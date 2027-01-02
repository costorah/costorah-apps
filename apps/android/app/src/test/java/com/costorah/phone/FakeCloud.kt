package com.costorah.phone

import com.costorah.phone.passkey.Phone
import okhttp3.Interceptor
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Protocol
import okhttp3.Response
import okhttp3.ResponseBody.Companion.toResponseBody
import okio.Buffer
import org.json.JSONObject
import java.io.IOException
import java.util.concurrent.CopyOnWriteArrayList

const val ORIGIN = "https://app.costorah.com"
const val RETURN = "$ORIGIN/app/return"
val CERT = List(32) { "AB" }.joinToString(":")
val CEREMONY = "c".repeat(32)
val CODE = "d".repeat(43)

class TestPhone(var browser: String? = "com.android.chrome", var certificates: Set<String> = setOf(CERT)) : Phone {
    override fun browser() = browser
    override fun certificates() = certificates
}

/** Answers the app without a network. Unknown paths are a 404, as in an older cloud. */
class FakeCloud : Interceptor {
    class Call(val route: String, val body: String) {
        val json get() = JSONObject(body)
    }

    val calls = CopyOnWriteArrayList<Call>()
    private val answers = mutableMapOf<String, () -> Pair<Int, String>>()
    val http = OkHttpClient.Builder().addInterceptor(this).build()

    init {
        on("GET /v1/app", 200, """{"version":1,"return_url":"$RETURN","package":"com.costorah.phone","certs":["$CERT"]}""")
        on("POST /v1/app/start", 200, """{"ceremony":"$CEREMONY","url":"$ORIGIN/app/passkey#$CEREMONY","expires_in":300}""")
        on("POST /v1/app/finish", 200, """{"ok":true}""")
    }

    fun on(route: String, status: Int, body: String) = on(route) { status to body }

    @Synchronized
    fun on(route: String, answer: () -> Pair<Int, String>) {
        answers[route] = answer
    }

    fun offline(route: String) = on(route) { throw IOException("no network") }

    fun sent(route: String) = calls.filter { it.route == route }

    override fun intercept(chain: Interceptor.Chain): Response {
        val request = chain.request()
        val route = "${request.method} ${request.url.encodedPath}"
        calls += Call(route, Buffer().also { request.body?.writeTo(it) }.readUtf8())
        val (status, body) = synchronized(this) { answers[route] }?.invoke() ?: (404 to "")
        return Response.Builder().request(request).protocol(Protocol.HTTP_1_1).code(status).message("")
            .body(body.toResponseBody("application/json".toMediaType())).build()
    }
}
