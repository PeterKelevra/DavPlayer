package com.davplayer.app.ui

import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.darkColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.ui.graphics.Color

// Misma paleta que la app de iOS (colores del sistema en modo oscuro).
/** Azul de acento (systemBlue). */
val Accent = Color(0xFF0A84FF)
val Downloaded = Color(0xFF34C759)
/** Naranja (systemOrange): descargas parciales e identificación manual, como en iOS. */
val Partial = Color(0xFFFF9F0A)

private val scheme = darkColorScheme(
    primary = Accent,
    onPrimary = Color.White,
    primaryContainer = Color(0xFF0A3D73),
    onPrimaryContainer = Color.White,
    secondary = Accent,
    onSecondary = Color.White,
    background = Color.Black,
    onBackground = Color(0xFFFFFFFF),
    surface = Color.Black,
    onSurface = Color(0xFFFFFFFF),
    surfaceVariant = Color(0xFF2C2C2E),
    onSurfaceVariant = Color(0xFF98989F),
    surfaceContainerLowest = Color.Black,
    surfaceContainerLow = Color(0xFF111112),
    surfaceContainer = Color(0xFF1C1C1E),
    surfaceContainerHigh = Color(0xFF2C2C2E),
    surfaceContainerHighest = Color(0xFF3A3A3C),
    outline = Color(0xFF545458),
    outlineVariant = Color(0xFF38383A),
    // Indicador de la pestaña activa y chips seleccionados
    secondaryContainer = Color(0xFF0A2F57),
    onSecondaryContainer = Accent,
    error = Color(0xFFFF453A),
)

@OptIn(androidx.compose.material3.ExperimentalMaterial3Api::class)
private val tvRipple = androidx.compose.material3.RippleConfiguration(
    color = Color.White,
    rippleAlpha = androidx.compose.material.ripple.RippleAlpha(
        draggedAlpha = 0.16f, focusedAlpha = 0.32f, hoveredAlpha = 0.08f, pressedAlpha = 0.24f,
    ),
)

@OptIn(androidx.compose.material3.ExperimentalMaterial3Api::class)
@Composable
fun DavTheme(content: @Composable () -> Unit) {
    val context = androidx.compose.ui.platform.LocalContext.current
    val isTv = androidx.compose.runtime.remember { context.isTelevision() }
    MaterialTheme(colorScheme = scheme) {
        // En la tele, el elemento seleccionado con el mando se marca con un velo blanco bien visible
        // (el de Material, pensado para teclado, apenas se distingue)
        val ripple = if (isTv) tvRipple else androidx.compose.material3.LocalRippleConfiguration.current
        androidx.compose.runtime.CompositionLocalProvider(
            LocalIsTv provides isTv,
            androidx.compose.material3.LocalRippleConfiguration provides ripple,
            content = content,
        )
    }
}
