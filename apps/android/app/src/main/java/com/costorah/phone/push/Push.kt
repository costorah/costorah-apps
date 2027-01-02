package com.costorah.phone.push

import android.Manifest
import android.content.Context
import android.content.pm.PackageManager
import android.os.Build
import androidx.core.content.ContextCompat
import com.costorah.phone.BuildConfig
import com.costorah.phone.data.CloudApi
import com.costorah.phone.data.LocalStore
import com.google.android.gms.tasks.Tasks
import com.google.firebase.messaging.FirebaseMessaging
import java.util.concurrent.TimeUnit

/** Firebase Cloud Messaging, skipped entirely when this build has no google-services.json. */
object Push {
    fun configured(): Boolean = BuildConfig.HAS_FIREBASE

    fun needsPermissionPrompt(context: Context): Boolean {
        if (Build.VERSION.SDK_INT < 33) return false
        return ContextCompat.checkSelfPermission(context, Manifest.permission.POST_NOTIFICATIONS) !=
            PackageManager.PERMISSION_GRANTED
    }

    fun sync(context: Context, api: CloudApi, store: LocalStore) {
        if (!configured()) return
        if (!store.cookies.hasSession()) return
        try {
            Alerts.ensureChannel(context)
            val token = Tasks.await(FirebaseMessaging.getInstance().token, 20, TimeUnit.SECONDS)
            if (token.isNullOrBlank()) return
            store.pushToken = token
            PushRegistration.register(api, token)
        } catch (_: Exception) {
        }
    }
}
