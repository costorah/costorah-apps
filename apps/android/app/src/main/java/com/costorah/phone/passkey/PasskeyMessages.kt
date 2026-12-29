package com.costorah.phone.passkey

object PasskeyMessages {
    const val OLD_APP = "This cloud needs a newer version of the Costorah app. Update the app."
    const val CANCELLED = "The passkey step was not finished, so nothing was changed. You can still continue it."
    const val TOO_LATE = "The passkey step took too long, so nothing was changed. Start again."
    const val NOT_SENT = "The passkey step could not be sent to Costorah. Check your connection, then tap Continue."

    fun noBrowser(origin: String) =
        "This needs Chrome 137 or newer, or another browser that has Auth Tabs, and this phone has none turned on. " +
            "Update or install Chrome. ${instead(origin)}"

    fun oldCloud(origin: String) =
        "The cloud at $origin is not ready for this app yet. It needs an update. ${instead(origin)}"

    fun notSetUp(origin: String) =
        "The cloud at $origin is not set up for the Android app yet. ${instead(origin)}"

    fun otherSigner(origin: String) =
        "The cloud at $origin does not know this copy of the app, so your browser would not give it the result. " +
            "Install Costorah from the place your cloud tells you. ${instead(origin)}"

    fun notVerified(origin: String) =
        "Your browser could not confirm that this app belongs to $origin, so it kept the result and nothing was changed. " +
            "Try again later, or use $origin/approve in your browser."

    fun notVerifiedInTime(origin: String) =
        "Your browser took too long to confirm that this app belongs to $origin, so nothing was changed. " +
            "Check your connection and start again."

    fun unclear(origin: String) =
        "The answer for the passkey step was not one this app expects, so nothing was changed. Start again, or use $origin/approve in your browser."

    private fun instead(origin: String) = "Until then you can use $origin/approve in your browser."
}
