package com.davplayer.app.player

import android.os.Bundle
import android.view.WindowManager
import androidx.activity.ComponentActivity
import androidx.activity.compose.BackHandler
import androidx.activity.compose.setContent
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.foundation.background
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.foundation.focusable
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusProperties
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.input.key.KeyEventType
import androidx.compose.ui.input.key.key
import androidx.compose.ui.input.key.onPreviewKeyEvent
import androidx.compose.ui.input.key.onKeyEvent
import androidx.compose.ui.input.key.type
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsCompat
import androidx.core.view.WindowInsetsControllerCompat
import com.davplayer.app.data.Library
import com.davplayer.app.ui.DavTheme
import com.davplayer.app.ui.LocalIsTv
import com.davplayer.app.ui.focusHighlight
import com.davplayer.app.ui.formatTime
import kotlinx.coroutines.delay
import org.videolan.libvlc.util.VLCVideoLayout

class PlayerActivity : ComponentActivity() {
    companion object {
        const val EXTRA_ITEM = "item"
        const val EXTRA_FILE = "file"
        const val EXTRA_FROM_START = "fromStart"
    }

    private var model: PlayerModel? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val fileID = intent.getStringExtra(EXTRA_FILE)
        val item = intent.getStringExtra(EXTRA_ITEM)?.let { Library.item(it) } ?: fileID?.let { Library.itemContaining(it) }
        val file = item?.files?.firstOrNull { it.id == fileID }
        if (item == null || file == null) { finish(); return }

        window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        WindowCompat.setDecorFitsSystemWindows(window, false)
        WindowInsetsControllerCompat(window, window.decorView).apply {
            hide(WindowInsetsCompat.Type.systemBars())
            systemBarsBehavior = WindowInsetsControllerCompat.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE
        }

        val m = PlayerModel(this, item, file, intent.getBooleanExtra(EXTRA_FROM_START, false))
        model = m
        setContent { DavTheme { PlayerScreen(m, onClose = { finish() }) } }
    }

    override fun onPause() {
        super.onPause()
        model?.pause()
    }

    override fun onDestroy() {
        model?.release()
        model = null
        super.onDestroy()
    }
}

enum class PlayerSheet { AUDIO, SUBTITLES, OPTIONS }

@Composable
private fun PlayerScreen(model: PlayerModel, onClose: () -> Unit) {
    val isTv = LocalIsTv.current
    var controlsVisible by remember { mutableStateOf(true) }
    var sheet by remember { mutableStateOf<PlayerSheet?>(null) }
    var interaction by remember { mutableIntStateOf(0) }
    // Mando: con los controles ocultos, izquierda/derecha saltan ±10 s (se ve la barra de progreso)
    // en vez de moverse entre botones.
    var seeking by remember { mutableStateOf(false) }
    val root = remember { FocusRequester() }
    val playButton = remember { FocusRequester() }

    // En la tele, Atrás con los controles a la vista los oculta; si no, cierra
    BackHandler {
        if (isTv && controlsVisible && !seeking) controlsVisible = false else onClose()
    }
    LaunchedEffect(model.ended) { if (model.ended) onClose() }

    // Los controles se ocultan solos mientras se reproduce (nunca con un panel abierto).
    LaunchedEffect(controlsVisible, model.isPlaying, sheet, interaction) {
        if (controlsVisible && model.isPlaying && sheet == null) {
            delay(4000)
            controlsVisible = false
        }
    }

    // Con los controles a la vista se selecciona Pausa; al ocultarse, la selección vuelve a la pantalla
    // para seguir recibiendo las teclas del mando.
    LaunchedEffect(controlsVisible, seeking, sheet) {
        if (!isTv || sheet != null) return@LaunchedEffect
        runCatching { if (controlsVisible && !seeking) playButton.requestFocus() else root.requestFocus() }
    }
    LaunchedEffect(controlsVisible) { if (!controlsVisible) seeking = false }

    fun show() { controlsVisible = true; interaction++ }

    Box(
        Modifier.fillMaxSize().background(Color.Black)
            .focusRequester(root)
            .focusable()
            .onPreviewKeyEvent { event ->
                if (event.type != KeyEventType.KeyDown || sheet != null) return@onPreviewKeyEvent false
                when (event.key) {
                    Key.MediaPlayPause, Key.MediaPlay, Key.MediaPause -> {
                        if (event.key == Key.MediaPlay && model.isPlaying) return@onPreviewKeyEvent true
                        if (event.key == Key.MediaPause && !model.isPlaying) return@onPreviewKeyEvent true
                        model.togglePlay(); show(); true
                    }
                    Key.MediaFastForward -> { model.skip(10); seeking = !controlsVisible || seeking; show(); true }
                    Key.MediaRewind -> { model.skip(-10); seeking = !controlsVisible || seeking; show(); true }
                    Key.DirectionLeft, Key.DirectionRight -> {
                        if (controlsVisible && !seeking) return@onPreviewKeyEvent false   // moverse entre botones
                        model.skip(if (event.key == Key.DirectionLeft) -10 else 10)
                        seeking = true; show(); true
                    }
                    Key.DirectionCenter, Key.Enter, Key.NumPadEnter -> {
                        if (controlsVisible && !seeking) return@onPreviewKeyEvent false   // pulsa el botón seleccionado
                        if (!controlsVisible) model.togglePlay()
                        seeking = false; show(); true
                    }
                    Key.DirectionUp, Key.DirectionDown -> {
                        if (controlsVisible && !seeking) return@onPreviewKeyEvent false
                        seeking = false; show(); true
                    }
                    else -> false
                }
            }
    ) {
        AndroidView(
            factory = { ctx -> VLCVideoLayout(ctx).also { model.attach(it) } },
            modifier = Modifier.fillMaxSize(),
        )
        // Capa de gestos: un toque muestra/oculta, doble toque salta ±10 s.
        Box(
            Modifier.fillMaxSize().pointerInput(Unit) {
                detectTapGestures(
                    onTap = { controlsVisible = !controlsVisible },
                    onDoubleTap = { offset ->
                        model.skip(if (offset.x < size.width / 2) -10 else 10)
                        interaction++
                    },
                )
            }
        )
        if (model.isBuffering && model.error == null) {
            CircularProgressIndicator(Modifier.align(Alignment.Center).size(56.dp), color = Color.White)
        }
        model.error?.let { err ->
            Column(Modifier.align(Alignment.Center).padding(32.dp), horizontalAlignment = Alignment.CenterHorizontally) {
                Icon(Icons.Rounded.ErrorOutline, null, tint = Color.White, modifier = Modifier.size(48.dp))
                Spacer(Modifier.height(8.dp))
                Text(err, color = Color.White)
                Spacer(Modifier.height(12.dp))
                Button(onClick = onClose) { Text("Cerrar") }
            }
        }

        AnimatedVisibility(controlsVisible, enter = fadeIn(), exit = fadeOut(), modifier = Modifier.fillMaxSize()) {
            Box(
                Modifier.fillMaxSize().background(
                    Brush.verticalGradient(0f to Color.Black.copy(alpha = 0.6f), 0.3f to Color.Transparent, 0.7f to Color.Transparent, 1f to Color.Black.copy(alpha = 0.7f))
                )
            ) {
                Row(
                    Modifier.fillMaxWidth().safeDrawingPadding().padding(horizontal = 16.dp, vertical = 8.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(12.dp),
                ) {
                    CircleButton(Icons.Rounded.Close, "Cerrar", onClose)
                    Text(model.title, color = Color.White, fontWeight = FontWeight.SemiBold, maxLines = 1,
                        overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f))
                    CircleButton(Icons.Rounded.Subtitles, "Subtítulos") { sheet = PlayerSheet.SUBTITLES }
                    CircleButton(Icons.Rounded.Audiotrack, "Audio") { sheet = PlayerSheet.AUDIO }
                    CircleButton(Icons.Rounded.Tune, "Opciones") { sheet = PlayerSheet.OPTIONS }
                }
                Row(Modifier.align(Alignment.Center), horizontalArrangement = Arrangement.spacedBy(48.dp), verticalAlignment = Alignment.CenterVertically) {
                    CircleButton(Icons.Rounded.Replay10, "Atrás 10 s", size = 64.dp) { model.skip(-10); interaction++ }
                    CircleButton(
                        if (model.isPlaying) Icons.Rounded.Pause else Icons.Rounded.PlayArrow,
                        if (model.isPlaying) "Pausa" else "Reproducir", size = 84.dp,
                        modifier = Modifier.focusRequester(playButton),
                    ) { model.togglePlay(); interaction++ }
                    CircleButton(Icons.Rounded.Forward10, "Adelante 10 s", size = 64.dp) { model.skip(10); interaction++ }
                }
                ProgressBar(model, Modifier.align(Alignment.BottomCenter).safeDrawingPadding().padding(horizontal = 24.dp, vertical = 8.dp)) { interaction++ }
            }
        }
    }

    sheet?.let { s -> PlayerSheetContent(model, s) { sheet = null } }
}

@Composable
fun CircleButton(icon: ImageVector, description: String, onClick: () -> Unit) = CircleButton(icon, description, 48.dp, onClick = onClick)

@Composable
fun CircleButton(icon: ImageVector, description: String, size: Dp, modifier: Modifier = Modifier, onClick: () -> Unit) {
    IconButton(
        onClick = onClick,
        modifier = modifier.focusHighlight(CircleShape).size(size).clip(CircleShape).background(Color.Black.copy(alpha = 0.45f)),
    ) {
        Icon(icon, description, tint = Color.White, modifier = Modifier.size(size * 0.55f))
    }
}

@Composable
private fun ProgressBar(model: PlayerModel, modifier: Modifier, onInteract: () -> Unit) {
    val isTv = LocalIsTv.current
    var dragging by remember { mutableStateOf<Float?>(null) }
    // Mando: posición elegida con izquierda/derecha (ms); se salta a ella al dejar de pulsar
    var pending by remember { mutableStateOf<Long?>(null) }
    val length = model.length.coerceAtLeast(1)
    LaunchedEffect(pending) {
        val target = pending ?: return@LaunchedEffect
        delay(900)
        model.seek(target)
        pending = null
    }
    val fraction = dragging ?: pending?.let { it.toFloat() / length } ?: (model.time.toFloat() / length)
    // En la tele la barra se selecciona con el mando (el Slider de Material no aplica el salto con las
    // flechas, así que se maneja aquí): 10 s por pulsación, más si se mantiene pulsado
    val tvControl = if (!isTv) Modifier else Modifier
        .focusHighlight(RoundedCornerShape(10.dp), scale = 1f)
        .onKeyEvent { e ->
            if (e.type != KeyEventType.KeyDown) return@onKeyEvent false
            when (e.key) {
                Key.DirectionLeft, Key.DirectionRight -> {
                    val repeat = e.nativeKeyEvent.repeatCount.coerceAtMost(25)
                    val step = 10_000L + repeat * 2_000L   // de 10 s a 1 min manteniendo pulsado
                    val base = pending ?: model.time
                    pending = (base + if (e.key == Key.DirectionLeft) -step else step).coerceIn(0, length - 1000)
                    onInteract(); true
                }
                Key.DirectionCenter, Key.Enter, Key.NumPadEnter -> {
                    val target = pending
                    if (target != null) { model.seek(target); pending = null } else model.togglePlay()
                    onInteract(); true
                }
                else -> false
            }
        }
        .focusable()
        .padding(horizontal = 8.dp)
    Column(modifier.fillMaxWidth().then(tvControl)) {
        Slider(
            modifier = Modifier.focusProperties { canFocus = !isTv },
            value = fraction.coerceIn(0f, 1f),
            onValueChange = { dragging = it; onInteract() },
            onValueChangeFinished = { dragging?.let { model.seek((it * length).toLong()) }; dragging = null },
            colors = SliderDefaults.colors(thumbColor = Color.White, activeTrackColor = MaterialTheme.colorScheme.primary),
        )
        Row {
            Text(formatTime(fraction * length / 1000.0), color = Color.White, style = MaterialTheme.typography.labelMedium)
            Spacer(Modifier.weight(1f))
            Text("-" + formatTime((1 - fraction) * length / 1000.0), color = Color.White, style = MaterialTheme.typography.labelMedium)
        }
    }
}
