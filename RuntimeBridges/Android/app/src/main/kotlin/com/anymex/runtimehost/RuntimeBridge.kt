package com.anymex.runtimehost

import android.app.Activity
import android.app.Application
import android.content.Context
import android.content.ContextWrapper
import android.os.Bundle
import android.util.Log
import com.anymex.runtimehost.aniyomi.AnimeSourceMethods
import com.anymex.runtimehost.aniyomi.AniyomiExtensionManager
import com.anymex.runtimehost.aniyomi.AniyomiSourceMethods
import com.anymex.runtimehost.aniyomi.MangaSourceMethods
import com.anymex.runtimehost.network.MangaImageProxy
import java.lang.ref.WeakReference
import java.net.URLEncoder

import com.lagradost.cloudstream3.AcraApplication
import com.lagradost.cloudstream3.APIHolder
import com.lagradost.cloudstream3.CloudStreamApp
import com.lagradost.cloudstream3.plugins.PluginManager
import com.lagradost.cloudstream3.plugins.RepositoryManager
import com.lagradost.cloudstream3.plugins.AppCompatActivityWrapper
import com.lagradost.cloudstream3.utils.DataStore
import eu.kanade.tachiyomi.animesource.model.HttpServer
import eu.kanade.tachiyomi.animesource.model.Video
import eu.kanade.tachiyomi.animesource.model.Track
import eu.kanade.tachiyomi.animesource.model.TimeStamp
import eu.kanade.tachiyomi.animesource.model.SAnime
import eu.kanade.tachiyomi.animesource.model.SEpisode
import eu.kanade.tachiyomi.animesource.online.AnimeHttpSource
import eu.kanade.tachiyomi.network.NetworkHelper
import eu.kanade.tachiyomi.source.model.Page
import eu.kanade.tachiyomi.source.model.SChapter
import eu.kanade.tachiyomi.source.online.HttpSource
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.async
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.awaitAll
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import uy.kohesive.injekt.Injekt
import uy.kohesive.injekt.api.addSingletonFactory
import uy.kohesive.injekt.api.get
import java.io.File
import java.security.MessageDigest
import eu.kanade.tachiyomi.network.normalizeUrl
import eu.kanade.tachiyomi.network.normalizeMediaUrl
import okhttp3.HttpUrl.Companion.toHttpUrl


@Suppress("unused")
object RuntimeBridge {

    private const val TAG = "RuntimeBridge"
    private var extensionManager: AniyomiExtensionManager? = null
    private var initialized = false

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val csPathRegistry = mutableMapOf<String, String>() 
    private val csMetadataRegistry = mutableMapOf<String, ProviderMetadata>() 
    private val aniyomiPathRegistry = mutableMapOf<String, String>() 
    private val aniyomiIsAnimeRegistry = mutableMapOf<String, Boolean>() 
    private val activeRequests = mutableMapOf<String, Job>()
    private val activeHttpServers = java.util.concurrent.ConcurrentHashMap<String, HttpServer>()

    private var lastKnownActivity: WeakReference<Any>? = null 

    data class ProviderMetadata(
        val id: String,
        val name: String,
        val mainUrl: String,
        val lang: String,
        val sourcePlugin: String?,
        val iconUrl: String?,
        val internalName: String?,
        val hasSettings: Boolean = false,
        val hasMainPage: Boolean = false
    )

    @JvmOverloads
    fun initialize(context: Context, settingsMap: Map<String, Any?>? = null) {
        if (initialized) return

        Log.i(TAG, "Initializing Runtime Host - Version: 1.0.6")

        if (android.os.Looper.myLooper() == android.os.Looper.getMainLooper()) {
            val initialActivity = resolveAppCompatActivity(context) ?: resolveActivity(context)
            if (initialActivity != null) {
                lastKnownActivity = WeakReference(initialActivity)
                com.lagradost.cloudstream3.MainActivity.activity = initialActivity
                com.lagradost.cloudstream3.MainActivity.context = initialActivity
            }
        }

        try {
            Injekt.addSingletonFactory<android.app.Application> {
                context.applicationContext as android.app.Application
            }
            eu.kanade.tachiyomi.network.NetworkHelper.initUserAgent(context.applicationContext)
            Injekt.addSingletonFactory { NetworkHelper(context.applicationContext) }
            Injekt.addSingletonFactory { Injekt.get<NetworkHelper>().client }
            Injekt.addSingletonFactory {
                Json {
                    ignoreUnknownKeys = true
                    explicitNulls = false
                }
            }
            Injekt.addSingletonFactory<kotlinx.serialization.protobuf.ProtoBuf> {
                kotlinx.serialization.protobuf.ProtoBuf.Default
            }

            DataStore.init(context.applicationContext)
            AcraApplication.context = context.applicationContext
            CloudStreamApp.context = context.applicationContext

            try {
                okhttp3.OkHttp.initialize(context.applicationContext)
            } catch (e: Throwable) {
                Log.w(TAG, "Failed to initialize OkHttp platform context manually", e)
            }

            (context.applicationContext as? Application)?.registerActivityLifecycleCallbacks(
                object : Application.ActivityLifecycleCallbacks {
                    override fun onActivityResumed(activity: Activity) {
                        lastKnownActivity = WeakReference(activity)
                        com.lagradost.cloudstream3.MainActivity.activity = activity
                        com.lagradost.cloudstream3.MainActivity.context = activity
                    }
                    override fun onActivityCreated(a: Activity, b: Bundle?) {
                        com.lagradost.cloudstream3.MainActivity.activity = a
                        com.lagradost.cloudstream3.MainActivity.context = a
                    }
                    override fun onActivityStarted(a: Activity) {}
                    override fun onActivityPaused(a: Activity) {}
                    override fun onActivityStopped(a: Activity) {}
                    override fun onActivitySaveInstanceState(a: Activity, b: Bundle) {}
                    override fun onActivityDestroyed(a: Activity) {
                        if (lastKnownActivity?.get() === a) lastKnownActivity = null
                        if (com.lagradost.cloudstream3.MainActivity.activity === a) {
                            com.lagradost.cloudstream3.MainActivity.activity = null
                            com.lagradost.cloudstream3.MainActivity.context = null
                        }
                    }
                }
            )

            extensionManager = AniyomiExtensionManager(context.applicationContext)
            Injekt.addSingletonFactory<AniyomiExtensionManager> { extensionManager!! }

            val aniyomiExtensionsPath = settingsMap?.get("aniyomiExtensionsPath") as? String
            if (aniyomiExtensionsPath != null) {
                Log.i(TAG, "Proactive Loading: Starting Aniyomi extension scan at $aniyomiExtensionsPath")
                scope.launch {
                    getInstalledAnimeExtensions(context.applicationContext, aniyomiExtensionsPath)
                    getInstalledMangaExtensions(context.applicationContext)
                    Log.i(TAG, "Proactive Loading: Aniyomi background scan completed")
                }
            }
        } catch (e: Throwable) {
            Log.e(TAG, "Init Step 2 Failed (Skipping Critical Setup): ${e.message}")
        }

        Log.i(TAG, "Runtime Host Initialized successfully")
        try {
            val cacheDir = File(context.cacheDir, "manga_pages_cache")
            if (cacheDir.exists()) {
                cacheDir.deleteRecursively()
            }
            val dnsConfig = settingsMap?.get("dns") as? Map<String, Any?>
            if (dnsConfig != null) {
                val mode = dnsConfig["mode"] as? String
                val url = dnsConfig["url"] as? String
                val ip = dnsConfig["ip"] as? String
                eu.kanade.tachiyomi.network.BridgeDns.setDns(mode, url, ip)
            }
        } catch (_: Exception) {}
        initialized = true
    }

    @JvmStatic
    @JvmOverloads
    fun setDns(mode: String?, url: String? = null, ip: String? = null): Boolean {
        eu.kanade.tachiyomi.network.BridgeDns.setDns(mode, url, ip)
        return true
    }

    fun cancelRequest(token: String): Boolean {
        val job = activeRequests[token] ?: return false
        Log.i(TAG, "Cancelling network request for token: $token")
        job.cancel()
        activeRequests.remove(token)
        return true
    }

    fun shutdown() {
        Log.i(TAG, "Shutting down Runtime Host...")
        try {
            initialized = false
            activeRequests.values.forEach { it.cancel() }
            activeRequests.clear()

            try {
                MangaImageProxy.stop()
            } catch (e: Exception) {
                Log.e(TAG, "Error stopping MangaImageProxy: ${e.message}")
            }

            csPathRegistry.clear()
            csMetadataRegistry.clear()
            aniyomiPathRegistry.clear()
            aniyomiIsAnimeRegistry.clear()
            Log.i(TAG, "Runtime Host shutdown complete")
        } catch (e: Exception) {
            Log.e(TAG, "Error during shutdown: ${e.message}")
        }
    }

    fun getInstalledAnimeExtensions(context: Context, path: String? = null): List<Map<String, Any?>> {
        val extensions = extensionManager(context).fetchInstalledAnimeExtensions(path)
        
        extensions.forEach { ext ->
            ext.sources.forEach { source ->
                aniyomiPathRegistry[source.id.toString()] = path ?: ""
                aniyomiIsAnimeRegistry[source.id.toString()] = true
            }
        }

        return extensions.flatMap { ext ->
            ext.sources.map { source ->
                val baseUrl = (source as? AnimeHttpSource)?.baseUrl.orEmpty()
                val supportsLatest = (source as? eu.kanade.tachiyomi.animesource.AnimeCatalogueSource)?.supportsLatest ?: false
                val supportsPopular = source is eu.kanade.tachiyomi.animesource.AnimeCatalogueSource
                mapOf(
                    "id" to source.id.toString(),
                    "name" to ext.name,
                    "baseUrl" to baseUrl,
                    "lang" to source.lang,
                    "isNsfw" to ext.isNsfw,
                    "iconUrl" to ext.iconUrl,
                    "version" to ext.versionName,
                    "pkgName" to ext.pkgName,
                    "itemType" to 1,
                    "hasUpdate" to ext.hasUpdate,
                    "isObsolete" to ext.isObsolete,
                    "isShared" to ext.isShared,
                    "isPrivate" to (!ext.isShared),
                    "supportsLatest" to supportsLatest,
                    "supportsPopular" to supportsPopular,
                )
            }
        }
    }

    fun getInstalledMangaExtensions(context: Context, path: String? = null): List<Map<String, Any?>> {
        val extensions = extensionManager(context).fetchInstalledMangaExtensions(path)
        
        extensions.forEach { ext ->
            ext.sources.forEach { source ->
                aniyomiPathRegistry[source.id.toString()] = path ?: "" 
                aniyomiIsAnimeRegistry[source.id.toString()] = false
            }
        }

        return extensions.flatMap { ext ->
            ext.sources.filter { !it.isNovelSource }.map { source ->
                val baseUrl = (source as? HttpSource)?.baseUrl.orEmpty()
                val supportsLatest = (source as? eu.kanade.tachiyomi.source.CatalogueSource)?.supportsLatest ?: false
                val supportsPopular = source is eu.kanade.tachiyomi.source.CatalogueSource
                mapOf(
                    "id" to source.id.toString(),
                    "name" to ext.name,
                    "baseUrl" to baseUrl,
                    "lang" to source.lang,
                    "isNsfw" to ext.isNsfw,
                    "iconUrl" to ext.iconUrl,
                    "version" to ext.versionName,
                    "pkgName" to ext.pkgName,
                    "itemType" to 0,
                    "hasUpdate" to ext.hasUpdate,
                    "isObsolete" to ext.isObsolete,
                    "isShared" to ext.isShared,
                    "isPrivate" to (!ext.isShared),
                    "supportsLatest" to supportsLatest,
                    "supportsPopular" to supportsPopular,
                )
            }
        }
    }

    @JvmStatic
    @JvmOverloads
    fun getInstalledNovelExtensions(context: Context, path: String? = null): List<Map<String, Any?>> {
        val extensions = extensionManager(context).fetchInstalledMangaExtensions(path)

        extensions.forEach { ext ->
            ext.sources.filter { it.isNovelSource }.forEach { source ->
                aniyomiPathRegistry[source.id.toString()] = path ?: ""
                aniyomiIsAnimeRegistry[source.id.toString()] = false
            }
        }

        return extensions.flatMap { ext ->
            ext.sources.filter { it.isNovelSource }.map { source ->
                val baseUrl = (source as? HttpSource)?.baseUrl.orEmpty()
                val supportsLatest = (source as? eu.kanade.tachiyomi.source.CatalogueSource)?.supportsLatest ?: false
                val supportsPopular = source is eu.kanade.tachiyomi.source.CatalogueSource
                mapOf(
                    "id" to source.id.toString(),
                    "name" to ext.name,
                    "baseUrl" to baseUrl,
                    "lang" to source.lang,
                    "isNsfw" to ext.isNsfw,
                    "iconUrl" to ext.iconUrl,
                    "version" to ext.versionName,
                    "pkgName" to ext.pkgName,
                    "itemType" to 2,
                    "hasUpdate" to ext.hasUpdate,
                    "isObsolete" to ext.isObsolete,
                    "isShared" to ext.isShared,
                    "isPrivate" to (!ext.isShared),
                    "supportsLatest" to supportsLatest,
                    "supportsPopular" to supportsPopular,
                )
            }
        }
    }

    @JvmStatic
    @JvmOverloads
    fun aniyomiGetPopular(
        context: Context,
        sourceId: String,
        isAnime: Boolean,
        page: Int,
        parameters: Map<String, Any?>? = null,
    ): Map<String, Any?> {
        val token = parameters?.get("token") as? String
        val job = scope.async {
            val m = media(context, sourceId, isAnime)
            m.parameters = parameters
            val res = m.getPopular(page)
            mapOf("list" to res.animes.map { it.toMap() }, "hasNextPage" to res.hasNextPage)
        }
        if (token != null) activeRequests[token] = job
        return try {
            runBlocking { job.await() }
        } finally {
            if (token != null) activeRequests.remove(token)
        }
    }

    @JvmStatic
    @JvmOverloads
    fun aniyomiGetLatestUpdates(
        context: Context,
        sourceId: String,
        isAnime: Boolean,
        page: Int,
        parameters: Map<String, Any?>? = null,
    ): Map<String, Any?> {
        val token = parameters?.get("token") as? String
        val job = scope.async {
            val m = media(context, sourceId, isAnime)
            m.parameters = parameters
            val res = m.getLatestUpdates(page)
            mapOf("list" to res.animes.map { it.toMap() }, "hasNextPage" to res.hasNextPage)
        }
        if (token != null) activeRequests[token] = job
        return try {
            runBlocking { job.await() }
        } finally {
            if (token != null) activeRequests.remove(token)
        }
    }

    @JvmStatic
    @JvmOverloads
    fun aniyomiSearch(
        context: Context,
        sourceId: String,
        isAnime: Boolean,
        query: String,
        page: Int,
        filters: List<Any?>? = null,
        parameters: Map<String, Any?>? = null,
    ): Map<String, Any?> {
        val token = parameters?.get("token") as? String
        val job = scope.async {
            val m = media(context, sourceId, isAnime)
            val combinedParams = parameters?.toMutableMap() ?: mutableMapOf()
            if (filters != null) {
                combinedParams["filters"] = filters
            }
            m.parameters = combinedParams
            val res = m.getSearchResults(query, page)
            mapOf("list" to res.animes.map { it.toMap() }, "hasNextPage" to res.hasNextPage)
        }
        if (token != null) activeRequests[token] = job
        return try {
            runBlocking { job.await() }
        } finally {
            if (token != null) activeRequests.remove(token)
        }
    }

    @JvmStatic
    fun aniyomiGetFilterList(
        context: Context,
        sourceId: String,
        isAnime: Boolean
    ): List<Map<String, Any?>> {
        val m = media(context, sourceId, isAnime)
        return if (isAnime) {
            val source = (m as? com.anymex.runtimehost.aniyomi.AnimeSourceMethods)?.source ?: return emptyList()
            val filterList = try {
                source.getFilterList()
            } catch (e: Throwable) {
                Log.e("RuntimeBridge", "Error in getFilterList (Anime) for source $sourceId: ${e.message}", e)
                return emptyList()
            }
            filterList.list.map { serializeAnimeFilter(it) }
        } else {
            val source = (m as? com.anymex.runtimehost.aniyomi.MangaSourceMethods)?.source ?: return emptyList()
            val filterList = try {
                source.getFilterList()
            } catch (e: Throwable) {
                Log.e("RuntimeBridge", "Error in getFilterList (Manga) for source $sourceId: ${e.message}", e)
                return emptyList()
            }
            filterList.list.map { serializeMangaFilter(it) }
        }
    }

    private fun serializeAnimeFilter(filter: eu.kanade.tachiyomi.animesource.model.AnimeFilter<*>): Map<String, Any?> {
        val type = when (filter) {
            is eu.kanade.tachiyomi.animesource.model.AnimeFilter.Header -> "Header"
            is eu.kanade.tachiyomi.animesource.model.AnimeFilter.Separator -> "Separator"
            is eu.kanade.tachiyomi.animesource.model.AnimeFilter.CheckBox -> "CheckBox"
            is eu.kanade.tachiyomi.animesource.model.AnimeFilter.TriState -> "TriState"
            is eu.kanade.tachiyomi.animesource.model.AnimeFilter.Select<*> -> "Select"
            is eu.kanade.tachiyomi.animesource.model.AnimeFilter.Group<*> -> "Group"
            is eu.kanade.tachiyomi.animesource.model.AnimeFilter.Sort -> "Sort"
            is eu.kanade.tachiyomi.animesource.model.AnimeFilter.Text -> "Text"
            else -> "Unknown"
        }

        val state: Any? = when (filter) {
            is eu.kanade.tachiyomi.animesource.model.AnimeFilter.Group<*> -> {
                filter.state.map { serializeAnimeFilter(it as eu.kanade.tachiyomi.animesource.model.AnimeFilter<*>) }
            }
            is eu.kanade.tachiyomi.animesource.model.AnimeFilter.Sort -> {
                mapOf("index" to filter.state?.index, "ascending" to filter.state?.ascending)
            }
            else -> filter.state
        }

        val values: List<String>? = when (filter) {
            is eu.kanade.tachiyomi.animesource.model.AnimeFilter.Select<*> -> {
                filter.values.map { it.toString() }
            }
            is eu.kanade.tachiyomi.animesource.model.AnimeFilter.Sort -> {
                filter.values.toList()
            }
            else -> null
        }

        return mapOf(
            "name" to filter.name,
            "type" to type,
            "state" to state,
            "values" to values
        )
    }

    private fun serializeMangaFilter(filter: eu.kanade.tachiyomi.source.model.Filter<*>): Map<String, Any?> {
        val type = when (filter) {
            is eu.kanade.tachiyomi.source.model.Filter.Header -> "Header"
            is eu.kanade.tachiyomi.source.model.Filter.Separator -> "Separator"
            is eu.kanade.tachiyomi.source.model.Filter.CheckBox -> "CheckBox"
            is eu.kanade.tachiyomi.source.model.Filter.TriState -> "TriState"
            is eu.kanade.tachiyomi.source.model.Filter.Select<*> -> "Select"
            is eu.kanade.tachiyomi.source.model.Filter.Group<*> -> "Group"
            is eu.kanade.tachiyomi.source.model.Filter.Sort -> "Sort"
            is eu.kanade.tachiyomi.source.model.Filter.Text -> "Text"
            else -> "Unknown"
        }

        val state: Any? = when (filter) {
            is eu.kanade.tachiyomi.source.model.Filter.Group<*> -> {
                filter.state.map { serializeMangaFilter(it as eu.kanade.tachiyomi.source.model.Filter<*>) }
            }
            is eu.kanade.tachiyomi.source.model.Filter.Sort -> {
                mapOf("index" to filter.state?.index, "ascending" to filter.state?.ascending)
            }
            else -> filter.state
        }

        val values: List<String>? = when (filter) {
            is eu.kanade.tachiyomi.source.model.Filter.Select<*> -> {
                filter.values.map { it.toString() }
            }
            is eu.kanade.tachiyomi.source.model.Filter.Sort -> {
                filter.values.toList()
            }
            else -> null
        }

        return mapOf(
            "name" to filter.name,
            "type" to type,
            "state" to state,
            "values" to values
        )
    }

    @JvmStatic
    @JvmOverloads
    fun aniyomiGetDetail(
        context: Context,
        sourceId: String,
        isAnime: Boolean,
        mediaMap: Map<String, Any?>,
        parameters: Map<String, Any?>? = null,
    ): Map<String, Any?> {
        val token = parameters?.get("token") as? String
        val job = scope.async {
            val m = media(context, sourceId, isAnime)
            m.parameters = parameters
            val rawUrl = mediaMap["url"] as? String ?: ""
            val anime = SAnime.create().apply {
                title = mediaMap["title"] as? String ?: ""
                url = normalizeMediaUrl(rawUrl, m.baseUrl)
                thumbnail_url = (mediaMap["thumbnail_url"] as? String)?.takeIf { it.isNotBlank() }?.normalizeUrl()
                description = mediaMap["description"] as? String
                artist = mediaMap["artist"] as? String
                author = mediaMap["author"] as? String
                genre = mediaMap["genre"] as? String
            }
            
            if (!isAnime && m is com.anymex.runtimehost.aniyomi.MangaSourceMethods) {
                return@async m.getRichDetailsMap(anime)
            }

            val details = m.getDetails(anime)
            var seasonsList: List<Map<String, Any?>>? = null
            val mappedEpisodes: List<Map<String, Any?>>

            if (isAnime && details.fetch_type == eu.kanade.tachiyomi.animesource.model.FetchType.Seasons) {
                val rawSeasons = try {
                    m.getSeasonList(details)
                } catch (_: Throwable) {
                    emptyList()
                }
                if (rawSeasons.isNotEmpty()) {
                    seasonsList = rawSeasons.mapIndexed { index, seasonAnime ->
                        val sNum = resolveSeasonNumber(seasonAnime, index)
                        mapOf(
                            "season_number" to sNum,
                            "title" to seasonAnime.title,
                            "url" to seasonAnime.url,
                            "cover" to seasonAnime.thumbnail_url,
                            "banner" to seasonAnime.background_url,
                            "fetch_type" to seasonAnime.fetch_type.name
                        )
                    }
                    val firstSeason = rawSeasons.first()
                    val firstSeasonNum = resolveSeasonNumber(firstSeason, 0)
                    val firstEps = resolveEpisodesForSeason(m, firstSeason, 0)
                    mappedEpisodes = firstEps.map { mapEpisodeToMap(it, firstSeasonNum) }
                } else {
                    val eps = m.getEpisodeList(anime)
                    mappedEpisodes = eps.map { mapEpisodeToMap(it) }
                }
            } else {
                val eps = if (isAnime) m.getEpisodeList(anime) else m.getChapterList(anime)
                mappedEpisodes = eps.map { mapEpisodeToMap(it) }
            }

            val result = mutableMapOf<String, Any?>(
                "title" to anime.title,
                "url" to anime.url,
                "cover" to anime.thumbnail_url,
                "artist" to details.artist,
                "author" to details.author,
                "description" to details.description,
                "genre" to details.getGenres(),
                "status" to details.status,
                "episodes" to mappedEpisodes
            )
            if (seasonsList != null) {
                result["seasons"] = seasonsList
            }
            result
        }
        if (token != null) activeRequests[token] = job
        return try {
            runBlocking { job.await() }
        } finally {
            if (token != null) activeRequests.remove(token)
        }
    }

    @JvmStatic
    @JvmOverloads
    fun getSeasonEpisodes(
        context: Context,
        sourceId: String,
        seasonMap: Map<String, Any?>,
        parameters: Map<String, Any?>? = null
    ): List<Map<String, Any?>> {
        val token = parameters?.get("token") as? String
        val job = scope.async {
            val m = media(context, sourceId, true)
            m.parameters = parameters
            val rawUrl = seasonMap["url"] as? String ?: ""
            val title = seasonMap["title"] as? String ?: ""
            val seasonNumStr = (seasonMap["seasonNumber"] ?: seasonMap["season_number"] ?: seasonMap["season"])?.toString()?.takeIf { it.isNotBlank() }
            val seasonAnime = SAnime.create().apply {
                this.title = title
                this.url = normalizeMediaUrl(rawUrl, m.baseUrl)
            }
            val resolvedSeason = seasonNumStr ?: parseSeasonFromText(title)?.toString()
            val eps = resolveEpisodesForSeason(m, seasonAnime, 0)
            eps.map { mapEpisodeToMap(it, resolvedSeason) }
        }
        if (token != null) activeRequests[token] = job
        return try {
            runBlocking { job.await() }
        } finally {
            if (token != null) activeRequests.remove(token)
        }
    }

    @JvmStatic
    @JvmOverloads
    fun aniyomiGetVideoList(
        context: Context,
        sourceId: String,
        isAnime: Boolean,
        episodeMap: Map<String, Any?>,
        parameters: Map<String, Any?>? = null,
    ): List<Map<String, Any?>> {
        val token = parameters?.get("token") as? String
        val job = scope.async {
            val m = media(context, sourceId, isAnime)
            m.parameters = parameters
            val rawEpisodeUrl = episodeMap["url"] as? String ?: ""
            val ep = SEpisode.create().apply {
                name = episodeMap["name"] as? String ?: ""
                url = normalizeMediaUrl(rawEpisodeUrl, m.baseUrl)
                episode_number = (episodeMap["episode_number"] as? Number)?.toFloat() ?: 0f
                scanlator = episodeMap["scanlator"] as? String
            }
            val httpSource = m.getHttpSource() as? AnimeHttpSource
            m.getVideoList(ep).map { videoToMap(rewriteLocalVideoUrl(sourceId, httpSource, it)) }
        }
        if (token != null) activeRequests[token] = job
        return try {
            runBlocking { job.await() }
        } finally {
            if (token != null) activeRequests.remove(token)
        }
    }

    @JvmStatic
    @JvmOverloads
    fun aniyomiGetVideoListStream(
        context: Context,
        sourceId: String,
        episodeMap: Map<String, Any?>,
        onVideoFound: (Map<String, Any?>) -> Unit,
        parameters: Map<String, Any?>? = null,
    ) {
        val token = parameters?.get("token") as? String
        val extractionJob = kotlinx.coroutines.Job()
        if (token != null) activeRequests[token] = extractionJob

        try {
            runBlocking(extractionJob + kotlinx.coroutines.Dispatchers.IO) {
                val m = media(context, sourceId, true)
                m.parameters = parameters
                val rawEpisodeUrl = episodeMap["url"] as? String ?: ""
                val ep = SEpisode.create().apply {
                    name = episodeMap["name"] as? String ?: ""
                    url = normalizeMediaUrl(rawEpisodeUrl, m.baseUrl)
                    episode_number = (episodeMap["episode_number"] as? Number)?.toFloat() ?: 0f
                    scanlator = episodeMap["scanlator"] as? String
                }
                val httpSource = m.getHttpSource() as? AnimeHttpSource
                m.getVideoListStream(ep) { video ->
                    onVideoFound(videoToMap(rewriteLocalVideoUrl(sourceId, httpSource, video)))
                }
            }
        } catch (e: Exception) {
            if (e !is kotlinx.coroutines.CancellationException) {
                Log.e("RuntimeBridge", "aniyomiGetVideoListStream error: ${e.message}")
            }
        } finally {
            if (token != null) activeRequests.remove(token)
        }
    }

    private fun rewriteLocalVideoUrl(
        sourceId: String,
        httpSource: AnimeHttpSource?,
        video: Video,
    ): Video {
        if (!video.usesHttpServer() || httpSource == null) return video
        val server = synchronized(activeHttpServers) {
            val existing = activeHttpServers[sourceId] ?: httpSource.server
            val target = existing ?: httpSource.createHttpServer()?.also {
                activeHttpServers[sourceId] = it
            }
            if (target != null && !target.isRunning()) {
                target.start()
            }
            target
        } ?: return video
        val port = server.listeningPort
        return if (server.isRunning() && port > 0) {
            video.copyHttpServer(port)
        } else {
            video
        }
    }

    @JvmStatic
    @JvmOverloads
    fun aniyomiStopHttpServer(
        context: Context,
        sourceId: String,
        isAnime: Boolean,
    ): Boolean {
        if (!isAnime) return false
        return try {
            val m = media(context, sourceId, isAnime)
            val httpSource = m.getHttpSource() as? AnimeHttpSource
            val server = activeHttpServers.remove(sourceId) ?: httpSource?.server ?: return false
            if (server.isRunning()) {
                server.stop()
                Log.d("RuntimeBridge", "Successfully stopped HTTP server for source: $sourceId")
                true
            } else {
                false
            }
        } catch (e: Exception) {
            Log.e("RuntimeBridge", "Failed to stop HTTP server for source: $sourceId", e)
            false
        }
    }

    @JvmStatic
    @JvmOverloads
    fun aniyomiGetImageBytes(
        context: Context,
        sourceId: String,
        isAnime: Boolean,
        url: String,
    ): ByteArray? {
        return try {
            val m = media(context, sourceId, isAnime)
            val httpSource = m.getHttpSource()
            val client = when (httpSource) {
                is HttpSource -> httpSource.client
                is AnimeHttpSource -> httpSource.client
                else -> Injekt.get<NetworkHelper>().client
            }
            val headers = when (httpSource) {
                is HttpSource -> httpSource.headers
                is AnimeHttpSource -> httpSource.headers
                else -> okhttp3.Headers.Builder().build()
            }
            val request = okhttp3.Request.Builder()
                .url(url)
                .headers(headers)
                .build()
            val response = client.newCall(request).execute()
            if (response.isSuccessful) {
                response.body?.bytes()
            } else {
                Log.e("RuntimeBridge", "Failed to download image: HTTP ${response.code}")
                null
            }
        } catch (e: Exception) {
            Log.e("RuntimeBridge", "Failed to get image bytes for url $url", e)
            null
        }
    }

    @JvmStatic
    @JvmOverloads
    fun aniyomiGetPageList(
        context: Context,
        sourceId: String,
        isAnime: Boolean,
        chapterMap: Map<String, Any?>,
        parameters: Map<String, Any?>? = null,
    ): List<Map<String, Any?>> {
        val token = parameters?.get("token") as? String
        val job = scope.async {
            val m = media(context, sourceId, isAnime)
            m.parameters = parameters
            val rawChapterUrl = chapterMap["url"] as? String ?: ""
            val chapter = SChapter.create().apply {
                name = chapterMap["name"] as? String ?: ""
                url = normalizeMediaUrl(rawChapterUrl, m.baseUrl)
                val rawMemo = (chapterMap["memo"] as? String)
                    ?: (chapterMap["description"] as? String)
                    ?: (chapterMap["extra"] as? String)
                if (!rawMemo.isNullOrBlank()) {
                    try {
                        memo = Json.parseToJsonElement(rawMemo) as? JsonObject
                    } catch (_: Exception) {}
                }
            }
            
            val pages = m.getPageList(chapter)
            val httpSource = m.getHttpSource() as? HttpSource

            val sourceName = httpSource?.name?.lowercase() ?: ""
            val sourceClassName = httpSource?.javaClass?.name?.lowercase() ?: ""
            val isBypassed = sourceName.contains("mangadex") ||
                    sourceClassName.contains("mangadex") ||
                    sourceId.equals("mangadex", ignoreCase = true)
            val isWhitelisted = sourceName.contains("mangafire") ||
                    sourceClassName.contains("mangafire") ||
                    sourceId.equals("mangafire", ignoreCase = true)

            val overridesClient = try {
                val networkHelper = uy.kohesive.injekt.Injekt.get<eu.kanade.tachiyomi.network.NetworkHelper>()
                httpSource?.client !== networkHelper.client
            } catch (e: Exception) {
                false
            }

            val hasCustomGetImage = if (httpSource != null) {
                try {
                    val method = httpSource.javaClass.getMethod("getImage", eu.kanade.tachiyomi.source.model.Page::class.java, kotlin.coroutines.Continuation::class.java)
                    method.declaringClass != HttpSource::class.java
                } catch (e: Exception) {
                    false
                }
            } else {
                false
            }

            val useProxy = !isBypassed && (isWhitelisted || hasCustomGetImage || overridesClient)
            Log.i("RuntimeBridge", "Source '${sourceId}': isBypassed=$isBypassed, isWhitelisted=$isWhitelisted, hasCustomGetImage=$hasCustomGetImage, overridesClient=$overridesClient -> useProxy=$useProxy")
            val proxyPort = if (useProxy) MangaImageProxy.start() else 0

            pages.map { page ->
                val imageUrl = try {
                    if (httpSource != null) {
                        httpSource.imageRequest(page).url.toString()
                    } else {
                        page.imageUrl ?: ""
                    }
                } catch (e: Exception) {
                    Log.e("RuntimeBridge", "Error getting imageRequest URL: ${e.message}", e)
                    page.imageUrl ?: ""
                }
                
                if (useProxy && proxyPort > 0) {
                    val proxyUrl = if (imageUrl.isNotEmpty() || page.url.isNotEmpty()) {
                        "http://127.0.0.1:$proxyPort/image?sourceId=${java.net.URLEncoder.encode(sourceId, "UTF-8")}&imageUrl=${java.net.URLEncoder.encode(imageUrl, "UTF-8")}&pageUrl=${java.net.URLEncoder.encode(page.url ?: "", "UTF-8")}&pageNumber=${page.index}"
                    } else {
                        imageUrl
                    }
                    mapOf(
                        "url" to proxyUrl,
                        "headers" to emptyMap<String, String>(),
                        if (page.musicKey != null) "musicKey" to page.musicKey else "musicKey" to null,
                    ).filterValues { it != null }
                } else {
                    val headersMap = try {
                        if (httpSource != null) {
                            val reqHeaders = httpSource.imageRequest(page).headers
                            val map = mutableMapOf<String, String>()
                            for (i in 0 until reqHeaders.size) {
                                map[reqHeaders.name(i)] = reqHeaders.value(i)
                            }
                            map
                        } else {
                            emptyMap()
                        }
                    } catch (e: Exception) {
                        Log.e("RuntimeBridge", "Error getting imageRequest headers: ${e.message}", e)
                        emptyMap()
                    }
                    buildMap {
                        put("url", imageUrl)
                        put("headers", headersMap)
                        page.musicKey?.let { put("musicKey", it) }
                    }
                }
            }
        }
        if (token != null) activeRequests[token] = job
        return try {
            runBlocking { job.await() }
        } finally {
            if (token != null) activeRequests.remove(token)
        }
    }

    @JvmStatic
    @JvmOverloads
    fun aniyomiGetNovelPageText(
        context: Context,
        sourceId: String,
        pageMap: Map<String, Any?>,
        parameters: Map<String, Any?>? = null,
    ): String {
        val token = parameters?.get("token") as? String
        val job = scope.async {
            val m = media(context, sourceId, false)
            m.parameters = parameters
            val index = (pageMap["index"] as? Number)?.toInt() ?: 0
            val rawUrl = pageMap["url"] as? String ?: ""
            val imageUrl = pageMap["imageUrl"] as? String
            val page = eu.kanade.tachiyomi.source.model.Page(
                index = index,
                url = normalizeMediaUrl(rawUrl, m.baseUrl),
                imageUrl = imageUrl
            )
            val mangaSource = m.getHttpSource() as? eu.kanade.tachiyomi.source.MangaSource
            mangaSource?.fetchPageText(page) ?: ""
        }
        if (token != null) activeRequests[token] = job
        return try {
            runBlocking { job.await() }
        } finally {
            if (token != null) activeRequests.remove(token)
        }
    }

    private data class PrefHandlers(
        val pref: androidx.preference.Preference,
        val click: androidx.preference.Preference.OnPreferenceClickListener?,
        val change: androidx.preference.Preference.OnPreferenceChangeListener?
    )

    private val sourcePreferences = mutableMapOf<String, MutableMap<String, PrefHandlers>>()

    @android.annotation.SuppressLint("RestrictedApi")
    fun aniyomiGetPreference(
        context: Context,
        sourceId: String,
        isAnime: Boolean,
    ): List<Map<String, Any?>> = runBlocking {
        sourcePreferences.remove(sourceId)
        
        val prefManager = androidx.preference.PreferenceManager(context)
        prefManager.sharedPreferencesName = "source_$sourceId"
        
        val screen: androidx.preference.PreferenceScreen = try {
            prefManager.createPreferenceScreen(context)
        } catch (t: Throwable) {
            android.util.Log.w("RuntimeBridge", "createPreferenceScreen failed ($t), using reflection fallback")
            try {
                val constructor = androidx.preference.PreferenceScreen::class.java.getDeclaredConstructor(
                    Context::class.java,
                    android.util.AttributeSet::class.java
                )
                constructor.isAccessible = true
                val ps = constructor.newInstance(context, null)
                try {
                    val onAttached = androidx.preference.Preference::class.java.getDeclaredMethod(
                        "onAttachedToHierarchy",
                        androidx.preference.PreferenceManager::class.java
                    )
                    onAttached.isAccessible = true
                    onAttached.invoke(ps, prefManager)
                } catch (_: Throwable) {}
                ps
            } catch (t2: Throwable) {
                android.util.Log.e("RuntimeBridge", "Failed to construct PreferenceScreen: $t2", t2)
                return@runBlocking emptyList<Map<String, Any?>>()
            }
        }
        
        try {
            media(context, sourceId, isAnime).setupPreferenceScreen(screen)
        } catch (e: com.anymex.runtimehost.aniyomi.NoPreferenceScreenException) {
            return@runBlocking emptyList<Map<String, Any?>>()
        } catch (t: Throwable) {
            android.util.Log.w("RuntimeBridge", "setupPreferenceScreen failed for source $sourceId: $t")
            if (screen.preferenceCount == 0) {
                return@runBlocking emptyList<Map<String, Any?>>()
            }
        }

        val list = mutableListOf<Map<String, Any?>>()
        val store = sourcePreferences.getOrPut(sourceId) { mutableMapOf() }

        fun walk(group: androidx.preference.PreferenceGroup) {
            for (i in 0 until group.preferenceCount) {
                val p = group.getPreference(i)
                store[p.key] = PrefHandlers(p, p.onPreferenceClickListener, p.onPreferenceChangeListener)

                val map = mutableMapOf(
                    "key" to p.key,
                    "title" to p.title?.toString(),
                    "summary" to p.summary?.toString(),
                    "enabled" to p.isEnabled,
                    "type" to when (p) {
                        is androidx.preference.ListPreference -> "list"
                        is androidx.preference.MultiSelectListPreference -> "multi_select"
                        is androidx.preference.SwitchPreferenceCompat -> "switch"
                        is androidx.preference.EditTextPreference -> "text"
                        is androidx.preference.CheckBoxPreference -> "checkbox"
                        else -> "other"
                    },
                    "value" to when (p) {
                        is androidx.preference.ListPreference -> p.value
                        is androidx.preference.MultiSelectListPreference -> p.values.toList()
                        is androidx.preference.SwitchPreferenceCompat -> p.isChecked
                        is androidx.preference.EditTextPreference -> p.text
                        is androidx.preference.CheckBoxPreference -> p.isChecked
                        else -> null
                    }
                )

                if (p is androidx.preference.ListPreference) {
                    map["entries"] = p.entries?.map { it.toString() }
                    map["entryValues"] = p.entryValues?.map { it.toString() }
                } else if (p is androidx.preference.MultiSelectListPreference) {
                    map["entries"] = p.entries?.map { it.toString() }
                    map["entryValues"] = p.entryValues?.map { it.toString() }
                }

                list += map
                if (p is androidx.preference.PreferenceCategory) walk(p)
            }
        }

        walk(screen)
        list
    }

    fun aniyomiSavePreference(
        context: Context,
        sourceId: String,
        key: String,
        action: String?,
        value: Any?,
    ): Boolean = runBlocking(Dispatchers.Main) {
        val isAnime = aniyomiIsAnimeRegistry[sourceId] ?: true
        val handler = sourcePreferences[sourceId]?.get(key) ?: return@runBlocking false
        val pref = handler.pref
        
        val actualAction = action ?: "change"

        val actualValue = if (pref is androidx.preference.MultiSelectListPreference && value is List<*>) {
            value.filterIsInstance<String>().toSet()
        } else {
            value
        }

        if (actualAction == "click") {
            handler.click?.onPreferenceClick(pref)
        } else {
            handler.change?.onPreferenceChange(pref, actualValue)
        }

        val prefs = context.getSharedPreferences("source_$sourceId", Context.MODE_PRIVATE)
        val editor = prefs.edit()

        when (pref) {
            is androidx.preference.SwitchPreferenceCompat -> {
                val b = value as Boolean
                pref.isChecked = b
                editor.putBoolean(key, b)
            }
            is androidx.preference.ListPreference -> {
                val s = value as String
                pref.value = s
                editor.putString(key, s)
            }
            is androidx.preference.EditTextPreference -> {
                val s = value as String
                pref.text = s
                editor.putString(key, s)
            }
            is androidx.preference.MultiSelectListPreference -> {
                val newSet = when (value) {
                    is List<*> -> value.filterIsInstance<String>().toSet()
                    is Set<*> -> value.filterIsInstance<String>().toSet()
                    else -> emptySet()
                }
                pref.values = newSet.toMutableSet()
                editor.putStringSet(key, newSet)
            }
            is androidx.preference.CheckBoxPreference -> {
                val b = value as Boolean
                pref.isChecked = b
                editor.putBoolean(key, b)
            }
        }
        editor.apply()

        true
    }

    fun csLoadPlugin(context: Context, path: String): Boolean {
        val file = File(path)
        if (!file.exists()) {
            Log.e(TAG, "Plugin file not found: $path")
            return false
        }
        
        return runBlocking {
            val success = PluginManager.loadPlugin(context, file)
            if (success) {
                val pluginData = PluginManager.getPluginsOnline()
                APIHolder.apis.forEach { provider ->
                    if (provider.sourcePlugin == path || provider.sourcePlugin?.contains(file.name) == true) {
                        val data = pluginData.firstOrNull { it.filePath == provider.sourcePlugin }
                        val pluginInstance = PluginManager.plugins[provider.sourcePlugin]
                        val hasSettings = (pluginInstance as? com.lagradost.cloudstream3.plugins.Plugin)?.openSettings != null
                        csPathRegistry[provider.name] = path
                        csMetadataRegistry[provider.name] = ProviderMetadata(
                            id = provider.name,
                            name = provider.name,
                            mainUrl = provider.mainUrl,
                            lang = provider.lang,
                            sourcePlugin = provider.sourcePlugin,
                            iconUrl = data?.iconUrl,
                            internalName = data?.internalName,
                            hasSettings = hasSettings,
                            hasMainPage = provider.hasMainPage
                        )
                        Log.d(TAG, "Registered CloudStream Provider: ${provider.name}")
                    }
                }
            }
            success
        }
    }

    fun csUnloadPlugin(apiName: String): Boolean {
        if (apiName.isBlank()) return false
        
        val provider = APIHolder.apis.find { it.name.equals(apiName, ignoreCase = true) }
        val internalName = provider?.sourcePlugin ?: csMetadataRegistry[apiName]?.mainUrl ?: apiName
        
        Log.i(TAG, "Attempting to unload plugin: $apiName (Internal Path/ID: $internalName)")

        val removedCount = APIHolder.apis.count { 
            it.name.equals(apiName, ignoreCase = true) || 
            (it.sourcePlugin != null && it.sourcePlugin!!.endsWith(internalName, ignoreCase = true)) 
        }

        APIHolder.apis.removeIf { 
            it.name.equals(apiName, ignoreCase = true) || 
            (it.sourcePlugin != null && it.sourcePlugin!!.endsWith(internalName, ignoreCase = true)) 
        }

        csMetadataRegistry.remove(apiName)
        
        val fileName = internalName.substringAfterLast("/")
        if (fileName.length > 3) {
            val extraRemoved = APIHolder.apis.count { it.sourcePlugin?.endsWith(fileName, ignoreCase = true) == true }
            APIHolder.apis.removeIf { it.sourcePlugin?.endsWith(fileName, ignoreCase = true) == true }
            Log.d(TAG, "Extra removal check for '$fileName' hit $extraRemoved providers")
        }

        PluginManager.unloadPlugin(internalName)
        Log.i(TAG, "Unloaded $removedCount providers for plugin: $apiName")
        return true
    }

    fun csGetRegisteredProviders(): List<Map<String, Any?>> {
        return csMetadataRegistry.values.map { provider ->
            mapOf(
                "id" to provider.name,
                "name" to provider.name,
                "url" to provider.mainUrl,
                "language" to provider.lang,
                "plugin" to (provider.sourcePlugin ?: ""),
                "iconUrl" to (provider.iconUrl ?: ""),
                "internalName" to (provider.internalName ?: provider.name),
                "itemType" to 1,
                "hasSettings" to provider.hasSettings,
                "hasMainPage" to provider.hasMainPage,
                "supportsPopular" to provider.hasMainPage,
                "supportsLatest" to provider.hasMainPage,
            )
        }
    }

    fun resolveActivity(context: Context): Activity? {
        var ctx: Context? = context
        while (ctx != null) {
            if (ctx is Activity) return ctx
            ctx = if (ctx is ContextWrapper) ctx.baseContext else null
        }
        val cached = lastKnownActivity?.get()
        if (cached is Activity) return cached
        return null
    }

    private fun isSubclassOfAppCompatActivity(cls: Class<*>): Boolean {
        var c: Class<*>? = cls
        while (c != null) {
            if (c.name == "androidx.appcompat.app.AppCompatActivity") return true
            c = c.superclass
        }
        return false
    }

    fun resolveAppCompatActivity(context: Context): androidx.appcompat.app.AppCompatActivity? {
        val act = resolveActivity(context)
        if (act != null && isSubclassOfAppCompatActivity(act.javaClass)) {
            return act as? androidx.appcompat.app.AppCompatActivity
        }
        return null
    }

    @Volatile
    private var runtimeAssetsAdded = false

    private fun ensureRuntimeAssetsAdded(context: Context) {
        if (runtimeAssetsAdded) return
        val pluginsDir = File(context.filesDir, "plugins")
        val hostApk = File(pluginsDir, "anymex_runtime_host.apk").takeIf { it.exists() }
            ?: pluginsDir.listFiles()?.firstOrNull { it.name.contains("runtime_host") && it.name.endsWith(".apk") }
            ?: return
        try {
            val addAssetPath = android.content.res.AssetManager::class.java.getMethod(
                "addAssetPath",
                String::class.java
            )
            val cookie = addAssetPath.invoke(context.assets, hostApk.absolutePath) as? Int ?: 0
            if (cookie > 0) {
                runtimeAssetsAdded = true
            }
        } catch (e: Throwable) {
            Log.e(TAG, "Failed to add runtime host assets to context", e)
        }
    }

    fun csOpenSettings(context: Context, pluginName: String): Boolean {
        val meta = csMetadataRegistry[pluginName] ?: return false
        val pluginInstance = PluginManager.plugins[meta.sourcePlugin]
        val plugin = pluginInstance as? com.lagradost.cloudstream3.plugins.Plugin ?: return false
        val openSettingsFn = plugin.openSettings ?: return false

        val act = resolveAppCompatActivity(context)
            ?: com.lagradost.cloudstream3.plugins.AppCompatActivityWrapper(resolveActivity(context) ?: context)

        com.lagradost.cloudstream3.MainActivity.activity = act
        com.lagradost.cloudstream3.MainActivity.context = act

        val hostActivity = resolveActivity(context)
        val themeTarget = hostActivity ?: act
        ensureRuntimeAssetsAdded(themeTarget)
        val themePkg = themeTarget.packageName
        val matId = themeTarget.resources.getIdentifier(
            "Theme.MaterialComponents.DayNight.NoActionBar",
            "style",
            themePkg,
        )
        val appCompatId = if (matId != 0) matId else themeTarget.resources.getIdentifier(
            "Theme.AppCompat.DayNight.NoActionBar",
            "style",
            themePkg,
        )
        if (appCompatId != 0) {
            try {
                themeTarget.setTheme(appCompatId)
            } catch (e: Throwable) {
                Log.e(TAG, "Failed to setTheme on host activity", e)
            }
        }

        try {
            openSettingsFn(act)
        } catch (e: LinkageError) {
            Log.e(TAG, "csOpenSettings linkage error for $pluginName", e)
            throw IllegalStateException("CloudStream settings require an updated Runtime Host APK: ${e.message}", e)
        } catch (e: Throwable) {
            Log.e(TAG, "csOpenSettings failed for $pluginName", e)
            throw e
        }
        return true
    }


    @JvmStatic
    @JvmOverloads
    fun csGetPopular(
        context: Context,
        apiName: String,
        page: Int,
        parameters: Map<String, Any?>? = null,
    ): Map<String, Any?> {
        val token = parameters?.get("token") as? String
        val job = scope.async {
            val provider = APIHolder.apis.find { it.name.equals(apiName, ignoreCase = true) }
                ?: return@async mapOf("list" to emptyList<Any>(), "hasNextPage" to false)
            com.anymex.runtimehost.cloudstream.CloudStreamSourceMethods(provider).getPopular(page)
        }
        if (token != null) activeRequests[token] = job
        return try {
            runBlocking { job.await() }
        } finally {
            if (token != null) activeRequests.remove(token)
        }
    }

    @JvmStatic
    @JvmOverloads
    fun csGetLatestUpdates(
        context: Context,
        apiName: String,
        page: Int,
        parameters: Map<String, Any?>? = null,
    ): Map<String, Any?> {
        val token = parameters?.get("token") as? String
        val job = scope.async {
            val provider = APIHolder.apis.find { it.name.equals(apiName, ignoreCase = true) }
                ?: return@async mapOf("list" to emptyList<Any>(), "hasNextPage" to false)
            com.anymex.runtimehost.cloudstream.CloudStreamSourceMethods(provider).getLatestUpdates(page)
        }
        if (token != null) activeRequests[token] = job
        return try {
            runBlocking { job.await() }
        } finally {
            if (token != null) activeRequests.remove(token)
        }
    }

    @JvmStatic
    fun csGetFilterList(
        context: Context,
        apiName: String,
    ): List<Map<String, Any?>> {
        val provider = APIHolder.apis.find { it.name.equals(apiName, ignoreCase = true) }
            ?: return emptyList()
        return com.anymex.runtimehost.cloudstream.CloudStreamSourceMethods(provider).getFilterList()
    }

    @JvmStatic
    @JvmOverloads
    fun csSearch(
        context: Context,
        query: String,
        apiName: String?,
        page: Int,
        parameters: Map<String, Any?>? = null,
        filters: List<Any?>? = null,
    ): Map<String, Any?> {
        val token = parameters?.get("token") as? String
        val job = scope.async {
            if (apiName != null) {
                val provider = APIHolder.apis.find { it.name.equals(apiName, ignoreCase = true) }
                    ?: return@async mapOf("list" to emptyList<Any>(), "hasNextPage" to false)
                com.anymex.runtimehost.cloudstream.CloudStreamSourceMethods(provider).search(query, page, filters)
            } else {
                val allItems = APIHolder.apis.flatMap { provider ->
                    @Suppress("UNCHECKED_CAST")
                    com.anymex.runtimehost.cloudstream.CloudStreamSourceMethods(provider)
                        .search(query, page, null)["list"] as? List<Map<String, Any?>> ?: emptyList()
                }
                mapOf("list" to allItems, "hasNextPage" to false)
            }
        }
        if (token != null) activeRequests[token] = job
        return try {
            runBlocking { job.await() }
        } finally {
            if (token != null) activeRequests.remove(token)
        }
    }

    @JvmStatic
    @JvmOverloads
    fun csGetDetail(
        context: Context,
        apiName: String,
        url: String,
        parameters: Map<String, Any?>? = null,
    ): Map<String, Any?> {
        val token = parameters?.get("token") as? String
        val job = scope.async {
            try {
                val provider = APIHolder.apis.find { it.name.equals(apiName, ignoreCase = true) }
                    ?: return@async mapOf("title" to null, "url" to url, "error" to "Provider not found")
                com.anymex.runtimehost.cloudstream.CloudStreamSourceMethods(provider).getDetails(url) ?: emptyMap()
            } catch (e: Exception) {
                Log.e(TAG, "csGetDetail failed: ${e.message}")
                mapOf("title" to null, "url" to url, "error" to e.message)
            }
        }
        if (token != null) activeRequests[token] = job
        return try {
            runBlocking { job.await() }
        } finally {
            if (token != null) activeRequests.remove(token)
        }
    }

    @JvmStatic
    @JvmOverloads
    fun csGetVideoList(
        context: Context,
        apiName: String,
        url: String,
        parameters: Map<String, Any?>? = null,
    ): List<Map<String, Any?>> {
        val token = parameters?.get("token") as? String
        val job = scope.async {
            val provider = APIHolder.apis.find { it.name.equals(apiName, ignoreCase = true) }
                ?: throw IllegalArgumentException("Provider '$apiName' not found")
            com.anymex.runtimehost.cloudstream.CloudStreamSourceMethods(provider).loadLinks(url)
        }
        if (token != null) activeRequests[token] = job
        return try {
            runBlocking { job.await() }
        } finally {
            if (token != null) activeRequests.remove(token)
        }
    }

    @JvmStatic
    @JvmOverloads
    fun csGetVideoListStream(
        context: Context,
        apiName: String,
        url: String,
        onLinkFound: (Map<String, Any?>) -> Unit,
        parameters: Map<String, Any?>? = null,
    ) {
        val token = parameters?.get("token") as? String
        val extractionJob = kotlinx.coroutines.Job()
        if (token != null) activeRequests[token] = extractionJob

        try {
            runBlocking(extractionJob + kotlinx.coroutines.Dispatchers.IO) {
                val provider = APIHolder.apis.find { it.name.equals(apiName, ignoreCase = true) }
                    ?: throw IllegalArgumentException("Provider '$apiName' not found")
                
                com.anymex.runtimehost.cloudstream.CloudStreamSourceMethods(provider)
                    .loadLinksStream(url, onLinkFound)
            }
        } catch (e: Exception) {
            if (e !is kotlinx.coroutines.CancellationException) {
                Log.e("RuntimeBridge", "Extraction error: ${e.message}")
            }
        } finally {
            if (token != null) activeRequests.remove(token)
        }
        
        System.gc()
    }

    @JvmStatic
    @JvmOverloads
    fun kotatsuLoadExtensions(context: Context, folderPath: String?): List<Map<String, Any?>> {
        return runBlocking {
            com.anymex.runtimehost.kotatsu.KotatsuExtensionLoader.loadExtensions(context, folderPath)
        }
    }

    @JvmStatic
    @JvmOverloads
    fun kotatsuGetPopular(context: Context, sourceId: String, page: Int): Map<String, Any?> {
        return runBlocking {
            com.anymex.runtimehost.kotatsu.KotatsuExtensionLoader.getPopular(sourceId, page)
        }
    }

    @JvmStatic
    @JvmOverloads
    fun kotatsuGetLatestUpdates(context: Context, sourceId: String, page: Int): Map<String, Any?> {
        return runBlocking {
            com.anymex.runtimehost.kotatsu.KotatsuExtensionLoader.getLatestUpdates(sourceId, page)
        }
    }

    @JvmStatic
    @JvmOverloads
    fun kotatsuSearch(context: Context, sourceId: String, query: String, page: Int): Map<String, Any?> {
        return runBlocking {
            com.anymex.runtimehost.kotatsu.KotatsuExtensionLoader.search(sourceId, query, page)
        }
    }

    @JvmStatic
    @JvmOverloads
    fun kotatsuGetDetail(context: Context, sourceId: String, url: String, title: String, cover: String): Map<String, Any?> {
        return runBlocking {
            com.anymex.runtimehost.kotatsu.KotatsuExtensionLoader.getDetails(sourceId, url, title, cover)
        }
    }

    @JvmStatic
    @JvmOverloads
    fun kotatsuGetPageList(context: Context, sourceId: String, url: String, name: String): List<Map<String, Any?>> {
        return runBlocking {
            com.anymex.runtimehost.kotatsu.KotatsuExtensionLoader.getPageList(sourceId, url, name)
        }
    }

    private fun extensionManager(context: Context): AniyomiExtensionManager {
        if (extensionManager == null) initialize(context)
        return extensionManager!!
    }

    private val sourceMethodsCache = java.util.concurrent.ConcurrentHashMap<String, AniyomiSourceMethods>()

    private fun media(context: Context, sourceId: String, isAnime: Boolean): AniyomiSourceMethods {
        val key = "$sourceId-$isAnime"
        var methods = sourceMethodsCache[key]
        if (methods == null) {
            methods = if (isAnime) AnimeSourceMethods(sourceId) else MangaSourceMethods(sourceId)
            sourceMethodsCache[key] = methods
        }
        return methods
    }

    private fun okhttp3.Headers?.toMap(): Map<String, String> = this?.names()?.associateWith { name -> get(name).orEmpty() }.orEmpty()

    private fun SAnime.toMap(): Map<String, Any?> = mapOf(
        "url" to url,
        "title" to title,
        "artist" to artist,
        "author" to author,
        "description" to description,
        "genre" to getGenres(),
        "status" to status,
        "thumbnail_url" to thumbnail_url,
        "background_url" to background_url,
        "update_strategy" to update_strategy.name,
        "fetch_type" to fetch_type.name,
        "season_number" to season_number,
        "initialized" to initialized
    )

    private fun videoToMap(it: Video): Map<String, Any?> = mapOf(
        "title" to it.videoTitle,
        "url" to it.videoUrl,
        "quality" to (it.videoTitle.takeIf { t -> t.isNotBlank() } ?: it.resolution?.let { "${it}p" } ?: "Default"),
        "resolution" to it.resolution,
        "bitrate" to it.bitrate,
        "headers" to it.headers?.toMap(),
        "preferred" to it.preferred,
        "subtitles" to it.subtitleTracks.map { t -> mapOf("file" to t.url, "label" to t.lang) },
        "audios" to it.audioTracks.map { t -> mapOf("file" to t.url, "label" to t.lang) },
        "timestamps" to it.timestamps.map { ts ->
            mapOf(
                "start" to ts.start,
                "end" to ts.end,
                "name" to ts.name,
                "type" to ts.type.name
            )
        },
        "mpvArgs" to it.mpvArgs.toMap(),
        "ffmpegStreamArgs" to it.ffmpegStreamArgs.toMap(),
        "ffmpegVideoArgs" to it.ffmpegVideoArgs.toMap(),
        "internalData" to it.internalData,
        "initialized" to it.initialized
    )

    private suspend fun resolveEpisodesForSeason(
        m: com.anymex.runtimehost.aniyomi.AniyomiSourceMethods,
        seasonAnime: SAnime,
        depth: Int
    ): List<eu.kanade.tachiyomi.animesource.model.SEpisode> {
        if (depth >= 3) return emptyList()
        if (seasonAnime.fetch_type == eu.kanade.tachiyomi.animesource.model.FetchType.Seasons) {
            val nested = try { m.getSeasonList(seasonAnime) } catch (_: Throwable) { emptyList() }
            if (nested.isNotEmpty()) {
                return resolveEpisodesForSeason(m, nested.first(), depth + 1)
            }
        }
        return try {
            m.getEpisodeList(seasonAnime)
        } catch (_: Throwable) {
            val nested = try { m.getSeasonList(seasonAnime) } catch (_: Throwable) { emptyList() }
            if (nested.isNotEmpty()) resolveEpisodesForSeason(m, nested.first(), depth + 1) else emptyList()
        }
    }

    private fun resolveSeasonNumber(seasonAnime: SAnime, index: Int): String {
        val sn = seasonAnime.season_number
        if (sn >= 0.0) {
            return if (sn == sn.toInt().toDouble()) sn.toInt().toString() else sn.toString()
        }
        return parseSeasonFromText(seasonAnime.title)?.toString() ?: (index + 1).toString()
    }

    private fun mapEpisodeToMap(
        it: eu.kanade.tachiyomi.animesource.model.SEpisode,
        defaultSeason: String? = null
    ): Map<String, Any?> {
        val parsed = parseEpisodeInfoFromName(it.name)
        val seasonNum = parsed.second?.toString()
            ?: parseSeasonFromText(it.scanlator)?.toString()
            ?: defaultSeason
        val epNum = if (it.episode_number != -1f) {
            it.episode_number
        } else if (parsed.first >= 0f) {
            parsed.first
        } else if (it.name.contains("oneshot", ignoreCase = true)) {
            1f
        } else {
            -1f
        }
        return mapOf(
            "name" to it.name,
            "url" to it.url,
            "date_upload" to it.date_upload,
            "episode_number" to epNum,
            "season" to seasonNum,
            "scanlator" to it.scanlator,
            "description" to it.summary?.takeIf { s -> s.isNotBlank() },
            "memo" to it.summary?.takeIf { s -> s.isNotBlank() },
            "thumbnail" to it.preview_url?.takeIf { url -> url.isNotBlank() },
            "filler" to it.fillermark
        )
    }

    private fun parseSeasonFromText(text: String?): Int? {
        if (text.isNullOrBlank()) return null
        val sRegex = Regex("""(?i)\b(?:s|season)\s*(\d+)\b""")
        sRegex.find(text)?.groupValues?.get(1)?.toIntOrNull()?.let { return it }
        val ordRegex = Regex("""(?i)\b(\d+)(?:st|nd|rd|th)\s+season\b""")
        return ordRegex.find(text)?.groupValues?.get(1)?.toIntOrNull()
    }

    private fun parseEpisodeInfoFromName(name: String): Pair<Float, Int?> {
        val seasonRegex = Regex("""(?i)\b(?:s|season)\s*(\d+)""")
        val seasonMatch = seasonRegex.find(name)
        val season = seasonMatch?.groupValues?.get(1)?.toIntOrNull() ?: parseSeasonFromText(name)

        val cleanName = if (seasonMatch != null) name.replace(seasonMatch.value, "") else name

        val prefixRegex = Regex("""(?i)(?:chapter|ch\.|ch|ep\.|ep|episode|e)\s*(\d+(\.\d+)?)""")
        val prefixMatch = prefixRegex.find(cleanName)
        if (prefixMatch != null) {
            val epVal = prefixMatch.groupValues[1].toFloatOrNull() ?: -1f
            return Pair(epVal, season)
        }

        val fallbackRegex = Regex("""(\d+(\.\d+)?)""")
        val epVal = fallbackRegex.find(cleanName)?.groupValues?.get(1)?.toFloatOrNull() ?: -1f
        return Pair(epVal, season)
    }

    @JvmStatic
    fun aniyomiResolveUrl(
        context: Context,
        sourceId: String,
        isAnime: Boolean,
        url: String,
    ): Map<String, Any?>? {
        val m = media(context, sourceId, isAnime)
        val src = m.getHttpSource() ?: return null
        return runBlocking {
            if (src is eu.kanade.tachiyomi.source.ResolvableSource && src.isResolvable(url)) {
                when (val res = src.resolve(url)) {
                    is eu.kanade.tachiyomi.source.ResolvableSource.Resource.Manga -> {
                        val map = if (m is com.anymex.runtimehost.aniyomi.MangaSourceMethods) {
                            m.run { res.manga.toRichMap() }.toMutableMap()
                        } else {
                            mutableMapOf<String, Any?>(
                                "title" to res.manga.title,
                                "url" to res.manga.url,
                                "cover" to res.manga.thumbnail_url,
                            )
                        }
                        if (res.chapter != null) {
                            map["episodes"] = listOf(
                                mapOf(
                                    "name" to res.chapter.name,
                                    "url" to res.chapter.url,
                                    "episode_number" to res.chapter.chapter_number,
                                    "scanlator" to res.chapter.scanlator,
                                )
                            )
                        }
                        map
                    }
                }
            } else if (src is eu.kanade.tachiyomi.source.online.ResolvableSource) {
                @Suppress("DEPRECATION")
                when (src.getUriType(url)) {
                    eu.kanade.tachiyomi.source.online.UriType.Manga -> {
                        src.getManga(url)?.let { manga ->
                            if (m is com.anymex.runtimehost.aniyomi.MangaSourceMethods) {
                                m.run { manga.toRichMap() }
                            } else {
                                mapOf("title" to manga.title, "url" to manga.url, "cover" to manga.thumbnail_url)
                            }
                        }
                    }
                    eu.kanade.tachiyomi.source.online.UriType.Chapter -> {
                        src.getChapter(url)?.let { ch ->
                            mapOf(
                                "title" to ch.name,
                                "url" to ch.url,
                                "episodes" to listOf(
                                    mapOf(
                                        "name" to ch.name,
                                        "url" to ch.url,
                                        "episode_number" to ch.chapter_number,
                                    )
                                )
                            )
                        }
                    }
                    else -> null
                }
            } else {
                null
            }
        }
    }

    @JvmStatic
    @JvmOverloads
    fun shosetsuLoadExtension(id: String, luaCode: String, libDir: String? = null): Map<String, Any?> =
        com.anymex.shared.shosetsu.ShosetsuManager.loadExtension(id, luaCode, libDir)

    @JvmStatic
    fun shosetsuUnloadExtension(id: String) =
        com.anymex.shared.shosetsu.ShosetsuManager.unloadExtension(id)

    @JvmStatic
    fun shosetsuGetListing(id: String, listingIndex: Int, page: Int): Map<String, Any?> =
        runBlocking { com.anymex.shared.shosetsu.ShosetsuManager.getListing(id, listingIndex, page) }

    @JvmStatic
    fun shosetsuSearch(id: String, query: String, page: Int): Map<String, Any?> =
        runBlocking { com.anymex.shared.shosetsu.ShosetsuManager.search(id, query, page) }

    @JvmStatic
    fun shosetsuGetDetail(id: String, url: String): Map<String, Any?> =
        runBlocking { com.anymex.shared.shosetsu.ShosetsuManager.getDetail(id, url) }

    @JvmStatic
    fun shosetsuGetPassage(id: String, chapterUrl: String): String =
        runBlocking { com.anymex.shared.shosetsu.ShosetsuManager.getPassage(id, chapterUrl) }

    @JvmStatic
    @JvmOverloads
    fun ireaderLoadExtension(
        context: Context,
        id: String,
        path: String,
        className: String = com.anymex.shared.ireader.IReaderHost.DEFAULT_CLASS,
    ): Map<String, Any?> {
        com.anymex.shared.ireader.IReaderHost.configure(
            clientProvider = { Injekt.get<NetworkHelper>().client },
            uaProvider = { NetworkHelper.defaultUserAgentProvider() },
            prefsDir = File(context.filesDir, "ireader_prefs"),
        )
        val optDir = File(context.codeCacheDir, "ireader_opt").apply { mkdirs() }
        val file = File(path)
        file.setReadOnly()
        val parentLoader = RuntimeBridge::class.java.classLoader ?: context.classLoader
        val loader = object : dalvik.system.DexClassLoader(file.absolutePath, optDir.absolutePath, null, parentLoader) {
            private val parentPrefixes = listOf(
                "java.", "javax.", "android.", "androidx.", "kotlin.", "kotlinx.",
                "ireader.", "io.ktor.", "com.fleeksoft.", "co.touchlab.kermit.",
                "org.slf4j.", "okhttp3.", "okio.", "com.google.gson.",
            )
            override fun loadClass(name: String?, resolve: Boolean): Class<*> {
                if (name == null) throw ClassNotFoundException("null")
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
        return com.anymex.shared.ireader.IReaderHost.loadFromClassLoader(id, loader, className)
    }

    @JvmStatic
    fun ireaderUnloadExtension(id: String) =
        com.anymex.shared.ireader.IReaderHost.unload(id)

    @JvmStatic
    fun ireaderGetListing(id: String, latest: Boolean, page: Int): Map<String, Any?> =
        runBlocking { com.anymex.shared.ireader.IReaderHost.getListing(id, latest, page) }

    @JvmStatic
    fun ireaderSearch(id: String, query: String, page: Int): Map<String, Any?> =
        runBlocking { com.anymex.shared.ireader.IReaderHost.search(id, query, page) }

    @JvmStatic
    @JvmOverloads
    fun ireaderGetDetail(id: String, key: String, title: String = ""): Map<String, Any?> =
        runBlocking { com.anymex.shared.ireader.IReaderHost.getDetail(id, key, title) }

    @JvmStatic
    @JvmOverloads
    fun ireaderGetChapterText(id: String, chapterKey: String, chapterName: String = ""): String =
        runBlocking { com.anymex.shared.ireader.IReaderHost.getChapterText(id, chapterKey, chapterName) }
}
