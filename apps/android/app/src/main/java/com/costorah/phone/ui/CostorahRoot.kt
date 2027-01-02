package com.costorah.phone.ui

import android.Manifest
import android.os.Build
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.Inbox
import androidx.compose.material.icons.outlined.Person
import androidx.compose.material.icons.outlined.Shield
import androidx.compose.material.icons.automirrored.outlined.Undo
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Badge
import androidx.compose.material3.BadgedBox
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.Card
import androidx.compose.material3.Checkbox
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.FilterChip
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.NavigationBar
import androidx.compose.material3.NavigationBarItem
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Scaffold
import androidx.compose.material3.SnackbarDuration
import androidx.compose.material3.SnackbarHost
import androidx.compose.material3.SnackbarHostState
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBar
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import com.costorah.phone.BuildConfig
import com.costorah.phone.data.Approval
import com.costorah.phone.data.UndoFile
import com.costorah.phone.passkey.Purpose
import com.costorah.phone.ui.theme.Lime
import com.costorah.phone.ui.theme.Paper
import java.text.DateFormat
import java.util.Date

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun CostorahRoot(vm: AppViewModel) {
    val state by vm.state.collectAsStateWithLifecycle()
    val snack = remember { SnackbarHostState() }
    val notifyPermission = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { }
    LaunchedEffect(state.message) {
        val msg = state.message ?: return@LaunchedEffect
        snack.showSnackbar(msg, duration = if (state.messageError) SnackbarDuration.Long else SnackbarDuration.Short)
        vm.clearMessage()
    }
    if (state.askNotify) {
        AlertDialog(
            onDismissRequest = vm::skipNotifyPrompt,
            title = { Text("Alerts when your laptop needs you") },
            text = {
                Text("Costorah can tell you on this phone when your laptop needs a decision, even if the app is closed. Approving still happens only inside the app, with your passkey.")
            },
            confirmButton = {
                TextButton(onClick = {
                    vm.acceptNotifyPrompt()
                    if (Build.VERSION.SDK_INT >= 33) notifyPermission.launch(Manifest.permission.POST_NOTIFICATIONS)
                }) { Text("Allow") }
            },
            dismissButton = {
                TextButton(onClick = vm::skipNotifyPrompt) { Text("Not now") }
            },
        )
    }

    Box(Modifier.fillMaxSize()) {
        if (state.me == null) {
            SignInScreen(state, vm)
        } else {
            Scaffold(
                topBar = {
                    TopAppBar(title = {
                        Column {
                            Text("Costorah", fontWeight = FontWeight.SemiBold)
                            Text(state.me!!.email, style = MaterialTheme.typography.bodySmall)
                        }
                    })
                },
                bottomBar = {
                    NavigationBar {
                        val pending = state.approvals?.pending?.size ?: 0
                        val undoFresh = undoFreshCount(state)
                        NavigationBarItem(
                            selected = state.tab == Tab.Approvals,
                            onClick = { vm.setTab(Tab.Approvals) },
                            icon = {
                                BadgedBox(badge = { if (pending > 0) Badge { Text("$pending") } }) {
                                    Icon(Icons.Outlined.Inbox, contentDescription = "Approvals")
                                }
                            },
                            label = { Text("Approvals") },
                        )
                        NavigationBarItem(
                            selected = state.tab == Tab.Undo,
                            onClick = { vm.setTab(Tab.Undo) },
                            icon = {
                                BadgedBox(badge = { if (undoFresh > 0) Badge { Text("$undoFresh") } }) {
                                    Icon(Icons.AutoMirrored.Outlined.Undo, contentDescription = "Undo")
                                }
                            },
                            label = { Text("Undo") },
                        )
                        NavigationBarItem(
                            selected = state.tab == Tab.Protect,
                            onClick = { vm.setTab(Tab.Protect) },
                            icon = { Icon(Icons.Outlined.Shield, contentDescription = "Kill switch") },
                            label = { Text("Stop") },
                        )
                        NavigationBarItem(
                            selected = state.tab == Tab.Account,
                            onClick = { vm.setTab(Tab.Account) },
                            icon = { Icon(Icons.Outlined.Person, contentDescription = "Account") },
                            label = { Text("Account") },
                        )
                    }
                },
                snackbarHost = { SnackbarHost(snack) },
            ) { pad ->
                Column(Modifier.padding(pad).fillMaxSize()) {
                    state.unfinished?.let {
                        Box(Modifier.padding(start = 16.dp, end = 16.dp, top = 16.dp)) {
                            UnfinishedStepCard(it, state.busy, vm::continueStep, vm::dropStep)
                        }
                    }
                    when (state.tab) {
                        Tab.Approvals -> ApprovalsScreen(state, vm)
                        Tab.Undo -> UndoScreen(state, vm)
                        Tab.Protect -> ProtectScreen(state, vm)
                        Tab.Account -> AccountScreen(state, vm)
                    }
                }
            }
        }
        if (state.me == null) {
            SnackbarHost(snack, Modifier.align(Alignment.BottomCenter).padding(16.dp))
        }
    }
}

/** A passkey step that was closed or cancelled in the browser and can still be taken up again. */
@Composable
fun UnfinishedStepCard(purpose: Purpose, busy: Boolean, onContinue: () -> Unit, onDrop: () -> Unit) {
    Card(Modifier.fillMaxWidth()) {
        Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            Text(purpose.label, fontWeight = FontWeight.Medium)
            Text("The passkey step in your browser is not finished. It ends by itself after a few minutes.")
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                Button(onClick = onContinue, enabled = !busy) { Text("Continue") }
                OutlinedButton(onClick = onDrop, enabled = !busy) { Text("Cancel") }
            }
        }
    }
}

@Composable
private fun SignInScreen(state: UiState, vm: AppViewModel) {
    Column(
        Modifier
            .fillMaxSize()
            .verticalScroll(rememberScrollState())
            .padding(20.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        Spacer(Modifier.height(24.dp))
        Text("Costorah Personal", style = MaterialTheme.typography.headlineMedium, fontWeight = FontWeight.SemiBold)
        Text("Agent guard for your laptop", color = MaterialTheme.colorScheme.onBackground.copy(alpha = 0.7f))
        Text("Sign in", style = MaterialTheme.typography.headlineSmall)
        Text("Use the passkey on this phone. Your browser opens for it. Costorah never asks for a password.")
        state.unfinished?.let { UnfinishedStepCard(it, state.busy, vm::continueStep, vm::dropStep) }

        when (state.authStep) {
            AuthStep.SignIn -> {
                OutlinedTextField(
                    value = state.email,
                    onValueChange = vm::setEmail,
                    label = { Text("E-mail") },
                    modifier = Modifier.fillMaxWidth(),
                    singleLine = true,
                )
                if (state.signupMode == "invite") {
                    OutlinedTextField(
                        value = state.invite,
                        onValueChange = vm::setInvite,
                        label = { Text("Invite code (for a new account)") },
                        modifier = Modifier.fillMaxWidth(),
                        singleLine = true,
                    )
                }
                Button(
                    onClick = vm::signIn,
                    enabled = !state.busy && state.email.isNotBlank(),
                    modifier = Modifier.fillMaxWidth(),
                    colors = ButtonDefaults.buttonColors(containerColor = Paper, contentColor = Lime),
                ) { Text("Sign in with passkey") }
                if (state.signupMode != "closed") {
                    OutlinedButton(onClick = vm::startSignup, enabled = !state.busy && state.email.isNotBlank(), modifier = Modifier.fillMaxWidth()) {
                        Text("Create an account")
                    }
                }
                TextButton(onClick = vm::openRecover) { Text("Lost your passkey?") }
            }
            AuthStep.SignUpCode -> {
                Text("We sent a 6-digit code to ${state.email}.")
                OutlinedTextField(
                    value = state.code,
                    onValueChange = vm::setCode,
                    label = { Text("Code") },
                    modifier = Modifier.fillMaxWidth(),
                    singleLine = true,
                )
                Button(onClick = vm::finishSignup, enabled = !state.busy && state.code.isNotBlank(), modifier = Modifier.fillMaxWidth()) {
                    Text("Create my passkey")
                }
            }
            AuthStep.Recover -> {
                Text("Recover with a saved recovery code and a code we send to your e-mail. Then you make a new passkey.")
                OutlinedTextField(state.recEmail, vm::setRecEmail, label = { Text("E-mail") }, modifier = Modifier.fillMaxWidth(), singleLine = true)
                OutlinedButton(onClick = vm::sendRecover, enabled = !state.busy, modifier = Modifier.fillMaxWidth()) { Text("Send me an e-mail code") }
                OutlinedTextField(state.recCode, vm::setRecCode, label = { Text("Code from the e-mail") }, modifier = Modifier.fillMaxWidth(), singleLine = true)
                OutlinedTextField(state.recRecovery, vm::setRecRecovery, label = { Text("Recovery code") }, modifier = Modifier.fillMaxWidth(), singleLine = true)
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Checkbox(checked = state.recKeep, onCheckedChange = vm::setRecKeep)
                    Text("Keep my old passkeys. Leave this off if a device was lost or stolen.")
                }
                Button(onClick = vm::finishRecover, enabled = !state.busy, modifier = Modifier.fillMaxWidth()) { Text("Make a new passkey") }
                TextButton(onClick = vm::closeRecover) { Text("Back to sign in") }
            }
        }
        Text(
            "Your prompts, files and logs stay on your laptop. The account holds your e-mail, passkeys, laptop names, short approval summaries, and names of deleted files you can put back.",
            style = MaterialTheme.typography.bodySmall,
        )
        DeveloperOrigin(state, vm, signedIn = false)
    }
}

@Composable
private fun DeveloperOrigin(state: UiState, vm: AppViewModel, signedIn: Boolean) {
    if (!BuildConfig.SHOW_ORIGIN) return
    var open by remember { mutableStateOf(false) }
    TextButton(onClick = { open = !open }) {
        Text(if (open) "Hide developer cloud address" else "Developer: cloud address")
    }
    if (!open) return
    OutlinedTextField(
        value = state.originDraft,
        onValueChange = vm::setOriginDraft,
        label = { Text("Cloud origin") },
        modifier = Modifier.fillMaxWidth(),
        singleLine = true,
    )
    OutlinedButton(onClick = vm::applyOrigin, enabled = !state.busy) {
        Text(if (signedIn) "Save origin and sign out" else "Use this origin")
    }
}

@Composable
private fun ApprovalsScreen(state: UiState, vm: AppViewModel) {
    val page = state.approvals
    Column(
        Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(16.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        Text("Approvals", style = MaterialTheme.typography.headlineSmall)
        Text("When an agent asks for a risky step and you are away from the laptop, it waits here for your OK.")
        if (page != null && !page.canApprove) {
            Card(Modifier.fillMaxWidth()) {
                Text(
                    "Your passkeys cannot sign approvals (only P-256 and Ed25519 passkeys can). Add a passkey on this phone.",
                    Modifier.padding(16.dp),
                )
            }
        }
        Text("Waiting for you", fontWeight = FontWeight.Medium)
        val pending = page?.pending.orEmpty()
        if (pending.isEmpty()) {
            Text("Nothing is waiting. When a laptop asks, the request appears here within seconds.")
        }
        pending.forEach { p -> ApprovalCard(p, page?.canApprove == true, state.busy, vm) }
        UndoCards(state, vm)
        Text("Recent requests", fontWeight = FontWeight.Medium)
        val history = page?.history.orEmpty()
        if (history.isEmpty()) Text("No requests yet.")
        history.forEach { p ->
            Card(Modifier.fillMaxWidth()) {
                Row(Modifier.padding(12.dp).fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween) {
                    Text("${p.device} · ${p.tool}", Modifier.weight(1f))
                    Text(statusLabel(p.status))
                }
            }
        }
    }
}

@Composable
private fun ApprovalCard(p: Approval, canApprove: Boolean, busy: Boolean, vm: AppViewModel) {
    Card(Modifier.fillMaxWidth()) {
        Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            Text("${p.device} wants to run ${p.tool}", fontWeight = FontWeight.Medium)
            Text(ago(p.createdAt), style = MaterialTheme.typography.bodySmall)
            Text(p.summary, fontFamily = FontFamily.Monospace)
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                Button(onClick = { vm.approve(p) }, enabled = canApprove && !busy) { Text("Approve with passkey") }
                OutlinedButton(onClick = { vm.deny(p) }, enabled = !busy) { Text("Deny") }
            }
        }
    }
}

@Composable
private fun UndoCards(state: UiState, vm: AppViewModel) {
    val undo = state.undo ?: return
    val now = undo.now
    val groups = undo.files
        .filter { now - it.ts <= 86400 && it.state != "back" && it.key !in state.kept && (it.free || it.state == "asked") }
        .groupBy { Triple(it.deviceId, it.project, it.agent) }
    if (groups.isEmpty()) return
    Text("Deleted files", fontWeight = FontWeight.Medium)
    Text("Agents deleted these in the last day. Do you want them back?")
    groups.values.forEach { g ->
        val free = g.filter { it.free }
        val n = g.size
        Card(Modifier.fillMaxWidth()) {
            Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Text("${g[0].agent.ifBlank { "An agent" }} deleted ${if (n == 1) "a file" else "$n files"} on ${g[0].device}")
                Text(
                    g.take(8).joinToString("\n") { (if (it.project.isBlank()) "" else "${it.project}: ") + it.file } +
                        if (n > 8) "\nand ${n - 8} more" else "",
                    fontFamily = FontFamily.Monospace,
                )
                g.find { it.state == "failed" && it.why.isNotBlank() }?.let { Text("Not put back: ${it.why}") }
                if (free.isNotEmpty()) {
                    Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        Button(onClick = { vm.putBack(free) }, enabled = undo.canApprove && !state.busy) { Text("Put back with passkey") }
                        OutlinedButton(onClick = { vm.keepDeleted(free) }, enabled = !state.busy) { Text("Keep deleted") }
                    }
                } else {
                    FilterChip(selected = true, onClick = {}, label = { Text("Asked the laptop") })
                }
            }
        }
    }
}

@Composable
private fun UndoScreen(state: UiState, vm: AppViewModel) {
    val undo = state.undo
    val files = undo?.files.orEmpty()
    val free = files.filter { it.free }
    Column(
        Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(16.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        Text("Deleted files", style = MaterialTheme.typography.headlineSmall)
        Text("Files that agents deleted on your laptops in the last week. Pick the ones you want back.")
        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween, verticalAlignment = Alignment.CenterVertically) {
            Text(
                when {
                    free.isEmpty() -> "Nothing to put back"
                    free.size == 1 -> "1 file can be put back"
                    else -> "${free.size} files can be put back"
                },
                fontWeight = FontWeight.Medium,
            )
            if (free.size >= 2) {
                TextButton(onClick = vm::selectAllUndo) {
                    Text(if (state.picked.size == free.size) "Select none" else "Select all")
                }
            }
        }
        files.forEach { f ->
            Card(Modifier.fillMaxWidth()) {
                Row(Modifier.padding(8.dp), verticalAlignment = Alignment.CenterVertically) {
                    Checkbox(
                        checked = f.key in state.picked,
                        onCheckedChange = { vm.togglePick(f) },
                        enabled = f.free,
                    )
                    Column(Modifier.weight(1f)) {
                        Text(f.file, fontWeight = FontWeight.Medium)
                        Text(listOf(f.project, f.agent, f.device, ago(f.ts)).filter { it.isNotBlank() }.joinToString(", "), style = MaterialTheme.typography.bodySmall)
                        if (f.state == "failed" && f.why.isNotBlank()) Text(f.why, style = MaterialTheme.typography.bodySmall)
                    }
                    Text(
                        when (f.state) {
                            "asked" -> "Asked"
                            "back" -> "Back"
                            "failed" -> "Failed"
                            else -> ""
                        },
                    )
                }
            }
        }
        if (free.isNotEmpty()) {
            val n = state.picked.size
            Button(
                onClick = vm::putBackSelected,
                enabled = n > 0 && undo?.canApprove == true && !state.busy,
                modifier = Modifier.fillMaxWidth(),
            ) {
                Text(
                    when {
                        undo?.canApprove != true -> "Add a passkey that can approve first"
                        n == 0 -> "Select files to put back"
                        n == 1 -> "Put 1 file back with passkey"
                        else -> "Put $n files back with passkey"
                    },
                )
            }
        }
        Text(
            "The laptop checks your passkey itself and puts the files back from its own copies. Only the names are listed here, never what is in the files.",
            style = MaterialTheme.typography.bodySmall,
        )
    }
}

@Composable
private fun ProtectScreen(state: UiState, vm: AppViewModel) {
    val on = state.approvals?.killOn == true
    Column(
        Modifier.fillMaxSize().padding(16.dp),
        verticalArrangement = Arrangement.spacedBy(16.dp),
    ) {
        Text("Kill switch", style = MaterialTheme.typography.headlineSmall)
        Text("One tap stops every agent on all your connected laptops. Turning them back on needs your passkey.")
        KillSwitchCard(on = on, busy = state.busy, onStop = vm::killOn, onResume = vm::killOff)
    }
}

@Composable
private fun AccountScreen(state: UiState, vm: AppViewModel) {
    val me = state.me ?: return
    Column(
        Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(16.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        Text("Account", style = MaterialTheme.typography.headlineSmall)
        Text(me.email)
        if (state.recoveryCodes.isNotEmpty()) {
            Card(Modifier.fillMaxWidth()) {
                Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    Text("Save your recovery codes", fontWeight = FontWeight.Medium)
                    Text("Shown only now. Each code gets you back in once if you lose every passkey.")
                    Text(state.recoveryCodes.joinToString("\n"), fontFamily = FontFamily.Monospace)
                    Button(onClick = vm::dismissCodes) { Text("I have saved them") }
                }
            }
        }
        Text("Passkeys", fontWeight = FontWeight.Medium)
        me.passkeys.forEach { p ->
            Card(Modifier.fillMaxWidth()) {
                Column(Modifier.padding(12.dp)) {
                    Text(p.name, fontWeight = FontWeight.Medium)
                    Text(if (p.canApprove) "Can approve · ${p.alg ?: ""}" else "Can sign in, cannot approve", style = MaterialTheme.typography.bodySmall)
                    p.fingerprint?.let { Text("key $it", fontFamily = FontFamily.Monospace, style = MaterialTheme.typography.bodySmall) }
                }
            }
        }
        OutlinedButton(onClick = vm::addPasskey, enabled = !state.busy) { Text("Add a passkey") }
        Text("Laptops", fontWeight = FontWeight.Medium)
        if (me.devices.isEmpty()) Text("No laptops yet. Run aineb-agent login --server ${state.origin} on the laptop.")
        me.devices.forEach { d ->
            Card(Modifier.fillMaxWidth()) {
                Column(Modifier.padding(12.dp)) {
                    Text(d.name, fontWeight = FontWeight.Medium)
                    Text("${d.platform} · ${d.fingerprint}", style = MaterialTheme.typography.bodySmall)
                }
            }
        }
        Text(
            if (me.sessions > 1) "Signed in here and on ${me.sessions - 1} other session(s)." else "Signed in on this phone only.",
            style = MaterialTheme.typography.bodySmall,
        )
        OutlinedButton(onClick = vm::logout) { Text("Sign out") }
        DeveloperOrigin(state, vm, signedIn = true)
    }
}

private fun statusLabel(status: String) = when (status) {
    "approved" -> "Approved"
    "denied" -> "Denied"
    "expired" -> "Timed out"
    "cancelled" -> "Cancelled"
    else -> status
}

private fun ago(t: Long): String {
    val s = ((System.currentTimeMillis() / 1000) - t).coerceAtLeast(0)
    return when {
        s < 90 -> "$s s ago"
        s < 5400 -> "${s / 60} min ago"
        s < 172800 -> "${s / 3600} h ago"
        else -> DateFormat.getDateTimeInstance(DateFormat.SHORT, DateFormat.SHORT).format(Date(t * 1000))
    }
}

private fun undoFreshCount(state: UiState): Int {
    val undo = state.undo ?: return 0
    return undo.files.count { it.free && it.ts > 0 && it.key !in state.kept }
}
