package com.costorah.phone

import com.costorah.phone.passkey.CeremonyWaiter
import com.costorah.phone.passkey.PasskeyException
import com.costorah.phone.passkey.PasskeyMessages
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.test.currentTime
import kotlinx.coroutines.test.runTest
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

@OptIn(ExperimentalCoroutinesApi::class)
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34], application = android.app.Application::class)
class CeremonyWaiterTest {
    private val origin = "https://app.costorah.com"
    private val waiter = CeremonyWaiter()

    @Test
    fun aPageThatNeverAnswersEndsInAMessage() = runTest {
        val message = failure { waiter.run(origin, 75_000) {} }
        assertEquals(PasskeyMessages.timedOut(origin), message)
        assertEquals(75_000, currentTime)
    }

    @Test
    fun aRefusalFromThePageEndsInAMessage() = runTest {
        val message = failure { waiter.run(origin, 75_000) { waiter.error(it, "NotAllowedError", "raw browser text") } }
        assertTrue(message, message.contains("not allowed in this app yet"))
        assertTrue(message, message.contains("$origin/approve"))
        assertEquals(0, currentTime)
    }

    @Test
    fun anUnreadableAnswerIsAFailure() = runTest {
        val message = failure { waiter.run(origin, 75_000) { waiter.result(it, "not json") } }
        assertTrue(message, message.contains("could not be read"))
    }

    @Test
    fun aLateAnswerToAnEarlierCeremonyIsIgnored() = runTest {
        var first = 0
        failure { waiter.run(origin, 1_000) { first = it } }
        val got = waiter.run(origin, 1_000) {
            waiter.result(first, """{"id":"old"}""")
            waiter.error(first, "NotAllowedError", "")
            waiter.result(it, """{"id":"new"}""")
        }
        assertEquals("new", got.getString("id"))
    }

    @Test
    fun theTimeoutOutlastsTheCeremony() {
        assertEquals(315_000, CeremonyWaiter.timeoutFor(JSONObject().put("timeout", 300_000)))
        assertEquals(75_000, CeremonyWaiter.timeoutFor(JSONObject()))
    }

    private suspend fun failure(block: suspend () -> Unit): String {
        try {
            block()
        } catch (e: PasskeyException) {
            return e.message!!
        }
        fail("expected a PasskeyException")
        return ""
    }
}
