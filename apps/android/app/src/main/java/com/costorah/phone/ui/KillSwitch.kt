package com.costorah.phone.ui

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.Card
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import com.costorah.phone.ui.theme.Lime
import com.costorah.phone.ui.theme.Paper

/** The same question the web app asks (`killOn` in crates/costorah-cloud/src/web/app.js). */
const val STOP_ALL_QUESTION =
    "Stop every AI agent on all your laptops now? Turning them back on needs your passkey."

@Composable
fun KillSwitchCard(on: Boolean, busy: Boolean, onStop: () -> Unit, onResume: () -> Unit) {
    var asking by rememberSaveable(on) { mutableStateOf(false) }
    Card(Modifier.fillMaxWidth()) {
        Column(Modifier.padding(20.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
            Text(if (on) "Stopped" else "Protection on", style = MaterialTheme.typography.headlineMedium)
            Text(if (on) "All agents are stopped" else "Every agent action is checked on your laptops")
            if (!on) {
                Button(
                    onClick = { asking = true },
                    enabled = !busy,
                    colors = ButtonDefaults.buttonColors(containerColor = Paper, contentColor = Lime),
                ) { Text("Stop all agents now") }
            } else {
                Button(onClick = onResume, enabled = !busy) { Text("Let agents run again") }
            }
        }
    }
    if (asking) {
        AlertDialog(
            onDismissRequest = { asking = false },
            text = { Text(STOP_ALL_QUESTION) },
            confirmButton = {
                TextButton(onClick = {
                    asking = false
                    onStop()
                }) { Text("OK") }
            },
            dismissButton = { TextButton(onClick = { asking = false }) { Text("Cancel") } },
        )
    }
}
