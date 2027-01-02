package com.costorah.phone

import android.app.Application
import android.os.Looper
import androidx.browser.auth.AuthTabIntent
import com.costorah.phone.data.CloudApi
import com.costorah.phone.data.LocalStore
import com.costorah.phone.passkey.PasskeyMessages
import com.costorah.phone.passkey.PasskeyStep
import com.costorah.phone.passkey.Purpose
import com.costorah.phone.ui.AppViewModel
import com.costorah.phone.ui.AuthStep
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config

private const val ME = """{"email":"khan@example.com","account":"a","sessions":1,"passkeys":[],"devices":[]}"""

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34], application = Application::class)
class PasskeyFlowTest {
    private val app: Application = RuntimeEnvironment.getApplication()
    private val cloud = FakeCloud()
    private val phone = TestPhone()
    private val opened = mutableListOf<PasskeyStep>()

    private fun vm() = AppViewModel(app, cloud.http, phone).also { vm ->
        CoroutineScope(Dispatchers.Main).launch { vm.openTab.collect { opened += it } }
        until { cloud.sent("GET /v1/me").isNotEmpty() && !vm.state.value.busy }
    }

    private fun signedIn() {
        cloud.on("GET /v1/me", 200, ME)
        cloud.on("GET /v1/approvals", 200, """{"pending":[{"id":"r1","device_id":"d1"}],"history":[],"can_approve":true}""")
        cloud.on("GET /v1/undo", 200, """{"files":[{"device_id":"d1","offer":"o1"},{"device_id":"d1","offer":"o2"},{"device_id":"d2","offer":"o3"}],"now":1,"can_approve":true}""")
    }

    private fun until(what: () -> Boolean) {
        repeat(500) {
            shadowOf(Looper.getMainLooper()).idle()
            if (what()) return
            Thread.sleep(10)
        }
        fail("did not happen")
    }

    private fun AppViewModel.saying(text: String) = until { state.value.message == text && !state.value.busy }

    private fun AppViewModel.back(address: String = "$RETURN?code=$CODE") = tabClosed(AuthTabIntent.RESULT_OK, address)

    @Test
    fun signingIn() {
        cloud.on("GET /v1/me", 401, "")
        val vm = vm()
        vm.setEmail(" khan@example.com ")
        vm.signIn()
        until { opened.size == 1 }
        signedIn()
        vm.back()
        vm.saying("Signed in.")
        assertEquals("khan@example.com", vm.state.value.me?.email)
        assertNull(vm.state.value.unfinished)
    }

    @Test
    fun theAppWasClosedWhileTheTabWasOpen() {
        cloud.on("GET /v1/me", 401, "")
        val first = vm()
        first.setEmail("khan@example.com")
        first.signIn()
        until { opened.size == 1 }

        val second = vm()
        assertEquals(Purpose.SignIn, second.state.value.unfinished)
        signedIn()
        second.back()
        second.saying("Signed in.")
        assertEquals(opened[0].secret, cloud.sent("POST /v1/app/finish").single().json.getString("secret"))
    }

    @Test
    fun aClosedTabCanBeOpenedAgain() {
        signedIn()
        val vm = vm()
        vm.killOff()
        until { opened.size == 1 }
        vm.tabClosed(AuthTabIntent.RESULT_CANCELED, null)
        vm.saying(PasskeyMessages.CANCELLED)
        assertEquals(Purpose.KillOff, vm.state.value.unfinished)
        vm.continueStep()
        until { opened.size == 2 }
        assertEquals(opened[0], opened[1])
        assertEquals(1, cloud.sent("POST /v1/app/start").size)
        vm.back("$RETURN?error=cancelled")
        vm.saying(PasskeyMessages.CANCELLED)
        vm.dropStep()
        assertNull(vm.state.value.unfinished)
        assertNull(vm.store.passkeyStep)
        assertTrue(cloud.sent("POST /v1/app/finish").isEmpty())
    }

    @Test
    fun otherWaysForTheTabToClose() {
        signedIn()
        val vm = vm()
        for ((result, message) in mapOf(
            AuthTabIntent.RESULT_VERIFICATION_FAILED to PasskeyMessages.notVerified(ORIGIN),
            AuthTabIntent.RESULT_VERIFICATION_TIMED_OUT to PasskeyMessages.notVerifiedInTime(ORIGIN),
            AuthTabIntent.RESULT_UNKNOWN_CODE to PasskeyMessages.unclear(ORIGIN),
        )) {
            opened.clear()
            vm.killOff()
            until { opened.size == 1 }
            vm.tabClosed(result, null)
            vm.saying(message)
            assertNull(vm.state.value.unfinished)
        }
        // its time ran out while the tab was open
        vm.back()
        vm.saying(PasskeyMessages.TOO_LATE)
        assertTrue(cloud.sent("POST /v1/app/finish").isEmpty())
    }

    @Test
    fun aResultThatWasNotSentIsSentAgainWithoutTheBrowser() {
        signedIn()
        val vm = vm()
        until { vm.state.value.approvals != null }
        cloud.offline("POST /v1/app/finish")
        vm.approve(vm.state.value.approvals!!.pending.single())
        until { opened.size == 1 }
        vm.back()
        vm.saying(PasskeyMessages.NOT_SENT)
        assertEquals(Purpose.Approve, vm.state.value.unfinished)
        cloud.on("POST /v1/app/finish", 200, """{"ok":true}""")
        vm.continueStep()
        vm.saying("Approved. The agent goes ahead.")
        assertEquals(1, opened.size)
        assertEquals("r1", cloud.sent("POST /v1/app/start").single().json.getString("id"))
    }

    @Test
    fun filesOfTwoLaptopsAreOneStep() {
        signedIn()
        val vm = vm()
        until { vm.state.value.undo != null }
        vm.putBack(vm.state.value.undo!!.files)
        until { opened.size == 1 }
        assertEquals(
            """[{"device_id":"d1","offers":["o1","o2"]},{"device_id":"d2","offers":["o3"]}]""",
            cloud.sent("POST /v1/app/start").single().json.getJSONArray("laptops").toString(),
        )
        cloud.on("POST /v1/app/finish", 200, """{"ok":false,"asked":2,"error":"not on the list any more"}""")
        vm.back()
        vm.saying("Asked for some of the files. The others: not on the list any more")
    }

    @Test
    fun addingAPasskeySignsInFirstWhenTheCloudAsksForIt() {
        signedIn()
        val vm = vm()
        until { vm.state.value.me != null }
        var fresh = false
        val started = """{"ceremony":"$CEREMONY","url":"$ORIGIN/app/passkey#$CEREMONY","expires_in":300}"""
        cloud.on("POST /v1/app/start") {
            val purpose = cloud.sent("POST /v1/app/start").last().json.getString("purpose")
            if (purpose == "add_passkey" && !fresh) 403 to """{"error":"sign in again","sign_in_again":true}""" else 200 to started
        }
        vm.addPasskey()
        until { opened.size == 1 }
        assertEquals(Purpose.SignIn, opened[0].purpose)
        fresh = true
        vm.back()
        until { opened.size == 2 }
        assertEquals(Purpose.AddPasskey, opened[1].purpose)
        until { !vm.state.value.busy }
        vm.back()
        vm.saying("Passkey added. Confirm it on each laptop with aineb-agent approvers.")
    }

    @Test
    fun signUpAndRecoveryCodesAreNotSentForAStepThatCannotWork() {
        cloud.on("GET /v1/app", 404, "")
        val vm = vm()
        vm.setEmail("khan@example.com")
        vm.setInvite("CST-1")
        vm.startSignup()
        vm.saying(PasskeyMessages.oldCloud(ORIGIN))
        vm.openRecover()
        vm.sendRecover()
        until { vm.state.value.message != null && !vm.state.value.busy }
        vm.finishSignup()
        until { cloud.sent("GET /v1/app").size == 3 && !vm.state.value.busy }
        vm.finishRecover()
        until { cloud.sent("GET /v1/app").size == 4 && !vm.state.value.busy }
        assertTrue(cloud.calls.none { it.route.startsWith("POST") })
    }

    @Test
    fun signingUpShowsTheRecoveryCodes() {
        val vm = vm()
        cloud.on("POST /v1/signup/email", 200, "{}")
        vm.setEmail("khan@example.com")
        vm.startSignup()
        until { vm.state.value.authStep == AuthStep.SignUpCode && !vm.state.value.busy }
        vm.setCode("123456")
        vm.finishSignup()
        until { opened.size == 1 }
        val sent = cloud.sent("POST /v1/app/start").single().json
        assertEquals(listOf("sign_up", "khan@example.com", "123456"), listOf("purpose", "email", "code").map(sent::getString))
        assertTrue("the e-mail code is not kept", !vm.store.passkeyStep!!.toJson().toString().contains("123456"))
        signedIn()
        cloud.on("POST /v1/app/finish", 200, """{"recovery_codes":["one","two"]}""")
        vm.back()
        vm.saying("Account created. Save the recovery codes.")
        assertEquals(listOf("one", "two"), vm.state.value.recoveryCodes)
    }

    @Test
    fun signingOutForgetsTheStep() {
        signedIn()
        val vm = vm()
        vm.killOff()
        until { opened.size == 1 && !vm.state.value.busy }
        assertNotNull(vm.store.passkeyStep)
        vm.logout()
        vm.saying("Signed out.")
        assertNull(LocalStore(app).passkeyStep)
        assertEquals(CloudApi.DEFAULT_ORIGIN, vm.state.value.origin)
    }
}
