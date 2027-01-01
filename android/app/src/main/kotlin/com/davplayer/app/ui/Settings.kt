package com.davplayer.app.ui

import android.net.Uri
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.*
import androidx.compose.material.icons.automirrored.rounded.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.text.input.VisualTransformation
import androidx.compose.ui.unit.dp
import androidx.navigation.NavController
import com.davplayer.app.BuildConfig
import com.davplayer.app.data.Credentials
import com.davplayer.app.data.Library
import com.davplayer.core.DavItem
import com.davplayer.core.ServerConfig
import com.davplayer.core.WebDavClient
import kotlinx.coroutines.launch

@Composable
fun SettingsScreen(nav: NavController) {
    val scope = rememberCoroutineScope()
    Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState())) {
        ScreenHeader("Ajustes") {
            IconButton(onClick = { nav.navigate("server") }) { Icon(Icons.Rounded.Add, "Añadir servidor") }
        }
        SectionTitle("Servidores WebDAV")
        if (Library.servers.isEmpty()) {
            ListItem(
                modifier = Modifier.clickable { nav.navigate("server") },
                leadingContent = { Icon(Icons.Rounded.AddCircle, null, tint = Accent) },
                headlineContent = { Text("Añadir servidor") },
                supportingContent = { Text("Real-Debrid: https://dav.real-debrid.com con tu usuario y la contraseña WebDAV de tu cuenta.") },
            )
        }
        Library.servers.forEach { s ->
            val missing = Library.isPasswordMissing(s.id)
            ListItem(
                modifier = Modifier.clickable { nav.navigate("server?id=${Uri.encode(s.id)}") },
                leadingContent = { Icon(Icons.Rounded.Dns, null) },
                headlineContent = { Text(s.name) },
                supportingContent = {
                    Column {
                        Text(s.baseURL + " · " + s.rootPaths.joinToString(", "))
                        if (missing) Text("Falta la contraseña: vuelve a escribirla", color = Partial)
                    }
                },
                trailingContent = { Icon(Icons.Rounded.ChevronRight, null) },
            )
        }

        SectionTitle("Catálogo")
        ListItem(
            headlineContent = { Text("${Library.movies.size} películas · ${Library.series.size} series") },
            supportingContent = {
                Text(Library.lastScan?.let { "Último escaneo: " + android.text.format.DateUtils.getRelativeTimeSpanString(it) } ?: "Sin escanear")
            },
            trailingContent = {
                if (Library.isScanning) CircularProgressIndicator(Modifier.size(24.dp), strokeWidth = 2.dp)
                else TextButton(onClick = { scope.launch { Library.scan() } }, enabled = Library.servers.isNotEmpty()) { Text("Escanear") }
            },
        )
        ScanStatus()

        SectionTitle("Acerca de")
        ListItem(headlineContent = { Text("Versión") }, trailingContent = { Text("${BuildConfig.VERSION_NAME} (${BuildConfig.VERSION_CODE})") })
        Text(
            "Metadatos de Cinemeta (IMDb) y subtítulos de OpenSubtitles. Reproducción con libVLC.",
            style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant,
            modifier = Modifier.padding(16.dp),
        )
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun ServerEditScreen(nav: NavController, serverID: String?) {
    val existing = remember { Library.servers.firstOrNull { it.id == serverID } }
    val scope = rememberCoroutineScope()
    var name by remember { mutableStateOf(existing?.name ?: "Real-Debrid") }
    var url by remember { mutableStateOf(existing?.baseURL ?: "https://dav.real-debrid.com") }
    var user by remember { mutableStateOf(existing?.username ?: "") }
    var password by remember { mutableStateOf(existing?.let { Credentials.get(it.id) } ?: "") }
    var showPassword by remember { mutableStateOf(false) }
    // Real-Debrid: /torrents (la raíz también tiene /links, con copias de lo ya reproducido)
    var folders by remember { mutableStateOf(existing?.rootPaths ?: listOf("/torrents")) }
    var testResult by remember { mutableStateOf<String?>(null) }
    var testing by remember { mutableStateOf(false) }
    var picking by remember { mutableStateOf(false) }
    var confirmDelete by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf<String?>(null) }

    fun config(): ServerConfig? {
        val clean = url.trim().trimEnd('/')
        if (!clean.startsWith("http://") && !clean.startsWith("https://")) return null
        return ServerConfig(
            id = existing?.id ?: java.util.UUID.randomUUID().toString(),
            name = name.trim().ifEmpty { "WebDAV" }, baseURL = clean, username = user.trim(),
            rootPaths = folders.ifEmpty { listOf("/") },
        )
    }

    Scaffold(
        topBar = {
            TopAppBar(
                title = { Text(if (existing == null) "Nuevo servidor" else "Servidor") },
                navigationIcon = { IconButton(onClick = { nav.popBackStack() }) { Icon(Icons.AutoMirrored.Rounded.ArrowBack, "Atrás") } },
                actions = {
                    TextButton(enabled = user.isNotBlank() && url.isNotBlank(), onClick = {
                        val c = config()
                        if (c == null) { error = "La URL debe empezar por https:// o http://"; return@TextButton }
                        if (!Library.saveServer(c, password)) { error = "No se pudo guardar la contraseña"; return@TextButton }
                        scope.launch { Library.scan() }
                        nav.popBackStack()
                    }) { Text("Guardar") }
                },
            )
        },
    ) { padding ->
        Column(
            Modifier.padding(padding).fillMaxSize().verticalScroll(rememberScrollState()).padding(horizontal = 16.dp),
            verticalArrangement = Arrangement.spacedBy(10.dp),
        ) {
            OutlinedTextField(name, { name = it }, label = { Text("Nombre") }, singleLine = true, modifier = Modifier.fillMaxWidth().tvTextFieldNavigation())
            OutlinedTextField(url, { url = it }, label = { Text("URL") }, singleLine = true, modifier = Modifier.fillMaxWidth().tvTextFieldNavigation(),
                keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Uri))
            OutlinedTextField(user, { user = it }, label = { Text("Usuario") }, singleLine = true, modifier = Modifier.fillMaxWidth().tvTextFieldNavigation())
            OutlinedTextField(
                password, { password = it }, label = { Text("Contraseña") }, singleLine = true, modifier = Modifier.fillMaxWidth().tvTextFieldNavigation(),
                visualTransformation = if (showPassword) VisualTransformation.None else PasswordVisualTransformation(),
                keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Password),
                trailingIcon = {
                    IconButton(onClick = { showPassword = !showPassword }) {
                        Icon(if (showPassword) Icons.Rounded.VisibilityOff else Icons.Rounded.Visibility, if (showPassword) "Ocultar contraseña" else "Mostrar contraseña")
                    }
                },
            )
            Text("Carpetas a escanear", style = MaterialTheme.typography.titleSmall, color = Accent, modifier = Modifier.padding(top = 8.dp))
            folders.forEach { f ->
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Icon(Icons.Rounded.Folder, null, tint = MaterialTheme.colorScheme.onSurfaceVariant)
                    Spacer(Modifier.width(8.dp))
                    Text(f, Modifier.weight(1f))
                    if (folders.size > 1) IconButton(onClick = { folders = folders - f }) { Icon(Icons.Rounded.Close, "Quitar") }
                }
            }
            OutlinedButton(onClick = { picking = true }, enabled = user.isNotBlank() && password.isNotEmpty() && config() != null) {
                Icon(Icons.Rounded.FolderOpen, null); Spacer(Modifier.width(6.dp)); Text("Elegir carpetas…")
            }
            Button(
                onClick = {
                    val c = config() ?: run { testResult = "La URL debe empezar por https:// o http://"; return@Button }
                    testing = true; testResult = null
                    scope.launch {
                        testResult = runCatching { Library.testConnection(c, password) }
                            .fold({ "✓ Conexión correcta: $it elementos en ${c.rootPaths.first()}" }, { "✗ ${it.message}" })
                        testing = false
                    }
                },
                enabled = !testing && user.isNotBlank(),
                modifier = Modifier.fillMaxWidth(),
            ) {
                if (testing) CircularProgressIndicator(Modifier.size(18.dp), strokeWidth = 2.dp) else Icon(Icons.Rounded.NetworkCheck, null)
                Spacer(Modifier.width(6.dp)); Text("Probar conexión")
            }
            testResult?.let { Text(it, color = if (it.startsWith("✓")) Downloaded else MaterialTheme.colorScheme.error) }
            error?.let { Text(it, color = MaterialTheme.colorScheme.error) }
            if (existing != null) {
                TextButton(onClick = { confirmDelete = true }, colors = ButtonDefaults.textButtonColors(contentColor = MaterialTheme.colorScheme.error)) {
                    Icon(Icons.Rounded.Delete, null); Spacer(Modifier.width(6.dp)); Text("Eliminar servidor")
                }
            }
            Text(
                "La contraseña se guarda cifrada en el teléfono. En Real-Debrid es la contraseña WebDAV que aparece en tu cuenta, no la de acceso.",
                style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant,
                modifier = Modifier.padding(vertical = 8.dp),
            )
        }
    }

    if (picking) config()?.let { c ->
        FolderPickerDialog(WebDavClient(c, password), folders, onDismiss = { picking = false }) { folders = it; picking = false }
    }
    if (confirmDelete && existing != null) {
        AlertDialog(
            onDismissRequest = { confirmDelete = false },
            title = { Text("¿Eliminar «${existing.name}»?") },
            text = { Text("Sus títulos desaparecerán del catálogo (las descargas se conservan).") },
            confirmButton = { TextButton(onClick = { Library.deleteServer(existing); nav.popBackStack() }) { Text("Eliminar") } },
            dismissButton = { TextButton(onClick = { confirmDelete = false }) { Text("Cancelar") } },
        )
    }
}

/** Explorador de carpetas del WebDAV con selección múltiple. */
@Composable
private fun FolderPickerDialog(client: WebDavClient, initial: List<String>, onDismiss: () -> Unit, onDone: (List<String>) -> Unit) {
    var path by remember { mutableStateOf("/") }
    var entries by remember { mutableStateOf<List<DavItem>>(emptyList()) }
    var loading by remember { mutableStateOf(true) }
    var error by remember { mutableStateOf<String?>(null) }
    var selected by remember { mutableStateOf(initial.filter { it != "/" }.toSet()) }

    LaunchedEffect(path) {
        loading = true; error = null
        runCatching { client.list(path) }
            .onSuccess { list -> entries = list.filter { it.isDirectory }.sortedBy { it.name.lowercase() } }
            .onFailure { error = it.message; entries = emptyList() }
        loading = false
    }

    AlertDialog(
        onDismissRequest = onDismiss,
        title = {
            Row(verticalAlignment = Alignment.CenterVertically) {
                if (path != "/") IconButton(onClick = { path = path.trimEnd('/').substringBeforeLast('/').ifEmpty { "/" } }) {
                    Icon(Icons.AutoMirrored.Rounded.ArrowBack, "Subir")
                }
                Text(if (path == "/") "Carpetas" else path, style = MaterialTheme.typography.titleMedium, maxLines = 1)
            }
        },
        text = {
            Column {
                Text(
                    if (selected.isEmpty()) "Ninguna marcada: se escaneará todo el servidor." else "Marcadas: ${selected.sorted().joinToString(", ")}",
                    style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
                when {
                    loading -> Box(Modifier.fillMaxWidth().height(160.dp), contentAlignment = Alignment.Center) { CircularProgressIndicator() }
                    error != null -> Text(error!!, color = MaterialTheme.colorScheme.error, modifier = Modifier.padding(vertical = 16.dp))
                    entries.isEmpty() -> Text("Sin subcarpetas", modifier = Modifier.padding(vertical = 16.dp))
                    else -> LazyColumn(Modifier.heightIn(max = 360.dp)) {
                        items(entries, key = { it.path }) { e ->
                            val p = WebDavClient.normalize(e.path)
                            Row(Modifier.fillMaxWidth().clickable { path = p }, verticalAlignment = Alignment.CenterVertically) {
                                Checkbox(p in selected, onCheckedChange = { selected = if (it) selected + p else selected - p })
                                Icon(Icons.Rounded.Folder, null, tint = Accent, modifier = Modifier.size(20.dp))
                                Spacer(Modifier.width(8.dp))
                                Text(e.name, Modifier.weight(1f).padding(vertical = 12.dp), maxLines = 1)
                                Icon(Icons.Rounded.ChevronRight, null)
                            }
                        }
                    }
                }
            }
        },
        confirmButton = { TextButton(onClick = { onDone(selected.sorted().ifEmpty { listOf("/") }) }) { Text("Usar") } },
        dismissButton = { TextButton(onClick = onDismiss) { Text("Cancelar") } },
    )
}
