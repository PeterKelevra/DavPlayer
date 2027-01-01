package com.davplayer.app

import android.Manifest
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.layout.*
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.focus.focusProperties
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.foundation.focusGroup
import androidx.compose.ui.unit.dp
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.navigation.NavController
import androidx.navigation.NavGraph.Companion.findStartDestination
import androidx.navigation.NavType
import androidx.navigation.compose.NavHost
import androidx.navigation.compose.composable
import androidx.navigation.compose.currentBackStackEntryAsState
import androidx.navigation.compose.rememberNavController
import androidx.navigation.navArgument
import com.davplayer.app.data.Library
import com.davplayer.app.player.PlayerActivity
import com.davplayer.app.ui.*
import com.davplayer.core.MediaKind

class MainActivity : ComponentActivity() {
    companion object {
        /** Abrir directamente la pestaña Descargas (al tocar la notificación de una descarga). */
        const val EXTRA_OPEN_DOWNLOADS = "openDownloads"
    }

    private val notificationPermission = registerForActivityResult(ActivityResultContracts.RequestPermission()) {}

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        // Iconos de la barra de estado siempre claros (la app es oscura).
        enableEdgeToEdge(
            statusBarStyle = androidx.activity.SystemBarStyle.dark(android.graphics.Color.TRANSPARENT),
            navigationBarStyle = androidx.activity.SystemBarStyle.dark(android.graphics.Color.TRANSPARENT),
        )
        if (Build.VERSION.SDK_INT >= 33) notificationPermission.launch(Manifest.permission.POST_NOTIFICATIONS)
        Library.refreshIfStale()
        val debugDownload = if (isDebuggable) intent.getStringExtra("debugDownload") else null
        val openDownloads = debugDownload != null || intent.getBooleanExtra(EXTRA_OPEN_DOWNLOADS, false)
        setContent { DavTheme { AppRoot(if (openDownloads) "downloads" else "home") } }
        // Solo debug: descarga el fichero más pequeño del título indicado.
        debugDownload?.let { title ->
            Library.items.firstOrNull { it.displayName.equals(title, ignoreCase = true) }?.let { item ->
                com.davplayer.app.data.Downloads.download(item.files.minBy { it.file.size ?: Long.MAX_VALUE }, item)
            }
        }
        // Solo debug: adb shell am start -n com.davplayer.app/.MainActivity --es debugPlay "Paddington 2"
        if (isDebuggable) intent.getStringExtra("debugPlay")?.let { title ->
            Library.items.firstOrNull { it.displayName.equals(title, ignoreCase = true) }?.let { item ->
                play(item.id, item.files.first().id, fromStart = intent.getBooleanExtra("debugFromStart", false))
            }
        }
    }
}

private data class Tab(val route: String, val label: String, val icon: ImageVector)

private val tabs = listOf(
    Tab("home", "Inicio", Icons.Rounded.Home),
    Tab("movies", "Películas", Icons.Rounded.Movie),
    Tab("series", "Series", Icons.Rounded.Tv),
    Tab("downloads", "Descargas", Icons.Rounded.Download),
    Tab("settings", "Ajustes", Icons.Rounded.Settings),
)

fun NavController.openItem(id: String, fileID: String? = null) =
    navigate("detail/${Uri.encode(id)}" + (fileID?.let { "?file=${Uri.encode(it)}" } ?: ""))

fun NavController.openMatchEditor(itemID: String, fileIDs: List<String>? = null) =
    navigate("match/${Uri.encode(itemID)}" + (fileIDs?.let { "?files=${Uri.encode(it.joinToString("\n"))}" } ?: ""))

/** Abre el reproductor a pantalla completa. */
fun android.content.Context.play(itemID: String, fileID: String, fromStart: Boolean = false) {
    startActivity(
        Intent(this, PlayerActivity::class.java)
            .putExtra(PlayerActivity.EXTRA_ITEM, itemID)
            .putExtra(PlayerActivity.EXTRA_FILE, fileID)
            .putExtra(PlayerActivity.EXTRA_FROM_START, fromStart)
    )
}

@Composable
private fun AppRoot(start: String) {
    val nav = rememberNavController()
    val backStack by nav.currentBackStackEntryAsState()
    val route = backStack?.destination?.route
    val isTv = LocalIsTv.current
    // En la tele no hay Descargas (poco espacio y se ve directamente del servidor)
    val shownTabs = if (isTv) tabs.filter { it.route != "downloads" } else tabs
    val onTab = shownTabs.any { it.route == route }
    fun open(tab: Tab) = nav.navigate(tab.route) {
        popUpTo(nav.graph.findStartDestination().id) { saveState = true }
        launchSingleTop = true
        restoreState = true
    }
    Scaffold(
        bottomBar = {
            if (onTab && !isTv) {
                NavigationBar {
                    shownTabs.forEach { tab ->
                        NavigationBarItem(
                            selected = route == tab.route,
                            onClick = { open(tab) },
                            icon = { Icon(tab.icon, null) },
                            // Una sola línea: con letra grande «Descargas» se partía en dos
                            label = {
                                Text(
                                    tab.label,
                                    style = MaterialTheme.typography.labelSmall,
                                    maxLines = 1,
                                    softWrap = false,
                                    overflow = androidx.compose.ui.text.style.TextOverflow.Ellipsis,
                                )
                            },
                        )
                    }
                }
            }
        },
        contentWindowInsets = WindowInsets(0),
    ) { padding ->
      val content = remember { androidx.compose.ui.focus.FocusRequester() }
      var contentFocused by remember { mutableStateOf(false) }
      var railFocused by remember { mutableStateOf(false) }
      Row(Modifier.padding(padding)) {
        // En la tele, menú lateral (en horizontal sobra ancho y falta alto)
        if (onTab && isTv) {
            // Al entrar en el menú con el mando, la selección va a la pestaña actual (no a la más cercana)
            val itemRequesters = remember { shownTabs.associate { it.route to androidx.compose.ui.focus.FocusRequester() } }
            NavigationRail(
                Modifier.padding(vertical = 24.dp)
                    .onFocusChanged { railFocused = it.hasFocus }
                    .focusProperties {
                        @OptIn(androidx.compose.ui.ExperimentalComposeUiApi::class)
                        enter = { itemRequesters[route] ?: androidx.compose.ui.focus.FocusRequester.Default }
                    }
                    .focusGroup()
            ) {
                Spacer(Modifier.weight(1f))
                shownTabs.forEach { tab ->
                    NavigationRailItem(
                        selected = route == tab.route,
                        onClick = { open(tab) },
                        icon = { Icon(tab.icon, null) },
                        label = { Text(tab.label, maxLines = 1) },
                        modifier = Modifier.padding(vertical = 4.dp)
                            .focusRequester(itemRequesters.getValue(tab.route))
                            .focusHighlight(androidx.compose.foundation.shape.RoundedCornerShape(16.dp), scale = 1f),
                    )
                }
                Spacer(Modifier.weight(1f))
            }
        }
        // En la tele, si tras cambiar de pantalla no queda nada seleccionado, se selecciona lo primero
        // (si no, el mando no movería nada)
        LaunchedEffect(route) {
            if (!isTv) return@LaunchedEffect
            kotlinx.coroutines.delay(400)
            if (!contentFocused && !railFocused) runCatching { content.requestFocus() }
        }
        NavHost(
            nav, startDestination = start,
            modifier = Modifier.weight(1f)
                .focusRequester(content)
                .onFocusChanged { contentFocused = it.hasFocus }
                .focusGroup(),
        ) {
            composable("home") { HomeScreen(nav) }
            composable("movies") { LibraryScreen(nav, MediaKind.MOVIE) }
            composable("series") { LibraryScreen(nav, MediaKind.SERIES) }
            composable("downloads") { DownloadsScreen(nav) }
            composable("settings") { SettingsScreen(nav) }
            composable(
                "detail/{id}?file={file}",
                arguments = listOf(
                    navArgument("id") { type = NavType.StringType },
                    navArgument("file") { type = NavType.StringType; nullable = true; defaultValue = null },
                ),
            ) { entry ->
                DetailScreen(nav, entry.arguments?.getString("id").orEmpty(), entry.arguments?.getString("file"))
            }
            composable("collection/{title}") { entry ->
                CollectionScreen(nav, entry.arguments?.getString("title").orEmpty())
            }
            composable(
                "match/{id}?files={files}",
                arguments = listOf(
                    navArgument("id") { type = NavType.StringType },
                    navArgument("files") { type = NavType.StringType; nullable = true; defaultValue = null },
                ),
            ) { entry ->
                MatchEditorScreen(
                    nav,
                    entry.arguments?.getString("id").orEmpty(),
                    entry.arguments?.getString("files")?.split("\n"),
                )
            }
            composable(
                "server?id={id}",
                arguments = listOf(navArgument("id") { type = NavType.StringType; nullable = true; defaultValue = null }),
            ) { entry -> ServerEditScreen(nav, entry.arguments?.getString("id")) }
        }
      }
    }
}
