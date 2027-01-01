package com.anymex.desktop

import android.app.Application
import android.content.Context
import eu.kanade.tachiyomi.animesource.AnimeSource
import eu.kanade.tachiyomi.animesource.AnimeCatalogueSource
import eu.kanade.tachiyomi.animesource.AnimeSourceFactory
import eu.kanade.tachiyomi.animesource.ConfigurableAnimeSource
import eu.kanade.tachiyomi.animesource.model.*
import eu.kanade.tachiyomi.source.MangaSource
import eu.kanade.tachiyomi.source.CatalogueSource
import eu.kanade.tachiyomi.source.SourceFactory
import eu.kanade.tachiyomi.source.ConfigurableSource
import eu.kanade.tachiyomi.source.model.*
import eu.kanade.tachiyomi.network.NetworkHelper
import eu.kanade.tachiyomi.util.lang.awaitSingle
import eu.kanade.tachiyomi.PreferenceScreen as EuPreferenceScreen
import androidx.preference.*
import kotlinx.coroutines.runBlocking
import kotlinx.serialization.json.Json
import uy.kohesive.injekt.Injekt
import uy.kohesive.injekt.api.addSingletonFactory
import uy.kohesive.injekt.api.get
import java.io.File
import java.net.URLClassLoader
import java.util.zip.ZipFile
import com.google.gson.Gson
import com.google.gson.JsonArray
import com.google.gson.JsonElement
import com.google.gson.JsonObject
import com.google.gson.JsonPrimitive
import kotlinx.coroutines.*
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import java.util.concurrent.ConcurrentHashMap
import tachiyomi.core.util.lang.awaitSingle
import okhttp3.Protocol
import kotlinx.coroutines.asContextElement

object DesktopExtensionLoader {
    private val gson = Gson()
    val loadedAnimeSources = ConcurrentHashMap<String, AnimeSource>()
    val loadedMangaSources = ConcurrentHashMap<String, MangaSource>()
    private val classLoaders = ConcurrentHashMap<String, URLClassLoader>()
    private var initialized = false

    private data class PrefHandlers(
        val pref: Preference,
        val click: Preference.OnPreferenceClickListener?,
        val change: Preference.OnPreferenceChangeListener?
    )
    private val sourcePreferences = ConcurrentHashMap<String, ConcurrentHashMap<String, PrefHandlers>>()
    private val sourceLocks = ConcurrentHashMap<String, Mutex>()

    suspend fun <T> withSourceLock(sourceId: String?, block: suspend () -> T): T {
        if (sourceId.isNullOrEmpty()) return block()
        return sourceLocks.getOrPut(sourceId) { Mutex() }.withLock { block() }
    }

    fun handleRequest(requestJson: String): String {
        return try {
            val request = gson.fromJson(requestJson, JsonObject::class.java)
            val method = request.get("method")?.let { if (it.isJsonPrimitive) it.asString else null }
                ?: return createErrorEnvelope("Missing method", null)
            val methodArgs = request.getAsJsonObject("args") ?: JsonObject()
            val resultData = runBlocking {
                executeMethod(method, methodArgs, null)
            }
            createSuccessEnvelope(resultData)
        } catch (e: Throwable) {
            createErrorEnvelope(e.message ?: e.javaClass.simpleName, e.stackTraceToString())
        }
    }

    fun createSuccessEnvelope(data: Any?): String {
        val envelope = JsonObject()
        envelope.addProperty("success", true)
        val decoded = if (data is String) {
            try { gson.fromJson(data, JsonElement::class.java) } catch (_: Exception) { JsonPrimitive(data) }
        } else {
            gson.toJsonTree(data)
        }
        envelope.add("data", decoded)
        return gson.toJson(envelope)
    }

    fun createErrorEnvelope(error: String, trace: String?): String {
        val envelope = JsonObject()
        envelope.addProperty("success", false)
        envelope.addProperty("error", error)
        if (trace != null) {
            envelope.addProperty("trace", trace)
        }
        return gson.toJson(envelope)
    }

    suspend fun executeMethod(
        method: String,
        methodArgs: JsonObject,
        onPartialResponse: ((Any?) -> Unit)? = null
    ): Any? {
        val sourceId = methodArgs.get("sourceId")?.let { if (it.isJsonPrimitive) it.asString else null }
        return withSourceLock(sourceId) {
            executeMethodInternal(method, methodArgs, onPartialResponse)
        }
    }

    private suspend fun executeMethodInternal(
        method: String,
        methodArgs: JsonObject,
        onPartialResponse: ((Any?) -> Unit)? = null
    ): Any? {
        fun getSafeString(key: String): String =
            methodArgs.get(key)?.let { if (it.isJsonPrimitive) it.asString else "" } ?: ""

        fun getSafeInt(key: String, default: Int): Int =
            methodArgs.get(key)?.let { if (it.isJsonPrimitive && it.asJsonPrimitive.isNumber) it.asInt else default } ?: default

        fun getSafeBoolean(key: String, default: Boolean): Boolean =
            methodArgs.get(key)?.let { if (it.isJsonPrimitive && it.asJsonPrimitive.isBoolean) it.asBoolean else default } ?: default

        return when (method) {
            "convertApk" -> {
                val apkPath = getSafeString("apkPath")
                val outJarPath = getSafeString("outJarPath")
                ApkConverter.convertApkToJar(apkPath, outJarPath)
                mapOf("success" to true, "outJarPath" to outJarPath)
            }
            "convertCs3" -> {
                val cs3Path = getSafeString("cs3Path")
                val outJarPath = getSafeString("outJarPath")
                ApkConverter.convertCs3ToJar(cs3Path, outJarPath)
                mapOf("success" to true, "outJarPath" to outJarPath)
            }
            "dex2jar" -> {
                val dexPath = getSafeString("dexPath")
                val outJarPath = getSafeString("outJarPath")
                val dexFile = File(dexPath)
                val outJar = File(outJarPath)
                outJar.parentFile?.mkdirs()
                PackageTools.dex2jar(dexFile, outJar)
                com.anymex.desktop.util.BytecodeEditor.fixInterfaceMethodRefsInJar(outJar.toPath())
                mapOf("success" to true, "outJarPath" to outJarPath)
            }
            "loadExtensions", "getInstalledNovelExtensions" -> {
                val path = if (methodArgs.has("folderPath")) getSafeString("folderPath") else getSafeString("path")
                AniyomiSourceMethods.loadExtensions(path)
            }
            "getPopular" -> {
                val sourceId = getSafeString("sourceId")
                val page = getSafeInt("page", 1)
                val isAnime = getSafeBoolean("isAnime", true)
                AniyomiSourceMethods.fetchPopular(sourceId, page, isAnime)
            }
            "getLatestUpdates" -> {
                val sourceId = getSafeString("sourceId")
                val page = getSafeInt("page", 1)
                val isAnime = getSafeBoolean("isAnime", true)
                AniyomiSourceMethods.fetchLatestUpdates(sourceId, page, isAnime)
            }
            "search" -> {
                val sourceId = getSafeString("sourceId")
                val query = getSafeString("query")
                val page = getSafeInt("page", 1)
                val isAnime = getSafeBoolean("isAnime", true)
                val filters = methodArgs.getAsJsonArray("filters")
                AniyomiSourceMethods.search(sourceId, query, page, isAnime, filters)
            }
            "getDetail" -> {
                val sourceId = getSafeString("sourceId")
                val media = methodArgs.getAsJsonObject("media") ?: JsonObject()
                val url = media.get("url")?.let { if (it.isJsonPrimitive) it.asString else "" } ?: ""
                val title = media.get("title")?.let { if (it.isJsonPrimitive) it.asString else "" } ?: ""
                val cover = media.get("thumbnail_url")?.let { if (it.isJsonPrimitive) it.asString else "" } ?: ""
                val memo = media.get("memo")?.let { if (it.isJsonPrimitive) it.asString else it.toString() }
                    ?: media.get("description")?.let { if (it.isJsonPrimitive) it.asString else it.toString() }
                val isAnime = getSafeBoolean("isAnime", true)
                AniyomiSourceMethods.fetchDetails(sourceId, url, title, cover, isAnime, memo)
            }
            "getSeasonEpisodes" -> {
                val sourceId = getSafeString("sourceId")
                val season = methodArgs.getAsJsonObject("season") ?: JsonObject()
                val url = season.get("url")?.let { if (it.isJsonPrimitive) it.asString else "" } ?: ""
                val title = season.get("title")?.let { if (it.isJsonPrimitive) it.asString else "" } ?: ""
                val seasonNum = (season.get("seasonNumber") ?: season.get("season_number") ?: season.get("season"))
                    ?.let { if (it.isJsonPrimitive) it.asString else "" } ?: ""
                AniyomiSourceMethods.fetchSeasonEpisodes(sourceId, url, title, seasonNum)
            }
            "getVideoList" -> {
                val sourceId = getSafeString("sourceId")
                val episode = methodArgs.getAsJsonObject("episode") ?: JsonObject()
                val url = episode.get("url")?.let { if (it.isJsonPrimitive) it.asString else "" } ?: ""
                val name = episode.get("name")?.let { if (it.isJsonPrimitive) it.asString else "" } ?: ""
                AniyomiSourceMethods.fetchVideoList(sourceId, url, name)
            }
            "getVideoListStream", "aniyomiGetVideoListStream" -> {
                val sourceId = getSafeString("sourceId")
                val episode = methodArgs.getAsJsonObject("episode") ?: JsonObject()
                val url = episode.get("url")?.let { if (it.isJsonPrimitive) it.asString else "" } ?: ""
                val name = episode.get("name")?.let { if (it.isJsonPrimitive) it.asString else "" } ?: ""
                if (onPartialResponse == null) {
                    AniyomiSourceMethods.fetchVideoList(sourceId, url, name)
                } else {
                    AniyomiSourceMethods.fetchVideoListStream(sourceId, url, name) { videoJson ->
                        onPartialResponse.invoke(videoJson)
                    }
                    "completed"
                }
            }
            "getPageList" -> {
                val sourceId = getSafeString("sourceId")
                val episode = methodArgs.getAsJsonObject("episode") ?: JsonObject()
                val url = episode.get("url")?.let { if (it.isJsonPrimitive) it.asString else "" } ?: ""
                val name = episode.get("name")?.let { if (it.isJsonPrimitive) it.asString else "" } ?: ""
                val memo = episode.get("memo")?.let { if (it.isJsonPrimitive) it.asString else it.toString() }
                    ?: episode.get("description")?.let { if (it.isJsonPrimitive) it.asString else it.toString() }
                AniyomiSourceMethods.fetchPageList(sourceId, url, name, memo)
            }
            "getNovelPageText" -> {
                val sourceId = getSafeString("sourceId")
                val page = methodArgs.getAsJsonObject("page") ?: JsonObject()
                val url = page.get("url")?.let { if (it.isJsonPrimitive) it.asString else "" } ?: ""
                val imageUrl = page.get("imageUrl")?.let { if (it.isJsonPrimitive) it.asString else null }
                val index = page.get("index")?.let { if (it.isJsonPrimitive && it.asJsonPrimitive.isNumber) it.asInt else 0 } ?: 0
                AniyomiSourceMethods.fetchNovelPageText(sourceId, url, imageUrl, index)
            }
            "stopHttpServer" -> {
                val sourceId = getSafeString("sourceId")
                val isAnime = getSafeBoolean("isAnime", true)
                AniyomiSourceMethods.stopHttpServer(sourceId, isAnime)
                "null"
            }
            "unloadExtension" -> {
                val sourceId = getSafeString("sourceId")
                sourceLocks.remove(sourceId)
                AniyomiSourceMethods.unloadExtension(sourceId)
                "null"
            }
            "getFilterList" -> {
                val sourceId = getSafeString("sourceId")
                val isAnime = getSafeBoolean("isAnime", true)
                AniyomiSourceMethods.getFilterList(sourceId, isAnime)
            }
            "aniyomiGetPreferences" -> {
                val sourceId = getSafeString("sourceId")
                val isAnime = getSafeBoolean("isAnime", true)
                AniyomiSourceMethods.getPreferences(sourceId, isAnime)
            }
            "aniyomiSavePreference" -> {
                val sourceId = getSafeString("sourceId")
                val key = getSafeString("key")
                val value = methodArgs.get("value")
                val isAnime = getSafeBoolean("isAnime", true)
                val actualValue: Any? = if (value == null || value.isJsonNull) {
                    null
                } else if (value.isJsonPrimitive) {
                    val p = value.asJsonPrimitive
                    when {
                        p.isBoolean -> p.asBoolean
                        p.isNumber -> {
                            val n = p.asNumber
                            if (n.toDouble() == n.toInt().toDouble()) n.toInt() else n.toDouble()
                        }
                        else -> p.asString
                    }
                } else if (value.isJsonArray) {
                    value.asJsonArray.map { it.asString }.toSet()
                } else {
                    value.toString()
                }
                val result = AniyomiSourceMethods.savePreference(sourceId, key, actualValue, isAnime)
                if (result == "success") "true" else "false"
            }
            "resolveUrl" -> {
                val sourceId = getSafeString("sourceId")
                val url = getSafeString("url")
                AniyomiSourceMethods.resolveUrl(sourceId, url)
            }
            "csLoadExtensions" -> {
                val path = getSafeString("folderPath")
                com.anymex.desktop.cloudstream.CloudStreamExtensionLoader.loadExtensions(path)
            }
            "shosetsuLoadExtension" -> {
                val id = getSafeString("id")
                val luaCode = getSafeString("luaCode")
                val libDir = methodArgs.get("libDir")?.let { if (it.isJsonPrimitive) it.asString else null }
                com.anymex.shared.shosetsu.ShosetsuManager.loadExtension(id, luaCode, libDir)
            }
            "shosetsuUnloadExtension" -> {
                val id = getSafeString("id")
                com.anymex.shared.shosetsu.ShosetsuManager.unloadExtension(id)
                "null"
            }
            "shosetsuGetListing" -> {
                val id = getSafeString("id")
                val listingIndex = getSafeInt("listingIndex", 0)
                val page = getSafeInt("page", 1)
                com.anymex.shared.shosetsu.ShosetsuManager.getListing(id, listingIndex, page)
            }
            "shosetsuSearch" -> {
                val id = getSafeString("id")
                val query = getSafeString("query")
                val page = getSafeInt("page", 1)
                com.anymex.shared.shosetsu.ShosetsuManager.search(id, query, page)
            }
            "shosetsuGetDetail" -> {
                val id = getSafeString("id")
                val url = getSafeString("url")
                com.anymex.shared.shosetsu.ShosetsuManager.getDetail(id, url)
            }
            "shosetsuGetPassage" -> {
                val id = getSafeString("id")
                val chapterUrl = getSafeString("chapterUrl")
                com.anymex.shared.shosetsu.ShosetsuManager.getPassage(id, chapterUrl)
            }
            "ireaderLoadExtension" -> {
                val id = getSafeString("id")
                val path = getSafeString("path")
                val className = getSafeString("className").ifEmpty { com.anymex.shared.ireader.IReaderHost.DEFAULT_CLASS }
                com.anymex.shared.ireader.IReaderHost.configure(
                    clientProvider = { uy.kohesive.injekt.Injekt.get<NetworkHelper>().client },
                    uaProvider = { NetworkHelper.defaultUserAgentProvider() },
                )
                com.anymex.shared.ireader.IReaderHost.loadFromJar(id, path, className)
            }
            "ireaderUnloadExtension" -> {
                val id = getSafeString("id")
                com.anymex.shared.ireader.IReaderHost.unload(id)
                "null"
            }
            "ireaderGetListing" -> {
                val id = getSafeString("id")
                val latest = methodArgs.get("latest")?.let { if (it.isJsonPrimitive) it.asBoolean else false } ?: false
                val page = getSafeInt("page", 1)
                com.anymex.shared.ireader.IReaderHost.getListing(id, latest, page)
            }
            "ireaderSearch" -> {
                val id = getSafeString("id")
                val query = getSafeString("query")
                val page = getSafeInt("page", 1)
                com.anymex.shared.ireader.IReaderHost.search(id, query, page)
            }
            "ireaderGetDetail" -> {
                val id = getSafeString("id")
                val key = getSafeString("key")
                val title = getSafeString("title")
                com.anymex.shared.ireader.IReaderHost.getDetail(id, key, title)
            }
            "ireaderGetChapterText" -> {
                val id = getSafeString("id")
                val chapterKey = getSafeString("chapterKey")
                val chapterName = getSafeString("chapterName")
                com.anymex.shared.ireader.IReaderHost.getChapterText(id, chapterKey, chapterName)
            }
            "csSearch" -> {
                val sourceId = getSafeString("sourceId")
                val query = getSafeString("query")
                val page = getSafeInt("page", 1)
                com.anymex.desktop.cloudstream.CloudStreamExtensionLoader.search(sourceId, query, page)
            }
            "cs3Request" -> {
                val requestJson = getSafeString("requestJson")
                val timeoutSec = getSafeInt("timeoutSeconds", 120).toLong()
                com.anymex.desktop.cloudstream.Cs3IsolatedHost.request(requestJson, timeoutSec)
            }
            "cs3PollEvents" -> {
                com.anymex.desktop.cloudstream.Cs3IsolatedHost.pollEvents()
            }
            "csGetDetail" -> {
                val sourceId = getSafeString("sourceId")
                val url = methodArgs.get("url")?.let { if (it.isJsonPrimitive) it.asString else "" } ?: ""
                com.anymex.desktop.cloudstream.CloudStreamExtensionLoader.fetchDetails(sourceId, url)
            }
            "csGetVideoList" -> {
                val sourceId = getSafeString("sourceId")
                val url = methodArgs.get("url")?.let { if (it.isJsonPrimitive) it.asString else "" } ?: ""
                com.anymex.desktop.cloudstream.CloudStreamExtensionLoader.fetchVideoList(sourceId, url)
            }
            "csGetVideoListStream" -> {
                val sourceId = getSafeString("sourceId")
                val url = methodArgs.get("url")?.let { if (it.isJsonPrimitive) it.asString else "" } ?: ""
                if (onPartialResponse == null) {
                    com.anymex.desktop.cloudstream.CloudStreamExtensionLoader.fetchVideoList(sourceId, url)
                } else {
                    com.anymex.desktop.cloudstream.CloudStreamExtensionLoader.fetchVideoListStream(sourceId, url) { linkJson ->
                        onPartialResponse.invoke(linkJson)
                    }
                    "completed"
                }
            }
            "kotatsuLoadExtensions" -> {
                val path = getSafeString("folderPath")
                com.anymex.desktop.kotatsu.KotatsuExtensionLoader.loadExtensions(path)
            }
            "kotatsuGetPopular" -> {
                val sourceId = getSafeString("sourceId")
                val page = getSafeInt("page", 1)
                com.anymex.desktop.kotatsu.KotatsuExtensionLoader.getPopular(sourceId, page)
            }
            "kotatsuGetLatestUpdates" -> {
                val sourceId = getSafeString("sourceId")
                val page = getSafeInt("page", 1)
                com.anymex.desktop.kotatsu.KotatsuExtensionLoader.getLatestUpdates(sourceId, page)
            }
            "kotatsuSearch" -> {
                val sourceId = getSafeString("sourceId")
                val query = getSafeString("query")
                val page = getSafeInt("page", 1)
                com.anymex.desktop.kotatsu.KotatsuExtensionLoader.search(sourceId, query, page)
            }
            "kotatsuGetDetail" -> {
                val sourceId = getSafeString("sourceId")
                val media = methodArgs.getAsJsonObject("media") ?: JsonObject()
                val url = media.get("url")?.let { if (it.isJsonPrimitive) it.asString else "" } ?: ""
                val title = media.get("title")?.let { if (it.isJsonPrimitive) it.asString else "" } ?: ""
                val cover = media.get("thumbnail_url")?.let { if (it.isJsonPrimitive) it.asString else "" } ?: ""
                com.anymex.desktop.kotatsu.KotatsuExtensionLoader.getDetails(sourceId, url, title, cover)
            }
            "kotatsuGetPageList" -> {
                val sourceId = getSafeString("sourceId")
                val episode = methodArgs.getAsJsonObject("episode") ?: JsonObject()
                val url = episode.get("url")?.let { if (it.isJsonPrimitive) it.asString else "" } ?: ""
                val name = episode.get("name")?.let { if (it.isJsonPrimitive) it.asString else "" } ?: ""
                com.anymex.desktop.kotatsu.KotatsuExtensionLoader.getPageList(sourceId, url, name)
            }
            "setCookies" -> {
                val url = getSafeString("url")
                val cookieString = getSafeString("cookieString")
                if (url.isBlank() || cookieString.isBlank()) {
                    "{\"error\": \"url and cookieString are required\"}"
                } else {
                    try {
                        val uri = java.net.URI(url)
                        cookieString.split(";").map { it.trim() }.filter { it.isNotEmpty() }.forEach { cookie ->
                            NetworkHelper.sharedCookieManager.cookieStore.add(uri, java.net.HttpCookie.parse("Set-Cookie: $cookie").firstOrNull() ?: return@forEach)
                        }
                        System.err.println("[RPC] setCookies: injected ${cookieString.split(";").size} cookie(s) for $url")
                        "ok"
                    } catch (e: Exception) {
                        System.err.println("[RPC] setCookies error: ${e.message}")
                        "{\"error\": \"${e.message}\"}"
                    }
                }
            }
            "setUserAgent" -> {
                val url = getSafeString("url")
                val userAgent = getSafeString("userAgent")
                if (url.isBlank() || userAgent.isBlank()) {
                    "{\"error\": \"url and userAgent are required\"}"
                } else {
                    try {
                        val host = java.net.URI(url).host ?: url
                        System.setProperty("anymex.ua.$host", userAgent)
                        System.err.println("[RPC] setUserAgent: stored UA for host=$host")
                        "ok"
                    } catch (e: Exception) {
                        System.err.println("[RPC] setUserAgent error: ${e.message}")
                        "{\"error\": \"${e.message}\"}"
                    }
                }
            }
            "setDns" -> {
                val mode = methodArgs.get("mode")?.let { if (it.isJsonPrimitive) it.asString else null }
                val url = methodArgs.get("url")?.let { if (it.isJsonPrimitive) it.asString else null }
                val ip = methodArgs.get("ip")?.let { if (it.isJsonPrimitive) it.asString else null }
                try {
                    eu.kanade.tachiyomi.network.BridgeDns.setDns(mode, url, ip)
                    "ok"
                } catch (e: Exception) {
                    System.err.println("[RPC] setDns error: ${e.message}")
                    "{\"error\": \"${e.message}\"}"
                }
            }
            "ping" -> "pong"
            "exit" -> {
                System.exit(0)
                ""
            }
            else -> "{\"error\": \"Unknown method: $method\"}"
        }
    }
}

fun main(args: Array<String>) = runBlocking {
    val reader = System.`in`.bufferedReader(Charsets.UTF_8)
    val originalOut = System.`out`
    val cleanOut = java.io.PrintStream(originalOut, true, "UTF-8")
    
    System.setOut(java.io.PrintStream(System.err, true, "UTF-8"))

    val gson = Gson()
    
    val activeJobs = ConcurrentHashMap<String, Job>()
    val outLock = Any()
    
    val bridgeScope = CoroutineScope(SupervisorJob() + Dispatchers.IO)

    System.err.println("AnymeX Sidecar Process Started")
    try {
        val cacheDir = File(System.getProperty("user.home"), ".anymex/cache/manga_pages_cache")
        if (cacheDir.exists()) {
            cacheDir.deleteRecursively()
        }
    } catch (_: Exception) {}
    System.err.println("All stdout has been redirected to stderr for IPC safety.")

    while (true) {
        val line = try { reader.readLine() } catch (e: Exception) { null } ?: break
        if (line.isBlank()) continue

        bridgeScope.launch {
            var reqId: String? = null
            try {
                val request = gson.fromJson(line, JsonObject::class.java)
                val requestId = request.get("id")?.let { if (it.isJsonPrimitive) it.asString else null } ?: request.get("id")?.toString()?.replace("\"", "")
                reqId = requestId
                val method = request.get("method")?.let { if (it.isJsonPrimitive) it.asString else null }
                if (method == null) {
                    if (requestId != null) {
                        val errObj = JsonObject()
                        errObj.addProperty("id", requestId)
                        errObj.addProperty("error", "Missing method")
                        synchronized(outLock) { cleanOut.println(gson.toJson(errObj)) }
                    }
                    return@launch
                }
                val methodArgs = request.getAsJsonObject("args") ?: JsonObject()

                fun getSafeString(key: String): String =
                    methodArgs.get(key)?.let { if (it.isJsonPrimitive) it.asString else "" } ?: ""

                fun getSafeInt(key: String, default: Int): Int =
                    methodArgs.get(key)?.let { if (it.isJsonPrimitive && it.asJsonPrimitive.isNumber) it.asInt else default } ?: default

                fun getSafeBoolean(key: String, default: Boolean): Boolean =
                    methodArgs.get(key)?.let { if (it.isJsonPrimitive && it.asJsonPrimitive.isBoolean) it.asBoolean else default } ?: default

                if (method == "cancel") {
                    val targetId = getSafeString("id")
                    if (targetId.isNotEmpty()) {
                        activeJobs.remove(targetId)?.cancel()
                        
                        try {
                           val client = Injekt.get<okhttp3.OkHttpClient>()
                           val calls = client.dispatcher.queuedCalls() + client.dispatcher.runningCalls()
                           calls.forEach { call ->
                               if (call.request().tag(String::class.java) == targetId) {
                                   call.cancel()
                                   System.err.println("[RPC] Forcibly cancelled OkHttp call for: $targetId")
                               }
                           }
                        } catch (e: Exception) {
                            System.err.println("[RPC] Error cancelling OkHttp calls: ${e.message}")
                        }
                        
                        System.err.println("[RPC] Cancelled request: $targetId")
                    }
                    return@launch
                }

                if (requestId != null) {
                    activeJobs[requestId] = coroutineContext[Job]!!
                }

                fun sendResponse(data: Any?, status: String? = null) {
                    if (requestId == null) return
                    val responseObj = JsonObject()
                    responseObj.addProperty("id", requestId)
                    if (status != null) responseObj.addProperty("status", status)
                    
                    try {
                        val decoded = if (data is String) {
                             try { gson.fromJson(data, JsonElement::class.java) } catch (e: Exception) { com.google.gson.JsonPrimitive(data) }
                        } else {
                             gson.toJsonTree(data)
                        }
                        responseObj.add("data", decoded)
                    } catch (e: Exception) {
                        responseObj.addProperty("data", data.toString())
                    }
                    
                    synchronized(outLock) {
                        cleanOut.println(gson.toJson(responseObj))
                    }
                }

                val ioContext = if (requestId != null) {
                    Dispatchers.IO + eu.kanade.tachiyomi.network.RequestTag.threadLocalId.asContextElement(requestId)
                } else {
                    Dispatchers.IO
                }

                val resultData = withContext(ioContext) {
                    DesktopExtensionLoader.executeMethod(method, methodArgs) { partialData ->
                        sendResponse(partialData, "partial")
                    }
                }

                if (requestId != null) {
                    if (resultData == "completed") {
                        sendResponse(null, "completed")
                    } else {
                        sendResponse(resultData)
                    }
                    activeJobs.remove(requestId)
                } else {
                    synchronized(outLock) {
                        cleanOut.println(resultData)
                    }
                }
            } catch (e: CancellationException) {
                if (reqId != null) activeJobs.remove(reqId)
            } catch (e: Throwable) {
                if (reqId != null) activeJobs.remove(reqId)
                System.err.println("[RPC] Error processing line: $line")
                e.printStackTrace()
                
                val errorResponse = JsonObject()
                if (reqId != null) {
                    errorResponse.addProperty("id", reqId)
                }
                errorResponse.addProperty("error", e.message ?: e.toString())
                
                synchronized(outLock) {
                    cleanOut.println(gson.toJson(errorResponse))
                }
            }
        }
    }
}
