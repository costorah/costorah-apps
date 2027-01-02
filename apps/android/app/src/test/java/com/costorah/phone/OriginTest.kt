package com.costorah.phone

import com.costorah.phone.data.CloudApi
import org.junit.Assert.assertEquals
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test

class OriginTest {
    @Test
    fun httpsIsNormalizedWhetherOrNotHttpIsAllowed() {
        for (allowHttp in listOf(true, false)) {
            assertEquals("https://app.costorah.com", CloudApi.normalizeOrigin(" https://app.costorah.com/ ", allowHttp))
            assertEquals("https://app.costorah.com", CloudApi.normalizeOrigin("HTTPS://App.Costorah.com:443", allowHttp))
            assertEquals("https://cloud.example:8443", CloudApi.normalizeOrigin("https://cloud.example:8443", allowHttp))
        }
    }

    @Test
    fun httpIsAcceptedOnlyWhenAllowed() {
        assertEquals("http://127.0.0.1:8787", CloudApi.normalizeOrigin("http://127.0.0.1:8787", allowHttp = true))
        for (raw in listOf("http://127.0.0.1:8787", "http://app.costorah.com", "HTTP://app.costorah.com", " http://localhost ")) {
            val message = refusal(raw, allowHttp = false)
            assertTrue(message, message.contains("only connects over https"))
        }
    }

    @Test
    fun theRefusalNamesOnlySchemesThatWork() {
        assertEquals("The cloud origin must start with https://", refusal("app.costorah.com", allowHttp = false))
        assertEquals("The cloud origin must start with http:// or https://", refusal("ftp://a.example", allowHttp = true))
        assertTrue(refusal("https://not a host", allowHttp = false).contains("not a valid address"))
        assertTrue(refusal("", allowHttp = false).contains("must start with"))
    }

    private fun refusal(raw: String, allowHttp: Boolean): String =
        assertThrows(IllegalArgumentException::class.java) { CloudApi.normalizeOrigin(raw, allowHttp) }.message!!
}
