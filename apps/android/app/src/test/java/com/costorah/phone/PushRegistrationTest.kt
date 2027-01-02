package com.costorah.phone

import android.app.Application
import android.content.Context
import com.costorah.phone.data.CloudApi
import com.costorah.phone.data.LocalStore
import com.costorah.phone.push.Push
import com.costorah.phone.push.PushRegistration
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
@Config(sdk = [34], application = Application::class)
class PushRegistrationTest {
    private val context: Context = RuntimeEnvironment.getApplication()
    private val cloud = FakeCloud()

    @Before
    fun clearStore() {
        context.getSharedPreferences("costorah", Context.MODE_PRIVATE).edit().clear().commit()
    }

    @Test
    fun theAlertTextIsGeneric() {
        assertEquals("Your laptop needs a decision.", PushRegistration.BODY)
        assertFalse(PushRegistration.BODY.contains("file", ignoreCase = true))
    }

    @Test
    fun aCloudWithoutPushRoutesIsIgnored() {
        val store = LocalStore(context)
        val api = CloudApi(ORIGIN, store.cookies, cloud.http)
        PushRegistration.register(api, "device-token")
        store.pushToken = "device-token"
        PushRegistration.unregister(api, store)
        assertEquals("device-token", cloud.sent("POST /v1/push/device").single().json.getString("token"))
        assertEquals("fcm", cloud.sent("POST /v1/push/device").single().json.getString("platform"))
        assertEquals("device-token", cloud.sent("DELETE /v1/push/device").single().json.getString("token"))
        assertNull(store.pushToken)
    }

    @Test
    fun aCloudThatAcceptsTheTokenIsCalledTheSameWay() {
        cloud.on("POST /v1/push/device", 200, """{"ok":true}""")
        cloud.on("DELETE /v1/push/device", 200, """{"ok":true}""")
        val store = LocalStore(context)
        val api = CloudApi(ORIGIN, store.cookies, cloud.http)
        PushRegistration.register(api, "abc")
        store.pushToken = "abc"
        PushRegistration.unregister(api, store)
        assertEquals(1, cloud.sent("POST /v1/push/device").size)
        assertEquals(1, cloud.sent("DELETE /v1/push/device").size)
    }

    @Test
    fun thisBuildHasNoFirebaseFileSoPushIsSkipped() {
        assertFalse(BuildConfig.HAS_FIREBASE)
        assertFalse(Push.configured())
        val store = LocalStore(context)
        val api = CloudApi(ORIGIN, store.cookies, cloud.http)
        Push.sync(context, api, store)
        assertTrue(cloud.sent("POST /v1/push/device").isEmpty())
    }
}
