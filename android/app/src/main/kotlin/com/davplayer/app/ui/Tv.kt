package com.davplayer.app.ui

import android.app.UiModeManager
import android.content.Context
import android.content.pm.PackageManager
import android.content.res.Configuration
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.foundation.border
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.compositionLocalOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.composed
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Shape
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.key.key
import androidx.compose.ui.input.key.onPreviewKeyEvent
import androidx.compose.ui.input.key.type
import androidx.compose.ui.unit.dp

// La misma app sirve para Android TV / Google TV: con el mando se navega con las flechas,
// así que lo seleccionado tiene que verse bien, y la interfaz se adapta a la pantalla grande.

/** true si la app corre en una tele (Android TV / Google TV). */
fun Context.isTelevision(): Boolean {
    val uiMode = (getSystemService(Context.UI_MODE_SERVICE) as? UiModeManager)?.currentModeType
    return uiMode == Configuration.UI_MODE_TYPE_TELEVISION ||
        packageManager.hasSystemFeature(PackageManager.FEATURE_LEANBACK)
}

/** En una tele: menú lateral, carátulas más grandes y sin Descargas. */
val LocalIsTv = compositionLocalOf { false }

/**
 * Marco blanco y un ligero aumento cuando el elemento está seleccionado con el mando o el teclado
 * (el resaltado de Material apenas se ve en una tele). Va antes del `clickable` del elemento.
 */
fun Modifier.focusHighlight(shape: Shape = RoundedCornerShape(10.dp), scale: Float = 1.05f): Modifier = composed {
    var focused by remember { mutableStateOf(false) }
    val s by animateFloatAsState(if (focused) scale else 1f, label = "focusScale")
    this
        .onFocusChanged { focused = it.hasFocus }
        .graphicsLayer { scaleX = s; scaleY = s }
        .border(3.dp, if (focused) Color.White else Color.Transparent, shape)
}

/**
 * En la tele, al cambiar de pantalla se pierde la selección y el mando no movería nada:
 * este elemento se selecciona al aparecer (p. ej. «Reproducir» en la ficha).
 */
fun Modifier.initialFocus(enabled: Boolean = true): Modifier = composed {
    if (!LocalIsTv.current || !enabled) return@composed this
    val requester = remember { FocusRequester() }
    // Solo la primera vez: en una lista, el elemento vuelve a aparecer al desplazarse y no debe robar la selección
    var done by androidx.compose.runtime.saveable.rememberSaveable { mutableStateOf(false) }
    LaunchedEffect(Unit) {
        if (done) return@LaunchedEffect
        kotlinx.coroutines.delay(80)
        if (runCatching { requester.requestFocus() }.isSuccess) done = true
    }
    this.focusRequester(requester)
}

/** Recuerda qué carátula se abrió, para volver a seleccionarla al volver atrás. */
object TvFocus {
    var lastOpened: String? = null
}

/** Vuelve a seleccionar este elemento si es el último que se abrió (al volver atrás en la tele). */
fun Modifier.restoreFocus(key: String): Modifier = composed {
    if (!LocalIsTv.current) return@composed this
    val requester = remember { FocusRequester() }
    LaunchedEffect(key) {
        if (TvFocus.lastOpened == key) {
            kotlinx.coroutines.delay(80)
            if (runCatching { requester.requestFocus() }.isSuccess) TvFocus.lastOpened = null
        }
    }
    this.focusRequester(requester)
}

/**
 * Para campos de texto en la tele: las flechas arriba/abajo pasan al elemento de encima o de debajo.
 * Sin esto, con el mando se queda atrapado en el campo.
 */
fun Modifier.tvTextFieldNavigation(): Modifier = composed {
    if (!LocalIsTv.current) return@composed this
    val focusManager = androidx.compose.ui.platform.LocalFocusManager.current
    this.onPreviewKeyEvent { e ->
        if (e.type != androidx.compose.ui.input.key.KeyEventType.KeyDown) return@onPreviewKeyEvent false
        when (e.key) {
            androidx.compose.ui.input.key.Key.DirectionDown -> focusManager.moveFocus(androidx.compose.ui.focus.FocusDirection.Down)
            androidx.compose.ui.input.key.Key.DirectionUp -> focusManager.moveFocus(androidx.compose.ui.focus.FocusDirection.Up)
            else -> false
        }
    }
}
