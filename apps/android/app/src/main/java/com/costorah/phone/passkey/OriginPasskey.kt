package com.costorah.phone.passkey

import android.annotation.SuppressLint
import android.webkit.JavascriptInterface
import android.webkit.WebResourceError
import android.webkit.WebResourceRequest
import android.webkit.WebResourceResponse
import android.webkit.WebView
import android.webkit.WebViewClient
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull
import org.json.JSONArray
import org.json.JSONObject

/**
 * Asks for a passkey from a WebView loaded on the cloud origin.
 *
 * This is expected to fail today. Android WebView has passkeys turned off unless the app opts in, and this
 * app does not yet: see "Passkeys do not work yet" in the README. Until then every ceremony must end in a
 * message the user can act on, and nothing may go ahead without a passkey signature.
 */
class OriginPasskey {
    @Volatile
    private var webView: WebView? = null
    private var ready: CompletableDeferred<Unit>? = null
    private var loaded: String? = null
    private var origin = ""
    private val waiter = CeremonyWaiter()

    fun attach(view: WebView) {
        if (webView !== view) loaded = null
        webView = view
    }

    fun detach(view: WebView) {
        if (webView === view) webView = null
    }

    /** Opens the cloud page and checks that it can ask for a passkey. Throws [PasskeyException] if not. */
    suspend fun prepare(origin: String) {
        var spins = 0
        while (webView == null && spins++ < 40) delay(50)
        val view = webView ?: throw PasskeyException(PasskeyMessages.NO_WEBVIEW)
        this.origin = origin
        val target = "$origin/approve"
        withContext(Dispatchers.Main) {
            if (loaded != target) {
                loaded = null
                val wait = CompletableDeferred<Unit>()
                ready = wait
                view.loadUrl(target)
                withTimeoutOrNull(LOAD_MS) { wait.await() }
                    ?: throw PasskeyException(PasskeyMessages.pageFailed(origin, "it took too long"))
                loaded = target
            }
            val check = CompletableDeferred<String>()
            view.evaluateJavascript(CHECK_JS) { check.complete(it.orEmpty().trim('"')) }
            val state = withTimeoutOrNull(CHECK_MS) { check.await() }
            if (state != "ok") {
                throw PasskeyException(PasskeyMessages.forError(state ?: "", "the page did not answer", origin))
            }
        }
    }

    suspend fun get(options: JSONObject): JSONObject = ceremony("get", unwrap(options))

    suspend fun create(options: JSONObject): JSONObject = ceremony("create", unwrap(options))

    suspend fun getCustom(challengeB64: String, rpId: String, credentials: List<String>): JSONObject {
        val allow = JSONArray()
        for (id in credentials) {
            allow.put(JSONObject().put("type", "public-key").put("id", id))
        }
        val pk = JSONObject()
            .put("challenge", challengeB64)
            .put("rpId", rpId)
            .put("userVerification", "required")
            .put("timeout", 60000)
            .put("allowCredentials", allow)
        return ceremony("get", pk)
    }

    private suspend fun ceremony(kind: String, publicKey: JSONObject): JSONObject {
        val view = webView ?: throw PasskeyException(PasskeyMessages.NO_WEBVIEW)
        val options = JSONObject.quote(publicKey.toString())
        return waiter.run(origin, CeremonyWaiter.timeoutFor(publicKey)) { id ->
            withContext(Dispatchers.Main) { view.evaluateJavascript(ceremonyJs(id, kind, options), null) }
        }
    }

    private fun pageFailed(why: String) {
        loaded = null
        ready?.completeExceptionally(PasskeyException(PasskeyMessages.pageFailed(origin, why)))
    }

    inner class Bridge {
        @JavascriptInterface
        fun onResult(id: Int, json: String) = waiter.result(id, json)

        @JavascriptInterface
        fun onError(id: Int, name: String, message: String) = waiter.error(id, name, message)
    }

    companion object {
        private const val LOAD_MS = 20_000L
        private const val CHECK_MS = 5_000L

        private const val CHECK_JS = "(function() {" +
            "if (!window.isSecureContext) return '${PasskeyMessages.INSECURE}';" +
            "if (!window.PublicKeyCredential || !navigator.credentials) return '${PasskeyMessages.UNSUPPORTED}';" +
            "return 'ok';" +
            "})()"

        fun unwrap(options: JSONObject): JSONObject =
            options.optJSONObject("publicKey") ?: options

        @SuppressLint("SetJavaScriptEnabled")
        fun configure(view: WebView, host: OriginPasskey) {
            view.settings.javaScriptEnabled = true
            view.settings.domStorageEnabled = true
            view.addJavascriptInterface(host.Bridge(), "CostorahPasskey")
            view.webViewClient = object : WebViewClient() {
                // Also called after a failed load. The error callbacks come first, so the failure stands.
                override fun onPageFinished(view: WebView?, url: String?) {
                    host.ready?.complete(Unit)
                }

                override fun onReceivedError(view: WebView, request: WebResourceRequest, error: WebResourceError) {
                    if (request.isForMainFrame) host.pageFailed(error.description.toString())
                }

                override fun onReceivedHttpError(view: WebView, request: WebResourceRequest, response: WebResourceResponse) {
                    if (request.isForMainFrame) host.pageFailed("HTTP ${response.statusCode}")
                }
            }
        }

        private fun ceremonyJs(id: Int, kind: String, quotedOptions: String): String = """
            (async function() {
              const b64u = {
                dec(s) {
                  s = String(s).replace(/-/g, "+").replace(/_/g, "/");
                  while (s.length % 4) s += "=";
                  const bin = atob(s);
                  const out = new Uint8Array(bin.length);
                  for (let i = 0; i < bin.length; i++) out[i] = bin.charCodeAt(i);
                  return out.buffer;
                },
                enc(buf) {
                  let s = "";
                  for (const b of new Uint8Array(buf)) s += String.fromCharCode(b);
                  return btoa(s).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
                }
              };
              try {
                const pk = JSON.parse($quotedOptions);
                pk.challenge = b64u.dec(pk.challenge);
                if (pk.user && pk.user.id) pk.user.id = b64u.dec(pk.user.id);
                (pk.excludeCredentials || []).forEach((c) => { c.id = b64u.dec(c.id); });
                (pk.allowCredentials || []).forEach((c) => { c.id = b64u.dec(c.id); });
                const cred = await navigator.credentials.$kind({ publicKey: pk });
                if (!cred) throw new Error("No passkey was returned");
                let body;
                if ("$kind" === "create") {
                  body = {
                    id: cred.id, rawId: b64u.enc(cred.rawId), type: cred.type,
                    response: {
                      attestationObject: b64u.enc(cred.response.attestationObject),
                      clientDataJSON: b64u.enc(cred.response.clientDataJSON),
                      transports: cred.response.getTransports ? cred.response.getTransports() : []
                    },
                    extensions: cred.getClientExtensionResults ? cred.getClientExtensionResults() : {}
                  };
                } else {
                  body = {
                    id: cred.id, rawId: b64u.enc(cred.rawId), type: cred.type,
                    response: {
                      authenticatorData: b64u.enc(cred.response.authenticatorData),
                      clientDataJSON: b64u.enc(cred.response.clientDataJSON),
                      signature: b64u.enc(cred.response.signature),
                      userHandle: cred.response.userHandle ? b64u.enc(cred.response.userHandle) : null
                    },
                    extensions: cred.getClientExtensionResults ? cred.getClientExtensionResults() : {}
                  };
                }
                CostorahPasskey.onResult($id, JSON.stringify(body));
              } catch (e) {
                CostorahPasskey.onError($id, String((e && e.name) || ""), String((e && e.message) || e));
              }
            })();
        """.trimIndent()
    }
}
