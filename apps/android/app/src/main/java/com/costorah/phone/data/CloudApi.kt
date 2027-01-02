package com.costorah.phone.data

import com.costorah.phone.BuildConfig
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import org.json.JSONObject
import java.net.URI
import java.net.URISyntaxException
import java.util.concurrent.TimeUnit

class CloudException(message: String, val status: Int, val signInAgain: Boolean = false) : Exception(message)

/**
 * Talks to the Costorah cloud the same way the web app does: JSON bodies, the session cookie,
 * and an Origin header on requests that change something (the cloud checks it).
 */
class CloudApi(
    origin: String,
    private val cookies: CookieStore,
    http: OkHttpClient = OkHttpClient(),
) {
    val origin: String = normalizeOrigin(origin)
    private val jsonType = "application/json; charset=utf-8".toMediaType()
    private val client = http.newBuilder()
        .cookieJar(cookies)
        .connectTimeout(20, TimeUnit.SECONDS)
        .readTimeout(30, TimeUnit.SECONDS)
        .build()

    fun get(path: String): JSONObject = request("GET", path, null)

    fun post(path: String, body: JSONObject = JSONObject()): JSONObject = request("POST", path, body)

    fun delete(path: String, body: JSONObject? = null): JSONObject = request("DELETE", path, body)

    private fun request(method: String, path: String, body: JSONObject?): JSONObject {
        val builder = Request.Builder()
            .url(origin + path)
            .header("Accept", "application/json")
            .header("Origin", origin)
        if (body != null) {
            builder.method(method, body.toString().toRequestBody(jsonType))
        } else if (method != "GET") {
            builder.method(method, ByteArray(0).toRequestBody(null))
        }
        client.newCall(builder.build()).execute().use { resp ->
            val text = resp.body?.string().orEmpty()
            val json = try {
                if (text.isBlank()) JSONObject() else JSONObject(text)
            } catch (_: Exception) {
                JSONObject()
            }
            if (!resp.isSuccessful) {
                val err = json.optString("error").ifBlank { "HTTP ${resp.code}" }
                throw CloudException(err, resp.code, json.optBoolean("sign_in_again"))
            }
            return json
        }
    }

    companion object {
        const val DEFAULT_ORIGIN = "https://app.costorah.com"

        /** Plain http is for a local cloud while developing, so release builds refuse it. */
        fun normalizeOrigin(raw: String, allowHttp: Boolean = BuildConfig.ALLOW_HTTP): String {
            val schemes = if (allowHttp) "http:// or https://" else "https://"
            val uri = try {
                URI(raw.trim().trimEnd('/'))
            } catch (_: URISyntaxException) {
                throw IllegalArgumentException("That cloud origin is not a valid address. It should look like $DEFAULT_ORIGIN")
            }
            val scheme = uri.scheme?.lowercase()
            if (scheme == "http" && !allowHttp) {
                throw IllegalArgumentException("This app only connects over https, so your session is never sent unencrypted. Use an address that starts with https://")
            }
            if (scheme != "https" && scheme != "http") {
                throw IllegalArgumentException("The cloud origin must start with $schemes")
            }
            val host = uri.host?.lowercase() ?: throw IllegalArgumentException("The cloud origin needs a host name")
            val port = uri.port
            val defaultPort = (scheme == "https" && port == 443) || (scheme == "http" && port == 80)
            return if (port == -1 || defaultPort) "$scheme://$host" else "$scheme://$host:$port"
        }
    }
}
