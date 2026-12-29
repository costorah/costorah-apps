package com.costorah.phone.passkey

class PasskeyException(message: String) : Exception(message)

/** What the user reads when a passkey ceremony cannot run or does not finish. */
object PasskeyMessages {
    /** Codes the page check returns next to the WebAuthn DOMException names. */
    const val INSECURE = "Insecure"
    const val UNSUPPORTED = "Unsupported"

    const val NO_WEBVIEW =
        "The passkey window could not open. Check that Android System WebView is installed and turned on."

    fun pageFailed(origin: String, why: String) = "Could not open $origin for the passkey check ($why)."

    fun timedOut(origin: String) = "The passkey check did not finish in time. ${instead(origin)}"

    fun forError(name: String, detail: String, origin: String): String = when (name) {
        INSECURE -> "Passkeys need an https address, and $origin is not one."
        UNSUPPORTED, "NotSupportedError" -> "This app cannot use passkeys on this phone yet. ${instead(origin)}"
        "NotAllowedError", "AbortError" ->
            "The passkey check was cancelled, timed out, or is not allowed in this app yet. ${instead(origin)}"
        "SecurityError" -> "This app is not allowed to use passkeys for $origin. ${instead(origin)}"
        "InvalidStateError" -> "This phone already has a passkey for this account."
        else -> "The passkey check failed${if (detail.isBlank()) "" else ": $detail"}. ${instead(origin)}"
    }

    private fun instead(origin: String) = "You can open $origin/approve in your browser instead."
}
