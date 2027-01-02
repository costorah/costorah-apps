package com.costorah.phone

import android.content.Context
import com.costorah.phone.data.CloudApi
import com.costorah.phone.data.CloudException
import com.costorah.phone.data.LocalStore
import com.costorah.phone.passkey.PasskeyException
import com.costorah.phone.passkey.PasskeyMessages
import com.costorah.phone.passkey.PasskeyStep
import com.costorah.phone.passkey.PasskeySteps
import com.costorah.phone.passkey.Purpose
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34], application = android.app.Application::class)
class PasskeyStepsTest {
    private val context: Context = RuntimeEnvironment.getApplication()
    private val cloud = FakeCloud()
    private val phone = TestPhone()
    private val store = LocalStore(context)
    private var time = 1_000_000L
    private val steps = steps(ORIGIN)

    private fun steps(origin: String) = PasskeySteps(CloudApi(origin, store.cookies, cloud.http), store, phone) { time }

    private fun signIn() = steps.start(Purpose.SignIn, JSONObject().put("email", "khan@example.com"))

    @Test
    fun onlyTheHashOfTheSecretLeavesThePhoneAtTheStart() {
        val step = signIn()
        val sent = cloud.sent("POST /v1/app/start").single()
        assertEquals("sign_in", sent.json.getString("purpose"))
        assertEquals("khan@example.com", sent.json.getString("email"))
        assertEquals(PasskeySteps.secretHash(step.secret), sent.json.getString("secret_hash"))
        assertFalse(sent.body.contains(step.secret))
        assertEquals("$ORIGIN/app/passkey#$CEREMONY", step.url)
        assertFalse(step.toString().contains(step.secret))
        assertNotEquals("a new one each time", step.secret, signIn().secret)
    }

    @Test
    fun theHashIsTheOneTheCloudMakes() {
        // RFC 7636, appendix B
        assertEquals("E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM", PasskeySteps.secretHash("dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk"))
    }

    @Test
    fun theCodeAndTheSecretFinishTheStepOnce() {
        val step = signIn()
        val signed = steps.returned(step, "$RETURN?code=$CODE")!!
        steps.finish(signed)
        val sent = cloud.sent("POST /v1/app/finish").single().json
        assertEquals(listOf(CEREMONY, CODE, step.secret), listOf("ceremony", "code", "secret").map(sent::getString))
        assertNull(steps.current())
    }

    @Test
    fun anAddressThatIsNotTheExpectedOneEndsTheStep() {
        val wrong = listOf(
            null, "", RETURN, "$RETURN?", "$RETURN?code=", "$RETURN?code=short", "$RETURN?code=$CODE&x=1", "$RETURN?code=$CODE#x",
            "$RETURN?x=1&code=$CODE", "$RETURN?error=other", "$RETURN/?code=$CODE", "$RETURN.example?code=$CODE",
            "http://app.costorah.com/app/return?code=$CODE", "https://evil.example/app/return?code=$CODE",
            "https://app.costorah.com:444/app/return?code=$CODE", "com.costorah.phone.dev://return?code=$CODE",
        )
        for (address in wrong) {
            val step = signIn()
            val e = assertThrows(address, PasskeyException::class.java) { steps.returned(step, address) }
            assertEquals(PasskeyMessages.unclear(ORIGIN), e.message)
            assertNull(address, steps.current())
        }
        assertTrue(cloud.sent("POST /v1/app/finish").isEmpty())
    }

    @Test
    fun aCancelledStepCanBeTakenUpAgainUntilItsTimeIsOver() {
        val step = signIn()
        assertNull(steps.returned(step, "$RETURN?error=cancelled"))
        assertEquals(step, steps.current())
        time += 299_999
        assertEquals(step, steps.current())
        time += 1
        assertNull(steps.current())
        assertNull(store.passkeyStep)
    }

    @Test
    fun aStepOutlivesTheAppAndStaysWithItsCloud() {
        val step = steps.start(Purpose.SignIn, next = Purpose.AddPasskey)
        val signed = steps.returned(step, "$RETURN?code=$CODE")
        val afterwards = LocalStore(context)
        assertEquals(signed, afterwards.passkeyStep)
        assertNull(steps("https://other.example").current())
        assertNull(afterwards.passkeyStep)
    }

    @Test
    fun aResultThatCouldNotBeSentIsKept() {
        val signed = steps.returned(signIn(), "$RETURN?code=$CODE")!!
        cloud.offline("POST /v1/app/finish")
        assertEquals(PasskeyMessages.NOT_SENT, assertThrows(PasskeyException::class.java) { steps.finish(signed) }.message)
        assertEquals(signed, steps.current())
        cloud.on("POST /v1/app/finish", 502, "<html>")
        assertEquals(PasskeyMessages.NOT_SENT, assertThrows(PasskeyException::class.java) { steps.finish(signed) }.message)
        assertEquals(signed, steps.current())
        cloud.on("POST /v1/app/finish", 400, """{"error":"used already"}""")
        assertEquals("used already", assertThrows(CloudException::class.java) { steps.finish(signed) }.message)
        assertNull(steps.current())
    }

    @Test
    fun nothingStartsWhenTheStepCouldNotWork() {
        fun refused(message: String) {
            assertEquals(message, assertThrows(PasskeyException::class.java) { signIn() }.message)
            assertTrue(cloud.sent("POST /v1/app/start").isEmpty())
            assertNull(store.passkeyStep)
        }
        fun info(certs: String, returns: String = RETURN, version: Int = 1) =
            cloud.on("GET /v1/app", 200, """{"version":$version,"return_url":"$returns","certs":$certs}""")

        phone.browser = null
        refused(PasskeyMessages.noBrowser(ORIGIN))
        phone.browser = "com.android.chrome"
        cloud.on("GET /v1/app", 404, "")
        refused(PasskeyMessages.oldCloud(ORIGIN))
        info("[]")
        refused(PasskeyMessages.notSetUp(ORIGIN))
        info("""["${CERT.replace("AB", "CD")}"]""")
        refused(PasskeyMessages.otherSigner(ORIGIN))
        info("""["$CERT"]""", version = 2)
        refused(PasskeyMessages.OLD_APP)
        // a return address that the browser would not check
        info("""["$CERT"]""", returns = "com.costorah.phone.dev://return")
        refused(PasskeyMessages.unclear(ORIGIN))
    }

    @Test
    fun aPageOnAnotherSiteIsNotOpened() {
        cloud.on("POST /v1/app/start", 200, """{"ceremony":"$CEREMONY","url":"https://evil.example/app/passkey#$CEREMONY","expires_in":300}""")
        assertEquals(PasskeyMessages.unclear(ORIGIN), assertThrows(PasskeyException::class.java) { signIn() }.message)
        assertNull(store.passkeyStep)
    }

    @Test
    fun aDamagedSavedStepIsIgnored() {
        store.passkeyStep = signIn()
        context.getSharedPreferences("costorah", Context.MODE_PRIVATE).edit().putString("passkey-step", """{"purpose":"x"}""").commit()
        assertNull(steps.current())
        assertEquals(PasskeyStep.fromJson(signIn().toJson()), store.passkeyStep)
    }
}
