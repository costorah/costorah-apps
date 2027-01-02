package com.costorah.phone.ui

import android.app.Application
import androidx.browser.auth.AuthTabIntent
import androidx.lifecycle.AndroidViewModel
import androidx.lifecycle.viewModelScope
import com.costorah.phone.data.Account
import com.costorah.phone.data.Approval
import com.costorah.phone.data.ApprovalsPage
import com.costorah.phone.data.CloudApi
import com.costorah.phone.data.CloudException
import com.costorah.phone.data.LocalStore
import com.costorah.phone.data.UndoFile
import com.costorah.phone.data.UndoPage
import com.costorah.phone.data.bool
import com.costorah.phone.data.parseAccount
import com.costorah.phone.data.parseApprovals
import com.costorah.phone.data.parseUndo
import com.costorah.phone.data.str
import com.costorah.phone.data.strings
import com.costorah.phone.passkey.AndroidPhone
import com.costorah.phone.passkey.PasskeyException
import com.costorah.phone.passkey.PasskeyMessages
import com.costorah.phone.passkey.PasskeyStep
import com.costorah.phone.passkey.PasskeySteps
import com.costorah.phone.passkey.Phone
import com.costorah.phone.passkey.Purpose
import com.costorah.phone.push.Push
import com.costorah.phone.push.PushRegistration
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.receiveAsFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import okhttp3.OkHttpClient
import org.json.JSONArray
import org.json.JSONObject
import java.io.IOException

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
    /** A passkey step that was started and can still be continued. */
    val unfinished: Purpose? = null,
    val recoveryCodes: List<String> = emptyList(),
    /** After sign-in, ask in plain language before the Android notification prompt. */
    val askNotify: Boolean = false,
)

class AppViewModel @JvmOverloads constructor(
    app: Application,
    private val http: OkHttpClient = OkHttpClient(),
    private val phone: Phone = AndroidPhone(app),
) : AndroidViewModel(app) {
    val store = LocalStore(app)
    private val _state = MutableStateFlow(
        UiState(
            origin = store.origin,
            originDraft = store.origin,
            email = store.email,
            kept = store.keptUndo(),
        ),
    )
    val state: StateFlow<UiState> = _state
    private var api = CloudApi(store.origin, store.cookies, http)
    private var steps = PasskeySteps(api, store, phone)
    private var poll: Job? = null
    private var sessionCheck: Job? = null
    private var stepEnds: Job? = null

    private val tabs = Channel<PasskeyStep>(Channel.CONFLATED)

    /** Passkey steps whose page the activity opens in the browser. */
    val openTab = tabs.receiveAsFlow()

    init {
        store.refusedOrigin?.let { saved ->
            val text = if (runCatching { CloudApi.normalizeOrigin(saved) }.isFailure) {
                "The saved cloud origin $saved does not use https, so the app is back on ${store.origin}."
            } else {
                "The saved cloud origin $saved is not the default, so the app is back on ${store.origin}."
            }
            say(text, true)
        }
        // Android may have closed the app while the browser tab was open
        showUnfinished()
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
                withContextIo { PushRegistration.unregister(api, store) }
                store.origin = next
                store.cookies.clear()
                api = CloudApi(next, store.cookies, http)
                dropStep()
                steps = PasskeySteps(api, store, phone)
                stopPoll()
                _state.update { it.copy(origin = next, originDraft = next, me = null, approvals = null, undo = null, askNotify = false) }
                say("Cloud origin set to $next")
                loadSignupMode()
            } catch (e: Exception) {
                say(e.message ?: "That origin is not valid", true)
            }
        }
    }

    fun refreshSession() {
        sessionCheck = viewModelScope.launch {
            try {
                val me = withContext(Dispatchers.IO) { parseAccount(api.get("/v1/me")) }
                _state.update { it.copy(me = me, email = me.email) }
                store.email = me.email
                signedInReady()
            } catch (e: CancellationException) {
                throw e
            } catch (_: Exception) {
                stopPoll()
                _state.update { it.copy(me = null, approvals = null, undo = null) }
            }
        }
    }

    fun signIn() = launchWork {
        val email = _state.value.email.trim()
        store.email = email
        begin(Purpose.SignIn, JSONObject().put("email", email))
    }

    fun startSignup() = launchWork {
        val email = _state.value.email.trim()
        val invite = _state.value.invite.trim().ifBlank { null }
        val body = JSONObject().put("email", email)
        if (invite != null) body.put("invite", invite)
        withContextIo { steps.check() }
        withContextIo { api.post("/v1/signup/email", body) }
        _state.update { it.copy(authStep = AuthStep.SignUpCode, code = "") }
        say("We sent a 6-digit code to $email.")
    }

    fun finishSignup() = launchWork {
        val s = _state.value
        val fields = JSONObject().put("email", s.email.trim()).put("code", s.code.trim()).put("name", PASSKEY_NAME)
        if (s.invite.isNotBlank()) fields.put("invite", s.invite.trim())
        begin(Purpose.SignUp, fields)
    }

    fun sendRecover() = launchWork {
        withContextIo { steps.check() }
        withContextIo { api.post("/v1/recover/start", JSONObject().put("email", _state.value.recEmail.trim())) }
        say("If this address has an account with recovery codes left, a code is on its way.")
    }

    fun finishRecover() = launchWork {
        val s = _state.value
        begin(
            Purpose.Recover,
            JSONObject()
                .put("email", s.recEmail.trim())
                .put("code", s.recCode.trim())
                .put("recovery_code", s.recRecovery.trim())
                .put("name", PASSKEY_NAME)
                .put("keep_passkeys", s.recKeep),
        )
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
        begin(Purpose.Approve, JSONObject().put("id", p.id))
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
        val laptops = files.groupBy { it.deviceId }.map { (device, group) ->
            JSONObject().put("device_id", device).put("offers", JSONArray(group.map { it.offer }))
        }
        begin(Purpose.PutBack, JSONObject().put("laptops", JSONArray(laptops)))
    }

    fun killOn() = launchWork {
        withContextIo { api.post("/v1/kill", JSONObject().put("on", true)) }
        say("Stopping agents on all your laptops.")
        loadPhone()
    }

    fun killOff() = launchWork { begin(Purpose.KillOff) }

    fun addPasskey() = launchWork { beginAddPasskey() }

    /** Opens the unfinished step again, or sends its result when that is all that is missing. */
    fun continueStep() = launchWork {
        val step = withContextIo { steps.current() } ?: return@launchWork stepIsOver()
        if (step.code == null) tabs.send(step) else carryOut(step)
    }

    fun dropStep() {
        steps.forget()
        showUnfinished()
    }

    /** The browser tab closed. [result] is one of the codes in [AuthTabIntent]. */
    fun tabClosed(result: Int, address: String?) = launchWork {
        val step = withContextIo { steps.current() } ?: return@launchWork stepIsOver()
        when (result) {
            AuthTabIntent.RESULT_OK -> {
                val signed = withContextIo { steps.returned(step, address) } ?: throw PasskeyException(PasskeyMessages.CANCELLED)
                carryOut(signed)
            }
            AuthTabIntent.RESULT_CANCELED -> throw PasskeyException(PasskeyMessages.CANCELLED)
            AuthTabIntent.RESULT_VERIFICATION_FAILED -> endStep(PasskeyMessages.notVerified(step.origin))
            AuthTabIntent.RESULT_VERIFICATION_TIMED_OUT -> endStep(PasskeyMessages.notVerifiedInTime(step.origin))
            else -> endStep(PasskeyMessages.unclear(step.origin))
        }
    }

    /** The browser was removed or turned off since the step began. */
    fun tabNotOpened() = say(PasskeyMessages.noBrowser(api.origin), true)

    fun browser(): String? = phone.browser()

    fun logout() = launchWork {
        withContextIo { PushRegistration.unregister(api, store) }
        try {
            withContextIo { api.post("/v1/logout") }
        } catch (_: Exception) {
        }
        store.cookies.clear()
        dropStep()
        stopPoll()
        _state.update { it.copy(me = null, approvals = null, undo = null, tab = Tab.Approvals, askNotify = false) }
        say("Signed out.")
    }

    fun openApprovalsFromNotification() {
        _state.update { it.copy(tab = Tab.Approvals) }
        loadPhone()
    }

    fun acceptNotifyPrompt() {
        store.askedNotifyPermission = true
        _state.update { it.copy(askNotify = false) }
    }

    fun skipNotifyPrompt() {
        store.askedNotifyPermission = true
        _state.update { it.copy(askNotify = false) }
    }

    private suspend fun begin(purpose: Purpose, fields: JSONObject = JSONObject(), next: Purpose? = null) {
        val step = withContextIo { steps.start(purpose, fields, next) }
        tabs.send(step)
    }

    /** The cloud adds a passkey only shortly after a sign-in, so that may have to come first. */
    private suspend fun beginAddPasskey() {
        try {
            begin(Purpose.AddPasskey, JSONObject().put("name", PASSKEY_NAME))
        } catch (e: CloudException) {
            signInFirst(e, Purpose.AddPasskey)
        }
    }

    private suspend fun signInFirst(e: CloudException, next: Purpose) {
        val me = _state.value.me
        if (!e.signInAgain || me == null) throw e
        begin(Purpose.SignIn, JSONObject().put("email", me.email), next)
    }

    private suspend fun carryOut(step: PasskeyStep) {
        // the check that began when the app started knows nothing of the session that these steps bring
        if (step.purpose in BRING_A_SESSION) sessionCheck?.cancel()
        val answer = try {
            withContextIo { steps.finish(step) }
        } catch (e: Exception) {
            if (step.purpose in BRING_A_SESSION && _state.value.me == null) refreshSession()
            if (e is CloudException && step.purpose == Purpose.AddPasskey) return signInFirst(e, Purpose.AddPasskey)
            throw e
        }
        when (step.purpose) {
            Purpose.SignIn -> {
                refreshMe()
                if (step.next == Purpose.AddPasskey) beginAddPasskey() else say("Signed in.")
            }
            Purpose.SignUp -> {
                val codes = answer.optJSONArray("recovery_codes")?.strings().orEmpty()
                _state.update { it.copy(authStep = AuthStep.SignIn, recoveryCodes = codes, tab = Tab.Account) }
                refreshMe()
                say("Account created. Save the recovery codes.")
            }
            Purpose.Recover -> {
                _state.update { it.copy(authStep = AuthStep.SignIn) }
                refreshMe()
                say("You are back in with a new passkey. Confirm it on each laptop with aineb-agent approvers.")
            }
            Purpose.AddPasskey -> {
                refreshMe()
                say("Passkey added. Confirm it on each laptop with aineb-agent approvers.")
            }
            Purpose.Approve -> {
                say("Approved. The agent goes ahead.")
                loadPhone()
            }
            Purpose.PutBack -> {
                _state.update { it.copy(picked = emptySet()) }
                if (answer.bool("ok")) say("Asked the laptop to put the files back.")
                else say("Asked for some of the files. The others: ${answer.str("error")}", true)
                loadPhone()
            }
            Purpose.KillOff -> {
                say("Agents may run again on all your laptops.")
                loadPhone()
            }
        }
    }

    /** Shows the unfinished step, if there is one, for as long as it lasts. */
    private fun showUnfinished() {
        val step = steps.current()
        stepEnds?.cancel()
        _state.update { it.copy(unfinished = step?.purpose) }
        if (step != null) stepEnds = viewModelScope.launch {
            delay(step.expiresAt - System.currentTimeMillis())
            _state.update { it.copy(unfinished = null) }
        }
    }

    private fun stepIsOver() = endStep(PasskeyMessages.TOO_LATE)

    private fun endStep(why: String) {
        steps.forget()
        throw PasskeyException(why)
    }

    private suspend fun refreshMe() {
        val me = withContextIo { parseAccount(api.get("/v1/me")) }
        store.email = me.email
        _state.update { it.copy(me = me, email = me.email) }
        signedInReady()
    }

    private fun signedInReady() {
        startPoll()
        loadPhone()
        maybeAskNotify()
        viewModelScope.launch(Dispatchers.IO) { Push.sync(getApplication(), api, store) }
    }

    private fun maybeAskNotify() {
        if (!Push.needsPermissionPrompt(getApplication())) return
        if (store.askedNotifyPermission) return
        _state.update { it.copy(askNotify = true) }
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
                    store.pushToken = null
                    stopPoll()
                    _state.update { it.copy(me = null, askNotify = false) }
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
            } catch (e: IOException) {
                say("Costorah could not be reached at ${api.origin}. Check your connection and try again.", true)
            } catch (e: Exception) {
                say(e.message ?: "Something went wrong", true)
            } finally {
                showUnfinished()
                _state.update { it.copy(busy = false) }
            }
        }
    }

    private suspend fun <T> withContextIo(block: () -> T): T = withContext(Dispatchers.IO) { block() }

    private fun say(text: String, error: Boolean = false) {
        _state.update { it.copy(message = text, messageError = error) }
    }

    private companion object {
        const val PASSKEY_NAME = "Android phone"
        val BRING_A_SESSION = setOf(Purpose.SignIn, Purpose.SignUp, Purpose.Recover)
    }
}
