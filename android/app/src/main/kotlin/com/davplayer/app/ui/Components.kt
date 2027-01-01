package com.davplayer.app.ui

import androidx.compose.foundation.background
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
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import coil3.compose.SubcomposeAsyncImage
import com.davplayer.app.data.Downloads
import com.davplayer.app.data.Library
import com.davplayer.core.LibraryItem

/** Imagen remota con caché; muestra [placeholder] mientras carga o si falla. */
@Composable
fun RemoteImage(
    url: String?,
    modifier: Modifier = Modifier,
    contentScale: ContentScale = ContentScale.Crop,
    placeholder: @Composable () -> Unit = {},
) {
    if (url == null) {
        Box(modifier) { placeholder() }
        return
    }
    SubcomposeAsyncImage(
        model = url,
        contentDescription = null,
        contentScale = contentScale,
        modifier = modifier,
        loading = { placeholder() },
        error = { placeholder() },
    )
}

/** Valoración de IMDb con estrella. */
@Composable
fun RatingBadge(value: String?, large: Boolean = false) {
    val rating = value?.toDoubleOrNull() ?: return
    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(2.dp)) {
        Icon(Icons.Rounded.Star, null, tint = Color(0xFFFFC53D), modifier = Modifier.size(if (large) 18.dp else 12.dp))
        Text(
            "%.1f".format(rating).replace('.', ','),
            style = if (large) MaterialTheme.typography.titleSmall else MaterialTheme.typography.labelSmall,
            fontWeight = FontWeight.SemiBold,
        )
    }
}

/** Carátula 2:3 con título, año, valoración, icono de descarga y progreso. */
@Composable
fun PosterCard(item: LibraryItem, modifier: Modifier = Modifier, onClick: () -> Unit) {
    val badge = Downloads.badge(item)
    val progress = item.files.firstNotNullOfOrNull { Library.progress[it.id] }
    Column(modifier) {
        Card(
            onClick = { TvFocus.lastOpened = item.id; onClick() },
            shape = RoundedCornerShape(10.dp),
            modifier = Modifier.fillMaxWidth().aspectRatio(2f / 3f).restoreFocus(item.id).focusHighlight(RoundedCornerShape(10.dp)),
        ) {
            Box(Modifier.fillMaxSize()) {
                RemoteImage(item.meta?.poster, Modifier.fillMaxSize()) { PosterPlaceholder(item.displayName) }
                if (badge != null) {
                    Box(
                        Modifier.align(Alignment.TopEnd).padding(6.dp).size(24.dp).clip(CircleShape)
                            .background(if (badge) Downloaded else Partial),
                        contentAlignment = Alignment.Center,
                    ) {
                        Icon(Icons.Rounded.DownloadDone, "Descargada", tint = Color.White, modifier = Modifier.size(16.dp))
                    }
                }
                if (progress != null && !progress.isWatched && item.kind == com.davplayer.core.MediaKind.MOVIE) {
                    LinearProgressIndicator(
                        progress = { progress.fraction.toFloat() },
                        modifier = Modifier.align(Alignment.BottomCenter).fillMaxWidth().padding(6.dp).height(4.dp),
                        trackColor = Color.Black.copy(alpha = 0.5f),
                    )
                }
            }
        }
        Spacer(Modifier.height(6.dp))
        Row(verticalAlignment = Alignment.CenterVertically) {
            Text(
                item.displayName, style = MaterialTheme.typography.labelLarge, maxLines = 1,
                overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f, fill = false),
            )
            Spacer(Modifier.width(4.dp))
            RatingBadge(item.meta?.imdbRating)
        }
        item.displayYear?.let {
            Text(it, style = MaterialTheme.typography.labelSmall, color = MaterialTheme.colorScheme.onSurfaceVariant, maxLines = 1)
        }
    }
}

@Composable
fun PosterPlaceholder(title: String) {
    Box(
        Modifier.fillMaxSize().background(Brush.verticalGradient(listOf(Color(0xFF2C2C2E), Color(0xFF1C1C1E)))),
        contentAlignment = Alignment.Center,
    ) {
        Column(horizontalAlignment = Alignment.CenterHorizontally, modifier = Modifier.padding(8.dp)) {
            Icon(Icons.Rounded.Movie, null, tint = MaterialTheme.colorScheme.onSurfaceVariant)
            Spacer(Modifier.height(6.dp))
            Text(title, fontSize = 12.sp, textAlign = TextAlign.Center, maxLines = 3, color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
    }
}

/** Mensaje centrado para pantallas vacías. */
@Composable
fun EmptyState(icon: androidx.compose.ui.graphics.vector.ImageVector, title: String, message: String, modifier: Modifier = Modifier) {
    Column(
        modifier.fillMaxWidth().padding(32.dp),
        horizontalAlignment = Alignment.CenterHorizontally,
    ) {
        Icon(icon, null, modifier = Modifier.size(48.dp), tint = MaterialTheme.colorScheme.onSurfaceVariant)
        Spacer(Modifier.height(12.dp))
        Text(title, style = MaterialTheme.typography.titleMedium)
        Spacer(Modifier.height(4.dp))
        Text(message, style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant, textAlign = TextAlign.Center)
    }
}

/** Cabecera de pantalla: título grande a la izquierda e iconos a la derecha. */
@Composable
fun ScreenHeader(title: String, actions: @Composable RowScope.() -> Unit = {}) {
    Row(
        Modifier.fillMaxWidth().statusBarsPadding().padding(start = 16.dp, end = 8.dp, top = 8.dp, bottom = 4.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Text(title, style = MaterialTheme.typography.headlineMedium, fontWeight = FontWeight.Bold, modifier = Modifier.weight(1f))
        actions()
    }
}

fun formatBytes(bytes: Long): String {
    if (bytes <= 0) return "0 MB"
    val gb = bytes / 1_000_000_000.0
    return if (gb >= 1) "%.1f GB".format(gb).replace('.', ',') else "%d MB".format(bytes / 1_000_000)
}

fun formatTime(seconds: Double): String {
    val s = seconds.toLong().coerceAtLeast(0)
    val h = s / 3600; val m = (s % 3600) / 60; val sec = s % 60
    return if (h > 0) "%d:%02d:%02d".format(h, m, sec) else "%d:%02d".format(m, sec)
}
