package com.davplayer.app.ui

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.*
import androidx.compose.material.icons.automirrored.rounded.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.unit.dp
import androidx.navigation.NavController
import com.davplayer.app.data.Library
import com.davplayer.core.CinemetaClient
import com.davplayer.core.FilenameParser
import com.davplayer.core.MediaKind
import kotlinx.coroutines.launch

/**
 * Editar con qué nombre/año/tipo se buscan los metadatos y, opcionalmente, fijar un resultado
 * concreto. El mapeo se guarda y se respeta en cada escaneo.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun MatchEditorScreen(nav: NavController, itemID: String, initialFileIDs: List<String>?) {
    val item = remember { Library.item(itemID) }
    if (item == null) {
        LaunchedEffect(Unit) { nav.popBackStack() }
        return
    }
    val scope = rememberCoroutineScope()
    val initial = remember { item.files.filter { initialFileIDs == null || it.id in initialFileIDs } }
    var selectedFiles by remember { mutableStateOf(initial.map { it.id }.toSet()) }
    var title by remember { mutableStateOf("") }
    var yearText by remember { mutableStateOf("") }
    var kind by remember { mutableStateOf(item.kind) }
    var results by remember { mutableStateOf<List<CinemetaClient.SearchResult>>(emptyList()) }
    /** null = mejor coincidencia automática. */
    var selectedID by remember { mutableStateOf<String?>(null) }
    var searching by remember { mutableStateOf(false) }
    var saving by remember { mutableStateOf(false) }

    val year = yearText.trim().toIntOrNull()
    val filesScope = item.files.filter { it.id in selectedFiles }
    val scopeHasOverride = filesScope.any { Library.override(it, item) != null }

    suspend fun search() {
        val t = title.trim()
        if (t.isEmpty()) return
        searching = true
        var found = Library.search(t, kind)
        if (found.isEmpty() && year != null) found = Library.search("$t $year", kind)
        val meta = item.meta
        val id = selectedID
        if (id != null && found.none { it.id == id } && meta != null && meta.imdbID == id) {
            found = listOf(CinemetaClient.SearchResult(id, meta.name, meta.year, meta.poster)) + found
        }
        results = found
        searching = false
    }

    fun finish(newID: String?) {
        nav.previousBackStackEntry?.savedStateHandle?.set("itemID", newID)
        nav.popBackStack()
    }

    LaunchedEffect(Unit) {
        val first = initial.firstOrNull()
        val o = first?.let { Library.override(it, item) }
        when {
            o != null -> { title = o.title; yearText = o.year?.toString() ?: ""; kind = o.kind; selectedID = o.imdbID }
            initial.size == 1 && initial.size < item.files.size && first != null -> {
                // Un fichero suelto de una ficha con varios: partir de su propio nombre.
                val p = FilenameParser.parse(first.file)
                title = p.title; yearText = p.year?.toString() ?: ""
                kind = if (p.isEpisode) MediaKind.SERIES else MediaKind.MOVIE
            }
            else -> { title = item.parsedTitle; yearText = item.parsedYear?.toString() ?: "" }
        }
        search()
    }

    Scaffold(
        topBar = {
            TopAppBar(
                title = { Text("Identificar") },
                navigationIcon = { IconButton(onClick = { nav.popBackStack() }) { Icon(Icons.Rounded.Close, "Cancelar") } },
                actions = {
                    if (saving) CircularProgressIndicator(Modifier.padding(12.dp).size(24.dp), strokeWidth = 2.dp)
                    else TextButton(
                        enabled = title.isNotBlank() && filesScope.isNotEmpty(),
                        onClick = {
                            saving = true
                            scope.launch { finish(Library.setOverride(item, filesScope, title.trim(), year, kind, selectedID)) }
                        },
                    ) { Text("Guardar") }
                },
            )
        },
    ) { padding ->
        LazyColumn(Modifier.padding(padding), contentPadding = PaddingValues(bottom = 32.dp)) {
            item { SectionTitle("Identificado como") }
            item {
                val meta = item.meta
                if (meta != null) ResultRow(meta.name, meta.year, meta.poster, meta.imdbID, selected = false) {}
                else ListItem(headlineContent = { Text("Sin identificar", color = Partial) }, leadingContent = { Icon(Icons.AutoMirrored.Rounded.HelpOutline, null, tint = Partial) })
                if (scopeHasOverride) Text("Mapeo manual activo", color = Partial, style = MaterialTheme.typography.labelMedium, modifier = Modifier.padding(horizontal = 16.dp))
            }

            item { SectionTitle("Buscar metadatos como") }
            item {
                Column(Modifier.padding(horizontal = 16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    OutlinedTextField(
                        title, { title = it }, label = { Text("Título") }, singleLine = true, modifier = Modifier.fillMaxWidth().tvTextFieldNavigation(),
                        keyboardOptions = KeyboardOptions(imeAction = ImeAction.Search),
                        keyboardActions = KeyboardActions(onSearch = { scope.launch { search() } }),
                    )
                    OutlinedTextField(
                        yearText, { yearText = it.filter(Char::isDigit).take(4) }, label = { Text("Año (opcional)") }, singleLine = true,
                        modifier = Modifier.fillMaxWidth().tvTextFieldNavigation(), keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Number),
                    )
                    SingleChoiceSegmentedButtonRow(Modifier.fillMaxWidth()) {
                        listOf(MediaKind.MOVIE to "Película", MediaKind.SERIES to "Serie").forEachIndexed { i, (k, label) ->
                            SegmentedButton(selected = kind == k, onClick = { kind = k }, shape = SegmentedButtonDefaults.itemShape(i, 2)) { Text(label) }
                        }
                    }
                    Button(onClick = { scope.launch { search() } }, enabled = title.isNotBlank() && !searching, modifier = Modifier.fillMaxWidth()) {
                        if (searching) CircularProgressIndicator(Modifier.size(18.dp), strokeWidth = 2.dp) else Icon(Icons.Rounded.Search, null)
                        Spacer(Modifier.width(6.dp)); Text("Buscar")
                    }
                    Text("Cinemeta usa títulos en inglés: si no aparece, prueba con el título original o en inglés.",
                        style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                }
            }

            item { SectionTitle("Resultado") }
            item {
                ListItem(
                    modifier = Modifier.clickable { selectedID = null },
                    leadingContent = { Icon(Icons.Rounded.AutoAwesome, null, tint = Accent) },
                    headlineContent = { Text("Mejor coincidencia automática") },
                    trailingContent = { if (selectedID == null) Icon(Icons.Rounded.Check, null, tint = Accent) },
                )
            }
            items(results, key = { it.id }) { r ->
                ResultRow(r.name, r.releaseInfo, r.poster, r.id, selected = selectedID == r.id) { selectedID = r.id }
            }

            item {
                Row(Modifier.padding(start = 16.dp, end = 8.dp, top = 20.dp), verticalAlignment = Alignment.CenterVertically) {
                    Text("Aplicar a ${filesScope.size} de ${item.files.size} ficheros", style = MaterialTheme.typography.titleSmall,
                        color = Accent, modifier = Modifier.weight(1f))
                    if (item.files.size > 1) TextButton(onClick = {
                        selectedFiles = if (filesScope.size == item.files.size) emptySet() else item.files.map { it.id }.toSet()
                    }) { Text(if (filesScope.size == item.files.size) "Ninguno" else "Todos") }
                }
            }
            items(item.files, key = { "f" + it.id }) { f ->
                val checked = f.id in selectedFiles
                ListItem(
                    modifier = Modifier.clickable { selectedFiles = if (checked) selectedFiles - f.id else selectedFiles + f.id },
                    leadingContent = { Checkbox(checked, onCheckedChange = null) },
                    headlineContent = { Text(f.file.fileName, style = MaterialTheme.typography.bodySmall, maxLines = 2) },
                    supportingContent = Library.override(f, item)?.let { o -> { Text("Buscado como «${o.title}»", color = Partial) } },
                )
            }
            if (item.files.size > 1) item {
                Text("Si un torrent contiene varias películas, selecciona solo los ficheros de una de ellas: el resto conserva su identificación.",
                    style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.padding(horizontal = 16.dp))
            }
            if (scopeHasOverride) item {
                TextButton(
                    onClick = { saving = true; scope.launch { finish(Library.clearOverride(item, filesScope)) } },
                    colors = ButtonDefaults.textButtonColors(contentColor = MaterialTheme.colorScheme.error),
                    modifier = Modifier.padding(horizontal = 8.dp, vertical = 16.dp),
                ) { Text("Restablecer identificación automática") }
            }
        }
    }
}

@Composable
fun SectionTitle(text: String) {
    Text(text, style = MaterialTheme.typography.titleSmall, color = Accent, modifier = Modifier.padding(start = 16.dp, end = 16.dp, top = 20.dp, bottom = 6.dp))
}

@Composable
private fun ResultRow(name: String, year: String?, poster: String?, subtitle: String?, selected: Boolean, onClick: () -> Unit) {
    ListItem(
        modifier = Modifier.clickable(onClick = onClick),
        leadingContent = {
            RemoteImage(poster, Modifier.width(40.dp).height(60.dp).clip(RoundedCornerShape(4.dp))) { PosterPlaceholder("") }
        },
        headlineContent = { Text(name) },
        supportingContent = { Text(listOfNotNull(year, subtitle).joinToString(" · ")) },
        trailingContent = { if (selected) Icon(Icons.Rounded.Check, null, tint = Accent) },
    )
}
