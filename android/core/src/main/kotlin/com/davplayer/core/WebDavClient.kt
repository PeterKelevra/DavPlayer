package com.davplayer.core

import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.withContext
import okhttp3.Credentials
import okhttp3.HttpUrl
import okhttp3.HttpUrl.Companion.toHttpUrl
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import org.xml.sax.Attributes
import org.xml.sax.InputSource
import org.xml.sax.helpers.DefaultHandler
import java.io.ByteArrayOutputStream
import java.io.IOException
import java.io.StringReader
import java.time.ZonedDateTime
import java.time.format.DateTimeFormatter
import java.util.concurrent.TimeUnit
import javax.xml.parsers.SAXParserFactory

class WebDavException(message: String) : IOException(message) {
    companion object {
        fun http(code: Int) = WebDavException("El servidor WebDAV respondió con el código $code")
        val unauthorized get() = WebDavException("Usuario o contraseña WebDAV incorrectos")
        val invalidResponse get() = WebDavException("Respuesta WebDAV no válida")
    }
}

object Http {
    val client: OkHttpClient by lazy {
        OkHttpClient.Builder()
            .connectTimeout(30, TimeUnit.SECONDS)
            .readTimeout(60, TimeUnit.SECONDS)
            .build()
    }
}

/** Cliente WebDAV mínimo: PROPFIND (Depth 1) y construcción de URLs autenticadas. */
class WebDavClient(
    val config: ServerConfig,
    private val password: String,
    private val http: OkHttpClient = Http.client,
) {
    val authorizationHeader: String
        get() = Credentials.basic(config.username, password, Charsets.UTF_8)

    /** URL de un fichero (sin credenciales; usar [authorizationHeader]). */
    fun url(path: String): HttpUrl = url(config.baseURL.toHttpUrl(), path)

    /** URL con credenciales embebidas (user:pass@host) para reproductores externos. */
    fun authenticatedURL(path: String): HttpUrl =
        url(path).newBuilder().username(config.username).password(password).build()

    suspend fun list(path: String): List<DavItem> = withContext(Dispatchers.IO) {
        var dirPath = if (path.endsWith("/")) path else "$path/"
        if (!dirPath.startsWith("/")) dirPath = "/$dirPath"
        val body = """<?xml version="1.0" encoding="utf-8"?>
<d:propfind xmlns:d="DAV:"><d:prop>
<d:resourcetype/><d:getcontentlength/><d:getlastmodified/><d:getcontenttype/>
</d:prop></d:propfind>""".toRequestBody("application/xml; charset=utf-8".toMediaType())
        val target = url(dirPath)
        val request = Request.Builder()
            .url(target)
            .method("PROPFIND", body)
            .header("Depth", "1")
            .header("Authorization", authorizationHeader)
            .build()
        http.newCall(request).execute().use { response ->
            if (response.code == 401 || response.code == 403) throw WebDavException.unauthorized
            if (response.code != 207 && response.code != 200) throw WebDavException.http(response.code)
            val xml = response.body?.string() ?: throw WebDavException.invalidResponse
            val items = PropfindParser.parse(xml)
            val selfPath = normalize(decodePercent(target.encodedPath))
            items.filter { normalize(it.path) != selfPath }
        }
    }

    /** Recorre recursivamente las carpetas y devuelve los ficheros de vídeo. */
    suspend fun scanVideos(
        roots: List<String>,
        maxConcurrent: Int = 6,
        progress: ((Int) -> Unit)? = null,
    ): List<MediaFile> = coroutineScope {
        val pending = ArrayDeque(roots)
        val visited = HashSet<String>()
        val found = ArrayList<MediaFile>()
        var foldersDone = 0
        while (pending.isNotEmpty()) {
            val batch = buildList { repeat(minOf(maxConcurrent, pending.size)) { add(pending.removeFirst()) } }
                .filter { visited.add(normalize(it)) }
            val results = batch.map { dir -> async { list(dir) } }.awaitAll()
            for (items in results) {
                foldersDone++
                for (item in items) {
                    if (item.isDirectory) {
                        pending.addLast(item.path)
                    } else if (VideoExtensions.isVideo(item.name) && !FilenameParser.isSample(item.name)) {
                        found += MediaFile(config.id, item.path, item.size, item.modified)
                    }
                }
            }
            progress?.invoke(foldersDone)
        }
        found
    }

    companion object {
        fun url(base: HttpUrl, path: String): HttpUrl {
            val basePath = decodePercent(base.encodedPath).trimEnd('/')
            val rel = if (path.startsWith("/")) path else "/$path"
            // Si la ruta ya incluye la base (hrefs absolutos del servidor) no la duplicamos.
            val full = if (basePath.isEmpty() || rel.startsWith("$basePath/")) rel else basePath + rel
            val builder = base.newBuilder().encodedPath("/")
            val segments = full.trim('/').split('/').filter { it.isNotEmpty() }
            segments.forEach { builder.addPathSegment(it) }
            if (full.endsWith("/") && segments.isNotEmpty()) builder.addPathSegment("")
            return builder.build()
        }

        fun normalize(path: String): String {
            var p = path
            while (p.endsWith("/") && p.length > 1) p = p.dropLast(1)
            return p
        }

        /** Decodifica %XX como UTF-8 (sin tratar '+' como espacio). */
        fun decodePercent(s: String): String {
            if ('%' !in s) return s
            val out = ByteArrayOutputStream()
            var i = 0
            while (i < s.length) {
                val c = s[i]
                if (c == '%' && i + 2 < s.length) {
                    val v = s.substring(i + 1, i + 3).toIntOrNull(16)
                    if (v != null) {
                        out.write(v)
                        i += 3
                        continue
                    }
                }
                val cp = s.codePointAt(i)
                out.write(String(Character.toChars(cp)).toByteArray(Charsets.UTF_8))
                i += Character.charCount(cp)
            }
            return out.toString(Charsets.UTF_8.name())
        }
    }
}

/** Parser de respuestas multistatus de PROPFIND. */
object PropfindParser {
    fun parse(xml: String): List<DavItem> {
        val factory = SAXParserFactory.newInstance().apply { isNamespaceAware = true }
        val handler = Handler()
        try {
            factory.newSAXParser().parse(InputSource(StringReader(xml)), handler)
        } catch (e: Exception) {
            throw WebDavException.invalidResponse
        }
        return handler.items
    }

    private class Handler : DefaultHandler() {
        val items = ArrayList<DavItem>()
        private var current: DavItem? = null
        private val text = StringBuilder()
        private var inResourceType = false

        override fun startElement(uri: String?, localName: String?, qName: String?, attributes: Attributes?) {
            text.setLength(0)
            when (local(localName, qName)) {
                "response" -> current = DavItem(path = "", isDirectory = false)
                "resourcetype" -> inResourceType = true
                "collection" -> if (inResourceType) current = current?.copy(isDirectory = true)
            }
        }

        override fun characters(ch: CharArray, start: Int, length: Int) {
            text.appendRange(ch, start, start + length)
        }

        override fun endElement(uri: String?, localName: String?, qName: String?) {
            val value = text.toString().trim()
            when (local(localName, qName)) {
                "href" -> {
                    // Puede venir como ruta o como URL absoluta, normalmente percent-encoded.
                    val raw = if (value.startsWith("http")) {
                        runCatching { value.toHttpUrl().encodedPath }.getOrDefault(value)
                    } else value
                    current = current?.copy(
                        path = WebDavClient.decodePercent(raw),
                        isDirectory = (current?.isDirectory == true) || value.endsWith("/"),
                    )
                }
                "getcontentlength" -> current = current?.copy(size = value.toLongOrNull())
                "getlastmodified" -> current = current?.copy(modified = parseDate(value))
                "getcontenttype" -> current = current?.copy(contentType = value)
                "resourcetype" -> inResourceType = false
                "response" -> {
                    current?.let { items += it }
                    current = null
                }
            }
            text.setLength(0)
        }

        private fun local(localName: String?, qName: String?): String =
            localName?.takeIf { it.isNotEmpty() } ?: qName?.substringAfter(':').orEmpty()

        private fun parseDate(value: String): Long? = runCatching {
            ZonedDateTime.parse(value, DateTimeFormatter.RFC_1123_DATE_TIME).toInstant().toEpochMilli()
        }.getOrNull()
    }
}
