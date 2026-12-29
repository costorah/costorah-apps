package com.costorah.phone.passkey

import org.json.JSONObject

/** What the person reads when a passkey step cannot run or does not finish. */
class PasskeyException(message: String) : Exception(message)

/** What a passkey step is for, by the cloud's name for it. */
enum class Purpose(val wire: String, val label: String) {
    SignIn("sign_in", "Sign in"),
    SignUp("sign_up", "Create your account"),
    Recover("recover", "Recover your account"),
    AddPasskey("add_passkey", "Add a passkey"),
    Approve("approve", "Approve a step"),
    PutBack("put_back", "Put files back"),
    KillOff("kill_off", "Let agents run again"),
}

/**
 * A passkey step that was started and is not finished. It is kept on the phone, because Android may close the app
 * while the browser tab is in front, and the result is worth nothing without [secret].
 */
data class PasskeyStep(
    val purpose: Purpose,
    val origin: String,
    val ceremony: String,
    val secret: String,
    val returnUrl: String,
    val expiresAt: Long,
    /** The one-time code, once the browser has handed it back. */
    val code: String? = null,
    /** What to do after this step: signing in again comes before adding a passkey. */
    val next: Purpose? = null,
) {
    val url: String get() = "$origin/app/passkey#$ceremony"

    fun toJson(): JSONObject = JSONObject()
        .put("purpose", purpose.wire)
        .put("origin", origin)
        .put("ceremony", ceremony)
        .put("secret", secret)
        .put("return_url", returnUrl)
        .put("expires_at", expiresAt)
        .putOpt("code", code)
        .putOpt("next", next?.wire)

    /** Without the secret and the code, so that they do not end up in a log. */
    override fun toString() = "PasskeyStep(${purpose.wire}, $origin)"

    companion object {
        fun fromJson(o: JSONObject): PasskeyStep = PasskeyStep(
            purpose = purpose(o.getString("purpose"))!!,
            origin = o.getString("origin"),
            ceremony = o.getString("ceremony"),
            secret = o.getString("secret"),
            returnUrl = o.getString("return_url"),
            expiresAt = o.getLong("expires_at"),
            code = o.optString("code").ifEmpty { null },
            next = purpose(o.optString("next")),
        )

        private fun purpose(wire: String) = Purpose.entries.find { it.wire == wire }
    }
}
