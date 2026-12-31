package com.costorah.phone

import android.content.ActivityNotFoundException
import android.content.Intent
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.activity.viewModels
import androidx.browser.auth.AuthTabIntent
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.lifecycleScope
import androidx.lifecycle.repeatOnLifecycle
import com.costorah.phone.passkey.AuthTab
import com.costorah.phone.passkey.PasskeyStep
import com.costorah.phone.push.Alerts
import com.costorah.phone.ui.AppViewModel
import com.costorah.phone.ui.CostorahRoot
import com.costorah.phone.ui.theme.CostorahTheme
import kotlinx.coroutines.launch

class MainActivity : ComponentActivity() {
    private val vm: AppViewModel by viewModels()

    // Registered with every new activity, so a result still arrives when Android closed the app behind the tab.
    private val tab = AuthTabIntent.registerActivityResultLauncher(this) { vm.tabClosed(it.resultCode, it.resultUri?.toString()) }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()
        setContent {
            CostorahTheme {
                CostorahRoot(vm)
            }
        }
        lifecycleScope.launch {
            repeatOnLifecycle(Lifecycle.State.STARTED) { vm.openTab.collect(::open) }
        }
        if (Alerts.wantsApprovals(intent)) vm.openApprovalsFromNotification()
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        if (Alerts.wantsApprovals(intent)) vm.openApprovalsFromNotification()
    }

    override fun onResume() {
        super.onResume()
        vm.loadPhone()
    }

    private fun open(step: PasskeyStep) {
        val browser = vm.browser() ?: return vm.tabNotOpened()
        try {
            AuthTab.open(tab, browser, step)
        } catch (_: ActivityNotFoundException) {
            vm.tabNotOpened()
        }
    }
}
