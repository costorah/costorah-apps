package com.costorah.phone.passkey

import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import androidx.activity.result.ActivityResultLauncher
import androidx.browser.auth.AuthTabIntent
import androidx.browser.customtabs.CustomTabsClient
import java.security.MessageDigest

class AndroidPhone(private val context: Context) : Phone {
    /**
     * The person's default browser when it has Auth Tabs, otherwise Chrome. Other installed apps that say they have
     * them are left out. There is no fallback to an ordinary Custom Tab: its result would come as a link, and a link
     * can be opened by another app or sent by one (docs/ANDROID_PASSKEYS.md).
     */
    override fun browser(): String? =
        listOfNotNull(CustomTabsClient.getPackageName(context, null), CHROME)
            .firstOrNull { CustomTabsClient.isAuthTabSupported(context, it) }

    override fun certificates(): Set<String> {
        val info = context.packageManager.getPackageInfo(context.packageName, PackageManager.GET_SIGNING_CERTIFICATES)
        return info.signingInfo?.apkContentsSigners.orEmpty().map { fingerprint(it.toByteArray()) }.toSet()
    }

    companion object {
        const val CHROME = "com.android.chrome"

        fun fingerprint(certificate: ByteArray): String =
            MessageDigest.getInstance("SHA-256").digest(certificate).joinToString(":") { "%02X".format(it) }
    }
}

object AuthTab {
    /** Opens the step's page. Throws `ActivityNotFoundException` when [browser] is gone meanwhile. */
    fun open(launcher: ActivityResultLauncher<Intent>, browser: String, step: PasskeyStep) {
        val tab = AuthTabIntent.Builder().build()
        tab.intent.setPackage(browser)
        val page = Uri.parse(step.url)
        val back = Uri.parse(step.returnUrl)
        if (back.scheme == "https") {
            tab.launch(launcher, page, back.host!!, back.path!!)
        } else {
            tab.launch(launcher, page, back.scheme!!)
        }
    }
}
