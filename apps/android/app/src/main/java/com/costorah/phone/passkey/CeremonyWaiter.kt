package com.costorah.phone.passkey

import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.withTimeoutOrNull
import org.json.JSONObject

/**
 * Waits for the page to answer one ceremony. Every ceremony ends in a result or a [PasskeyException]:
 * a page that never answers runs into the timeout, and an answer to an earlier ceremony is ignored.
 */
class CeremonyWaiter {
    private class Pending(val id: Int, val origin: String, val answer: CompletableDeferred<JSONObject>)

    @Volatile
    private var pending: Pending? = null
    private var lastId = 0

    suspend fun run(origin: String, timeoutMs: Long, start: suspend (id: Int) -> Unit): JSONObject {
        val current = Pending(++lastId, origin, CompletableDeferred())
        pending = current
        try {
            return withTimeoutOrNull(timeoutMs) {
                start(current.id)
                current.answer.await()
            } ?: throw PasskeyException(PasskeyMessages.timedOut(origin))
        } finally {
            if (pending === current) pending = null
        }
    }

    fun result(id: Int, json: String) {
        val current = pending?.takeIf { it.id == id } ?: return
        try {
            current.answer.complete(JSONObject(json))
        } catch (e: Exception) {
            error(id, "", "the answer could not be read")
        }
    }

    fun error(id: Int, name: String, detail: String) {
        val current = pending?.takeIf { it.id == id } ?: return
        current.answer.completeExceptionally(
            PasskeyException(PasskeyMessages.forError(name, detail, current.origin)),
        )
    }

    companion object {
        private const val DEFAULT_MS = 60_000L
        private const val MARGIN_MS = 15_000L

        /** Longer than the ceremony's own timeout, so the page normally reports the failure first. */
        fun timeoutFor(publicKey: JSONObject): Long =
            publicKey.optLong("timeout", 0).let { if (it > 0) it else DEFAULT_MS } + MARGIN_MS
    }
}
