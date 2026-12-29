package com.costorah.phone.data

import android.content.SharedPreferences
import okhttp3.Cookie
import okhttp3.CookieJar
import okhttp3.HttpUrl
import org.json.JSONArray
import org.json.JSONObject

/** Session cookies from the cloud, kept on this phone. */
class CookieStore(private val prefs: SharedPreferences) : CookieJar {
    private val cookies = mutableListOf<Cookie>()

    init {
        val raw = prefs.getString(KEY, null)
        if (raw != null) try {
            val arr = JSONArray(raw)
            for (i in 0 until arr.length()) {
                val o = arr.getJSONObject(i)
                val builder = Cookie.Builder()
                    .name(o.getString("name"))
                    .value(o.getString("value"))
                    .path(o.optString("path", "/"))
                    .expiresAt(o.optLong("expires", Long.MAX_VALUE))
                val domain = o.optString("domain")
                if (o.optBoolean("hostOnly", true)) builder.hostOnlyDomain(domain) else builder.domain(domain)
                if (o.optBoolean("secure")) builder.secure()
                if (o.optBoolean("httpOnly")) builder.httpOnly()
                cookies += builder.build()
            }
        } catch (_: Exception) {
            cookies.clear()
        }
    }

    @Synchronized
    override fun saveFromResponse(url: HttpUrl, cookies: List<Cookie>) {
        for (c in cookies) {
            this.cookies.removeAll { it.name == c.name && it.domain == c.domain && it.path == c.path }
            if (c.expiresAt > System.currentTimeMillis()) this.cookies += c
        }
        persist()
    }

    @Synchronized
    override fun loadForRequest(url: HttpUrl): List<Cookie> {
        val now = System.currentTimeMillis()
        cookies.removeAll { it.expiresAt <= now }
        return cookies.filter { it.matches(url) }
    }

    @Synchronized
    fun clear() {
        cookies.clear()
        persist()
    }

    @Synchronized
    fun hasSession(): Boolean {
        val now = System.currentTimeMillis()
        return cookies.any { it.expiresAt > now && (it.name == "costorah_session" || it.name == "__Host-costorah") }
    }

    private fun persist() {
        val arr = JSONArray()
        for (c in cookies) {
            arr.put(
                JSONObject()
                    .put("name", c.name)
                    .put("value", c.value)
                    .put("domain", c.domain)
                    .put("path", c.path)
                    .put("expires", c.expiresAt)
                    .put("secure", c.secure)
                    .put("httpOnly", c.httpOnly)
                    .put("hostOnly", c.hostOnly),
            )
        }
        prefs.edit().putString(KEY, arr.toString()).apply()
    }

    companion object {
        private const val KEY = "cookies"
    }
}
