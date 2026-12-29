package com.costorah.phone.ui.theme

import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.ui.graphics.Color

val Ink = Color(0xFFEEEEE7)
val Paper = Color(0xFF121414)
val Lime = Color(0xFFC1EB5A)
val Orange = Color(0xFFEC8A2C)
val Deny = Color(0xFFD23F2A)
val Quiet = Color(0xFF6B6C66)
val Panel = Color(0xFFFAFCFC)

private val Light = lightColorScheme(
    primary = Paper,
    onPrimary = Panel,
    secondary = Lime,
    onSecondary = Paper,
    background = Ink,
    onBackground = Paper,
    surface = Panel,
    onSurface = Paper,
    error = Deny,
)

private val Dark = darkColorScheme(
    primary = Lime,
    onPrimary = Paper,
    secondary = Lime,
    onSecondary = Paper,
    background = Color(0xFF0F1110),
    onBackground = Color(0xFFEDEDE6),
    surface = Color(0xFF181B1A),
    onSurface = Color(0xFFEDEDE6),
    error = Color(0xFFFF6B5B),
)

@Composable
fun CostorahTheme(content: @Composable () -> Unit) {
    MaterialTheme(
        colorScheme = if (isSystemInDarkTheme()) Dark else Light,
        content = content,
    )
}
