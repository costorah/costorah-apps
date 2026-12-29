package com.costorah.phone

import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.activity.viewModels
import com.costorah.phone.ui.AppViewModel
import com.costorah.phone.ui.CostorahRoot
import com.costorah.phone.ui.theme.CostorahTheme

class MainActivity : ComponentActivity() {
    private val vm: AppViewModel by viewModels()

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()
        setContent {
            CostorahTheme {
                CostorahRoot(vm)
            }
        }
    }

    override fun onResume() {
        super.onResume()
        vm.loadPhone()
    }
}
