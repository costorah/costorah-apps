package com.costorah.phone.push

import com.costorah.phone.data.CloudApi
import com.costorah.phone.data.CloudException
import com.costorah.phone.data.LocalStore
import org.json.JSONObject

/**
 * Tells the cloud which phone should get lock-screen alerts.
 * A cloud that does not have these routes yet answers 404; that is ignored so polling still works.
 */
object PushRegistration {
    const val TITLE = "Costorah"
    const val BODY = "Your laptop needs a decision."

    fun register(api: CloudApi, token: String) {
        quietly {
            api.post("/v1/push/device", JSONObject().put("platform", "fcm").put("token", token))
        }
    }

    fun unregister(api: CloudApi, store: LocalStore) {
        val token = store.pushToken ?: return
        quietly {
            api.delete("/v1/push/device", JSONObject().put("token", token))
        }
        store.pushToken = null
    }

    private fun quietly(block: () -> Unit) {
        try {
            block()
        } catch (_: CloudException) {
        } catch (_: Exception) {
        }
    }
}
