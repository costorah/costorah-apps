package com.costorah.phone.passkey

import android.annotation.SuppressLint
import android.webkit.JavascriptInterface
import android.webkit.WebView
import android.webkit.WebViewClient
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeout
import org.json.JSONArray
import org.json.JSONObject

/**
 * Runs a WebAuthn ceremony in a WebView loaded on the cloud origin.
 *
 * The laptop and the cloud accept a passkey assertion only when clientDataJSON.origin is the cloud
 * web origin (for example https://app.costorah.com). Android Credential Manager native assertions
 * use origin `android:apk-key-hash:…`, which the current server rejects. A page on the cloud origin
 * produces the same origin a browser does, so the existing API can verify the signature.
 */
class OriginPasskey {
    @Volatile
    private var webView: WebView? = null
    private var ready: CompletableDeferred<Unit>? = null
    private var pending: CompletableDeferred<JSONObject>? = null

    fun attach(view: WebView) {
        webView = view
    }

    fun detach(view: WebView) {
        if (webView === view) webView = null
    }

    fun markReady() {
        ready?.complete(Unit)
    }

    fun markFailed(message: String) {
        ready?.completeExceptionally(IllegalStateException(message))
        pending?.completeExceptionally(IllegalStateException(message))
    }

    suspend fun prepare(origin: String) {
        var view = webView
        var spins = 0
        while (view == null && spins < 40) {
            delay(50)
            view = webView
            spins++
        }
        val readyView = view ?: throw IllegalStateException("Passkey view is not ready")
        val target = "$origin/approve"
        if (readyView.url == target && ready?.isCompleted == true) return
        val wait = CompletableDeferred<Unit>()
        ready = wait
        withContext(Dispatchers.Main) {
            readyView.loadUrl(target)
        }
        withTimeout(20_000) { wait.await() }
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
        val view = webView ?: throw IllegalStateException("Passkey view is not ready")
        val result = CompletableDeferred<JSONObject>()
        pending = result
        val payload = JSONObject.quote(publicKey.toString())
        val js = ceremonyJs(kind, payload)
        withContext(Dispatchers.Main) {
            view.evaluateJavascript(js, null)
        }
        return result.await()
    }

    inner class Bridge {
        @JavascriptInterface
        fun onResult(json: String) {
            try {
                pending?.complete(JSONObject(json))
            } catch (e: Exception) {
                pending?.completeExceptionally(e)
            }
        }

        @JavascriptInterface
        fun onError(message: String) {
            pending?.completeExceptionally(PasskeyException(message.ifBlank { "The passkey was cancelled or failed" }))
        }
    }

    companion object {
        fun unwrap(options: JSONObject): JSONObject =
            options.optJSONObject("publicKey") ?: options

        @SuppressLint("SetJavaScriptEnabled")
        fun configure(view: WebView, host: OriginPasskey) {
            view.settings.javaScriptEnabled = true
            view.settings.domStorageEnabled = true
            view.addJavascriptInterface(host.Bridge(), "CostorahPasskey")
            view.webViewClient = object : WebViewClient() {
                override fun onPageFinished(view: WebView?, url: String?) {
                    host.markReady()
                }
            }
        }

        private fun ceremonyJs(kind: String, quotedOptions: String): String = """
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
                CostorahPasskey.onResult(JSON.stringify(body));
              } catch (e) {
                CostorahPasskey.onError(String(e && e.message ? e.message : e));
              }
            })();
        """.trimIndent()
    }
}

class PasskeyException(message: String) : Exception(message)
