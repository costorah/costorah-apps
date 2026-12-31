package com.costorah.phone

import com.costorah.phone.data.CloudApi
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class DebugOriginTest {
    @Test
    fun debugBuildsAcceptHttp() {
        assertTrue(BuildConfig.ALLOW_HTTP)
        assertTrue(BuildConfig.SHOW_ORIGIN)
        assertFalse(BuildConfig.HAS_FIREBASE)
        assertEquals("http://localhost:8787", CloudApi.normalizeOrigin("http://localhost:8787"))
    }
}
