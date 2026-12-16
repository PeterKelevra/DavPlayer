package com.davplayer.app.player

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.*
import androidx.compose.material.icons.automirrored.rounded.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import com.davplayer.app.data.Subtitles
import com.davplayer.app.ui.Accent
import com.davplayer.core.SubtitleLanguage
import com.davplayer.core.SubtitleResult
import kotlinx.coroutines.launch

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun PlayerSheetContent(model: PlayerModel, sheet: PlayerSheet, onDismiss: () -> Unit) {
    val state = rememberModalBottomSheetState(skipPartiallyExpanded = true)
    ModalBottomSheet(onDismissRequest = onDismiss, sheetState = state) {
        Box(Modifier.fillMaxWidth().heightIn(max = 600.dp).navigationBarsPadding()) {
            when (sheet) {
                PlayerSheet.AUDIO -> TrackList("Audio", model.audioTracks, model.currentAudio, "Sin pistas de audio") { model.setAudio(it) }
                PlayerSheet.SUBTITLES -> SubtitlesPanel(model)
                PlayerSheet.OPTIONS -> OptionsPanel(model)
            }
        }
    }
}

@Composable
private fun TrackList(title: String, tracks: List<TrackOption>, current: Int, empty: String, onSelect: (Int) -> Unit) {
    LazyColumn(contentPadding = PaddingValues(bottom = 16.dp)) {
        item { Text(title, style = MaterialTheme.typography.titleLarge, fontWeight = FontWeight.Bold, modifier = Modifier.padding(16.dp)) }
        if (tracks.isEmpty()) item { Text(empty, Modifier.padding(16.dp), color = MaterialTheme.colorScheme.onSurfaceVariant) }
        items(tracks, key = { it.id }) { t -> TrackRow(t.name, t.id == current) { onSelect(t.id) } }
    }
}

@Composable
private fun TrackRow(name: String, selected: Boolean, onClick: () -> Unit) {
    ListItem(
        modifier = Modifier.clickable(onClick = onClick),
        headlineContent = { Text(name, fontWeight = if (selected) FontWeight.SemiBold else FontWeight.Normal) },
        trailingContent = { if (selected) Icon(Icons.Rounded.Check, null, tint = Accent) },
        colors = ListItemDefaults.colors(containerColor = androidx.compose.ui.graphics.Color.Transparent),
    )
}

@Composable
private fun SubtitlesPanel(model: PlayerModel) {
    var searching by remember { mutableStateOf(false) }
    if (searching) {
        SubtitleSearch(model) { searching = false }
        return
    }
    LazyColumn(contentPadding = PaddingValues(bottom = 16.dp)) {
        item { Text("Subtítulos", style = MaterialTheme.typography.titleLarge, fontWeight = FontWeight.Bold, modifier = Modifier.padding(16.dp)) }
        item {
            FilledTonalButton(
                onClick = { searching = true }, enabled = model.item.meta != null,
                modifier = Modifier.fillMaxWidth().padding(horizontal = 16.dp).height(52.dp),
            ) {
                Icon(Icons.Rounded.Search, null); Spacer(Modifier.width(8.dp)); Text("Buscar subtítulos en español / inglés")
            }
            if (model.item.meta == null) Text("Identifica el título para poder buscar subtítulos.", style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.padding(horizontal = 16.dp, vertical = 4.dp))
        }
        item { DelaySection(model) }
        item { Text("Pistas", style = MaterialTheme.typography.titleSmall, color = Accent, modifier = Modifier.padding(start = 16.dp, top = 16.dp)) }
        if (model.subtitleTracks.isEmpty()) item {
            TrackRow("Desactivados", true) {}
        }
        items(model.subtitleTracks, key = { it.id }) { t -> TrackRow(t.name, t.id == model.currentSubtitle) { model.setSubtitle(t.id) } }
    }
}

/** Adelantar o retrasar los subtítulos en pasos de 0,1 s y 1 s. */
@Composable
private fun DelaySection(model: PlayerModel) {
    val d = model.subtitleDelay
    val text = when {
        d == 0.0 -> "Sincronizados"
        d > 0 -> "Retrasados ${"%.1f".format(d).replace('.', ',')} s"
        else -> "Adelantados ${"%.1f".format(-d).replace('.', ',')} s"
    }
    Column(Modifier.padding(horizontal = 16.dp, vertical = 12.dp)) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Text("Sincronización", style = MaterialTheme.typography.titleSmall, color = Accent, modifier = Modifier.weight(1f))
            Text(text, style = MaterialTheme.typography.bodyMedium, fontWeight = FontWeight.SemiBold)
        }
        Spacer(Modifier.height(8.dp))
        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            listOf(-1.0 to "−1 s", -0.1 to "−0,1 s", 0.1 to "+0,1 s", 1.0 to "+1 s").forEach { (v, label) ->
                OutlinedButton(onClick = { model.adjustSubtitleDelay(v) }, modifier = Modifier.weight(1f), contentPadding = PaddingValues(0.dp)) {
                    Text(label, textAlign = TextAlign.Center)
                }
            }
        }
        if (d != 0.0) TextButton(onClick = { model.changeSubtitleDelay(0.0) }) { Text("Volver a 0") }
        Text("Retrasa si los subtítulos aparecen antes que la voz; adelanta si aparecen después.",
            style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
    }
}

/** Subtítulos guardados para este vídeo y resultados de OpenSubtitles agrupados por idioma. */
@Composable
private fun SubtitleSearch(model: PlayerModel, onBack: () -> Unit) {
    val scope = rememberCoroutineScope()
    var results by remember { mutableStateOf<List<SubtitleResult>?>(null) }
    var error by remember { mutableStateOf<String?>(null) }
    var downloading by remember { mutableStateOf<String?>(null) }
    val saved = Subtitles.savedFor(model.file.id)

    LaunchedEffect(Unit) {
        runCatching { Subtitles.search(model.item, model.file) }
            .onSuccess { results = it }
            .onFailure { error = it.message ?: "Error al buscar"; results = emptyList() }
    }

    fun use(r: SubtitleResult) {
        downloading = r.id
        scope.launch {
            runCatching { Subtitles.download(r, model.file.id) }
                .onSuccess { model.addSubtitle(Subtitles.localFile(it)); onBack() }
                .onFailure { error = "No se pudo descargar: ${it.message}" }
            downloading = null
        }
    }

    LazyColumn(contentPadding = PaddingValues(bottom = 16.dp)) {
        item {
            Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.padding(8.dp)) {
                IconButton(onClick = onBack) { Icon(Icons.AutoMirrored.Rounded.ArrowBack, "Atrás") }
                Text("Buscar subtítulos", style = MaterialTheme.typography.titleLarge, fontWeight = FontWeight.Bold)
            }
        }
        if (saved.isNotEmpty()) {
            item { Text("Descargados", style = MaterialTheme.typography.titleSmall, color = Accent, modifier = Modifier.padding(start = 16.dp, top = 8.dp)) }
            items(saved, key = { "s" + it.id }) { s ->
                ListItem(
                    modifier = Modifier.clickable {
                        Subtitles.select(s.id, model.file.id)
                        model.addSubtitle(Subtitles.localFile(s)); onBack()
                    },
                    headlineContent = { Text(s.name, maxLines = 2, overflow = TextOverflow.Ellipsis) },
                    supportingContent = { Text(s.language?.displayName ?: s.lang) },
                    trailingContent = {
                        IconButton(onClick = { Subtitles.delete(s, model.file.id) }) { Icon(Icons.Rounded.Delete, "Borrar") }
                    },
                    colors = ListItemDefaults.colors(containerColor = androidx.compose.ui.graphics.Color.Transparent),
                )
            }
        }
        error?.let { item { Text(it, color = MaterialTheme.colorScheme.error, modifier = Modifier.padding(16.dp)) } }
        val list = results
        if (list == null) {
            item { Box(Modifier.fillMaxWidth().padding(32.dp), contentAlignment = Alignment.Center) { CircularProgressIndicator() } }
        } else if (list.isEmpty() && error == null) {
            item { Text("No hay subtítulos en español ni en inglés para este título.", Modifier.padding(16.dp), color = MaterialTheme.colorScheme.onSurfaceVariant) }
        } else {
            SubtitleLanguage.entries.forEach { lang ->
                val group = list.filter { it.language == lang }
                if (group.isNotEmpty()) {
                    item { Text("${lang.displayName} (${group.size})", style = MaterialTheme.typography.titleSmall, color = Accent, modifier = Modifier.padding(start = 16.dp, top = 12.dp)) }
                    items(group, key = { "r" + it.id }) { r ->
                        ListItem(
                            modifier = Modifier.clickable(enabled = downloading == null) { use(r) },
                            headlineContent = { Text(r.displayName, maxLines = 2, overflow = TextOverflow.Ellipsis, style = MaterialTheme.typography.bodyMedium) },
                            trailingContent = {
                                if (downloading == r.id) CircularProgressIndicator(Modifier.size(20.dp), strokeWidth = 2.dp)
                                else Icon(Icons.Rounded.Download, "Usar")
                            },
                            colors = ListItemDefaults.colors(containerColor = androidx.compose.ui.graphics.Color.Transparent),
                        )
                    }
                }
            }
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun OptionsPanel(model: PlayerModel) {
    Column(Modifier.padding(16.dp).padding(bottom = 16.dp)) {
        Text("Opciones", style = MaterialTheme.typography.titleLarge, fontWeight = FontWeight.Bold)
        Spacer(Modifier.height(16.dp))
        Text("Velocidad", style = MaterialTheme.typography.titleSmall, color = Accent)
        Spacer(Modifier.height(8.dp))
        val rates = listOf(0.5f, 0.75f, 1f, 1.25f, 1.5f, 2f)
        SingleChoiceSegmentedButtonRow(Modifier.fillMaxWidth()) {
            rates.forEachIndexed { i, r ->
                SegmentedButton(selected = model.rate == r, onClick = { model.updateRate(r) }, shape = SegmentedButtonDefaults.itemShape(i, rates.size)) {
                    Text(("${r}x").replace(".0x", "x").replace('.', ','))
                }
            }
        }
        Spacer(Modifier.height(16.dp))
        Row(verticalAlignment = Alignment.CenterVertically) {
            Column(Modifier.weight(1f)) {
                Text("Rellenar pantalla")
                Text("Recorta los bordes para ocupar toda la pantalla", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
            Switch(model.fill, onCheckedChange = { model.toggleFill() })
        }
    }
}
