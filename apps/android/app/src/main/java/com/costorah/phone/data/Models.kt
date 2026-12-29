package com.costorah.phone.data

import org.json.JSONArray
import org.json.JSONObject

data class Account(
    val email: String,
    val account: String,
    val sessions: Int,
    val rpId: String,
    val passkeys: List<PasskeyInfo>,
    val devices: List<Laptop>,
)

data class PasskeyInfo(
    val name: String,
    val credId: String,
    val canApprove: Boolean,
    val fingerprint: String?,
    val alg: String?,
)

data class Laptop(
    val id: String,
    val name: String,
    val platform: String,
    val lastSeen: Long?,
    val fingerprint: String,
)

data class Approval(
    val id: String,
    val deviceId: String,
    val device: String,
    val tool: String,
    val summary: String,
    val createdAt: Long,
    val expiresAt: Long,
    val status: String,
)

data class ApprovalsPage(
    val pending: List<Approval>,
    val history: List<Approval>,
    val canApprove: Boolean,
    val killOn: Boolean,
)

data class UndoFile(
    val deviceId: String,
    val device: String,
    val lastSeen: Long?,
    val offer: String,
    val file: String,
    val project: String,
    val agent: String,
    val ts: Long,
    val state: String,
    val why: String,
    val news: Boolean,
    val listed: Boolean,
) {
    val key: String get() = "$deviceId/$offer"
    val free: Boolean get() = listed && (state == "offered" || state == "failed")
}

data class UndoPage(
    val files: List<UndoFile>,
    val now: Long,
    val canApprove: Boolean,
)

fun JSONObject.str(key: String, fallback: String = ""): String =
    if (isNull(key)) fallback else optString(key, fallback)

fun JSONObject.long(key: String, fallback: Long = 0): Long =
    if (isNull(key)) fallback else optLong(key, fallback)

fun JSONObject.bool(key: String, fallback: Boolean = false): Boolean =
    if (isNull(key)) fallback else optBoolean(key, fallback)

fun JSONArray.objects(): List<JSONObject> = (0 until length()).map { getJSONObject(it) }

fun JSONArray.strings(): List<String> = (0 until length()).map { getString(it) }

fun parseAccount(o: JSONObject) = Account(
    email = o.str("email"),
    account = o.str("account"),
    sessions = o.optInt("sessions", 1),
    rpId = o.str("rp_id"),
    passkeys = o.optJSONArray("passkeys")?.objects()?.map {
        PasskeyInfo(
            name = it.str("name"),
            credId = it.str("cred_id"),
            canApprove = it.bool("can_approve"),
            fingerprint = it.str("fingerprint").ifBlank { null },
            alg = it.str("alg").ifBlank { null },
        )
    } ?: emptyList(),
    devices = o.optJSONArray("devices")?.objects()?.map {
        Laptop(
            id = it.str("id"),
            name = it.str("name"),
            platform = it.str("platform"),
            lastSeen = if (it.isNull("last_seen")) null else it.optLong("last_seen"),
            fingerprint = it.str("fingerprint"),
        )
    } ?: emptyList(),
)

fun parseApproval(o: JSONObject) = Approval(
    id = o.str("id"),
    deviceId = o.str("device_id"),
    device = o.str("device"),
    tool = o.str("tool"),
    summary = o.str("summary"),
    createdAt = o.long("created_at"),
    expiresAt = o.long("expires_at"),
    status = o.str("status"),
)

fun parseApprovals(o: JSONObject) = ApprovalsPage(
    pending = o.optJSONArray("pending")?.objects()?.map(::parseApproval) ?: emptyList(),
    history = o.optJSONArray("history")?.objects()?.map(::parseApproval) ?: emptyList(),
    canApprove = o.bool("can_approve"),
    killOn = o.optJSONObject("kill")?.bool("on") == true,
)

fun parseUndo(o: JSONObject) = UndoPage(
    files = o.optJSONArray("files")?.objects()?.map {
        UndoFile(
            deviceId = it.str("device_id"),
            device = it.str("device"),
            lastSeen = if (it.isNull("last_seen")) null else it.optLong("last_seen"),
            offer = it.str("offer"),
            file = it.str("file"),
            project = it.str("project"),
            agent = it.str("agent"),
            ts = it.long("ts"),
            state = it.str("state"),
            why = it.str("why"),
            news = it.bool("news"),
            listed = it.bool("listed", true),
        )
    } ?: emptyList(),
    now = o.long("now"),
    canApprove = o.bool("can_approve"),
)
