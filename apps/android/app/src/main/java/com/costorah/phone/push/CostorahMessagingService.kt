package com.costorah.phone.push

import android.content.Intent
import com.costorah.phone.BuildConfig
import com.costorah.phone.data.CloudApi
import com.costorah.phone.data.LocalStore
import com.google.firebase.messaging.FirebaseMessagingService
import com.google.firebase.messaging.RemoteMessage

class CostorahMessagingService : FirebaseMessagingService() {
    /**
     * Drop any title or body the cloud put on the message so Android cannot show laptop
     * names or request details. [onMessageReceived] then shows a generic alert.
     */
    override fun handleIntent(intent: Intent) {
        try {
            intent.extras?.let { extras ->
                listOf(
                    "gcm.notification.title",
                    "gcm.notification.body",
                    "gcm.n.title",
                    "gcm.n.body",
                    "gcm.notification.e",
                ).forEach { extras.remove(it) }
                intent.replaceExtras(extras)
            }
        } catch (_: Exception) {
        }
        super.handleIntent(intent)
    }

    override fun onMessageReceived(message: RemoteMessage) {
        Alerts.showLaptopNeedsDecision(this)
    }

    override fun onNewToken(token: String) {
        if (!BuildConfig.HAS_FIREBASE) return
        Thread {
            val store = LocalStore(applicationContext)
            store.pushToken = token
            if (!store.cookies.hasSession()) return@Thread
            val api = CloudApi(store.origin, store.cookies)
            PushRegistration.register(api, token)
        }.start()
    }
}
