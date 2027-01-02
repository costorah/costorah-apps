package com.costorah.phone

import android.content.Context
import com.costorah.phone.data.CloudApi
import com.costorah.phone.data.LocalStore
import okhttp3.Cookie
import okhttp3.HttpUrl.Companion.toHttpUrl
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34], application = android.app.Application::class)
class LocalStoreTest {
    private val context: Context = RuntimeEnvironment.getApplication()

    @Before
    fun signedInOverHttp() {
        context.getSharedPreferences("costorah", Context.MODE_PRIVATE).edit()
            .putString("origin", "http://192.168.1.5:8787").commit()
        val url = "http://192.168.1.5:8787/".toHttpUrl()
        val session = Cookie.Builder().name("costorah_session").value("s").hostOnlyDomain(url.host)
            .expiresAt(System.currentTimeMillis() + 60_000).build()
        LocalStore(context, allowHttp = true).cookies.saveFromResponse(url, listOf(session))
    }

    @Test
    fun aSavedHttpOriginIsDroppedWithItsSessionWhenHttpIsRefused() {
        val store = LocalStore(context, allowHttp = false)
        assertEquals("http://192.168.1.5:8787", store.refusedOrigin)
        assertEquals(CloudApi.DEFAULT_ORIGIN, store.origin)
        assertFalse(store.cookies.hasSession())
        assertNull("reported once", LocalStore(context, allowHttp = false).refusedOrigin)
    }

    @Test
    fun aSavedHttpOriginIsKeptWhenHttpIsAllowed() {
        val store = LocalStore(context, allowHttp = true)
        assertNull(store.refusedOrigin)
        assertEquals("http://192.168.1.5:8787", store.origin)
        assertTrue(store.cookies.hasSession())
    }
}
