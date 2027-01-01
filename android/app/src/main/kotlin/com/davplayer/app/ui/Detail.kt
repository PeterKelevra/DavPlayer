@file:OptIn(androidx.compose.ui.ExperimentalComposeUiApi::class)

package com.davplayer.app.ui

import android.content.ActivityNotFoundException
import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.widget.Toast
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.*
import androidx.compose.material.icons.automirrored.rounded.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.focus.focusProperties
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.focus.focusRestorer
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.navigation.NavController
import com.davplayer.app.data.Downloads
import com.davplayer.app.data.Genres
import com.davplayer.app.data.Library
import com.davplayer.app.openMatchEditor
import com.davplayer.app.play
import com.davplayer.core.ExternalPlayer
import com.davplayer.core.LibraryFile
import com.davplayer.core.LibraryItem
import com.davplayer.core.MediaKind

@Composable
fun DetailScreen(nav: NavController, itemID: String, anchorFileID: String?) {
    // Tras reidentificar, el elemento puede cambiar de id (lo devuelve el editor) o se sigue a su fichero.
    val handle = nav.currentBackStackEntry?.savedStateHandle
    val updatedID by (handle?.getStateFlow<String?>("itemID", null) ?: kotlinx.coroutines.flow.MutableStateFlow(null)).collectAsState()
    var anchor by rememberSaveable { mutableStateOf(anchorFileID) }
    val item = updatedID?.let { Library.item(it) } ?: Library.item(itemID) ?: anchor?.let { Library.itemContaining(it) }
    LaunchedEffect(item?.id) { if (anchor == null) anchor = item?.files?.firstOrNull()?.id }
    if (item == null) {
        Column(Modifier.fillMaxSize().statusBarsPadding()) {
            IconButton(onClick = { nav.popBackStack() }) { Icon(Icons.AutoMirrored.Rounded.ArrowBack, "Atrás") }
            EmptyState(Icons.Rounded.SearchOff, "No encontrado", "Este título ya no está en el catálogo.")
        }
        return
    }
    val context = LocalContext.current
    var menu by remember { mutableStateOf(false) }
    val seasons = item.files.map { it.season ?: 1 }.distinct().sorted()
    var season by rememberSaveable(item.id) { mutableIntStateOf(seasons.firstOrNull() ?: 1) }

    // En la tele, desde los botones de arriba (superpuestos a la imagen) la flecha abajo no encontraba
    // el listado: se le indica a mano, y vuelve a lo último seleccionado en él
    val listFocus = remember { androidx.compose.ui.focus.FocusRequester() }
    val listState = androidx.compose.foundation.lazy.rememberLazyListState()
    // Al seleccionar «Reproducir» al entrar, la lista se desplazaba y escondía la cabecera:
    // se vuelve arriba (el botón sigue a la vista)
    if (LocalIsTv.current) LaunchedEffect(item.id) {
        kotlinx.coroutines.delay(400)
        if (listState.firstVisibleItemIndex <= 3) listState.animateScrollToItem(0)
    }
    Box(Modifier.fillMaxSize()) {
        LazyColumn(
            Modifier.fillMaxSize().focusRequester(listFocus).focusRestorer(),
            state = listState,
            contentPadding = PaddingValues(bottom = 32.dp),
        ) {
            item { Header(item, nav) }
            item {
                item.meta?.description?.let { Description(it) }
            }
            if (item.kind == MediaKind.MOVIE) {
                items(item.files, key = { it.id }) { f -> FileActions(item, f, nav, compact = false, focusFirst = f == item.files.first()) }
            } else {
                item {
                    Row(Modifier.padding(horizontal = 16.dp, vertical = 8.dp), verticalAlignment = Alignment.CenterVertically) {
                        Box(Modifier.weight(1f)) { SeasonPicker(seasons, season) { season = it } }
                        SeasonDownloadButton(item, item.files.filter { (it.season ?: 1) == season })
                    }
                }
                val groups = episodeGroups(item.files.filter { (it.season ?: 1) == season })
                items(groups, key = { it.first().id }) { files ->
                    // Como en iOS y web: capítulo y sinopsis arriba y una fila de opciones por cada fichero
                    EpisodeVersions(item, files, nav, focusFirst = files === groups.first())
                }
            }
            if (item.meta?.cast?.isNotEmpty() == true) item {
                Text("Reparto", style = MaterialTheme.typography.titleMedium, modifier = Modifier.padding(start = 16.dp, top = 16.dp))
                Text(item.meta!!.cast.joinToString(", "), style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.padding(horizontal = 16.dp, vertical = 4.dp))
            }
        }
        // Barra superior flotante sobre la imagen.
        Row(Modifier.fillMaxWidth().statusBarsPadding().padding(8.dp)) {
            FilledTonalIconButton(onClick = { nav.popBackStack() }, colors = overlayButtonColors(),
                modifier = Modifier.focusProperties { down = listFocus }.focusHighlight(CircleShape)) {
                Icon(Icons.AutoMirrored.Rounded.ArrowBack, "Atrás")
            }
            Spacer(Modifier.weight(1f))
            Box {
                FilledTonalIconButton(onClick = { menu = true }, colors = overlayButtonColors(),
                    modifier = Modifier.focusProperties { down = listFocus }.focusHighlight(CircleShape)) { Icon(Icons.Rounded.MoreVert, "Más") }
                DropdownMenu(menu, onDismissRequest = { menu = false }) {
                    DropdownMenuItem(
                        text = { Text("Editar identificación") }, leadingIcon = { Icon(Icons.Rounded.Edit, null) },
                        onClick = { menu = false; nav.openMatchEditor(item.id) },
                    )
                    item.meta?.imdbID?.let { id ->
                        DropdownMenuItem(
                            text = { Text("Ver en IMDb") }, leadingIcon = { Icon(Icons.AutoMirrored.Rounded.OpenInNew, null) },
                            onClick = { menu = false; context.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse("https://www.imdb.com/title/$id/"))) },
                        )
                    }
                }
            }
        }
    }
}

@Composable
private fun overlayButtonColors() = IconButtonDefaults.filledTonalIconButtonColors(containerColor = Color.Black.copy(alpha = 0.45f), contentColor = Color.White)

@Composable
private fun Header(item: LibraryItem, nav: NavController) {
    val meta = item.meta
    Box(Modifier.fillMaxWidth().height(320.dp)) {
        RemoteImage(meta?.background ?: meta?.poster, Modifier.fillMaxSize())
        Box(
            Modifier.fillMaxSize().background(
                Brush.verticalGradient(0f to Color.Black.copy(alpha = 0.25f), 0.55f to Color.Transparent, 1f to MaterialTheme.colorScheme.background)
            )
        )
        Row(Modifier.align(Alignment.BottomStart).padding(16.dp), verticalAlignment = Alignment.Bottom) {
            Card(shape = RoundedCornerShape(8.dp), modifier = Modifier.width(100.dp).aspectRatio(2f / 3f)) {
                RemoteImage(meta?.poster, Modifier.fillMaxSize()) { PosterPlaceholder(item.displayName) }
            }
            Spacer(Modifier.width(14.dp))
            Column(Modifier.weight(1f)) {
                if (meta?.logo != null) {
                    RemoteImage(meta.logo, Modifier.height(56.dp).fillMaxWidth(), contentScale = ContentScale.Fit, placeholder = {
                        Text(item.displayName, style = MaterialTheme.typography.headlineSmall, fontWeight = FontWeight.Bold)
                    })
                } else {
                    Text(item.displayName, style = MaterialTheme.typography.headlineSmall, fontWeight = FontWeight.Bold)
                }
                Spacer(Modifier.height(6.dp))
                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                    RatingBadge(meta?.imdbRating, large = true)
                    item.displayYear?.let { Text(it, style = MaterialTheme.typography.bodyMedium) }
                    meta?.runtime?.let { Text(it, style = MaterialTheme.typography.bodyMedium) }
                }
                if (meta?.genres?.isNotEmpty() == true) {
                    Text(meta.genres.joinToString(" · ") { Genres.displayName(it) }, style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant, maxLines = 2)
                }
                when {
                    meta == null -> AssistChip(onClick = { nav.openMatchEditor(item.id) }, label = { Text("Sin identificar · Editar") },
                        leadingIcon = { Icon(Icons.Rounded.Warning, null, Modifier.size(16.dp)) })
                    item.override != null -> Text("Identificación manual", style = MaterialTheme.typography.labelSmall, color = Partial)
                }
            }
        }
    }
}

/**
 * Sinopsis. En la tele se puede seleccionar (y al pulsarla se despliega entera): entre los botones
 * de arriba y los capítulos solo hay imagen y texto, y si el primer capítulo quedaba fuera de la
 * pantalla, la flecha abajo no encontraba a dónde ir.
 */
@Composable
private fun Description(text: String) {
    if (!LocalIsTv.current) {
        Text(text, style = MaterialTheme.typography.bodyMedium, modifier = Modifier.padding(horizontal = 16.dp, vertical = 8.dp))
        return
    }
    var expanded by rememberSaveable { mutableStateOf(false) }
    Text(
        text,
        style = MaterialTheme.typography.bodyMedium,
        maxLines = if (expanded) Int.MAX_VALUE else 3,
        overflow = TextOverflow.Ellipsis,
        modifier = Modifier.padding(horizontal = 8.dp, vertical = 4.dp)
            .focusHighlight(RoundedCornerShape(8.dp), scale = 1f)
            .clip(RoundedCornerShape(8.dp))
            .clickable { expanded = !expanded }
            .padding(horizontal = 8.dp, vertical = 6.dp),
    )
}

/** Botón de reproducir a todo el ancho, descarga y menú de acciones de un fichero. */
@Composable
private fun FileActions(item: LibraryItem, f: LibraryFile, nav: NavController, compact: Boolean, focusFirst: Boolean = false) {
    val context = LocalContext.current
    val p = Library.progress[f.id]
    val resumable = p != null && !p.isWatched && p.position > 30
    Column(Modifier.padding(horizontal = if (compact) 0.dp else 16.dp, vertical = if (compact) 0.dp else 6.dp)) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            if (!compact) {
                Button(onClick = { context.play(item.id, f.id) }, modifier = Modifier.weight(1f).height(48.dp).initialFocus(focusFirst)) {
                    Icon(Icons.Rounded.PlayArrow, null)
                    Spacer(Modifier.width(6.dp))
                    Text(if (resumable) "Continuar" else "Reproducir", fontWeight = FontWeight.SemiBold)
                }
                Spacer(Modifier.width(8.dp))
            }
            DownloadButton(item, f)
            FileMenu(item, f, nav)
        }
        if (!compact) {
            val details = listOfNotNull(
                if (resumable) "Quedan ${((p!!.duration - p.position) / 60).toInt()} min" else null,
                f.quality, f.file.size?.let { formatBytes(it) },
                if (item.files.size > 1) f.file.fileName else null,
            )
            Text(details.joinToString(" · "), style = MaterialTheme.typography.labelSmall, color = MaterialTheme.colorScheme.onSurfaceVariant,
                maxLines = 2, overflow = TextOverflow.Ellipsis, modifier = Modifier.padding(top = 4.dp))
            if (resumable) LinearProgressIndicator(progress = { p!!.fraction.toFloat() }, modifier = Modifier.fillMaxWidth().padding(top = 4.dp))
            Downloads.record(f.file)?.takeIf { it.state == Downloads.State.FAILED }?.errorMessage?.let {
                Text(it, style = MaterialTheme.typography.labelSmall, color = MaterialTheme.colorScheme.error, modifier = Modifier.padding(top = 4.dp))
            }
        }
    }
}

@Composable
private fun FileMenu(item: LibraryItem, f: LibraryFile, nav: NavController) {
    val context = LocalContext.current
    var open by remember { mutableStateOf(false) }
    val watched = Library.progress[f.id]?.isWatched == true
    Box {
        IconButton(onClick = { open = true }) { Icon(Icons.Rounded.MoreHoriz, "Más acciones") }
        DropdownMenu(open, onDismissRequest = { open = false }) {
            DropdownMenuItem(text = { Text("Abrir en VLC") }, leadingIcon = { Icon(Icons.AutoMirrored.Rounded.OpenInNew, null) },
                onClick = { open = false; openInVLC(context, item, f) })
            DropdownMenuItem(text = { Text("Copiar enlace") }, leadingIcon = { Icon(Icons.Rounded.ContentCopy, null) },
                onClick = {
                    open = false
                    Library.streamURL(f.file)?.let { url ->
                        context.getSystemService(ClipboardManager::class.java).setPrimaryClip(ClipData.newPlainText("DavPlayer", url))
                    }
                })
            DropdownMenuItem(text = { Text("Identificar este archivo…") }, leadingIcon = { Icon(Icons.Rounded.Edit, null) },
                onClick = { open = false; nav.openMatchEditor(item.id, listOf(f.id)) })
            DropdownMenuItem(
                text = { Text(if (watched) "Marcar como no visto" else "Marcar como visto") },
                leadingIcon = { Icon(if (watched) Icons.Rounded.VisibilityOff else Icons.Rounded.Visibility, null) },
                onClick = { open = false; Library.markWatched(f.id, !watched) },
            )
        }
    }
}

fun openInVLC(context: Context, item: LibraryItem, f: LibraryFile) {
    val local = Downloads.localFile(f.file)
    val uri = if (local != null) {
        androidx.core.content.FileProvider.getUriForFile(context, "${context.packageName}.files", local)
    } else {
        Library.streamURL(f.file)?.let(Uri::parse) ?: return
    }
    val intent = Intent(Intent.ACTION_VIEW).apply {
        setPackage(ExternalPlayer.VLC_PACKAGE)
        setDataAndType(uri, "video/*")
        putExtra("title", item.displayName)
        addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
    }
    try {
        context.startActivity(intent)
    } catch (e: ActivityNotFoundException) {
        Toast.makeText(context, "VLC no está instalado", Toast.LENGTH_SHORT).show()
        runCatching {
            context.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse("market://details?id=${ExternalPlayer.VLC_PACKAGE}")))
        }
    }
}

@Composable
private fun DownloadButton(item: LibraryItem, f: LibraryFile) {
    if (LocalIsTv.current) return   // en la tele no se descarga
    val r = Downloads.record(f.file)
    var confirm by remember { mutableStateOf(false) }
    Box(Modifier.size(48.dp), contentAlignment = Alignment.Center) {
        when (r?.state) {
            null -> IconButton(onClick = { Downloads.download(f, item) }) { Icon(Icons.Rounded.Download, "Descargar") }
            Downloads.State.COMPLETED -> IconButton(onClick = { confirm = true }) {
                Icon(Icons.Rounded.DownloadDone, "Descargada", tint = Downloaded)
            }
            Downloads.State.FAILED -> IconButton(onClick = { Downloads.retry(r) }) {
                Icon(Icons.Rounded.ErrorOutline, "Error · reintentar", tint = MaterialTheme.colorScheme.error)
            }
            // En pausa: anillo naranja con lo que lleva; al pulsar sigue donde iba
            Downloads.State.PAUSED -> IconButton(onClick = { Downloads.resume(r) }) {
                CircularProgressIndicator(progress = { r.fraction.toFloat() }, modifier = Modifier.size(28.dp), strokeWidth = 3.dp, color = Partial)
                Icon(Icons.Rounded.Download, "Reanudar descarga", Modifier.size(16.dp), tint = Partial)
            }
            else -> IconButton(onClick = { Downloads.pause(r) }) {
                if (r.fraction > 0) CircularProgressIndicator(progress = { r.fraction.toFloat() }, modifier = Modifier.size(28.dp), strokeWidth = 3.dp)
                else CircularProgressIndicator(Modifier.size(28.dp), strokeWidth = 3.dp)
                Icon(Icons.Rounded.Pause, "Pausar descarga", Modifier.size(14.dp))
            }
        }
    }
    if (confirm && r != null) {
        AlertDialog(
            onDismissRequest = { confirm = false },
            title = { Text("¿Borrar la descarga?") },
            text = { Text("Podrás volver a descargarla cuando quieras.") },
            confirmButton = { TextButton(onClick = { Downloads.delete(r); confirm = false }) { Text("Borrar") } },
            dismissButton = { TextButton(onClick = { confirm = false }) { Text("No") } },
        )
    }
}

@Composable
private fun SeasonDownloadButton(item: LibraryItem, files: List<LibraryFile>) {
    if (LocalIsTv.current) return
    val pending = files.filter {
        val state = Downloads.record(it.file)?.state
        state == null || state == Downloads.State.FAILED || state == Downloads.State.PAUSED
    }
    val allDone = files.all { Downloads.isDownloaded(it.file) }
    when {
        allDone -> Icon(Icons.Rounded.DownloadDone, "Temporada descargada", tint = Downloaded, modifier = Modifier.padding(12.dp))
        pending.isNotEmpty() -> TextButton(onClick = { pending.forEach { Downloads.download(it, item) } }) {
            Icon(Icons.Rounded.Download, null, Modifier.size(18.dp))
            Spacer(Modifier.width(4.dp))
            Text("Temporada")
        }
        else -> CircularProgressIndicator(Modifier.padding(12.dp).size(20.dp), strokeWidth = 2.dp)
    }
}

/**
 * Selector de temporada como en iOS y web: «Temporada N ⌄» abre un menú con todas.
 * Con una sola temporada es solo el título.
 */
@Composable
private fun SeasonPicker(seasons: List<Int>, season: Int, onSelect: (Int) -> Unit) {
    if (seasons.size <= 1) {
        Text("Temporada $season", style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.SemiBold)
        return
    }
    var open by remember { mutableStateOf(false) }
    Box {
        Row(
            Modifier.clip(RoundedCornerShape(8.dp)).clickable { open = true }.padding(vertical = 6.dp, horizontal = 2.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Text("Temporada $season", style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.SemiBold,
                color = MaterialTheme.colorScheme.primary)
            Icon(Icons.Rounded.KeyboardArrowDown, "Elegir temporada", tint = MaterialTheme.colorScheme.primary)
        }
        DropdownMenu(open, onDismissRequest = { open = false }) {
            seasons.forEach { s ->
                DropdownMenuItem(
                    text = { Text("Temporada $s") },
                    trailingIcon = { if (s == season) Icon(Icons.Rounded.Check, null, tint = MaterialTheme.colorScheme.primary) },
                    onClick = { open = false; onSelect(s) },
                )
            }
        }
    }
}

/** Agrupa los ficheros del mismo episodio (varias versiones): vienen ordenados por temporada y episodio. */
private fun episodeGroups(files: List<LibraryFile>): List<List<LibraryFile>> {
    val groups = mutableListOf<MutableList<LibraryFile>>()
    for (f in files) {
        val last = groups.lastOrNull()?.first()
        if (last != null && f.episode != null && last.episode == f.episode && (last.season ?: 1) == (f.season ?: 1)) groups.last().add(f)
        else groups.add(mutableListOf(f))
    }
    return groups
}

/**
 * Un episodio: miniatura, título y sinopsis una sola vez y, debajo, una fila por fichero (versión)
 * con Reproducir, calidad, tamaño, descargar y el menú. Igual que en iOS y web.
 */
@Composable
private fun EpisodeVersions(item: LibraryItem, files: List<LibraryFile>, nav: NavController, focusFirst: Boolean = false) {
    val first = files.first()
    val ep = item.meta?.episodes?.firstOrNull { it.season == (first.season ?: 1) && it.episode == first.episode }
    // La barra de la miniatura muestra la versión vista más recientemente
    val p = files.mapNotNull { Library.progress[it.id] }.maxByOrNull { it.updatedAt }
    // En pantallas anchas (tele, tablet) las versiones con su botón van bajo la sinopsis, junto a la
    // miniatura; en el móvil, en una línea aparte debajo
    BoxWithConstraints(Modifier.fillMaxWidth().padding(vertical = 8.dp)) {
        val wide = maxWidth >= 600.dp
        Column {
            Row(Modifier.padding(horizontal = 16.dp), verticalAlignment = Alignment.Top) {
                Box(Modifier.width(if (wide) 160.dp else 128.dp).aspectRatio(16f / 9f).clip(RoundedCornerShape(8.dp))) {
                    RemoteImage(ep?.thumbnail ?: item.meta?.background, Modifier.fillMaxSize()) { PosterPlaceholder("") }
                    if (p != null) LinearProgressIndicator(
                        progress = { p.fraction.toFloat() },
                        modifier = Modifier.align(Alignment.BottomCenter).fillMaxWidth().height(3.dp),
                        trackColor = Color.Black.copy(alpha = 0.5f),
                    )
                }
                Spacer(Modifier.width(12.dp))
                Column(Modifier.weight(1f)) {
                    Text(
                        (first.episode?.let { "$it. " } ?: "") + (ep?.name ?: first.file.fileName),
                        style = MaterialTheme.typography.titleSmall, maxLines = 2, overflow = TextOverflow.Ellipsis,
                    )
                    if (files.size > 1) {
                        Text("${files.size} versiones", style = MaterialTheme.typography.labelSmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                    }
                    // Sinopsis bajo el título, junto a la miniatura (como en iOS y web)
                    ep?.overview?.let {
                        Text(it, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant,
                            maxLines = 3, overflow = TextOverflow.Ellipsis, modifier = Modifier.padding(top = 2.dp))
                    }
                    if (wide) {
                        Spacer(Modifier.height(6.dp))
                        files.forEach { f -> VersionRow(item, f, nav, focusFirst && f == files.first(), inline = true) }
                    }
                }
            }
            if (!wide) {
                Spacer(Modifier.height(6.dp))
                files.forEach { f -> VersionRow(item, f, nav, focusFirst && f == files.first()) }
            }
        }
    }
}

/** Una versión de un episodio: Reproducir, calidad · tamaño, descargar y menú. */
@Composable
private fun VersionRow(item: LibraryItem, f: LibraryFile, nav: NavController, focusFirst: Boolean = false, inline: Boolean = false) {
    val context = LocalContext.current
    val p = Library.progress[f.id]
    val resumable = p != null && !p.isWatched && p.position > 30
    Column(Modifier.padding(start = if (inline) 0.dp else 16.dp, end = if (inline) 0.dp else 8.dp, top = 2.dp)) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            FilledTonalButton(onClick = { context.play(item.id, f.id) }, contentPadding = PaddingValues(horizontal = 12.dp),
                modifier = Modifier.height(36.dp).initialFocus(focusFirst).focusHighlight(RoundedCornerShape(50), scale = 1.04f)) {
                Icon(Icons.Rounded.PlayArrow, null, Modifier.size(18.dp))
                Spacer(Modifier.width(4.dp))
                // «Continuar» y «Reproducir» con el mismo ancho: se reserva el de la palabra más larga
                Box {
                    Text("Reproducir", style = MaterialTheme.typography.labelLarge, color = Color.Transparent)
                    Text(if (resumable) "Continuar" else "Reproducir", style = MaterialTheme.typography.labelLarge)
                }
            }
            Spacer(Modifier.width(10.dp))
            val info = listOfNotNull(f.quality, f.file.size?.let { formatBytes(it) }, if (p?.isWatched == true) "Visto" else null)
            Text(info.joinToString(" · "), style = MaterialTheme.typography.labelSmall, color = MaterialTheme.colorScheme.onSurfaceVariant,
                maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f))
            DownloadButton(item, f)
            FileMenu(item, f, nav)
        }
        Downloads.record(f.file)?.takeIf { it.state == Downloads.State.FAILED }?.errorMessage?.let {
            Text(it, style = MaterialTheme.typography.labelSmall, color = MaterialTheme.colorScheme.error)
        }
    }
}

