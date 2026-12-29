package com.costorah.phone.data

import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import org.json.JSONObject
import java.net.URI
import java.util.concurrent.TimeUnit

class CloudException(message: String, val status: Int, val signInAgain: Boolean = false) : Exception(message)

/**
 * Talks to the Costorah cloud the same way the web app does: JSON bodies, the session cookie,
 * and an Origin header on requests that change something (the cloud checks it).
 */
class CloudApi(
    origin: String,
    private val cookies: CookieStore,
) {
    val origin: String = normalizeOrigin(origin)
    private val jsonType = "application/json; charset=utf-8".toMediaType()
    private val client = OkHttpClient.Builder()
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

        fun normalizeOrigin(raw: String): String {
            val trimmed = raw.trim().trimEnd('/')
            val uri = URI(trimmed)
            val scheme = uri.scheme ?: throw IllegalArgumentException("Cloud origin needs http:// or https://")
            val host = uri.host ?: throw IllegalArgumentException("Cloud origin needs a host name")
            if (scheme != "https" && scheme != "http") {
                throw IllegalArgumentException("Cloud origin must be http or https")
            }
            val port = uri.port
            val defaultPort = (scheme == "https" && port == 443) || (scheme == "http" && port == 80)
            return if (port == -1 || defaultPort) "$scheme://$host" else "$scheme://$host:$port"
        }
    }
}
