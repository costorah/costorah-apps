package com.costorah.phone.data

import android.content.Context
import com.costorah.phone.BuildConfig
import org.json.JSONArray

class LocalStore(context: Context, allowHttp: Boolean = BuildConfig.ALLOW_HTTP) {
    private val prefs = context.getSharedPreferences("costorah", Context.MODE_PRIVATE)
    val cookies = CookieStore(prefs)

    /** An origin saved by an earlier build that this build refuses. The app is back on the default origin. */
    val refusedOrigin: String?

    init {
        val saved = prefs.getString(ORIGIN, null)
        val refused = saved != null && runCatching { CloudApi.normalizeOrigin(saved, allowHttp) }.isFailure
        refusedOrigin = if (refused) saved else null
        if (refused) {
            prefs.edit().remove(ORIGIN).apply()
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
        private const val ORIGIN = "origin"
        private const val EMAIL = "email"
        private const val KEPT = "undo-kept"
        private const val SEEN = "undo-seen"
    }
}
