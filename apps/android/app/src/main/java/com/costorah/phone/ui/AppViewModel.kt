package com.costorah.phone.ui

import android.app.Application
import androidx.lifecycle.AndroidViewModel
import androidx.lifecycle.viewModelScope
import com.costorah.phone.data.Account
import com.costorah.phone.data.Approval
import com.costorah.phone.data.ApprovalsPage
import com.costorah.phone.data.Challenges
import com.costorah.phone.data.CloudApi
import com.costorah.phone.data.CloudException
import com.costorah.phone.data.LocalStore
import com.costorah.phone.data.UndoFile
import com.costorah.phone.data.UndoPage
import com.costorah.phone.data.assertionFromWebAuthn
import com.costorah.phone.data.parseAccount
import com.costorah.phone.data.parseApprovals
import com.costorah.phone.data.parseKill
import com.costorah.phone.data.parseUndo
import com.costorah.phone.passkey.OriginPasskey
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.json.JSONObject

enum class Tab { Approvals, Undo, Protect, Account }

enum class AuthStep { SignIn, SignUpCode, Recover }

data class UiState(
    val origin: String = CloudApi.DEFAULT_ORIGIN,
    val originDraft: String = CloudApi.DEFAULT_ORIGIN,
    val email: String = "",
    val invite: String = "",
    val signupMode: String = "open",
    val authStep: AuthStep = AuthStep.SignIn,
    val code: String = "",
    val recEmail: String = "",
    val recCode: String = "",
    val recRecovery: String = "",
    val recKeep: Boolean = false,
    val me: Account? = null,
    val tab: Tab = Tab.Approvals,
    val approvals: ApprovalsPage? = null,
    val undo: UndoPage? = null,
    val kept: Set<String> = emptySet(),
    val picked: Set<String> = emptySet(),
    val message: String? = null,
    val messageError: Boolean = false,
    val busy: Boolean = false,
    val passkeyPrompt: Boolean = false,
    val recoveryCodes: List<String> = emptyList(),
)

class AppViewModel(app: Application) : AndroidViewModel(app) {
    val store = LocalStore(app)
    val passkey = OriginPasskey()
    private val _state = MutableStateFlow(
        UiState(
            origin = store.origin,
            originDraft = store.origin,
            email = store.email,
            kept = store.keptUndo(),
        ),
    )
    val state: StateFlow<UiState> = _state
    private var api = CloudApi(store.origin, store.cookies)
    private var poll: Job? = null

    init {
        store.refusedOrigin?.let {
            say("The saved cloud origin $it does not use https, so the app is back on ${store.origin}.", true)
        }
        refreshSession()
        loadSignupMode()
    }

    fun setEmail(v: String) = _state.update { it.copy(email = v) }
    fun setInvite(v: String) = _state.update { it.copy(invite = v) }
    fun setCode(v: String) = _state.update { it.copy(code = v) }
    fun setOriginDraft(v: String) = _state.update { it.copy(originDraft = v) }
    fun setTab(tab: Tab) = _state.update { it.copy(tab = tab) }
    fun setRecEmail(v: String) = _state.update { it.copy(recEmail = v) }
    fun setRecCode(v: String) = _state.update { it.copy(recCode = v) }
    fun setRecRecovery(v: String) = _state.update { it.copy(recRecovery = v) }
    fun setRecKeep(v: Boolean) = _state.update { it.copy(recKeep = v) }
    fun openRecover() = _state.update { it.copy(authStep = AuthStep.Recover, recEmail = it.email) }
    fun closeRecover() = _state.update { it.copy(authStep = AuthStep.SignIn) }
    fun dismissCodes() = _state.update { it.copy(recoveryCodes = emptyList()) }
    fun clearMessage() = _state.update { it.copy(message = null) }

    fun applyOrigin() {
        viewModelScope.launch {
            try {
                val next = CloudApi.normalizeOrigin(_state.value.originDraft)
                store.origin = next
                store.cookies.clear()
                api = CloudApi(next, store.cookies)
                stopPoll()
                _state.update { it.copy(origin = next, originDraft = next, me = null, approvals = null, undo = null) }
                say("Cloud origin set to $next")
                loadSignupMode()
            } catch (e: Exception) {
                say(e.message ?: "That origin is not valid", true)
            }
        }
    }

    fun refreshSession() {
        viewModelScope.launch {
            try {
                val me = withContext(Dispatchers.IO) { parseAccount(api.get("/v1/me")) }
                _state.update { it.copy(me = me, email = me.email) }
                store.email = me.email
                startPoll()
                loadPhone()
            } catch (_: Exception) {
                stopPoll()
                _state.update { it.copy(me = null, approvals = null, undo = null) }
            }
        }
    }

    fun signIn() = launchWork {
        val email = _state.value.email.trim()
        store.email = email
        signInWithPasskey(email)
        refreshMe()
        say("Signed in.")
    }

    fun startSignup() = launchWork {
        val email = _state.value.email.trim()
        val invite = _state.value.invite.trim().ifBlank { null }
        val body = JSONObject().put("email", email)
        if (invite != null) body.put("invite", invite)
        passkey.prepare(api.origin)
        withContextIo { api.post("/v1/signup/email", body) }
        _state.update { it.copy(authStep = AuthStep.SignUpCode, code = "") }
        say("We sent a 6-digit code to $email.")
    }

    fun finishSignup() = launchWork {
        val s = _state.value
        val verify = JSONObject().put("email", s.email.trim()).put("code", s.code.trim())
        if (s.invite.isNotBlank()) verify.put("invite", s.invite.trim())
        passkey.prepare(api.origin)
        val start = withContextIo { api.post("/v1/signup/verify", verify) }
        _state.update { it.copy(passkeyPrompt = true) }
        val cred = passkey.create(start.getJSONObject("options"))
        val finish = JSONObject()
            .put("ceremony", start.getString("ceremony"))
            .put("credential", cred)
            .put("name", "Android phone")
        val done = withContextIo { api.post("/v1/signup/finish", finish) }
        val codes = done.optJSONArray("recovery_codes")
        val list = if (codes == null) emptyList() else (0 until codes.length()).map { codes.getString(it) }
        _state.update { it.copy(authStep = AuthStep.SignIn, recoveryCodes = list, tab = Tab.Account) }
        refreshMe()
        say("Account created. Save the recovery codes.")
    }

    fun sendRecover() = launchWork {
        passkey.prepare(api.origin)
        withContextIo { api.post("/v1/recover/start", JSONObject().put("email", _state.value.recEmail.trim())) }
        say("If this address has an account with recovery codes left, a code is on its way.")
    }

    fun finishRecover() = launchWork {
        val s = _state.value
        passkey.prepare(api.origin)
        val start = withContextIo {
            api.post(
                "/v1/recover/verify",
                JSONObject()
                    .put("email", s.recEmail.trim())
                    .put("code", s.recCode.trim())
                    .put("recovery_code", s.recRecovery.trim()),
            )
        }
        _state.update { it.copy(passkeyPrompt = true) }
        val cred = passkey.create(start.getJSONObject("options"))
        val finish = JSONObject()
            .put("ceremony", start.getString("ceremony"))
            .put("credential", cred)
            .put("name", "Android phone")
            .put("keep_passkeys", s.recKeep)
        withContextIo { api.post("/v1/recover/finish", finish) }
        _state.update { it.copy(authStep = AuthStep.SignIn) }
        refreshMe()
        say("You are back in with a new passkey. Confirm it on each laptop with aineb-agent approvers.")
    }

    fun deny(p: Approval) = launchWork {
        withContextIo {
            api.post("/v1/approvals/${p.id}", JSONObject().put("decision", "deny"))
        }
        say("Denied. The agent was told no.")
        loadPhone()
    }

    fun approve(p: Approval) = launchWork {
        val page = _state.value.approvals ?: throw IllegalStateException("Approvals are not loaded")
        if (!page.canApprove) throw IllegalStateException("Add a passkey that can approve first")
        passkey.prepare(api.origin)
        _state.update { it.copy(passkeyPrompt = true) }
        val ch = Challenges.b64url(Challenges.approval(p.deviceId, p.id, p.actionHash, "approve"))
        val cred = passkey.getCustom(ch, page.rpId, page.credentials)
        val assertion = assertionFromWebAuthn(cred)
        withContextIo {
            api.post(
                "/v1/approvals/${p.id}",
                JSONObject().put("decision", "approve").put("assertion", assertion.toJson()),
            )
        }
        say("Approved. The agent goes ahead.")
        loadPhone()
    }

    fun keepDeleted(files: List<UndoFile>) {
        store.keepUndo(files.map { it.key })
        _state.update { it.copy(kept = store.keptUndo()) }
    }

    fun togglePick(file: UndoFile) {
        if (!file.free) return
        _state.update {
            val next = it.picked.toMutableSet()
            if (!next.add(file.key)) next.remove(file.key)
            it.copy(picked = next)
        }
    }

    fun selectAllUndo() {
        val free = _state.value.undo?.files?.filter { it.free }.orEmpty()
        val all = free.isNotEmpty() && _state.value.picked.size == free.size
        _state.update { it.copy(picked = if (all) emptySet() else free.map { f -> f.key }.toSet()) }
    }

    fun putBackSelected() {
        val files = _state.value.undo?.files?.filter { it.key in _state.value.picked && it.free }.orEmpty()
        putBack(files)
    }

    fun putBack(files: List<UndoFile>) = launchWork {
        val page = _state.value.undo ?: throw IllegalStateException("Undo list is not loaded")
        if (!page.canApprove) throw IllegalStateException("Add a passkey that can approve first")
        if (files.isEmpty()) throw IllegalStateException("Choose the files to put back")
        passkey.prepare(api.origin)
        _state.update { it.copy(passkeyPrompt = true) }
        val skew = page.now - System.currentTimeMillis() / 1000
        val byDevice = files.groupBy { it.deviceId }
        for ((device, group) in byDevice) {
            val offers = group.map { it.offer }.distinct().sorted()
            val askedAt = System.currentTimeMillis() / 1000 + skew
            val ch = Challenges.b64url(Challenges.undo(device, askedAt, offers))
            val cred = passkey.getCustom(ch, page.rpId, page.credentials)
            val assertion = assertionFromWebAuthn(cred)
            val body = JSONObject()
                .put("device_id", device)
                .put("offers", org.json.JSONArray(offers))
                .put("asked_at", askedAt)
                .put("assertion", assertion.toJson())
            withContextIo { api.post("/v1/undo", body) }
        }
        _state.update { it.copy(picked = emptySet()) }
        say("Asked the laptop to put the files back.")
        loadPhone()
    }

    fun killOn() = launchWork {
        withContextIo { api.post("/v1/kill", JSONObject().put("on", true)) }
        say("Stopping agents on all your laptops.")
        loadPhone()
    }

    fun killOff() = launchWork {
        passkey.prepare(api.origin)
        val k = withContextIo { parseKill(api.get("/v1/kill")) }
        _state.update { it.copy(passkeyPrompt = true) }
        val ch = Challenges.b64url(Challenges.killOff(k.account, k.nextSeq))
        val cred = passkey.getCustom(ch, k.rpId, k.credentials)
        val assertion = assertionFromWebAuthn(cred)
        withContextIo {
            api.post("/v1/kill", JSONObject().put("on", false).put("assertion", assertion.toJson()))
        }
        say("Agents may run again on all your laptops.")
        loadPhone()
    }

    fun addPasskey() = launchWork {
        passkey.prepare(api.origin)
        val start = withWriteRetry { api.post("/v1/passkeys/start") }
        _state.update { it.copy(passkeyPrompt = true) }
        val cred = passkey.create(start.getJSONObject("options"))
        withWriteRetry {
            api.post(
                "/v1/passkeys/finish",
                JSONObject()
                    .put("ceremony", start.getString("ceremony"))
                    .put("credential", cred)
                    .put("name", "Android phone"),
            )
        }
        refreshMe()
        say("Passkey added. Confirm it on each laptop with aineb-agent approvers.")
    }

    fun logout() = launchWork {
        try {
            withContextIo { api.post("/v1/logout") }
        } catch (_: Exception) {
        }
        store.cookies.clear()
        stopPoll()
        _state.update { it.copy(me = null, approvals = null, undo = null, tab = Tab.Approvals) }
        say("Signed out.")
    }

    private suspend fun signInWithPasskey(email: String) {
        passkey.prepare(api.origin)
        val start = withContextIo { api.post("/v1/login/start", JSONObject().put("email", email)) }
        _state.update { it.copy(passkeyPrompt = true) }
        val cred = passkey.get(start.getJSONObject("options"))
        withContextIo {
            api.post(
                "/v1/login/finish",
                JSONObject().put("ceremony", start.getString("ceremony")).put("credential", cred),
            )
        }
    }

    private suspend fun refreshMe() {
        val me = withContextIo { parseAccount(api.get("/v1/me")) }
        store.email = me.email
        _state.update { it.copy(me = me, email = me.email) }
        startPoll()
        loadPhone()
    }

    private fun loadSignupMode() {
        viewModelScope.launch {
            try {
                val m = withContextIo { api.get("/v1/signup/mode") }
                _state.update { it.copy(signupMode = m.optString("mode", "open")) }
            } catch (_: Exception) {
                _state.update { it.copy(signupMode = "open") }
            }
        }
    }

    fun loadPhone() {
        if (_state.value.me == null) return
        viewModelScope.launch {
            try {
                val approvals = withContextIo { parseApprovals(api.get("/v1/approvals")) }
                val undo = withContextIo { parseUndo(api.get("/v1/undo")) }
                val newest = undo.files.maxOfOrNull { it.ts } ?: 0
                if (_state.value.tab == Tab.Undo && newest > 0) store.markUndoSeen(newest)
                _state.update { it.copy(approvals = approvals, undo = undo, kept = store.keptUndo()) }
            } catch (e: CloudException) {
                if (e.status == 401) {
                    store.cookies.clear()
                    stopPoll()
                    _state.update { it.copy(me = null) }
                }
            } catch (_: Exception) {
            }
        }
    }

    private fun startPoll() {
        if (poll?.isActive == true) return
        poll = viewModelScope.launch {
            while (isActive) {
                delay(3000)
                loadPhone()
            }
        }
    }

    private fun stopPoll() {
        poll?.cancel()
        poll = null
    }

    private fun launchWork(block: suspend () -> Unit) {
        viewModelScope.launch {
            _state.update { it.copy(busy = true, message = null) }
            try {
                block()
            } catch (e: Exception) {
                say(e.message ?: "Something went wrong", true)
            } finally {
                _state.update { it.copy(busy = false, passkeyPrompt = false) }
            }
        }
    }

    private suspend fun withWriteRetry(block: () -> JSONObject): JSONObject {
        return try {
            withContextIo(block)
        } catch (e: CloudException) {
            if (e.signInAgain && _state.value.me != null) {
                signInWithPasskey(_state.value.me!!.email)
                withContextIo(block)
            } else {
                throw e
            }
        }
    }

    private suspend fun <T> withContextIo(block: () -> T): T = withContext(Dispatchers.IO) { block() }

    private fun say(text: String, error: Boolean = false) {
        _state.update { it.copy(message = text, messageError = error) }
    }
}
