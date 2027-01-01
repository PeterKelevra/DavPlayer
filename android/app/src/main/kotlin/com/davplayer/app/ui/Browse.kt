package com.davplayer.app.ui

import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.withStyle
import android.net.Uri
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.grid.GridCells
import androidx.compose.foundation.lazy.grid.LazyVerticalGrid
import androidx.compose.foundation.lazy.grid.items
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.*
import androidx.compose.material.icons.automirrored.rounded.*
import androidx.compose.material3.*
import androidx.compose.material3.pulltorefresh.PullToRefreshBox
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.animation.core.LinearEasing
import androidx.compose.animation.core.animateFloat
import androidx.compose.animation.core.infiniteRepeatable
import androidx.compose.animation.core.rememberInfiniteTransition
import androidx.compose.animation.core.tween
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.navigation.NavController
import com.davplayer.app.data.Downloads
import com.davplayer.app.data.Genres
import com.davplayer.app.data.Library
import com.davplayer.app.openItem
import com.davplayer.app.play
import com.davplayer.core.FilenameParser
import com.davplayer.core.LibraryFile
import com.davplayer.core.LibraryItem
import com.davplayer.core.MediaKind
import kotlinx.coroutines.launch

private const val ROW_LIMIT = 20

data class ItemCollection(val title: String, val items: List<LibraryItem>)

private fun rating(i: LibraryItem) = i.meta?.imdbRating?.toDoubleOrNull() ?: 0.0

/** Filas de carátulas de Inicio, en orden de aparición (igual que en iOS). */
fun homeCollections(): List<ItemCollection> {
    val items = Library.items
    val rows = ArrayList<ItemCollection>()
    fun add(title: String, list: List<LibraryItem>) { if (list.isNotEmpty()) rows += ItemCollection(title, list) }
    add("Disponible sin conexión", items.filter { Downloads.badge(it) != null })
    add("Películas recientes", Library.movies)
    add("Series recientes", Library.series)
    add("Sin ver", items.filter { item -> item.files.all { Library.progress[it.id] == null } })
    add("Mejor valoradas", items.filter { rating(it) >= 7 }.sortedByDescending(::rating))
    // Géneros con al menos 3 títulos, los más numerosos primero.
    val byGenre = LinkedHashMap<String, MutableList<LibraryItem>>()
    for (item in items) for (g in item.meta?.genres.orEmpty()) byGenre.getOrPut(Genres.displayName(g)) { mutableListOf() } += item
    byGenre.filter { it.value.size >= 3 }
        .entries.sortedWith(compareByDescending<Map.Entry<String, MutableList<LibraryItem>>> { it.value.size }.thenBy { it.key })
        .take(10)
        .forEach { add(it.key, it.value.sortedByDescending(::rating)) }
    return rows
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun HomeScreen(nav: NavController) {
    val isTv = LocalIsTv.current
    val scope = rememberCoroutineScope()
    val collections = homeCollections()
    val cont = Library.continueWatching
    Column(Modifier.fillMaxSize()) {
        ScreenHeader("Inicio") {
            // El propio botón gira mientras se escanea (como en la web)
            val spin = rememberInfiniteTransition(label = "scan")
            val angle by spin.animateFloat(0f, 360f, infiniteRepeatable(tween(1000, easing = LinearEasing)), label = "angle")
            // Sin desactivarlo al escanear: en la tele un botón desactivado pierde la selección
            // (scan() ya ignora la pulsación si hay un escaneo en marcha)
            IconButton(onClick = { scope.launch { Library.scan() } }) {
                Icon(Icons.Rounded.Refresh, "Escanear", Modifier.graphicsLayer { rotationZ = if (Library.isScanning) angle else 0f })
            }
        }
        // Deslizar hacia abajo para escanear solo en el móvil (en la tele su indicador se quedaba flotando
        // al moverse con el mando); el giro se ve en el botón, así que el indicador no se queda fijo
        val list = @Composable {
            LazyColumn(contentPadding = PaddingValues(bottom = 24.dp), verticalArrangement = Arrangement.spacedBy(20.dp)) {
                if (Library.servers.isEmpty()) item {
                    EmptyState(
                        Icons.Rounded.Dns, "Sin servidores",
                        "Añade tu WebDAV (Real-Debrid, Zurg, rclone, NAS…) en Ajustes para crear el catálogo.",
                        Modifier.padding(top = 80.dp),
                    )
                }
                item { ScanStatus() }
                if (cont.isNotEmpty()) item {
                    RowHeader("Continuar viendo", null, nav)
                    LazyRow(contentPadding = PaddingValues(horizontal = 16.dp, vertical = if (isTv) 8.dp else 0.dp), horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                        items(cont, key = { it.second.id }) { (item, file) -> ContinueCard(item, file, nav) }
                    }
                }
                items(collections, key = { it.title }) { c ->
                    RowHeader(c.title, c, nav)
                    LazyRow(contentPadding = PaddingValues(horizontal = 16.dp, vertical = if (isTv) 8.dp else 0.dp), horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                        items(c.items.take(ROW_LIMIT), key = { it.id }) { item ->
                            PosterCard(item, Modifier.width(if (isTv) 150.dp else 120.dp)) { nav.openItem(item.id) }
                        }
                    }
                }
            }
        }
        if (isTv) list()
        else PullToRefreshBox(isRefreshing = false, onRefresh = { scope.launch { Library.scan() } }) { list() }
    }
}

@Composable
fun ScanStatus() {
    Column(Modifier.padding(horizontal = 16.dp)) {
        if (Library.isScanning) Row(verticalAlignment = Alignment.CenterVertically) {
            CircularProgressIndicator(Modifier.size(16.dp), strokeWidth = 2.dp)
            Spacer(Modifier.width(8.dp))
            Text(Library.scanStatus, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
        Library.lastError?.let {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Icon(Icons.Rounded.Warning, null, tint = Partial, modifier = Modifier.size(16.dp))
                Spacer(Modifier.width(6.dp))
                Text(it, style = MaterialTheme.typography.bodySmall, color = Partial)
            }
        }
    }
}

@Composable
private fun RowHeader(title: String, collection: ItemCollection?, nav: NavController) {
    Row(Modifier.fillMaxWidth().padding(start = 16.dp, end = 8.dp, bottom = 8.dp), verticalAlignment = Alignment.CenterVertically) {
        Text(title, style = MaterialTheme.typography.titleLarge, fontWeight = FontWeight.Bold, modifier = Modifier.weight(1f))
        if (collection != null && collection.items.size > ROW_LIMIT / 2) {
            TextButton(onClick = { nav.navigate("collection/${Uri.encode(collection.title)}") }) { Text("Ver todo") }
        }
    }
}

/** Tarjeta horizontal de "Continuar viendo". */
@Composable
private fun ContinueCard(item: LibraryItem, file: LibraryFile, nav: NavController) {
    val context = androidx.compose.ui.platform.LocalContext.current
    val p = Library.progress[file.id]
    val episode = item.meta?.episodes?.firstOrNull { it.season == file.season && it.episode == file.episode }
    Column(Modifier.width(if (LocalIsTv.current) 280.dp else 220.dp)) {
        Card(
            onClick = { context.play(item.id, file.id) },
            shape = RoundedCornerShape(10.dp),
            modifier = Modifier.fillMaxWidth().aspectRatio(16f / 9f).focusHighlight(RoundedCornerShape(10.dp)),
        ) {
            Box(Modifier.fillMaxSize()) {
                RemoteImage(episode?.thumbnail ?: item.meta?.background ?: item.meta?.poster, Modifier.fillMaxSize()) {
                    PosterPlaceholder(item.displayName)
                }
                Icon(
                    Icons.Rounded.PlayCircle, "Continuar", tint = Color.White,
                    modifier = Modifier.align(Alignment.Center).size(44.dp),
                )
                if (p != null) LinearProgressIndicator(
                    progress = { p.fraction.toFloat() },
                    modifier = Modifier.align(Alignment.BottomCenter).fillMaxWidth().padding(8.dp).height(4.dp),
                    trackColor = Color.Black.copy(alpha = 0.5f),
                )
                // Quitar de la fila: se borra el punto guardado (queda como sin ver)
                Box(
                    Modifier.align(Alignment.TopEnd).padding(4.dp).size(28.dp).clip(CircleShape)
                        .background(Color.Black.copy(alpha = 0.6f))
                        .clickable { Library.markWatched(file.id, false) },
                    contentAlignment = Alignment.Center,
                ) {
                    Icon(Icons.Rounded.Close, "Quitar de Continuar viendo", tint = Color.White, modifier = Modifier.size(16.dp))
                }
            }
        }
        Spacer(Modifier.height(6.dp))
        Text(item.displayName, style = MaterialTheme.typography.labelLarge, maxLines = 1, overflow = TextOverflow.Ellipsis,
            modifier = Modifier.clickable { nav.openItem(item.id, file.id) })
        val sub = if (file.episode != null) "T${file.season ?: 1} · E${file.episode}" + (episode?.name?.let { " · $it" } ?: "")
        else p?.let { "Quedan ${((it.duration - it.position) / 60).toInt()} min" }
        sub?.let { Text(it, style = MaterialTheme.typography.labelSmall, color = MaterialTheme.colorScheme.onSurfaceVariant, maxLines = 1, overflow = TextOverflow.Ellipsis) }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun CollectionScreen(nav: NavController, title: String) {
    val items = homeCollections().firstOrNull { it.title == title }?.items.orEmpty()
    Column(Modifier.fillMaxSize()) {
        TopAppBar(
            title = { Text(title) },
            navigationIcon = { IconButton(onClick = { nav.popBackStack() }) { Icon(Icons.AutoMirrored.Rounded.ArrowBack, "Atrás") } },
        )
        PosterGrid(items, nav)
    }
}

@Composable
fun PosterGrid(items: List<LibraryItem>, nav: NavController, modifier: Modifier = Modifier) {
    LazyVerticalGrid(
        columns = GridCells.Adaptive(if (LocalIsTv.current) 150.dp else 110.dp),
        contentPadding = PaddingValues(16.dp),
        horizontalArrangement = Arrangement.spacedBy(12.dp),
        verticalArrangement = Arrangement.spacedBy(16.dp),
        modifier = modifier.fillMaxSize(),
    ) {
        items(items, key = { it.id }) { item -> PosterCard(item) { nav.openItem(item.id) } }
    }
}

private enum class SortOrder(val label: String) { RECENT("Añadidas recientemente"), TITLE("Título"), YEAR("Año"), RATING("Valoración") }

/** Rejilla de películas o series con búsqueda, orden y filtros. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun LibraryScreen(nav: NavController, kind: MediaKind) {
    var query by rememberSaveable(kind) { mutableStateOf("") }
    var sort by rememberSaveable(kind) { mutableStateOf(SortOrder.RECENT) }
    var onlyDownloaded by rememberSaveable(kind) { mutableStateOf(false) }
    var genre by rememberSaveable(kind) { mutableStateOf<String?>(null) }
    var menu by remember { mutableStateOf(false) }

    val all = if (kind == MediaKind.MOVIE) Library.movies else Library.series
    val genres = all.flatMap { it.meta?.genres.orEmpty() }.map(Genres::displayName).distinct().sorted()
    val key = FilenameParser.normalizedKey(query)
    val shown = all
        .filter { key.isEmpty() || FilenameParser.normalizedKey(it.displayName).contains(key) }
        .filter { !onlyDownloaded || Downloads.badge(it) != null }
        .filter { g -> genre == null || g.meta?.genres.orEmpty().any { Genres.displayName(it) == genre } }
        .let { list ->
            when (sort) {
                SortOrder.RECENT -> list
                SortOrder.TITLE -> list.sortedBy { it.displayName.lowercase() }
                SortOrder.YEAR -> list.sortedByDescending { it.displayYear?.take(4) ?: "" }
                SortOrder.RATING -> list.sortedByDescending(::rating)
            }
        }

    Column(Modifier.fillMaxSize()) {
        ScreenHeader(if (kind == MediaKind.MOVIE) "Películas" else "Series") {
            if (!LocalIsTv.current) IconButton(onClick = { onlyDownloaded = !onlyDownloaded }) {
                Icon(
                    if (onlyDownloaded) Icons.Rounded.DownloadDone else Icons.Rounded.Download,
                    "Solo descargadas", tint = if (onlyDownloaded) Downloaded else LocalContentColor.current,
                )
            }
            Box {
                IconButton(onClick = { menu = true }) {
                    Icon(Icons.Rounded.FilterList, "Ordenar y filtrar", tint = if (genre != null) Accent else LocalContentColor.current)
                }
                DropdownMenu(menu, onDismissRequest = { menu = false }) {
                    Text("Ordenar por", style = MaterialTheme.typography.labelMedium, modifier = Modifier.padding(horizontal = 16.dp, vertical = 6.dp))
                    SortOrder.entries.forEach { s ->
                        DropdownMenuItem(
                            text = { Text(s.label) },
                            onClick = { sort = s; menu = false },
                            trailingIcon = { if (s == sort) Icon(Icons.Rounded.Check, null) },
                        )
                    }
                    HorizontalDivider()
                    Text("Género", style = MaterialTheme.typography.labelMedium, modifier = Modifier.padding(horizontal = 16.dp, vertical = 6.dp))
                    DropdownMenuItem(text = { Text("Todos") }, onClick = { genre = null; menu = false },
                        trailingIcon = { if (genre == null) Icon(Icons.Rounded.Check, null) })
                    genres.forEach { g ->
                        DropdownMenuItem(text = { Text(g) }, onClick = { genre = g; menu = false },
                            trailingIcon = { if (g == genre) Icon(Icons.Rounded.Check, null) })
                    }
                }
            }
        }
        SearchField(query) { query = it }
        if (genre != null) {
            AssistChip(
                onClick = { genre = null }, label = { Text(genre!!) },
                trailingIcon = { Icon(Icons.Rounded.Close, "Quitar filtro", Modifier.size(16.dp)) },
                modifier = Modifier.padding(start = 16.dp, top = 8.dp),
            )
        }
        ScanStatus()
        if (shown.isEmpty()) {
            EmptyState(
                if (kind == MediaKind.MOVIE) Icons.Rounded.Movie else Icons.Rounded.Tv,
                if (all.isEmpty()) "Nada todavía" else "Sin resultados",
                if (all.isEmpty()) "Añade un servidor en Ajustes y escanea para ver aquí tu catálogo." else "Prueba con otra búsqueda o quita los filtros.",
                Modifier.padding(top = 48.dp),
            )
        } else {
            PosterGrid(shown, nav)
        }
    }
}

/**
 * Buscador. En la tele es un botón: con el mando, pasar por un campo de texto abriría el teclado
 * y se quedaría con las flechas. Al pulsarlo se convierte en el campo (con el teclado) y, al salir
 * de él, vuelve a ser un botón.
 */
@Composable
private fun SearchField(query: String, onChange: (String) -> Unit) {
    val isTv = LocalIsTv.current
    var editing by remember { mutableStateOf(false) }
    val field = remember { androidx.compose.ui.focus.FocusRequester() }
    if (isTv && !editing) {
        OutlinedButton(
            onClick = { editing = true },
            shape = RoundedCornerShape(12.dp),
            contentPadding = PaddingValues(horizontal = 16.dp, vertical = 14.dp),
            modifier = Modifier.fillMaxWidth().padding(horizontal = 16.dp),
        ) {
            Icon(Icons.Rounded.Search, null)
            Spacer(Modifier.width(12.dp))
            Text(query.ifEmpty { "Buscar" }, color = if (query.isEmpty()) MaterialTheme.colorScheme.onSurfaceVariant else LocalContentColor.current,
                modifier = Modifier.weight(1f))
        }
        return
    }
    // Solo vuelve a ser botón al salir del campo después de haber entrado (al aparecer aún no tiene la selección)
    var hadFocus by remember { mutableStateOf(false) }
    LaunchedEffect(editing) { if (editing) { hadFocus = false; runCatching { field.requestFocus() } } }
    val focusManager = androidx.compose.ui.platform.LocalFocusManager.current
    OutlinedTextField(
        value = query, onValueChange = onChange,
        // En la tele, «Buscar» en el teclado y las flechas arriba/abajo salen del campo (si no, se queda atrapado)
        keyboardOptions = androidx.compose.foundation.text.KeyboardOptions(imeAction = androidx.compose.ui.text.input.ImeAction.Search),
        keyboardActions = androidx.compose.foundation.text.KeyboardActions(onSearch = {
            if (isTv) focusManager.moveFocus(androidx.compose.ui.focus.FocusDirection.Down)
        }),
        placeholder = { Text("Buscar") },
        leadingIcon = { Icon(Icons.Rounded.Search, null) },
        trailingIcon = { if (query.isNotEmpty()) IconButton(onClick = { onChange("") }) { Icon(Icons.Rounded.Close, "Borrar") } },
        singleLine = true,
        shape = RoundedCornerShape(12.dp),
        modifier = Modifier.fillMaxWidth().padding(horizontal = 16.dp)
            .focusRequester(field)
            .tvTextFieldNavigation()
            .onFocusChanged {
                if (it.hasFocus) hadFocus = true
                else if (editing && hadFocus) editing = false
            },
    )
}

/** Lista de descargas con espacio usado y libre. */
@Composable
fun DownloadsScreen(nav: NavController) {
    val records = Downloads.sortedRecords
    var confirm by remember { mutableStateOf<Downloads.Record?>(null) }
    Column(Modifier.fillMaxSize()) {
        ScreenHeader("Descargas")
        StorageMeter(Downloads.usedBytes, Downloads.freeBytes)
        if (records.isEmpty()) {
            EmptyState(Icons.Rounded.Download, "Sin descargas", "Descarga películas o episodios desde su ficha para verlos sin conexión.", Modifier.padding(top = 64.dp))
        }
        LazyColumn(contentPadding = PaddingValues(vertical = 8.dp)) {
            items(records, key = { it.id }) { r -> DownloadRow(r, nav) { confirm = r } }
        }
    }
    confirm?.let { r ->
        AlertDialog(
            onDismissRequest = { confirm = null },
            title = { Text(if (r.state == Downloads.State.COMPLETED) "¿Borrar descarga?" else "¿Cancelar descarga?") },
            text = { Text(r.title + (r.subtitle?.let { " · $it" } ?: "")) },
            confirmButton = { TextButton(onClick = { Downloads.delete(r); confirm = null }) { Text("Borrar") } },
            dismissButton = { TextButton(onClick = { confirm = null }) { Text("No") } },
        )
    }
}

/** Espacio ocupado por las descargas y disponible en el teléfono, con una barra de proporción. */
@Composable
private fun StorageMeter(used: Long, free: Long) {
    val total = used + free
    val fraction = if (total > 0) (used.toFloat() / total).coerceIn(0f, 1f) else 0f
    val muted = MaterialTheme.colorScheme.onSurfaceVariant
    Column(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 4.dp)) {
        Row(Modifier.fillMaxWidth()) {
            Text(
                buildAnnotatedString {
                    withStyle(SpanStyle(color = muted)) { append("Ocupado ") }
                    withStyle(SpanStyle(fontWeight = FontWeight.Medium)) { append(formatBytes(used)) }
                },
                style = MaterialTheme.typography.bodySmall,
            )
            Spacer(Modifier.weight(1f))
            Text(
                buildAnnotatedString {
                    withStyle(SpanStyle(color = muted)) { append("Disponible ") }
                    withStyle(SpanStyle(fontWeight = FontWeight.Medium)) { append(formatBytes(free)) }
                },
                style = MaterialTheme.typography.bodySmall,
            )
        }
        Spacer(Modifier.height(6.dp))
        Box(
            Modifier.fillMaxWidth().height(6.dp).clip(RoundedCornerShape(3.dp))
                .background(MaterialTheme.colorScheme.surfaceVariant)
        ) {
            // Mínimo visible si hay algo descargado
            if (used > 0) Box(
                Modifier.fillMaxHeight().fillMaxWidth(fraction).widthIn(min = 4.dp)
                    .clip(RoundedCornerShape(3.dp)).background(MaterialTheme.colorScheme.primary)
            )
        }
    }
}

@Composable
private fun DownloadRow(r: Downloads.Record, nav: NavController, onDelete: () -> Unit) {
    val context = androidx.compose.ui.platform.LocalContext.current
    ListItem(
        modifier = Modifier.clickable {
            if (r.state == Downloads.State.COMPLETED) context.play(r.itemID, r.id) else nav.openItem(r.itemID, r.id)
        },
        leadingContent = {
            RemoteImage(r.posterURL, Modifier.width(48.dp).aspectRatio(2f / 3f).clip(RoundedCornerShape(6.dp))) {
                PosterPlaceholder("")
            }
        },
        headlineContent = { Text(r.title, maxLines = 1, overflow = TextOverflow.Ellipsis) },
        supportingContent = {
            Column {
                r.subtitle?.let { Text(it) }
                when (r.state) {
                    Downloads.State.COMPLETED -> Text("Descargada · ${formatBytes(r.totalBytes)}", color = Downloaded)
                    Downloads.State.FAILED -> Text(r.errorMessage ?: "Error", color = MaterialTheme.colorScheme.error)
                    Downloads.State.PAUSED -> {
                        LinearProgressIndicator(progress = { r.fraction.toFloat() }, color = Partial,
                            modifier = Modifier.fillMaxWidth().padding(vertical = 4.dp))
                        Text(r.errorMessage ?: "En pausa · ${formatBytes(r.bytesWritten)} de ${formatBytes(r.totalBytes)}", color = Partial)
                    }
                    else -> {
                        LinearProgressIndicator(progress = { r.fraction.toFloat() }, modifier = Modifier.fillMaxWidth().padding(vertical = 4.dp))
                        Text(r.errorMessage ?: "${formatBytes(r.bytesWritten)} de ${formatBytes(r.totalBytes)}")
                    }
                }
            }
        },
        trailingContent = {
            Row {
                when (r.state) {
                    Downloads.State.FAILED -> IconButton(onClick = { Downloads.retry(r) }) { Icon(Icons.Rounded.Refresh, "Reintentar") }
                    Downloads.State.PAUSED -> IconButton(onClick = { Downloads.resume(r) }) { Icon(Icons.Rounded.PlayArrow, "Reanudar", tint = Partial) }
                    Downloads.State.DOWNLOADING, Downloads.State.QUEUED ->
                        IconButton(onClick = { Downloads.pause(r) }) { Icon(Icons.Rounded.Pause, "Pausar") }
                    Downloads.State.COMPLETED -> {}
                }
                IconButton(onClick = onDelete) {
                    Icon(if (r.state == Downloads.State.COMPLETED) Icons.Rounded.Delete else Icons.Rounded.Close, "Borrar")
                }
            }
        },
    )
}
