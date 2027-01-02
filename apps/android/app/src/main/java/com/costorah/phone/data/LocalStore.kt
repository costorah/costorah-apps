package com.costorah.phone.data

import android.annotation.SuppressLint
import android.content.Context
import com.costorah.phone.BuildConfig
import com.costorah.phone.passkey.PasskeyStep
import org.json.JSONArray
import org.json.JSONObject

class LocalStore(
    context: Context,
    allowHttp: Boolean = BuildConfig.ALLOW_HTTP,
    allowCustomOrigin: Boolean = customOriginForTests ?: BuildConfig.SHOW_ORIGIN,
) {
    private val prefs = context.getSharedPreferences("costorah", Context.MODE_PRIVATE)
    val cookies = CookieStore(prefs)

    /** An origin saved by an earlier build that this build refuses. The app is back on the default origin. */
    val refusedOrigin: String?

    init {
        val saved = prefs.getString(ORIGIN, null)
        val normalized = saved?.let { runCatching { CloudApi.normalizeOrigin(it, allowHttp) }.getOrNull() }
        val refused = saved != null && (
            normalized == null ||
                (!allowCustomOrigin && normalized != CloudApi.DEFAULT_ORIGIN)
            )
        refusedOrigin = if (refused) saved else null
        if (refused) {
            prefs.edit().remove(ORIGIN).remove(PUSH_TOKEN).apply()
            cookies.clear()
        }
    }

    var origin: String
        get() = prefs.getString(ORIGIN, CloudApi.DEFAULT_ORIGIN) ?: CloudApi.DEFAULT_ORIGIN
        set(value) {
            prefs.edit().putString(ORIGIN, CloudApi.normalizeOrigin(value)).apply()
        }

    var email: String
        get() = prefs.getString(EMAIL, "") ?: ""
        set(value) {
            prefs.edit().putString(EMAIL, value).apply()
        }

    var pushToken: String?
        get() = prefs.getString(PUSH_TOKEN, null)
        set(value) {
            prefs.edit().putString(PUSH_TOKEN, value).apply()
        }

    var askedNotifyPermission: Boolean
        get() = prefs.getBoolean(ASKED_NOTIFY, false)
        set(value) {
            prefs.edit().putBoolean(ASKED_NOTIFY, value).apply()
        }

    /** Written at once: Android may close the app as soon as the browser tab is in front of it. */
    var passkeyStep: PasskeyStep?
        get() = prefs.getString(STEP, null)?.let { runCatching { PasskeyStep.fromJson(JSONObject(it)) }.getOrNull() }
        @SuppressLint("ApplySharedPref")
        set(value) {
            prefs.edit().putString(STEP, value?.toJson()?.toString()).commit()
        }

    fun keptUndo(): MutableSet<String> {
        val raw = prefs.getString(KEPT, "[]") ?: "[]"
        val arr = try { JSONArray(raw) } catch (_: Exception) { JSONArray() }
        return (0 until arr.length()).map { arr.getString(it) }.toMutableSet()
    }

    fun keepUndo(keys: Collection<String>) {
        val next = (keptUndo() + keys).toList().takeLast(500)
        val arr = JSONArray()
        next.forEach { arr.put(it) }
        prefs.edit().putString(KEPT, arr.toString()).apply()
    }

    fun seenUndo(): Long = prefs.getLong(SEEN, 0)
    fun markUndoSeen(ts: Long) {
        if (ts > seenUndo()) prefs.edit().putLong(SEEN, ts).apply()
    }

    companion object {
        /** Lets a unit test keep a stand-in cloud address. The app never sets this. */
        @Volatile
        var customOriginForTests: Boolean? = null

        private const val ORIGIN = "origin"
        private const val EMAIL = "email"
        private const val STEP = "passkey-step"
        private const val KEPT = "undo-kept"
        private const val SEEN = "undo-seen"
        private const val PUSH_TOKEN = "push-token"
        private const val ASKED_NOTIFY = "asked-notify"
    }
}
