package com.costorah.phone.passkey

import com.costorah.phone.data.CloudApi
import com.costorah.phone.data.CloudException
import com.costorah.phone.data.LocalStore
import com.costorah.phone.data.str
import com.costorah.phone.data.strings
import org.json.JSONObject
import java.io.IOException
import java.security.MessageDigest
import java.security.SecureRandom
import java.util.Base64

/** What the app needs to know about the phone it runs on. */
interface Phone {
    /** The browser that can do a passkey step for the app, or null. */
    fun browser(): String?

    /** SHA-256 fingerprints of the certificates this app is signed with, as `AB:CD:...`. */
    fun certificates(): Set<String>
}

/**
 * The app's half of docs/ANDROID_PASSKEYS.md. A step runs on the cloud's own page in a browser tab. The tab hands back
 * a one-time code, which the cloud takes only together with the secret that [start] made and never sent anywhere.
 *
 * Everything here that talks to the cloud blocks, so call it off the main thread.
 */
class PasskeySteps(
    private val api: CloudApi,
    private val store: LocalStore,
    private val phone: Phone,
    private val now: () -> Long = System::currentTimeMillis,
) {
    /** The step that is not finished, if there still is one for this cloud. */
    fun current(): PasskeyStep? {
        val step = store.passkeyStep ?: return null
        if (step.origin == api.origin && step.expiresAt > now()) return step
        store.passkeyStep = null
        return null
    }

    fun forget() {
        store.passkeyStep = null
    }

    /**
     * Whether this phone and this cloud can do a passkey step at all, and where the tab returns to. Ask this before an
     * e-mail code or an invite is used, so that nothing is lost to a step that cannot work.
     */
    fun check(): String {
        val origin = api.origin
        if (phone.browser() == null) throw PasskeyException(PasskeyMessages.noBrowser(origin))
        val info = try {
            api.get("/v1/app")
        } catch (e: CloudException) {
            throw if (e.status == 404) PasskeyException(PasskeyMessages.oldCloud(origin)) else e
        }
        if (info.optInt("version") != VERSION) throw PasskeyException(PasskeyMessages.OLD_APP)
        val returnUrl = info.str("return_url")
        // plain http is a local cloud, for debug builds only; see CloudApi.normalizeOrigin
        val local = origin.startsWith("http://")
        if (returnUrl != if (local) LOCAL_RETURN else "$origin/app/return") throw PasskeyException(PasskeyMessages.unclear(origin))
        if (!local) {
            val certs = info.optJSONArray("certs")?.strings().orEmpty()
            if (certs.isEmpty()) throw PasskeyException(PasskeyMessages.notSetUp(origin))
            if (phone.certificates().none { it in certs }) throw PasskeyException(PasskeyMessages.otherSigner(origin))
        }
        return returnUrl
    }

    /** Starts a step. It takes the place of an unfinished one. */
    fun start(purpose: Purpose, fields: JSONObject = JSONObject(), next: Purpose? = null): PasskeyStep {
        val returnUrl = check()
        val secret = b64url(ByteArray(32).also { SecureRandom().nextBytes(it) })
        val body = JSONObject(fields.toString()).put("purpose", purpose.wire).put("secret_hash", secretHash(secret))
        val started = api.post("/v1/app/start", body)
        val step = PasskeyStep(
            purpose = purpose,
            origin = api.origin,
            ceremony = started.str("ceremony"),
            secret = secret,
            returnUrl = returnUrl,
            expiresAt = now() + started.optLong("expires_in") * 1000,
            next = next,
        )
        if (!ID.matches(step.ceremony) || started.str("url") != step.url) throw PasskeyException(PasskeyMessages.unclear(api.origin))
        store.passkeyStep = step
        return step
    }

    /**
     * The address the browser handed back. Returns the step with its code, or null when the person cancelled on the
     * page; the step then stays open. Any other address ends the step.
     */
    fun returned(step: PasskeyStep, address: String?): PasskeyStep? {
        val query = address?.removePrefix(step.returnUrl + "?")
        if (query == null || query == address) return refuse(step)
        if (query == "error=cancelled") return null
        val code = query.removePrefix("code=")
        if (code == query || !ID.matches(code)) return refuse(step)
        return step.copy(code = code).also { store.passkeyStep = it }
    }

    /**
     * Carries the step out and returns the cloud's answer. When the cloud cannot be reached the step is kept with its
     * code, so that it can be tried again; any other end is final.
     */
    fun finish(step: PasskeyStep): JSONObject {
        val body = JSONObject().put("ceremony", step.ceremony).put("code", step.code).put("secret", step.secret)
        val answer = try {
            api.post("/v1/app/finish", body)
        } catch (e: IOException) {
            throw PasskeyException(PasskeyMessages.NOT_SENT)
        } catch (e: CloudException) {
            if (e.status >= 500) throw PasskeyException(PasskeyMessages.NOT_SENT)
            forget()
            throw e
        }
        forget()
        return answer
    }

    private fun refuse(step: PasskeyStep): Nothing {
        forget()
        throw PasskeyException(PasskeyMessages.unclear(step.origin))
    }

    companion object {
        private const val VERSION = 1

        /** An Auth Tab does not return to an http address, so a local cloud uses a scheme that nothing checks. */
        const val LOCAL_SCHEME = "com.costorah.phone.dev"
        private const val LOCAL_RETURN = "$LOCAL_SCHEME://return"
        private val ID = Regex("[A-Za-z0-9_-]{16,128}")

        private fun b64url(bytes: ByteArray): String = Base64.getUrlEncoder().withoutPadding().encodeToString(bytes)

        fun secretHash(secret: String): String =
            b64url(MessageDigest.getInstance("SHA-256").digest(secret.toByteArray(Charsets.US_ASCII)))
    }
}
