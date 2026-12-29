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
    val actionHash: String,
    val createdAt: Long,
    val expiresAt: Long,
    val status: String,
)

data class ApprovalsPage(
    val pending: List<Approval>,
    val history: List<Approval>,
    val rpId: String,
    val credentials: List<String>,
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
    val rpId: String,
    val credentials: List<String>,
    val canApprove: Boolean,
)

data class KillState(
    val on: Boolean,
    val seq: Long,
    val nextSeq: Long,
    val account: String,
    val rpId: String,
    val credentials: List<String>,
)

data class Assertion(
    val credId: String,
    val authenticatorData: String,
    val clientDataJson: String,
    val signature: String,
) {
    fun toJson(): JSONObject = JSONObject()
        .put("cred_id", credId)
        .put("authenticator_data", authenticatorData)
        .put("client_data_json", clientDataJson)
        .put("signature", signature)
}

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
    actionHash = o.str("action_hash"),
    createdAt = o.long("created_at"),
    expiresAt = o.long("expires_at"),
    status = o.str("status"),
)

fun parseApprovals(o: JSONObject) = ApprovalsPage(
    pending = o.optJSONArray("pending")?.objects()?.map(::parseApproval) ?: emptyList(),
    history = o.optJSONArray("history")?.objects()?.map(::parseApproval) ?: emptyList(),
    rpId = o.str("rp_id"),
    credentials = o.optJSONArray("credentials")?.strings() ?: emptyList(),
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
    rpId = o.str("rp_id"),
    credentials = o.optJSONArray("credentials")?.strings() ?: emptyList(),
    canApprove = o.bool("can_approve"),
)

fun parseKill(o: JSONObject) = KillState(
    on = o.bool("on"),
    seq = o.long("seq"),
    nextSeq = o.long("next_seq"),
    account = o.str("account"),
    rpId = o.str("rp_id"),
    credentials = o.optJSONArray("credentials")?.strings() ?: emptyList(),
)

/** Map a WebAuthn get() JSON credential to the assertion the cloud and laptop check. */
fun assertionFromWebAuthn(cred: JSONObject): Assertion {
    val response = cred.getJSONObject("response")
    val id = cred.str("id").ifBlank { cred.str("rawId") }
    return Assertion(
        credId = id,
        authenticatorData = response.getString("authenticatorData"),
        clientDataJson = response.getString("clientDataJSON"),
        signature = response.getString("signature"),
    )
}
