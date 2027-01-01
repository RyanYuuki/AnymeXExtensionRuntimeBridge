package com.anymex.shared.ireader

import io.ktor.client.HttpClient
import io.ktor.client.engine.okhttp.OkHttp
import io.ktor.client.plugins.api.createClientPlugin
import io.ktor.client.plugins.contentnegotiation.ContentNegotiation
import io.ktor.http.HttpHeaders
import io.ktor.serialization.gson.gson
import ireader.core.http.BrowserEngine
import ireader.core.http.CookieSynchronizer
import ireader.core.http.HttpClientsInterface
import ireader.core.http.NetworkConfig
import ireader.core.http.SSLConfiguration
import ireader.core.prefs.Preference
import ireader.core.prefs.PreferenceStore
import ireader.core.source.CatalogSource
import ireader.core.source.Dependencies
import ireader.core.source.HttpSource
import ireader.core.source.Source
import ireader.core.source.model.ChapterInfo
import ireader.core.source.model.Filter
import ireader.core.source.model.ImageBase64
import ireader.core.source.model.ImageUrl
import ireader.core.source.model.Listing
import ireader.core.source.model.MangaInfo
import ireader.core.source.model.MangasPageInfo
import ireader.core.source.model.PageUrl
import ireader.core.source.model.Text
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.MutableSharedFlow
import kotlinx.coroutines.flow.SharingStarted
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.filter
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.flow.stateIn
import kotlinx.serialization.KSerializer
import kotlinx.serialization.json.Json
import kotlinx.serialization.modules.SerializersModule
import okhttp3.OkHttpClient
import java.io.File
import java.net.URLClassLoader
import java.util.Properties
import java.util.concurrent.ConcurrentHashMap

object IReaderHost {
    const val DEFAULT_CLASS = "tachiyomix.extension.Extension"

    private val sources = ConcurrentHashMap<String, Source>()
    private val latestKeywords = listOf("latest", "new", "update", "recent")

    @Volatile
    private var httpClientProvider: () -> OkHttpClient = { OkHttpClient() }

    @Volatile
    private var userAgentProvider: () -> String = {
        "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"
    }

    @Volatile
    private var prefsRootDir: File = File(System.getProperty("java.io.tmpdir"), "anymex_ireader_prefs")

    fun configure(
        clientProvider: () -> OkHttpClient,
        uaProvider: () -> String,
        prefsDir: File? = null,
    ) {
        httpClientProvider = clientProvider
        userAgentProvider = uaProvider
        if (prefsDir != null) {
            prefsRootDir = prefsDir
        }
    }

    private val webClients: HttpClientsInterface by lazy {
        object : HttpClientsInterface {
            private val agent = createClientPlugin("AnymeXAgent") {
                onRequest { request, _ ->
                    if (request.headers[HttpHeaders.UserAgent].isNullOrBlank()) {
                        request.headers[HttpHeaders.UserAgent] = userAgentProvider()
                    }
                }
            }
            private val client: HttpClient by lazy {
                HttpClient(OkHttp) {
                    engine { preconfigured = httpClientProvider() }
                    install(agent)
                    install(ContentNegotiation) { gson() }
                    expectSuccess = false
                }
            }
            override val default: HttpClient get() = client
            override val cloudflareClient: HttpClient get() = client
            override val browser: BrowserEngine by lazy { BrowserEngine() }
            override val config: NetworkConfig = NetworkConfig()
            override val sslConfig: SSLConfiguration by lazy { SSLConfiguration() }
            override val cookieSynchronizer: CookieSynchronizer
                get() = throw UnsupportedOperationException("No WebView cookie synchronizer")
        }
    }

    class FilePreferenceStore(name: String) : PreferenceStore {
        private val file: File = File(prefsRootDir, "${name.filter { it.isLetterOrDigit() || it == '_' }.ifEmpty { "default" }}.properties").apply {
            parentFile?.mkdirs()
        }
        private val props = Properties().apply {
            if (file.exists()) {
                runCatching { file.inputStream().use(::load) }
            }
        }
        private val changed = MutableSharedFlow<String>(extraBufferCapacity = 16)

        private fun save() {
            runCatching { file.outputStream().use { props.store(it, null) } }
        }

        private inner class Pref<T>(
            private val key: String,
            private val default: T,
            private val read: (String) -> T,
            private val write: (T) -> String,
        ) : Preference<T> {
            override fun key() = key
            override fun get(): T {
                val raw = props.getProperty(key) ?: return default
                return runCatching { read(raw) }.getOrDefault(default)
            }
            override fun set(value: T) {
                props.setProperty(key, write(value))
                save()
                changed.tryEmit(key)
            }
            override fun isSet() = props.containsKey(key)
            override fun delete() {
                props.remove(key)
                save()
                changed.tryEmit(key)
            }
            override fun defaultValue() = default
            override fun changes(): Flow<T> = changed.filter { it == key }.map { get() }
            override fun stateIn(scope: CoroutineScope): StateFlow<T> =
                changes().stateIn(scope, SharingStarted.Eagerly, get())
        }

        override fun getString(key: String, defaultValue: String): Preference<String> =
            Pref(key, defaultValue, { it }, { it })
        override fun getLong(key: String, defaultValue: Long): Preference<Long> =
            Pref(key, defaultValue, { it.toLong() }, { it.toString() })
        override fun getInt(key: String, defaultValue: Int): Preference<Int> =
            Pref(key, defaultValue, { it.toInt() }, { it.toString() })
        override fun getFloat(key: String, defaultValue: Float): Preference<Float> =
            Pref(key, defaultValue, { it.toFloat() }, { it.toString() })
        override fun getBoolean(key: String, defaultValue: Boolean): Preference<Boolean> =
            Pref(key, defaultValue, { it.toBoolean() }, { it.toString() })
        override fun getStringSet(key: String, defaultValue: Set<String>): Preference<Set<String>> =
            Pref(key, defaultValue, { s -> if (s.isEmpty()) emptySet() else s.split('\u001f').toSet() }, { it.joinToString("\u001f") })
        override fun <T> getObject(
            key: String,
            defaultValue: T,
            serializer: (T) -> String,
            deserializer: (String) -> T,
        ): Preference<T> = Pref(key, defaultValue, deserializer, serializer)
        override fun <T> getJsonObject(
            key: String,
            defaultValue: T,
            serializer: KSerializer<T>,
            serializersModule: SerializersModule,
        ): Preference<T> {
            val json = Json {
                this.serializersModule = serializersModule
                ignoreUnknownKeys = true
            }
            return getObject(key, defaultValue, { json.encodeToString(serializer, it) }, { json.decodeFromString(serializer, it) })
        }
    }

    private class DelegatingClassLoader(
        jarFile: File,
        parent: ClassLoader,
    ) : URLClassLoader(arrayOf(jarFile.toURI().toURL()), parent) {
        private val parentPrefixes = listOf(
            "java.", "javax.", "kotlin.", "kotlinx.", "ireader.", "io.ktor.",
            "com.fleeksoft.", "co.touchlab.kermit.", "org.slf4j.",
            "okhttp3.", "okio.", "com.google.gson.",
        )

        override fun loadClass(name: String, resolve: Boolean): Class<*> {
            findLoadedClass(name)?.let { return it }
            if (parentPrefixes.any { name.startsWith(it) }) {
                return super.loadClass(name, resolve)
            }
            return try {
                val c = findClass(name)
                if (resolve) resolveClass(c)
                c
            } catch (_: ClassNotFoundException) {
                super.loadClass(name, resolve)
            }
        }
    }

    fun loadFromJar(id: String, jarPath: String, className: String = DEFAULT_CLASS): Map<String, Any?> {
        val file = File(jarPath)
        require(file.exists()) { "IReader jar not found: $jarPath" }
        val loader = DelegatingClassLoader(file, IReaderHost::class.java.classLoader)
        return loadFromClassLoader(id, loader, className)
    }

    fun loadFromClassLoader(
        id: String,
        loader: ClassLoader,
        className: String = DEFAULT_CLASS,
    ): Map<String, Any?> {
        val cls = Class.forName(className, false, loader)
        val deps = Dependencies(webClients, FilePreferenceStore(id))
        val made = runCatching { cls.getDeclaredConstructor(Dependencies::class.java) }
            .getOrNull()?.newInstance(deps)
            ?: cls.getDeclaredConstructor().newInstance()
        val src = made as? Source ?: error("Not an IReader source: $className")
        sources[id] = src
        val baseUrl = (src as? HttpSource)?.baseUrl.orEmpty()
        val listings = runCatching { (src as? CatalogSource)?.getListings() }.getOrNull().orEmpty()
        val supportsLatest = listings.size > 1 &&
            listings.drop(1).any { l -> latestKeywords.any { l.name.contains(it, ignoreCase = true) } }
        return mapOf(
            "id" to id,
            "sourceId" to src.id.toString(),
            "name" to src.name,
            "lang" to src.lang.ifEmpty { "all" },
            "baseUrl" to baseUrl,
            "supportsLatest" to supportsLatest,
        )
    }

    fun unload(id: String) {
        sources.remove(id)
    }

    private fun absolute(baseUrl: String, u: String): String {
        val trimmed = u.trim()
        if (trimmed.isEmpty() || trimmed.startsWith("http://") || trimmed.startsWith("https://") || trimmed.startsWith("data:")) {
            return trimmed
        }
        if (trimmed.startsWith("//")) return "https:$trimmed"
        if (baseUrl.isEmpty()) return trimmed
        return if (trimmed.startsWith("/")) {
            baseUrl.trimEnd('/') + trimmed
        } else {
            "${baseUrl.trimEnd('/')}/$trimmed"
        }
    }

    private fun escapeHtml(s: String): String =
        s.replace("&", "&amp;")
            .replace("<", "&lt;")
            .replace(">", "&gt;")
            .replace("\"", "&quot;")

    private fun mapPage(baseUrl: String, page: MangasPageInfo): Map<String, Any?> = mapOf(
        "list" to page.mangas.filter { it.key.isNotBlank() }.map { m ->
            mapOf(
                "url" to m.key,
                "name" to m.title.trim(),
                "imageUrl" to absolute(baseUrl, m.cover),
                "author" to m.author.ifBlank { null },
                "artist" to m.artist.ifBlank { null },
                "description" to m.description.ifBlank { null },
                "genre" to m.genres.filter { it.isNotBlank() },
                "status" to m.status.toInt().takeIf { it in 0..6 },
            )
        },
        "hasNextPage" to page.hasNextPage,
    )

    suspend fun getListing(id: String, latest: Boolean, page: Int): Map<String, Any?> {
        val src = sources[id] ?: error("IReader source not loaded: $id")
        val catalog = src as? CatalogSource ?: error("IReader source not browsable: $id")
        val baseUrl = (src as? HttpSource)?.baseUrl.orEmpty()
        val listings: List<Listing> = runCatching { catalog.getListings() }.getOrNull().orEmpty()
        val target = if (latest && listings.size > 1) {
            listings.drop(1).firstOrNull { l -> latestKeywords.any { l.name.contains(it, ignoreCase = true) } }
                ?: listings.firstOrNull()
        } else {
            listings.firstOrNull()
        }
        return mapPage(baseUrl, catalog.getMangaList(target, page))
    }

    suspend fun search(id: String, query: String, page: Int): Map<String, Any?> {
        val src = sources[id] ?: error("IReader source not loaded: $id")
        val catalog = src as? CatalogSource ?: error("IReader source not browsable: $id")
        val baseUrl = (src as? HttpSource)?.baseUrl.orEmpty()
        val q = query.trim()
        if (q.isEmpty()) return getListing(id, false, page)
        val filters = mutableListOf<Filter<*>>(Filter.Title().apply { value = q })
        return mapPage(baseUrl, catalog.getMangaList(filters, page))
    }

    suspend fun getDetail(id: String, key: String, title: String = ""): Map<String, Any?> {
        val src = sources[id] ?: error("IReader source not loaded: $id")
        val baseUrl = (src as? HttpSource)?.baseUrl.orEmpty()
        val start = MangaInfo(key = key, title = title)
        val info = src.getMangaDetails(start, emptyList()).let {
            if (it.key.isBlank()) it.copy(key = key) else it
        }
        val rawChapters = src.getChapterList(info, emptyList()).filter { it.key.isNotBlank() }
        val ordered = if (rawChapters.size >= 2) {
            fun numOf(c: ChapterInfo) = c.number.takeIf { it >= 0f } ?: ChapterInfo.extractChapterNumber(c.name)
            val first = numOf(rawChapters.first())
            val last = numOf(rawChapters.last())
            val ascending = if (first >= 0f && last >= 0f && first != last) {
                first < last
            } else {
                rawChapters.first().dateUpload > 0 && rawChapters.last().dateUpload > 0 &&
                    rawChapters.first().dateUpload < rawChapters.last().dateUpload
            }
            if (ascending) rawChapters.asReversed() else rawChapters
        } else {
            rawChapters
        }
        return mapOf(
            "url" to key,
            "name" to info.title.trim().ifEmpty { title },
            "imageUrl" to absolute(baseUrl, info.cover),
            "author" to info.author.ifBlank { null },
            "artist" to info.artist.ifBlank { null },
            "description" to info.description.ifBlank { null },
            "genre" to info.genres.filter { it.isNotBlank() },
            "status" to info.status.toInt().takeIf { it in 0..6 },
            "chapters" to ordered.map { c ->
                mapOf(
                    "url" to c.key,
                    "name" to c.name.trim(),
                    "number" to (c.number.takeIf { it >= 0f } ?: ChapterInfo.extractChapterNumber(c.name)),
                    "scanlator" to c.scanlator.ifBlank { null },
                    "dateUpload" to c.dateUpload.toString(),
                )
            },
        )
    }

    suspend fun getChapterText(id: String, chapterKey: String, chapterName: String = ""): String {
        val src = sources[id] ?: error("IReader source not loaded: $id")
        val baseUrl = (src as? HttpSource)?.baseUrl.orEmpty()
        val parts = src.getPageList(ChapterInfo(key = chapterKey, name = chapterName), emptyList()).flatMap { p ->
            if (p is PageUrl) {
                listOfNotNull(runCatching { (src as? HttpSource)?.getPage(p) }.getOrNull())
            } else {
                listOf(p)
            }
        }
        return buildString {
            for (p in parts) {
                when (p) {
                    is Text -> p.text.split('\n')
                        .map { it.trim() }
                        .filter { it.isNotEmpty() }
                        .forEach { append("<p>").append(escapeHtml(it)).append("</p>\n") }
                    is ImageUrl -> append("<p><img src=\"")
                        .append(escapeHtml(absolute(baseUrl, p.url)))
                        .append("\"></p>\n")
                    is ImageBase64 -> {
                        val srcAttr = if (p.data.startsWith("data:")) {
                            p.data
                        } else {
                            "data:image/jpeg;base64,${p.data}"
                        }
                        append("<p><img src=\"").append(escapeHtml(srcAttr)).append("\"></p>\n")
                    }
                    else -> {}
                }
            }
        }
    }
}
