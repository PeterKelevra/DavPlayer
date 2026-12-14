package com.davplayer.app.ui

import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.darkColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.ui.graphics.Color

val Amber = Color(0xFFF59E1C)
val Coral = Color(0xFFFF6B5A)
val Downloaded = Color(0xFF34C759)
val Partial = Color(0xFFFF9F0A)

private val scheme = darkColorScheme(
    primary = Amber,
    onPrimary = Color(0xFF1A1000),
    secondary = Coral,
    background = Color(0xFF0B0F1A),
    onBackground = Color(0xFFF2F2F7),
    surface = Color(0xFF0B0F1A),
    onSurface = Color(0xFFF2F2F7),
    surfaceVariant = Color(0xFF1C2233),
    onSurfaceVariant = Color(0xFFA0A6B8),
    surfaceContainer = Color(0xFF141A28),
    surfaceContainerHigh = Color(0xFF1C2233),
    surfaceContainerHighest = Color(0xFF242B3E),
    surfaceContainerLow = Color(0xFF111624),
    secondaryContainer = Color(0xFF3A2A10),
    onSecondaryContainer = Amber,
    error = Color(0xFFFF6B5A),
)

@Composable
fun DavTheme(content: @Composable () -> Unit) {
    MaterialTheme(colorScheme = scheme, content = content)
}
