package com.costorah.phone

import android.app.Activity
import android.app.Application
import android.content.ComponentName
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.ActivityInfo
import android.content.pm.ApplicationInfo
import android.content.pm.ResolveInfo
import android.net.Uri
import android.os.Bundle
import android.os.Looper
import androidx.activity.result.ActivityResultLauncher
import androidx.activity.result.contract.ActivityResultContract
import androidx.activity.result.contract.ActivityResultContracts
import androidx.browser.auth.AuthTabIntent
import androidx.browser.customtabs.CustomTabsService
import androidx.core.app.ActivityOptionsCompat
import androidx.lifecycle.ViewModelProvider
import com.costorah.phone.data.LocalStore
import com.costorah.phone.passkey.AndroidPhone
import com.costorah.phone.passkey.AuthTab
import com.costorah.phone.passkey.PasskeyStep
import com.costorah.phone.passkey.Purpose
import com.costorah.phone.ui.AppViewModel
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34], application = Application::class)
class AuthTabTest {
    private val app: Application = RuntimeEnvironment.getApplication()
    private val packages = shadowOf(app.packageManager)

    @Before
    fun keepStandInOrigin() {
        LocalStore.customOriginForTests = true
    }

    @After
    fun forgetStandInOrigin() {
        LocalStore.customOriginForTests = null
    }

    private fun install(name: String, authTab: Boolean, default: Boolean = false) {
        val service = ComponentName(name, "$name.Tabs")
        packages.addServiceIfNotPresent(service)
        packages.addIntentFilterForService(
            service,
            IntentFilter(CustomTabsService.ACTION_CUSTOM_TABS_CONNECTION).apply { if (authTab) addCategory(CustomTabsService.CATEGORY_AUTH_TAB) },
        )
        if (default) {
            val web = ResolveInfo().apply {
                activityInfo = ActivityInfo().apply {
                    packageName = name
                    this.name = "$name.Main"
                    applicationInfo = ApplicationInfo().apply { packageName = name }
                }
            }
            @Suppress("DEPRECATION")
            packages.addResolveInfoForIntent(Intent(Intent.ACTION_VIEW, Uri.parse("http://")), web)
        }
    }

    @Test
    fun aBrowserWithoutAuthTabsIsNotUsed() {
        val phone = AndroidPhone(app)
        assertNull(phone.browser())
        install("com.android.chrome", authTab = false)
        assertNull("an old Chrome", phone.browser())
        install("org.example.other", authTab = true)
        assertNull("not the default browser and not Chrome", phone.browser())
    }

    @Test
    fun theDefaultBrowserComesFirst() {
        install("com.android.chrome", authTab = true)
        assertEquals("com.android.chrome", AndroidPhone(app).browser())
        install("org.example.browser", authTab = true, default = true)
        assertEquals("org.example.browser", AndroidPhone(app).browser())
    }

    @Test
    fun chromeStandsInForADefaultBrowserWithoutAuthTabs() {
        install("com.android.chrome", authTab = true)
        install("org.example.browser", authTab = false, default = true)
        assertEquals("com.android.chrome", AndroidPhone(app).browser())
    }

    @Test
    fun fingerprintsAreWrittenAsTheCloudWritesThem() {
        assertEquals(
            "BA:78:16:BF:8F:01:CF:EA:41:41:40:DE:5D:AE:22:23:B0:03:61:A3:96:17:7A:9C:B4:10:FF:61:F2:00:15:AD",
            AndroidPhone.fingerprint("abc".toByteArray()),
        )
    }

    private fun step(origin: String, back: String) =
        PasskeyStep(Purpose.SignIn, origin, CEREMONY, "s".repeat(43), back, System.currentTimeMillis() + 60_000)

    private fun launched(step: PasskeyStep): Intent {
        var got: Intent? = null
        AuthTab.open(object : ActivityResultLauncher<Intent>() {
            override fun launch(input: Intent, options: ActivityOptionsCompat?) { got = input }
            override fun unregister() = Unit
            override val contract: ActivityResultContract<Intent, *> = ActivityResultContracts.StartActivityForResult()
        }, "com.android.chrome", step)
        return got!!
    }

    @Test
    fun theTabKnowsWhereItReturnsTo() {
        val web = launched(step(ORIGIN, RETURN))
        assertEquals("com.android.chrome", web.`package`)
        assertEquals("$ORIGIN/app/passkey#$CEREMONY", web.dataString)
        assertTrue(web.getBooleanExtra(AuthTabIntent.EXTRA_LAUNCH_AUTH_TAB, false))
        assertEquals("app.costorah.com", web.getStringExtra(AuthTabIntent.EXTRA_HTTPS_REDIRECT_HOST))
        assertEquals("/app/return", web.getStringExtra(AuthTabIntent.EXTRA_HTTPS_REDIRECT_PATH))
        assertFalse(web.hasExtra(AuthTabIntent.EXTRA_REDIRECT_SCHEME))
        assertFalse("the secret stays here", web.extras.toString().contains("ssss"))

        val local = launched(step("http://localhost:8787", "com.costorah.phone.dev://return"))
        assertEquals("com.costorah.phone.dev", local.getStringExtra(AuthTabIntent.EXTRA_REDIRECT_SCHEME))
        assertFalse(local.hasExtra(AuthTabIntent.EXTRA_HTTPS_REDIRECT_HOST))
    }

    @Test
    fun theResultReachesAnActivityThatAndroidMadeAnew() {
        install("com.android.chrome", authTab = true)
        val nowhere = "https://localhost:1"
        val store = LocalStore(app)
        store.origin = nowhere
        store.passkeyStep = step(nowhere, "$nowhere/app/return")

        val before = Robolectric.buildActivity(MainActivity::class.java).setup()
        val vm = ViewModelProvider(before.get())[AppViewModel::class.java]
        vm.continueStep()
        until { shadowOf(before.get()).peekNextStartedActivityForResult() != null }
        val asked = shadowOf(before.get()).nextStartedActivityForResult
        assertEquals("$nowhere/app/passkey#$CEREMONY", asked.intent.dataString)
        val saved = Bundle()
        before.pause().stop().saveInstanceState(saved).destroy()

        val after = Robolectric.buildActivity(MainActivity::class.java).create(saved)
        after.get().activityResultRegistry.dispatchResult(asked.requestCode, Activity.RESULT_OK, Intent().setData(Uri.parse("$nowhere/app/return?code=$CODE")))
        after.start().resume()
        // nothing listens there, so the step stays, now with its code
        until { LocalStore(app).passkeyStep?.code == CODE }
    }

    private fun until(what: () -> Boolean) {
        repeat(500) {
            shadowOf(Looper.getMainLooper()).idle()
            if (what()) return
            Thread.sleep(10)
        }
        throw AssertionError("did not happen")
    }
}
