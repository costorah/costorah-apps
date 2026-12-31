package com.costorah.phone

import com.costorah.phone.data.CloudApi
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertThrows
import org.junit.Test

class ReleaseOriginTest {
    @Test
    fun releaseBuildsRefuseHttp() {
        assertFalse(BuildConfig.ALLOW_HTTP)
        assertFalse(BuildConfig.SHOW_ORIGIN)
        assertFalse(BuildConfig.HAS_FIREBASE)
        assertThrows(IllegalArgumentException::class.java) { CloudApi.normalizeOrigin("http://localhost:8787") }
        assertEquals(CloudApi.DEFAULT_ORIGIN, CloudApi.normalizeOrigin(CloudApi.DEFAULT_ORIGIN))
    }
}
