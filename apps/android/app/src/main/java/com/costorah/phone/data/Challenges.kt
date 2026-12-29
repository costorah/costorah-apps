package com.costorah.phone.data

import java.security.MessageDigest
import java.util.Base64

/** SHA-256 challenges the laptop checks. Same strings as crates/aineb-core/src/passkey.rs and the web app. */
object Challenges {
    fun approval(deviceId: String, requestId: String, actionHash: String, decision: String = "approve"): ByteArray =
        sha256Join("costorah-approval-v1", deviceId, requestId, actionHash, decision)

    fun undo(deviceId: String, askedAt: Long, offers: List<String>): ByteArray {
        val sorted = offers.distinct().sorted()
        return sha256Join("costorah-undo-v1", deviceId, askedAt.toString(), sorted.joinToString(","))
    }

    fun killOff(account: String, seq: Long): ByteArray =
        sha256Join("costorah-kill-off-v1", account, seq.toString())

    fun sha256Join(vararg parts: String): ByteArray =
        MessageDigest.getInstance("SHA-256").digest(parts.joinToString("\n").toByteArray(Charsets.UTF_8))

    fun b64url(bytes: ByteArray): String =
        Base64.getUrlEncoder().withoutPadding().encodeToString(bytes)

    fun unb64url(text: String): ByteArray {
        val padded = text.replace('-', '+').replace('_', '/')
        val pad = (4 - padded.length % 4) % 4
        return Base64.getDecoder().decode(padded + "=".repeat(pad))
    }
}
