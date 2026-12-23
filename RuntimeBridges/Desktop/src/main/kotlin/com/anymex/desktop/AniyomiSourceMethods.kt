package com.anymex.desktop

import android.app.Application
import android.content.Context
import androidx.preference.*
import com.google.gson.Gson
import eu.kanade.tachiyomi.PreferenceScreen as EuPreferenceScreen
import eu.kanade.tachiyomi.animesource.AnimeSource
import eu.kanade.tachiyomi.animesource.AnimeCatalogueSource
import eu.kanade.tachiyomi.animesource.ConfigurableAnimeSource
import eu.kanade.tachiyomi.animesource.model.SAnime
import eu.kanade.tachiyomi.animesource.model.SEpisode
import eu.kanade.tachiyomi.animesource.model.HttpServer
import eu.kanade.tachiyomi.animesource.model.Video
import kotlinx.coroutines.*
import eu.kanade.tachiyomi.source.CatalogueSource
import eu.kanade.tachiyomi.source.ConfigurableSource
import eu.kanade.tachiyomi.source.model.SChapter
import eu.kanade.tachiyomi.source.model.SManga
import uy.kohesive.injekt.Injekt
import uy.kohesive.injekt.api.get
import uy.kohesive.injekt.api.addSingletonFactory
import eu.kanade.tachiyomi.network.NetworkHelper
import eu.kanade.tachiyomi.source.online.HttpSource
import eu.kanade.tachiyomi.animesource.online.AnimeHttpSource
import eu.kanade.tachiyomi.source.model.Page
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put
import kotlinx.serialization.json.JsonPrimitive
import java.util.concurrent.ConcurrentHashMap
import eu.kanade.tachiyomi.network.normalizeUrl
import eu.kanade.tachiyomi.network.normalizeMediaUrl
object AniyomiSourceMethods {
    val chapterMemoCache = ConcurrentHashMap<String, JsonObject>()
    private val activeHttpServers = ConcurrentHashMap<String, HttpServer>()

    private fun rewriteLocalVideoUrl(sourceId: String, source: Any, video: Video): Video {
        if (!video.usesHttpServer()) return video
        val httpSource = source as? AnimeHttpSource ?: return video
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
    private val gson = Gson()
    
    private data class PrefHandlers(
        val pref: Preference,
        val click: Preference.OnPreferenceClickListener?,
        val change: Preference.OnPreferenceChangeListener?
    )
    private val sourcePreferences = ConcurrentHashMap<String, ConcurrentHashMap<String, PrefHandlers>>()
    private val mangaMemoCache = ConcurrentHashMap<String, kotlinx.serialization.json.JsonObject>()

    private inline fun <T> safe(block: () -> T?, default: T): T = try { block() ?: default } catch (e: Exception) { default }

    private fun SAnime.toDetailsMap(): Map<String, Any?> {
        safe({ memo }, null)?.let { m ->
            if (m.isNotEmpty()) {
                val norm = normalizeMediaUrl(safe({ url }, ""))
                if (norm.isNotBlank()) mangaMemoCache[norm] = m
            }
        }
        return mapOf<String, Any?>(
            "title" to safe({ title }, ""),
            "url" to normalizeMediaUrl(safe({ url }, "")),
            "cover" to safe({ thumbnail_url }, ""),
            "description" to safe({ description }, ""),
            "author" to safe({ author }, ""),
            "artist" to safe({ artist }, ""),
            "genre" to safe({ getGenres() }, emptyList<String>()),
            "status" to safe({ status }, 0),
            "background_url" to safe({ background_url }, ""),
            "update_strategy" to safe({ update_strategy.name }, "UNKNOWN"),
            "fetch_type" to safe({ fetch_type.name }, "UNKNOWN"),
            "season_number" to safe({ season_number }, -1.0),
            "initialized" to safe({ initialized }, false),
            "memo" to safe({ memo.takeIf { it.isNotEmpty() }?.toString() }, null)
        )
    }

    private fun SManga.toDetailsMap(): Map<String, Any?> {
        safe({ memo }, null)?.let { m ->
            if (m.isNotEmpty()) {
                val norm = normalizeMediaUrl(safe({ url }, ""))
                if (norm.isNotBlank()) mangaMemoCache[norm] = m
            }
        }
        val resultMap = mutableMapOf<String, Any?>(
            "title" to safe({ title }, ""),
            "url" to normalizeMediaUrl(safe({ url }, "")),
            "cover" to safe({ thumbnail_url }, ""),
            "description" to safe({ description }, ""),
            "author" to safe({ author }, ""),
            "artist" to safe({ artist }, ""),
            "genre" to safe({ genres }, emptyList<String>()),
            "status" to safe({ status }, 0),
            "update_strategy" to safe({ update_strategy.name }, "UNKNOWN"),
            "initialized" to safe({ initialized }, false),
            "memo" to safe({ memo?.takeIf { it.isNotEmpty() }?.toString() }, null)
        )
        safe({ altTitles }, emptyList<String>()).takeIf { it.isNotEmpty() }?.let { resultMap["altTitles"] = it }
        safe({ banner }, null)?.let { resultMap["banner"] = it }
        safe({ language }, null)?.let { resultMap["language"] = it }
        safe({ originalLanguage }, null)?.let { resultMap["originalLanguage"] = it }
        safe({ contentRating }, null)?.let { resultMap["contentRating"] = it.name }
        safe({ rating }, null)?.let { resultMap["rating"] = mapOf("score" to it.score, "votes" to it.votes) }
        safe({ externalLinks }, emptyList<SManga.ExternalLink>()).takeIf { it.isNotEmpty() }?.let { links ->
            resultMap["externalLinks"] = links.map { mapOf("label" to it.label, "url" to it.url, "language" to it.language) }
        }
        safe({ extraInfo }, emptyList<SManga.ExtraInfo>()).takeIf { it.isNotEmpty() }?.let { info ->
            resultMap["extraInfo"] = info.map { mapOf("label" to it.label, "value" to it.value) }
        }
        safe({ trackers }, emptyMap<SManga.Tracker, String>()).takeIf { it.isNotEmpty() }?.let { tr ->
            resultMap["trackers"] = tr.mapKeys { it.key.name }
        }
        safe({ stats }, null)?.takeIf { it.views != null || it.likes != null || it.followers != null }?.let {
            resultMap["stats"] = mapOf("views" to it.views, "likes" to it.likes, "followers" to it.followers)
        }
        safe({ readingMode }, null)?.let { resultMap["readingMode"] = it.name }
        return resultMap
    }

    private fun parseSeasonFromText(text: String?): Int? {
        if (text.isNullOrBlank()) return null
        val sRegex = Regex("""(?i)\b(?:s|season)\s*(\d+)\b""")
        sRegex.find(text)?.groupValues?.get(1)?.toIntOrNull()?.let { return it }
        val ordRegex = Regex("""(?i)\b(\d+)(?:st|nd|rd|th)\s+season\b""")
        return ordRegex.find(text)?.groupValues?.get(1)?.toIntOrNull()
    }

    private fun resolveSeasonNumber(seasonAnime: SAnime, index: Int): String {
        val sn = safe({ seasonAnime.season_number }, -1.0)
        if (sn >= 0.0) {
            return if (sn == sn.toInt().toDouble()) sn.toInt().toString() else sn.toString()
        }
        return parseSeasonFromText(safe({ seasonAnime.title }, ""))?.toString() ?: (index + 1).toString()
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

    private fun SEpisode.toDetailsMap(defaultSeason: String? = null): Map<String, Any> {
        val currentName = safe({ name }, "")
        val scanlatorVal = safe({ scanlator }, "")
        val parsed = parseEpisodeInfoFromName(currentName)
        val seasonNum: Any? = parsed.second ?: parseSeasonFromText(scanlatorVal) ?: defaultSeason
        val originalEpNum = safe({ episode_number }, -1f)
        val epNum = if (originalEpNum != -1f) {
            originalEpNum
        } else if (parsed.first >= 0f) {
            parsed.first
        } else if (currentName.contains("oneshot", ignoreCase = true)) {
            1f
        } else {
            -1f
        }
        
        val map = mutableMapOf<String, Any>(
            "name" to currentName,
            "url" to safe({ url }, ""),
            "date_upload" to safe({ date_upload }, 0L),
            "episode_number" to epNum,
            "scanlator" to scanlatorVal,
            "fillermark" to safe({ fillermark }, false),
            "summary" to safe({ summary }, ""),
            "preview_url" to safe({ preview_url }, ""),
            "thumbnail" to safe({ preview_url }, ""),
            "description" to safe({ summary }, ""),
            "filler" to safe({ fillermark }, false)
        )
        if (seasonNum != null) {
            map["season"] = seasonNum
        }
        return map
    }

    private fun SChapter.toDetailsMap(): Map<String, Any> {
        val currentName = safe({ name }, "")
        val parsed = parseEpisodeInfoFromName(currentName)
        val seasonNum = parsed.second
        val originalChNum = safe({ chapter_number }, -1f)
        val chNum = if (originalChNum != -1f) {
            originalChNum
        } else if (parsed.first >= 0f) {
            parsed.first
        } else if (currentName.contains("oneshot", ignoreCase = true)) {
            1f
        } else {
            -1f
        }

        val map = mutableMapOf<String, Any>(
            "name" to currentName,
            "url" to safe({ url }, ""),
            "date_upload" to safe({ date_upload }, 0L),
            "chapter_number" to chNum,
            "episode_number" to chNum, 
            "scanlator" to safe({ scanlator }, "")
        )
        safe({ scanlators }, emptyList<String>()).takeIf { it.isNotEmpty() }?.let { map["scanlators"] = it }
        safe({ thumbnail?.url }, null)?.let { map["thumbnail"] = it }
        safe({ volume }, null)?.takeIf { it != "nan" }?.let { map["volume"] = it }
        safe({ number }, null)?.takeIf { it != "nan" }?.let { map["number"] = it }
        safe({ language }, null)?.let { map["language"] = it }
        val access = safe({ contentAccess }, SChapter.ContentAccess.Open)
        map["contentAccess"] = when (access) {
            is SChapter.ContentAccess.Open -> "open"
            is SChapter.ContentAccess.Unlocked -> "unlocked"
            is SChapter.ContentAccess.Locked -> "locked"
            is SChapter.ContentAccess.Scheduled -> "scheduled"
        }
        (access as? SChapter.ContentAccess.Scheduled)?.let {
            map["unlockAt"] = it.unlockAt.toEpochMilliseconds()
        }
        safe({ note }, null)?.let { map["note"] = it }
        map["hasMusic"] = safe({ hasMusic }, false)
        safe({ stats }, null)?.takeIf { it.views != null || it.likes != null }?.let {
            map["stats"] = mapOf("views" to it.views, "likes" to it.likes)
        }
        val memoStr = safe({ memo?.toString() }, null)
        if (!memoStr.isNullOrBlank()) {
            map["memo"] = memoStr
            map["description"] = memoStr
        }
        if (seasonNum != null) {
            map["season"] = seasonNum
        }
        return map
    }

    suspend fun fetchPopular(className: String, page: Int, isAnimeObj: Any?): String {
        val anime = when (isAnimeObj) {
            is Boolean -> isAnimeObj
            is String -> isAnimeObj.toBoolean()
            else -> isAnimeObj.toString().toBoolean()
        }
        System.err.println("[INFO] fetchPopular called for source '$className' (page $page, isAnime: $anime)")
        return try {
            if (anime) {
                val source = DesktopExtensionLoader.loadedAnimeSources[className] as? AnimeCatalogueSource
                    ?: run {
                        System.err.println("[WARN] AnimeCatalogueSource not found for ID: '$className'. Available: ${DesktopExtensionLoader.loadedAnimeSources.keys}")
                        return "{\"list\": [], \"hasNextPage\": false}"
                    }
                val result = source.getPopularAnime(page)
                val map = mapOf("list" to result.animes.map { it.toDetailsMap() }, "hasNextPage" to result.hasNextPage)
                gson.toJson(map)
            } else {
                val source = DesktopExtensionLoader.loadedMangaSources[className] as? CatalogueSource
                    ?: run {
                        System.err.println("[WARN] CatalogueSource (Manga) not found for ID: '$className'. Available: ${DesktopExtensionLoader.loadedMangaSources.keys}")
                        return "{\"list\": [], \"hasNextPage\": false}"
                    }
                val result = source.getPopularManga(page)
                val map = mapOf("list" to result.mangas.map { it.toDetailsMap() }, "hasNextPage" to result.hasNextPage)
                gson.toJson(map)
            }
        } catch (e: Exception) {
            System.err.println("[ERROR] fetchPopular failed for source '$className' (page $page, isAnime: $anime): ${e.javaClass.simpleName}: ${e.message}")
            e.printStackTrace()
            gson.toJson(mapOf("list" to emptyList<Any>(), "hasNextPage" to false, "error" to (e.message ?: e.javaClass.simpleName)))
        }
    }

    suspend fun fetchLatestUpdates(className: String, page: Int, isAnimeObj: Any?): String {
        val anime = when (isAnimeObj) {
            is Boolean -> isAnimeObj
            is String -> isAnimeObj.toBoolean()
            else -> isAnimeObj.toString().toBoolean()
        }
        System.err.println("[INFO] fetchLatestUpdates called for source '$className' (page $page, isAnime: $anime)")
        return try {
            if (anime) {
                val source = DesktopExtensionLoader.loadedAnimeSources[className] as? AnimeCatalogueSource
                    ?: run {
                        System.err.println("[WARN] AnimeCatalogueSource not found for ID: '$className'. Available: ${DesktopExtensionLoader.loadedAnimeSources.keys}")
                        return "{\"list\": [], \"hasNextPage\": false}"
                    }
                val result = source.getLatestUpdates(page)
                gson.toJson(mapOf("list" to result.animes.map { it.toDetailsMap() }, "hasNextPage" to result.hasNextPage))
            } else {
                val source = DesktopExtensionLoader.loadedMangaSources[className] as? CatalogueSource
                    ?: run {
                        System.err.println("[WARN] CatalogueSource (Manga) not found for ID: '$className'. Available: ${DesktopExtensionLoader.loadedMangaSources.keys}")
                        return "{\"list\": [], \"hasNextPage\": false}"
                    }
                val result = source.getLatestUpdates(page)
                gson.toJson(mapOf("list" to result.mangas.map { it.toDetailsMap() }, "hasNextPage" to result.hasNextPage))
            }
        } catch (e: Exception) {
            System.err.println("[ERROR] fetchLatestUpdates failed for source '$className' (page $page, isAnime: $anime): ${e.javaClass.simpleName}: ${e.message}")
            e.printStackTrace()
            gson.toJson(mapOf("list" to emptyList<Any>(), "hasNextPage" to false, "error" to (e.message ?: e.javaClass.simpleName)))
        }
    }

    suspend fun search(className: String, query: String, page: Int, isAnimeObj: Any?, filtersJson: com.google.gson.JsonArray? = null): String {
        val anime = when (isAnimeObj) {
            is Boolean -> isAnimeObj
            is String -> isAnimeObj.toBoolean()
            else -> isAnimeObj.toString().toBoolean()
        }
        System.err.println("[INFO] search called for source '$className' (query '$query', page $page, isAnime: $anime)")
        return try {
            if (anime) {
                val source = DesktopExtensionLoader.loadedAnimeSources[className] as? AnimeCatalogueSource
                    ?: run {
                        System.err.println("[WARN] AnimeCatalogueSource not found for ID: '$className'. Available: ${DesktopExtensionLoader.loadedAnimeSources.keys}")
                        return "{\"list\": [], \"hasNextPage\": false}"
                    }
                val filters = try { source.getFilterList() } catch (t: Throwable) {
                    System.err.println("[WARN] getFilterList failed for anime source '$className': ${t.javaClass.simpleName}: ${t.message}")
                    t.printStackTrace()
                    eu.kanade.tachiyomi.animesource.model.AnimeFilterList()
                }
                if (filtersJson != null) {
                    applyAnimeFilters(filters, filtersJson)
                }
                val result = source.getSearchAnime(page, query, filters)
                gson.toJson(mapOf("list" to result.animes.map { it.toDetailsMap() }, "hasNextPage" to result.hasNextPage))
            } else {
                val source = DesktopExtensionLoader.loadedMangaSources[className] as? CatalogueSource
                    ?: run {
                        System.err.println("[WARN] CatalogueSource (Manga) not found for ID: '$className'. Available: ${DesktopExtensionLoader.loadedMangaSources.keys}")
                        return "{\"list\": [], \"hasNextPage\": false}"
                    }
                val filters = try { source.getFilterList() } catch (t: Throwable) {
                    System.err.println("[WARN] getFilterList failed for manga source '$className': ${t.javaClass.simpleName}: ${t.message}")
                    t.printStackTrace()
                    eu.kanade.tachiyomi.source.model.FilterList()
                }
                if (filtersJson != null) {
                    applyMangaFilters(filters, filtersJson)
                }
                val result = try {
                    source.getSearchManga(page, query, filters)
                } catch (e: NoSuchElementException) {
                    retrySearchWithRepairedFilters(source, page, query, filters) ?: throw e
                }
                gson.toJson(mapOf("list" to result.mangas.map { it.toDetailsMap() }, "hasNextPage" to result.hasNextPage))
            }
        } catch (e: Exception) {
            System.err.println("[ERROR] search failed for source '$className' (query '$query', page $page, isAnime: $anime): ${e.javaClass.simpleName}: ${e.message}")
            e.printStackTrace()
            gson.toJson(mapOf("list" to emptyList<Any>(), "hasNextPage" to false, "error" to (e.message ?: e.javaClass.simpleName)))
        }
    }

    private suspend fun retrySearchWithRepairedFilters(
        source: CatalogueSource,
        page: Int,
        query: String,
        filters: eu.kanade.tachiyomi.source.model.FilterList
    ): eu.kanade.tachiyomi.source.model.MangasPage? {
        return try {
            val plainSelects = filters.list.filter { it.javaClass == eu.kanade.tachiyomi.source.model.Filter.Select::class.java }
            if (plainSelects.isEmpty()) {
                System.err.println("[DEBUG] repairFilters: no plain Filter.Select in ${filters.list.map { it.javaClass.name }}")
                return null
            }
            val loader = source.javaClass.classLoader ?: return null
            val jarFiles = mutableListOf<java.io.File>()
            source.javaClass.protectionDomain?.codeSource?.location?.let { loc ->
                try {
                    val f = java.io.File(loc.toURI())
                    if (f.isFile) jarFiles.add(f)
                } catch (_: Throwable) {}
            }
            if (jarFiles.isEmpty() && loader is java.net.URLClassLoader) {
                for (url in loader.urLs) {
                    try {
                        val f = java.io.File(url.toURI())
                        if (f.isFile) jarFiles.add(f)
                    } catch (_: Throwable) {}
                }
            }
            if (jarFiles.isEmpty()) return null
            val existingClasses = filters.list.mapTo(mutableSetOf()) { it.javaClass }
            val candidates = mutableListOf<eu.kanade.tachiyomi.source.model.Filter.Select<*>>()
            for (jarFile in jarFiles) {
                java.util.jar.JarFile(jarFile).use { jar ->
                    val entries = jar.entries()
                    while (entries.hasMoreElements()) {
                        val name = entries.nextElement().name
                        if (!name.endsWith(".class") || name.contains('$')) continue
                        val className = name.removeSuffix(".class").replace('/', '.')
                        if (className.startsWith("eu.kanade.tachiyomi.") || className.startsWith("kotlin.") || className.startsWith("kotlinx.")) continue
                        val cls = try { Class.forName(className, false, loader) } catch (_: Throwable) { continue }
                        if (cls in existingClasses) continue
                        if (cls.superclass != eu.kanade.tachiyomi.source.model.Filter.Select::class.java) continue
                        val instance = try {
                            val ctor = cls.getDeclaredConstructor()
                            ctor.isAccessible = true
                            ctor.newInstance() as? eu.kanade.tachiyomi.source.model.Filter.Select<*>
                        } catch (_: Throwable) {
                            null
                        }
                        if (instance != null) {
                            candidates.add(instance)
                        }
                    }
                }
            }
            if (candidates.isEmpty()) return null
            for (candidate in candidates) {
                val baseList = filters.list.toMutableList()
                val idx = baseList.indexOfFirst { it.javaClass == eu.kanade.tachiyomi.source.model.Filter.Select::class.java }
                if (idx >= 0) {
                    val orig = baseList[idx] as eu.kanade.tachiyomi.source.model.Filter.Select<*>
                    candidate.state = orig.state
                    baseList[idx] = candidate
                } else {
                    baseList.add(candidate)
                }
                val repaired = eu.kanade.tachiyomi.source.model.FilterList(baseList)
                try {
                    return source.getSearchManga(page, query, repaired)
                } catch (e: NoSuchElementException) {
                    System.err.println("[DEBUG] repairFilters: retry with ${candidate.javaClass.name} still threw NoSuchElementException")
                }
            }
            null
        } catch (t: Throwable) {
            System.err.println("[DEBUG] repairFilters: outer error: $t")
            null
        }
    }

    private fun applyAnimeFilters(filterList: eu.kanade.tachiyomi.animesource.model.AnimeFilterList, filtersJson: com.google.gson.JsonArray?) {
        if (filtersJson == null) return
        for (i in 0 until minOf(filterList.list.size, filtersJson.size())) {
            val filter = filterList.list[i]
            val data = filtersJson.get(i)?.asJsonObject ?: continue
            val state = data.get("state") ?: continue
            applyAnimeFilterState(filter, state)
        }
    }

    private fun applyAnimeFilterState(filter: eu.kanade.tachiyomi.animesource.model.AnimeFilter<*>, state: com.google.gson.JsonElement) {
        when (filter) {
            is eu.kanade.tachiyomi.animesource.model.AnimeFilter.CheckBox -> {
                if (state.isJsonPrimitive && state.asJsonPrimitive.isBoolean) filter.state = state.asBoolean
            }
            is eu.kanade.tachiyomi.animesource.model.AnimeFilter.TriState -> {
                if (state.isJsonPrimitive && state.asJsonPrimitive.isNumber) filter.state = state.asInt
            }
            is eu.kanade.tachiyomi.animesource.model.AnimeFilter.Select<*> -> {
                if (state.isJsonPrimitive && state.asJsonPrimitive.isNumber) filter.state = state.asInt
            }
            is eu.kanade.tachiyomi.animesource.model.AnimeFilter.Text -> {
                if (state.isJsonPrimitive && state.asJsonPrimitive.isString) filter.state = state.asString
            }
            is eu.kanade.tachiyomi.animesource.model.AnimeFilter.Sort -> {
                if (state.isJsonObject) {
                    val obj = state.asJsonObject
                    val index = obj.get("index")?.asInt ?: filter.state?.index ?: 0
                    val ascending = obj.get("ascending")?.asBoolean ?: filter.state?.ascending ?: true
                    filter.state = eu.kanade.tachiyomi.animesource.model.AnimeFilter.Sort.Selection(index, ascending)
                }
            }
            is eu.kanade.tachiyomi.animesource.model.AnimeFilter.Group<*> -> {
                if (state.isJsonArray) {
                    val arr = state.asJsonArray
                    val subFilters = filter.state
                    for (j in 0 until minOf(subFilters.size, arr.size())) {
                        val subFilter = subFilters[j] as? eu.kanade.tachiyomi.animesource.model.AnimeFilter<*>
                        val subState = arr.get(j)?.asJsonObject?.get("state")
                        if (subFilter != null && subState != null) {
                            applyAnimeFilterState(subFilter, subState)
                        }
                    }
                }
            }
            else -> {}
        }
    }

    private fun applyMangaFilters(filterList: eu.kanade.tachiyomi.source.model.FilterList, filtersJson: com.google.gson.JsonArray?) {
        if (filtersJson == null) return
        for (i in 0 until minOf(filterList.list.size, filtersJson.size())) {
            val filter = filterList.list[i]
            val data = filtersJson.get(i)?.asJsonObject ?: continue
            val state = data.get("state") ?: continue
            applyMangaFilterState(filter, state)
        }
    }

    private fun applyMangaFilterState(filter: eu.kanade.tachiyomi.source.model.Filter<*>, state: com.google.gson.JsonElement) {
        when (filter) {
            is eu.kanade.tachiyomi.source.model.Filter.CheckBox -> {
                if (state.isJsonPrimitive && state.asJsonPrimitive.isBoolean) filter.state = state.asBoolean
            }
            is eu.kanade.tachiyomi.source.model.Filter.TriState -> {
                if (state.isJsonPrimitive && state.asJsonPrimitive.isNumber) filter.state = state.asInt
            }
            is eu.kanade.tachiyomi.source.model.Filter.Select<*> -> {
                if (state.isJsonPrimitive && state.asJsonPrimitive.isNumber) filter.state = state.asInt
            }
            is eu.kanade.tachiyomi.source.model.Filter.Text -> {
                if (state.isJsonPrimitive && state.asJsonPrimitive.isString) filter.state = state.asString
            }
            is eu.kanade.tachiyomi.source.model.Filter.Sort -> {
                if (state.isJsonObject) {
                    val obj = state.asJsonObject
                    val index = obj.get("index")?.asInt ?: filter.state?.index ?: 0
                    val ascending = obj.get("ascending")?.asBoolean ?: filter.state?.ascending ?: true
                    filter.state = eu.kanade.tachiyomi.source.model.Filter.Sort.Selection(index, ascending)
                }
            }
            is eu.kanade.tachiyomi.source.model.Filter.Group<*> -> {
                if (state.isJsonArray) {
                    val arr = state.asJsonArray
                    val subFilters = filter.state
                    for (j in 0 until minOf(subFilters.size, arr.size())) {
                        val subFilter = subFilters[j] as? eu.kanade.tachiyomi.source.model.Filter<*>
                        val subState = arr.get(j)?.asJsonObject?.get("state")
                        if (subFilter != null && subState != null) {
                            applyMangaFilterState(subFilter, subState)
                        }
                    }
                }
            }
            else -> {}
        }
    }

    private suspend fun fetchSeasonListSafe(source: eu.kanade.tachiyomi.animesource.AnimeSource, anime: SAnime): List<SAnime> {
        return try {
            source.getSeasonList(anime)
        } catch (e: Throwable) {
            if (e is UnsupportedOperationException || e is IllegalStateException) {
                try {
                    source.getAnimeSeasonUpdate(anime, emptyList(), fetchDetails = false, fetchSeasons = true).seasons
                } catch (_: Throwable) {
                    emptyList()
                }
            } else {
                emptyList()
            }
        }
    }

    private suspend fun fetchEpisodeListSafe(source: eu.kanade.tachiyomi.animesource.AnimeSource, anime: SAnime): List<SEpisode> {
        return try {
            source.getEpisodeList(anime)
        } catch (e: Throwable) {
            if (e is UnsupportedOperationException || e is IllegalStateException) {
                source.getAnimeEpisodeUpdate(anime, emptyList(), fetchDetails = false, fetchEpisodes = true).episodes
            } else {
                throw e
            }
        }
    }

    private suspend fun resolveEpisodesForSeason(
        source: eu.kanade.tachiyomi.animesource.AnimeSource,
        seasonAnime: SAnime,
        depth: Int
    ): List<SEpisode> {
        if (depth >= 3) return emptyList()
        val fetchType = safe({ seasonAnime.fetch_type }, eu.kanade.tachiyomi.animesource.model.FetchType.Episodes)
        if (fetchType == eu.kanade.tachiyomi.animesource.model.FetchType.Seasons) {
            val nested = fetchSeasonListSafe(source, seasonAnime)
            if (nested.isNotEmpty()) {
                return resolveEpisodesForSeason(source, nested.first(), depth + 1)
            }
        }
        return try {
            fetchEpisodeListSafe(source, seasonAnime)
        } catch (_: Throwable) {
            val nested = fetchSeasonListSafe(source, seasonAnime)
            if (nested.isNotEmpty()) resolveEpisodesForSeason(source, nested.first(), depth + 1) else emptyList()
        }
    }

    suspend fun fetchSeasonEpisodes(className: String, url: String, title: String, seasonNumber: String): String {
        return try {
            val source = DesktopExtensionLoader.loadedAnimeSources[className]
                ?: return "[]"
            val bUrl = (source as? AnimeHttpSource)?.baseUrl
            val seasonAnime = SAnime.create().apply {
                this.url = normalizeMediaUrl(url, bUrl)
                this.title = title
            }
            val resolvedSeason = seasonNumber.takeIf { it.isNotBlank() }
                ?: parseSeasonFromText(title)?.toString()
            val eps = resolveEpisodesForSeason(source, seasonAnime, 0)
            gson.toJson(eps.map { it.toDetailsMap(resolvedSeason) })
        } catch (e: Exception) {
            e.printStackTrace()
            "[]"
        }
    }

    @JvmOverloads
    suspend fun fetchDetails(className: String, url: String, title: String, cover: String, isAnimeObj: Any?, rawMemo: String? = null): String {
        val anime = when (isAnimeObj) {
            is Boolean -> isAnimeObj
            is String -> isAnimeObj.toBoolean()
            else -> isAnimeObj.toString().toBoolean()
        }
        System.err.println("[INFO] fetchDetails called for source '$className' (url '$url', title '$title', isAnime: $anime)")
        return try {
            val map = mutableMapOf<String, Any?>()
            val parsedMemo = rawMemo?.takeIf { it.isNotBlank() }?.let { raw ->
                try {
                    kotlinx.serialization.json.Json.parseToJsonElement(raw).let {
                        if (it is kotlinx.serialization.json.JsonObject) it else null
                    }
                } catch (_: Throwable) {
                    null
                }
            }
            if (anime) {
                val source = DesktopExtensionLoader.loadedAnimeSources[className]
                    ?: run {
                        System.err.println("[WARN] AnimeSource not found for ID: '$className'. Available: ${DesktopExtensionLoader.loadedAnimeSources.keys}")
                        return "{}"
                    }
                val bUrl = (source as? AnimeHttpSource)?.baseUrl
                val normUrl = normalizeMediaUrl(url, bUrl)
                val animeObj = SAnime.create().apply {
                    this.url = normUrl
                    this.title = title
                    this.thumbnail_url = cover.takeIf { it.isNotBlank() }?.normalizeUrl()
                    val memoToUse = parsedMemo ?: mangaMemoCache[normUrl]
                    if (memoToUse != null) {
                        this.memo = memoToUse
                    }
                }
                var details: SAnime? = null
                var episodes: List<SEpisode>? = null
                try {
                    details = source.getAnimeDetails(animeObj)
                } catch (e: Throwable) {
                    if (e is UnsupportedOperationException || e is IllegalStateException) {
                        val update = source.getAnimeEpisodeUpdate(animeObj, emptyList(), fetchDetails = true, fetchEpisodes = true)
                        details = update.anime
                        episodes = update.episodes
                    } else {
                        throw e
                    }
                }
                map.putAll(details!!.toDetailsMap())
                val fetchType = safe({ details.fetch_type }, eu.kanade.tachiyomi.animesource.model.FetchType.Episodes)
                if (fetchType == eu.kanade.tachiyomi.animesource.model.FetchType.Seasons) {
                    val rawSeasons = fetchSeasonListSafe(source, details)
                    if (rawSeasons.isNotEmpty()) {
                        map["seasons"] = rawSeasons.mapIndexed { index, seasonAnime ->
                            mapOf(
                                "season_number" to resolveSeasonNumber(seasonAnime, index),
                                "title" to safe({ seasonAnime.title }, ""),
                                "url" to normalizeMediaUrl(safe({ seasonAnime.url }, ""), bUrl),
                                "cover" to safe({ seasonAnime.thumbnail_url }, "")?.takeIf { it.isNotBlank() }?.normalizeUrl(),
                                "banner" to safe({ seasonAnime.background_url }, "")?.takeIf { it.isNotBlank() }?.normalizeUrl(),
                                "fetch_type" to safe({ seasonAnime.fetch_type.name }, "Episodes")
                            )
                        }
                        val firstSeason = rawSeasons.first()
                        val firstSeasonNum = resolveSeasonNumber(firstSeason, 0)
                        val firstEps = resolveEpisodesForSeason(source, firstSeason, 0)
                        map["episodes"] = firstEps.map { it.toDetailsMap(firstSeasonNum) }
                    } else {
                        if (episodes == null) {
                            episodes = fetchEpisodeListSafe(source, animeObj)
                        }
                        map["episodes"] = episodes.map { it.toDetailsMap() }
                    }
                } else {
                    if (episodes == null) {
                        episodes = fetchEpisodeListSafe(source, animeObj)
                    }
                    map["episodes"] = episodes.map { it.toDetailsMap() }
                }
            } else {
                val source = DesktopExtensionLoader.loadedMangaSources[className]
                    ?: run {
                        System.err.println("[WARN] MangaSource not found for ID: '$className'. Available: ${DesktopExtensionLoader.loadedMangaSources.keys}")
                        return "{}"
                    }
                val bUrl = (source as? HttpSource)?.baseUrl
                val normUrl = normalizeMediaUrl(url, bUrl)
                val manga = SManga.create().apply {
                    this.url = normUrl
                    this.title = title
                    this.thumbnail_url = cover.takeIf { it.isNotBlank() }?.normalizeUrl()
                    this.memo = parsedMemo ?: mangaMemoCache[normUrl] ?: kotlinx.serialization.json.JsonObject(emptyMap())
                }
                var details: SManga? = null
                var chapters: List<SChapter>? = null
                var relatedList: List<Map<String, Any?>>? = null
                try {
                    val update = source.getMangaUpdate(manga, emptyList(), fetchDetails = true, fetchChapters = true)
                    details = update.manga()
                    chapters = update.chapters()
                    relatedList = safe({ kotlinx.coroutines.runBlocking { update.related?.invoke() } }, null)
                        ?.map { it.toDetailsMap() }
                } catch (e: Throwable) {
                    if (e !is UnsupportedOperationException && e !is IllegalStateException && e !is AbstractMethodError && e !is NoSuchMethodError) {
                        throw e
                    }
                }
                if (details == null) {
                    details = source.getMangaDetails(manga)
                }
                if (chapters == null) {
                    chapters = try {
                        source.getChapterList(manga)
                    } catch (e: Throwable) {
                        if (e is UnsupportedOperationException || e is IllegalStateException || e is AbstractMethodError || e is NoSuchMethodError) {
                            val update = source.getMangaUpdate(manga, emptyList(), fetchDetails = false, fetchChapters = true)
                            update.chapters()
                        } else {
                            throw e
                        }
                    }
                }
                map.putAll(details!!.toDetailsMap())
                if (!relatedList.isNullOrEmpty()) {
                    map["related"] = relatedList
                }
                chapters!!.forEach { ch ->
                    safe({ ch.memo }, null)?.let { m ->
                        val u = safe({ ch.url }, "")
                        val n = safe({ ch.name }, "")
                        if (u.isNotBlank()) chapterMemoCache[u] = m
                        if (n.isNotBlank()) chapterMemoCache[n] = m
                    }
                }
                map["episodes"] = chapters!!.map { it.toDetailsMap() }
            }
            gson.toJson(map)
        } catch (e: Exception) {
            System.err.println("[ERROR] fetchDetails failed for source '$className' (url '$url'): ${e.javaClass.simpleName}: ${e.message}")
            e.printStackTrace()
            gson.toJson(mapOf("error" to (e.message ?: e.javaClass.simpleName)))
        }
    }

    private fun checkHasHosters(src: AnimeSource): Boolean {
        var current: Class<*>? = src::class.java
        while (current != null) {
            if (
                current.name == "eu.kanade.tachiyomi.animesource.online.ParsedAnimeHttpSource" ||
                current.name == "eu.kanade.tachiyomi.animesource.online.AnimeHttpSource" ||
                current.name == "eu.kanade.tachiyomi.animesource.AnimeCatalogueSource" ||
                current.name == "eu.kanade.tachiyomi.animesource.AnimeSource"
            ) {
                return false
            }
            if (current.declaredMethods.any {
                    it.name in listOf("getHosterList", "hosterListRequest", "hosterListParse", "hosterListSelector", "hosterFromElement")
                }
            ) {
                return true
            }
            current = current.superclass ?: return false
        }
        return false
    }

    suspend fun fetchVideoList(className: String, url: String, name: String): String {
        System.err.println("[INFO] fetchVideoList called for source '$className' (url '$url', name '$name')")
        return try {
            val source = DesktopExtensionLoader.loadedAnimeSources[className]
                ?: run {
                    System.err.println("[WARN] AnimeSource not found for ID: '$className'. Available: ${DesktopExtensionLoader.loadedAnimeSources.keys}")
                    return "[]"
                }
            val episode = SEpisode.create().apply {
                val bUrl = (source as? AnimeHttpSource)?.baseUrl
                this.url = normalizeMediaUrl(url, bUrl)
                this.name = name
            }
            val hasHosters = checkHasHosters(source)

            val videos = if (hasHosters) {
                val hosters = try {
                    source.getHosterList(episode)
                } catch (e: Exception) {
                    emptyList()
                }

                if (hosters.isNotEmpty()) {
                    println("[Desktop_Hoster] Source '${source.name}' hasHosters=true. Found ${hosters.size} hosters for episode ${episode.name}")
                    hosters.forEachIndexed { i, h ->
                        println("[Desktop_Hoster]   Hoster #$i: name='${h.hosterName}', url='${h.hosterUrl}', videoListSize=${h.videoList?.size ?: 0}")
                    }
                    hosters.flatMap { hoster ->
                        try {
                            val hosterVideos = source.getVideoList(hoster)
                            println("[Desktop_Hoster]   -> Fetched ${hosterVideos.size} videos from hoster '${hoster.hosterName}'")
                            hosterVideos.map { v ->
                                println("[Desktop_Hoster]      Video: title='${v.videoTitle}', quality='${v.quality}', url='${v.videoUrl}'")
                                val combinedTitle = if (hoster.hosterName.isNotBlank() && !v.videoTitle.contains(hoster.hosterName, ignoreCase = true)) {
                                    "${hoster.hosterName} - ${v.videoTitle.ifBlank { "Default" }}"
                                } else {
                                    v.videoTitle.ifBlank { hoster.hosterName.ifBlank { "Default" } }
                                }
                                v.copy(videoTitle = combinedTitle)
                            }
                        } catch (e: Exception) {
                            println("[Desktop_Hoster]   -> Failed fetching videos from hoster '${hoster.hosterName}': ${e.message}")
                            emptyList()
                        }
                    }
                } else {
                    val vids = source.getVideoList(episode)
                    println("[Desktop_Hoster] source.getVideoList(episode) returned ${vids.size} videos (hasHosters was true but hosters empty)")
                    vids
                }
            } else {
                try {
                    val vids = source.getVideoList(episode)
                    println("[Desktop_Hoster] source.getVideoList(episode) returned ${vids.size} videos (direct)")
                    vids.forEach { v ->
                        println("[Desktop_Hoster]    Direct Video: title='${v.videoTitle}', quality='${v.quality}', url='${v.videoUrl}'")
                    }
                    vids
                } catch (e: Exception) {
                    println("[Desktop_Hoster] source.getVideoList(episode) failed: ${e.message}, falling back to getHosterList(episode)")
                    val hosters = source.getHosterList(episode)
                    println("[Desktop_Hoster] Fallback hosters count: ${hosters.size}")
                    if (hosters.isNotEmpty()) {
                        hosters.flatMap { hoster ->
                            try {
                                println("[Desktop_Hoster]   Fallback hoster: name='${hoster.hosterName}', url='${hoster.hosterUrl}'")
                                val hosterVideos = source.getVideoList(hoster)
                                println("[Desktop_Hoster]   -> Fetched ${hosterVideos.size} videos from fallback hoster '${hoster.hosterName}'")
                                hosterVideos.map { v ->
                                    println("[Desktop_Hoster]      Video: title='${v.videoTitle}', quality='${v.quality}', url='${v.videoUrl}'")
                                    val combinedTitle = if (hoster.hosterName.isNotBlank() && !v.videoTitle.contains(hoster.hosterName, ignoreCase = true)) {
                                        "${hoster.hosterName} - ${v.videoTitle.ifBlank { "Default" }}"
                                    } else {
                                        v.videoTitle.ifBlank { hoster.hosterName.ifBlank { "Default" } }
                                    }
                                    v.copy(videoTitle = combinedTitle)
                                }
                            } catch (err: Exception) {
                                println("[Desktop_Hoster]   -> Failed fetching videos from fallback hoster '${hoster.hosterName}': ${err.message}")
                                emptyList()
                            }
                        }
                    } else {
                        throw e
                    }
                }
            }
            gson.toJson(videos.map { video -> videoToMap(rewriteLocalVideoUrl(className, source, video)) })
        } catch (e: Throwable) {
            System.err.println("[ERROR] fetchVideoList failed for source '$className' (url '$url'): ${e.javaClass.simpleName}: ${e.message}")
            e.printStackTrace()
            "[]"
        }
    }

    private fun videoToMap(video: Video): Map<String, Any?> = mapOf(
        "title" to (try { video.videoTitle } catch (e: Exception) { "" }),
        "url" to (try { video.videoUrl } catch (e: Exception) { "" }),
        "quality" to (try {
            video.videoTitle.takeIf { it.isNotBlank() }
                ?: video.resolution?.let { "${it}p" }
                ?: "Default"
        } catch (e: Exception) { "Default" }),
        "resolution" to (try { video.resolution } catch (e: Exception) { null }),
        "bitrate" to (try { video.bitrate } catch (e: Exception) { null }),
        "headers" to (try { video.headers?.names()?.associateWith { video.headers!![it] ?: "" } } catch (e: Exception) { emptyMap<String, String>() }),
        "preferred" to (try { video.preferred } catch (e: Exception) { false }),
        "subtitles" to (try { 
            val tracks = video.subtitleTracks
            tracks.map { mapOf("file" to it.url, "label" to it.lang) } 
        } catch (e: Throwable) { 
            emptyList<Map<String, String>>() 
        }),
        "audios" to (try { video.audioTracks.map { mapOf("file" to it.url, "label" to it.lang) } } catch (e: Exception) { emptyList<Map<String, String>>() }),
        "timestamps" to (try { video.timestamps.map { mapOf("start" to it.start, "end" to it.end, "name" to it.name, "type" to it.type.name) } } catch (e: Exception) { emptyList<Map<String, Any>>() }),
        "mpvArgs" to (try { video.mpvArgs.toMap() } catch (e: Exception) { emptyMap<String, String>() }),
        "ffmpegStreamArgs" to (try { video.ffmpegStreamArgs.toMap() } catch (e: Exception) { emptyMap<String, String>() }),
        "ffmpegVideoArgs" to (try { video.ffmpegVideoArgs.toMap() } catch (e: Exception) { emptyMap<String, String>() }),
        "internalData" to (try { video.internalData } catch (e: Exception) { "" }),
        "initialized" to (try { video.initialized } catch (e: Exception) { false })
    )

    suspend fun fetchVideoListStream(className: String, url: String, name: String, onVideoFound: (String) -> Unit) {
        System.err.println("[INFO] fetchVideoListStream called for source '$className' (url '$url', name '$name')")
        try {
            val source = DesktopExtensionLoader.loadedAnimeSources[className]
                ?: run {
                    System.err.println("[WARN] AnimeSource not found for ID: '$className'. Available: ${DesktopExtensionLoader.loadedAnimeSources.keys}")
                    return
                }
            val episode = SEpisode.create().apply {
                val bUrl = (source as? AnimeHttpSource)?.baseUrl
                this.url = normalizeMediaUrl(url, bUrl)
                this.name = name
            }
            val hasHosters = checkHasHosters(source)

            if (hasHosters) {
                val hosters = try {
                    source.getHosterList(episode)
                } catch (e: CancellationException) {
                    throw e
                } catch (e: Throwable) {
                    emptyList()
                }

                if (hosters.isNotEmpty()) {
                    coroutineScope {
                        hosters.map { hoster ->
                            async(Dispatchers.IO) {
                                try {
                                    val hosterVideos = source.getVideoList(hoster)
                                    hosterVideos.forEach { v ->
                                        val resolved = if (!v.initialized && source is AnimeHttpSource) {
                                            try { source.resolveVideo(v) ?: v } catch (_: Exception) { v }
                                        } else {
                                            v
                                        }
                                        val combinedTitle = if (hoster.hosterName.isNotBlank() && !resolved.videoTitle.contains(hoster.hosterName, ignoreCase = true)) {
                                            "${hoster.hosterName} - ${resolved.videoTitle.ifBlank { "Default" }}"
                                        } else {
                                            resolved.videoTitle.ifBlank { hoster.hosterName.ifBlank { "Default" } }
                                        }
                                        val finalVideo = rewriteLocalVideoUrl(className, source, resolved.copy(videoTitle = combinedTitle))
                                        val videoJson = gson.toJson(videoToMap(finalVideo))
                                        onVideoFound(videoJson)
                                    }
                                } catch (e: Exception) {
                                    println("[Desktop_Hoster] Failed fetching videos from hoster '${hoster.hosterName}': ${e.message}")
                                }
                            }
                        }.awaitAll()
                    }
                    return
                }
            }

            try {
                val vids = source.getVideoList(episode)
                vids.forEach { v ->
                    val resolved = if (!v.initialized && source is AnimeHttpSource) {
                        try { source.resolveVideo(v) ?: v } catch (_: Exception) { v }
                    } else {
                        v
                    }
                    val finalVideo = rewriteLocalVideoUrl(className, source, resolved)
                    val videoJson = gson.toJson(videoToMap(finalVideo))
                    onVideoFound(videoJson)
                }
            } catch (e: Exception) {
                val hosters = try {
                    source.getHosterList(episode)
                } catch (err: CancellationException) {
                    throw err
                } catch (_: Throwable) {
                    emptyList()
                }
                if (hosters.isNotEmpty()) {
                    coroutineScope {
                        hosters.map { hoster ->
                            async(Dispatchers.IO) {
                                try {
                                    val hosterVideos = source.getVideoList(hoster)
                                    hosterVideos.forEach { v ->
                                        val resolved = if (!v.initialized && source is AnimeHttpSource) {
                                            try { source.resolveVideo(v) ?: v } catch (_: Exception) { v }
                                        } else {
                                            v
                                        }
                                        val combinedTitle = if (hoster.hosterName.isNotBlank() && !resolved.videoTitle.contains(hoster.hosterName, ignoreCase = true)) {
                                            "${hoster.hosterName} - ${resolved.videoTitle.ifBlank { "Default" }}"
                                        } else {
                                            resolved.videoTitle.ifBlank { hoster.hosterName.ifBlank { "Default" } }
                                        }
                                        val finalVideo = rewriteLocalVideoUrl(className, source, resolved.copy(videoTitle = combinedTitle))
                                        val videoJson = gson.toJson(videoToMap(finalVideo))
                                        onVideoFound(videoJson)
                                    }
                                } catch (err: Exception) {
                                    println("[Desktop_Hoster] Failed fetching videos from fallback hoster '${hoster.hosterName}': ${err.message}")
                                }
                            }
                        }.awaitAll()
                    }
                } else {
                    throw e
                }
            }
        } catch (e: Throwable) {
            System.err.println("[ERROR] fetchVideoListStream failed for source '$className' (url '$url'): ${e.javaClass.simpleName}: ${e.message}")
            e.printStackTrace()
        }
    }

    suspend fun fetchPageList(className: String, url: String, name: String, rawMemo: String? = null): String {
        return try {
            val source = DesktopExtensionLoader.loadedMangaSources[className]
                ?: run {
                    System.err.println("[WARN] MangaSource not found for ID: '$className'. Available: ${DesktopExtensionLoader.loadedMangaSources.keys}")
                    return "[]"
                }
            val chapter = SChapter.create().apply {
                val bUrl = (source as? HttpSource)?.baseUrl
                this.url = normalizeMediaUrl(url, bUrl)
                this.name = name
                var restoredMemo: JsonObject? = null
                if (!rawMemo.isNullOrBlank()) {
                    try {
                        restoredMemo = Json.parseToJsonElement(rawMemo) as? JsonObject
                    } catch (_: Exception) {}
                }
                if (restoredMemo == null) {
                    restoredMemo = chapterMemoCache[url] ?: chapterMemoCache[name]
                }
                this.memo = restoredMemo ?: kotlinx.serialization.json.JsonObject(emptyMap())
            }
            val pages = try {
                source.getPageList(chapter)
            } catch (e: Exception) {
                if (e.message?.contains("Refresh Chapter List", ignoreCase = true) == true && chapter.memo?.isEmpty() != false) {
                    val slug = url.removePrefix("/").substringBefore("/").takeIf { it.isNotBlank() }
                    if (slug != null) {
                        chapter.memo = buildJsonObject {
                            put("mangaSlug", JsonPrimitive(slug))
                        }
                        source.getPageList(chapter)
                    } else {
                        throw e
                    }
                } else {
                    throw e
                }
            }
            val httpSource = source as? HttpSource

            val sourceName = httpSource?.name?.lowercase() ?: ""
            val sourceClassName = className.lowercase()
            val isBypassed = sourceName.contains("mangadex") ||
                    sourceClassName.contains("mangadex")
            val isWhitelisted = sourceName.contains("mangafire") ||
                    sourceClassName.contains("mangafire")

            val overridesClient = try {
                val networkHelper = uy.kohesive.injekt.Injekt.get<eu.kanade.tachiyomi.network.NetworkHelper>()
                httpSource?.client !== networkHelper.client
            } catch (e: Exception) {
                false
            }

            val hasCustomGetImage = if (source is HttpSource) {
                try {
                    val method = source.javaClass.getMethod("getImage", eu.kanade.tachiyomi.source.model.Page::class.java, kotlin.coroutines.Continuation::class.java)
                    method.declaringClass != HttpSource::class.java
                } catch (e: Exception) {
                    false
                }
            } else {
                false
            }

            val useProxy = !isBypassed && (isWhitelisted || hasCustomGetImage || overridesClient)
            System.err.println("Source '${className}': isBypassed=$isBypassed, isWhitelisted=$isWhitelisted, hasCustomGetImage=$hasCustomGetImage, overridesClient=$overridesClient -> useProxy=$useProxy")
            val proxyPort = if (useProxy) MangaImageProxy.start() else 0

            return gson.toJson(pages.map { page ->
                val imageUrl = try {
                    if (source is HttpSource) {
                        source.imageRequest(page).url.toString()
                    } else {
                        page.imageUrl ?: ""
                    }
                } catch (e: Exception) {
                    System.err.println("Error getting imageRequest URL: ${e.message}")
                    e.printStackTrace()
                    page.imageUrl ?: ""
                }
                
                if (useProxy && proxyPort > 0) {
                    val proxyUrl = if (imageUrl.isNotEmpty() || page.url.isNotEmpty()) {
                        "http://127.0.0.1:$proxyPort/image?sourceId=${java.net.URLEncoder.encode(className, "UTF-8")}&imageUrl=${java.net.URLEncoder.encode(imageUrl, "UTF-8")}&pageUrl=${java.net.URLEncoder.encode(page.url ?: "", "UTF-8")}&pageNumber=${page.index}"
                    } else {
                        imageUrl
                    }
                    buildMap {
                        put("url", proxyUrl)
                        put("headers", emptyMap<String, String>())
                        page.musicKey?.let { put("musicKey", it) }
                    }
                } else {
                    val headersMap = try {
                        if (source is HttpSource) {
                            val reqHeaders = source.imageRequest(page).headers
                            val map = mutableMapOf<String, String>()
                            for (i in 0 until reqHeaders.size) {
                                map[reqHeaders.name(i)] = reqHeaders.value(i)
                            }
                            map
                        } else {
                            emptyMap()
                        }
                    } catch (e: Exception) {
                        System.err.println("Error getting imageRequest headers: ${e.message}")
                        e.printStackTrace()
                        emptyMap()
                    }
                    buildMap {
                        put("url", imageUrl)
                        put("headers", headersMap)
                        page.musicKey?.let { put("musicKey", it) }
                    }
                }
            })
        } catch (e: Exception) {
            System.err.println("[ERROR] fetchPageList failed for source '$className' (url '$url'): ${e.javaClass.simpleName}: ${e.message}")
            e.printStackTrace()
            "[]"
        }
    }

    suspend fun fetchNovelPageText(className: String, url: String, imageUrl: String?, index: Int): String {
        return try {
            val source = DesktopExtensionLoader.loadedMangaSources[className]
                ?: return ""
            val bUrl = (source as? HttpSource)?.baseUrl
            val page = eu.kanade.tachiyomi.source.model.Page(
                index = index,
                url = normalizeMediaUrl(url, bUrl),
                imageUrl = imageUrl
            )
            source.fetchPageText(page)
        } catch (e: Exception) {
            System.err.println("[ERROR] fetchNovelPageText failed for source '$className' (url '$url'): ${e.javaClass.simpleName}: ${e.message}")
            ""
        }
    }

    suspend fun resolveUrl(className: String, url: String): String {
        val source = DesktopExtensionLoader.loadedMangaSources[className] ?: return "null"
        return try {
            if (source is eu.kanade.tachiyomi.source.ResolvableSource && source.isResolvable(url)) {
                when (val res = source.resolve(url)) {
                    is eu.kanade.tachiyomi.source.ResolvableSource.Resource.Manga -> {
                        val map = res.manga.toDetailsMap().toMutableMap()
                        if (res.chapter != null) {
                            map["episodes"] = listOf(res.chapter.toDetailsMap())
                        }
                        gson.toJson(map)
                    }
                }
            } else if (source is eu.kanade.tachiyomi.source.online.ResolvableSource) {
                @Suppress("DEPRECATION")
                when (source.getUriType(url)) {
                    eu.kanade.tachiyomi.source.online.UriType.Manga -> {
                        source.getManga(url)?.let { gson.toJson(it.toDetailsMap()) } ?: "null"
                    }
                    eu.kanade.tachiyomi.source.online.UriType.Chapter -> {
                        source.getChapter(url)?.let { ch ->
                            gson.toJson(mapOf("title" to ch.name, "url" to ch.url, "episodes" to listOf(ch.toDetailsMap())))
                        } ?: "null"
                    }
                    else -> "null"
                }
            } else {
                "null"
            }
        } catch (e: Exception) {
            System.err.println("[ERROR] resolveUrl failed for source '$className' (url '$url'): ${e.message}")
            "null"
        }
    }

    fun getPreferences(sourceId: String, isAnime: Any?): String {
        val isAnimeBool = when (isAnime) {
            is Boolean -> isAnime
            is String -> isAnime.toBoolean()
            else -> false
        }
        sourcePreferences.remove(sourceId)
        val context = Injekt.get<Application>()
        val screen = EuPreferenceScreen(context)
        
        try {
            val sources = if (isAnimeBool) DesktopExtensionLoader.loadedAnimeSources else DesktopExtensionLoader.loadedMangaSources
            val source = sources[sourceId] ?: return "[]"
            var called = false
            if (isAnimeBool && source is ConfigurableAnimeSource) {
                source.setupPreferenceScreen(screen)
                called = true
            } else if (!isAnimeBool && source is ConfigurableSource) {
                source.setupPreferenceScreen(screen)
                called = true
            }
            if (!called) {
                try {
                    val method = source.javaClass.methods.find { it.name == "setupPreferenceScreen" }
                    if (method != null) {
                        method.invoke(source, screen)
                        called = true
                    }
                } catch (_: Exception) {}
            }
        } catch (e: Exception) {
            return "[]"
        }

        val list = mutableListOf<Map<String, Any?>>()
        val store = sourcePreferences.getOrPut(sourceId) { ConcurrentHashMap() }
        val prefs = context.getSharedPreferences("source_$sourceId", Context.MODE_PRIVATE)

        fun walk(group: PreferenceGroup) {
            for (i in 0 until group.getPreferenceCount()) {
                val p = group.getPreference(i)
                if (p.key != null) {
                    store[p.key] = PrefHandlers(p, p.getOnPreferenceClickListener(), p.getOnPreferenceChangeListener())
                    when (p) {
                        is ListPreference -> p.value = prefs.getString(p.key, p.value)
                        is MultiSelectListPreference -> {
                            val saved = prefs.getStringSet(p.key, p.values)
                            if (saved != null) p.values = saved.toMutableSet()
                        }
                        is SwitchPreferenceCompat -> p.isChecked = prefs.getBoolean(p.key, p.isChecked)
                        is EditTextPreference -> p.text = prefs.getString(p.key, p.text)
                        is CheckBoxPreference -> p.isChecked = prefs.getBoolean(p.key, p.isChecked)
                    }
                }

                var summary = p.summary?.toString()
                if (summary != null && summary.contains("%s")) {
                    summary = when (p) {
                        is ListPreference -> {
                            val index = p.entryValues?.indexOf(p.value) ?: -1
                            if (index >= 0 && p.entries != null && index < p.entries!!.size) {
                                summary.replace("%s", p.entries!![index].toString())
                            } else {
                                summary.replace("%s", p.value ?: "")
                            }
                        }
                        is EditTextPreference -> summary.replace("%s", p.text ?: "")
                        else -> summary
                    }
                }

                val map = mutableMapOf(
                    "key" to p.key,
                    "title" to p.title?.toString(),
                    "summary" to summary,
                    "enabled" to p.isEnabled,
                    "type" to when (p) {
                        is ListPreference -> "list"
                        is MultiSelectListPreference -> "multi_select"
                        is SwitchPreferenceCompat -> "switch"
                        is EditTextPreference -> "text"
                        is CheckBoxPreference -> "checkBox"
                        else -> "other"
                    },
                    "value" to when (p) {
                        is ListPreference -> p.value
                        is MultiSelectListPreference -> p.values?.toList()
                        is SwitchPreferenceCompat -> p.isChecked
                        is EditTextPreference -> p.text
                        is CheckBoxPreference -> p.isChecked
                        else -> null
                    }
                )

                if (p is ListPreference) {
                    map["entries"] = p.entries?.map { it.toString() }
                    map["entryValues"] = p.entryValues?.map { it.toString() }
                } else if (p is MultiSelectListPreference) {
                    map["entries"] = p.entries?.map { it.toString() }
                    map["entryValues"] = p.entryValues?.map { it.toString() }
                } else if (p is EditTextPreference) {
                    map["dialogTitle"] = p.dialogTitle?.toString()
                    map["dialogMessage"] = p.dialogMessage?.toString()
                }

                list += map
                if (p is PreferenceCategory) walk(p)
            }
        }
        walk(screen)
        return gson.toJson(list)
    }

    fun savePreference(sourceId: String, key: String, value: Any?, isAnime: Any?): String {
        val context = Injekt.get<Application>()
        val prefs = context.getSharedPreferences("source_$sourceId", Context.MODE_PRIVATE)
        val editor = prefs.edit()
        
        try {
            val hMap = sourcePreferences[sourceId]
            val handler = hMap?.get(key)
            
            if (handler != null) {
                val pref = handler.pref
                val newValue = when (pref) {
                    is MultiSelectListPreference -> {
                        when (value) {
                            is Iterable<*> -> value.map { it.toString() }.toSet()
                            else -> emptySet<String>()
                        }
                    }
                    is ListPreference -> value?.toString() ?: ""
                    is EditTextPreference -> value?.toString() ?: ""
                    is SwitchPreferenceCompat -> {
                        when (value) {
                            is Boolean -> value
                            is String -> value.toBoolean()
                            else -> value as? Boolean ?: false
                        }
                    }
                    is CheckBoxPreference -> {
                        when (value) {
                            is Boolean -> value
                            is String -> value.toBoolean()
                            else -> value as? Boolean ?: false
                        }
                    }
                    else -> value
                }

                val shouldSave = try {
                    handler.change?.onPreferenceChange(pref, newValue) ?: true
                } catch (e: Exception) { true }
                
                if (!shouldSave) return "success"

                when (pref) {
                    is SwitchPreferenceCompat -> {
                        val b = (newValue as? Boolean) ?: false
                        pref.isChecked = b
                        editor.putBoolean(key, b)
                    }
                    is CheckBoxPreference -> {
                        val b = (newValue as? Boolean) ?: false
                        pref.isChecked = b
                        editor.putBoolean(key, b)
                    }
                    is ListPreference -> {
                        val s = newValue?.toString() ?: ""
                        pref.value = s
                        editor.putString(key, s)
                    }
                    is EditTextPreference -> {
                        val s = newValue?.toString() ?: ""
                        pref.text = s
                        editor.putString(key, s)
                    }
                    is MultiSelectListPreference -> {
                        val set = (newValue as? Set<*>)?.map { it.toString() }?.toSet() ?: emptySet()
                        pref.values = set.toMutableSet()
                        editor.putStringSet(key, set)
                    }
                }
            } else {
                when (value) {
                    is Boolean -> editor.putBoolean(key, value)
                    is String -> editor.putString(key, value)
                    is Iterable<*> -> editor.putStringSet(key, value.map { it.toString() }.toSet())
                    else -> editor.putString(key, value?.toString())
                }
            }
            
            editor.apply()
            return "success"
        } catch (e: Exception) { return "failure" }
    }

    val classLoaders = mutableMapOf<String, java.net.URLClassLoader>()

    private fun isAssignableByClassName(clazz: Class<*>, targetNames: List<String>): Boolean {
        var current: Class<*>? = clazz
        while (current != null) {
            if (targetNames.contains(current.name)) return true
            for (iface in current.interfaces) {
                if (isInterfaceAssignable(iface, targetNames)) return true
            }
            current = current.superclass
        }
        return false
    }

    private fun isInterfaceAssignable(iface: Class<*>, targetNames: List<String>): Boolean {
        if (targetNames.contains(iface.name)) return true
        for (parent in iface.interfaces) {
            if (isInterfaceAssignable(parent, targetNames)) return true
        }
        return false
    }



    private fun canInstantiateDirectly(clazz: Class<*>): Boolean {
        return try {
            clazz.declaredConstructors.any { c ->
                c.parameterCount == 0 || (c.parameterCount == 1 && c.parameterTypes[0] == Context::class.java)
            } || clazz.declaredFields.any { f -> f.name == "INSTANCE" }
        } catch (t: Throwable) {
            System.err.println("    [CAN_INSTANTIATE FAIL] ${clazz.name}: ${t.javaClass.simpleName}: ${t.message}")
            t.printStackTrace(System.err)
            false
        }
    }

    private fun instantiateSource(clazz: Class<*>): Any? {
        if (!canInstantiateDirectly(clazz)) return null
        try {
            try {
                val constructor = clazz.getDeclaredConstructor(Context::class.java)
                constructor.isAccessible = true
                return constructor.newInstance(Injekt.get<Context>())
            } catch (e: NoSuchMethodException) {
            }
            val constructor = clazz.getDeclaredConstructor()
            constructor.isAccessible = true
            return constructor.newInstance()
        } catch (e: Throwable) {
            try {
                val field = clazz.getDeclaredField("INSTANCE")
                field.isAccessible = true
                return field.get(null)
            } catch (e2: Throwable) {
                 val cause = e.cause ?: e
                 System.err.println("    [INSTANTIATE ERROR] ${clazz.name} constructor failed: ${cause.javaClass.simpleName}: ${cause.message}")
                 cause.printStackTrace(System.err)
                 return null
             }
        }
    }

    private var initialized = false

    @JvmStatic
    fun initialize() {
        if (initialized) return
        
        val context = Application()
        
        Injekt.addSingletonFactory<Application> { context }
        Injekt.addSingletonFactory<Context> { context }
        Injekt.addSingletonFactory { NetworkHelper(context) }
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

        initialized = true
        System.err.println("Desktop Runtime initialized!")
    }

    private fun registerLoadedSource(
        instance: Any,
        extractedVersion: String,
        extractedPkgName: String,
        className: String,
        classLoader: java.net.URLClassLoader,
        jsonArray: com.google.gson.JsonArray
    ) {
        when (instance) {
            is eu.kanade.tachiyomi.animesource.AnimeSource -> {
                val extObj = com.google.gson.JsonObject().apply {
                    addProperty("id", instance.id.toString())
                    addProperty("name", instance.name)
                    addProperty("lang", instance.lang)
                    addProperty("type", "anime")
                    val baseUrl = (instance as? eu.kanade.tachiyomi.animesource.online.AnimeHttpSource)?.baseUrl ?: ""
                    addProperty("baseUrl", baseUrl)
                    addProperty("isNsfw", false)
                    addProperty("version", extractedVersion)
                    addProperty("pkgName", extractedPkgName)
                    addProperty("className", className)
                    addProperty("itemType", 1)
                    addProperty("hasUpdate", false)
                    addProperty("isObsolete", false)
                    addProperty("isShared", false)
                    addProperty("supportsLatest", (instance as? eu.kanade.tachiyomi.animesource.AnimeCatalogueSource)?.supportsLatest ?: false)
                    addProperty("supportsPopular", instance is eu.kanade.tachiyomi.animesource.AnimeCatalogueSource)
                }
                jsonArray.add(extObj)
                DesktopExtensionLoader.loadedAnimeSources[instance.id.toString()] = instance
                classLoaders[instance.id.toString()] = classLoader
                System.err.println("    [OK] AnimeSource: ${instance.name} (${instance.lang})")
            }
            is eu.kanade.tachiyomi.animesource.AnimeSourceFactory -> {
                try {
                    instance.createSources().forEach { src ->
                        val extObj = com.google.gson.JsonObject().apply {
                            addProperty("id", src.id.toString())
                            addProperty("name", src.name)
                            addProperty("lang", src.lang)
                            addProperty("type", "anime")
                            val baseUrl = (src as? eu.kanade.tachiyomi.animesource.online.AnimeHttpSource)?.baseUrl ?: ""
                            addProperty("baseUrl", baseUrl)
                            addProperty("isNsfw", false)
                            addProperty("version", extractedVersion)
                            addProperty("pkgName", extractedPkgName)
                            addProperty("className", src.javaClass.name)
                            addProperty("itemType", 1)
                            addProperty("hasUpdate", false)
                            addProperty("isObsolete", false)
                            addProperty("isShared", false)
                            addProperty("supportsLatest", (src as? eu.kanade.tachiyomi.animesource.AnimeCatalogueSource)?.supportsLatest ?: false)
                            addProperty("supportsPopular", src is eu.kanade.tachiyomi.animesource.AnimeCatalogueSource)
                        }
                        jsonArray.add(extObj)
                        DesktopExtensionLoader.loadedAnimeSources[src.id.toString()] = src
                        classLoaders[src.id.toString()] = classLoader
                        System.err.println("    [OK] AnimeSource (factory): ${src.name} (${src.lang})")
                    }
                } catch (e: Throwable) {
                    System.err.println("    [FACTORY ERROR] AnimeSourceFactory.createSources() failed: ${e.message}")
                }
            }
            is eu.kanade.tachiyomi.source.MangaSource -> {
                val isNovel = instance.isNovelSource
                val extObj = com.google.gson.JsonObject().apply {
                    addProperty("id", instance.id.toString())
                    addProperty("name", instance.name)
                    addProperty("lang", instance.lang)
                    addProperty("type", if (isNovel) "novel" else "manga")
                    val baseUrl = (instance as? eu.kanade.tachiyomi.source.online.HttpSource)?.baseUrl ?: ""
                    addProperty("baseUrl", baseUrl)
                    addProperty("isNsfw", false)
                    addProperty("version", extractedVersion)
                    addProperty("pkgName", extractedPkgName)
                    addProperty("className", className)
                    addProperty("itemType", if (isNovel) 2 else 0)
                    addProperty("hasUpdate", false)
                    addProperty("isObsolete", false)
                    addProperty("supportsLatest", (instance as? eu.kanade.tachiyomi.source.CatalogueSource)?.supportsLatest ?: false)
                    addProperty("supportsPopular", instance is eu.kanade.tachiyomi.source.CatalogueSource)
                }
                jsonArray.add(extObj)
                DesktopExtensionLoader.loadedMangaSources[instance.id.toString()] = instance
                classLoaders[instance.id.toString()] = classLoader
                System.err.println("    [OK] ${if (isNovel) "NovelSource" else "MangaSource"}: ${instance.name} (${instance.lang})")
            }
            is eu.kanade.tachiyomi.source.SourceFactory -> {
                try {
                    instance.createSources().filterIsInstance<eu.kanade.tachiyomi.source.MangaSource>().forEach { src ->
                        val isNovel = src.isNovelSource
                        val extObj = com.google.gson.JsonObject().apply {
                            addProperty("id", src.id.toString())
                            addProperty("name", src.name)
                            addProperty("lang", src.lang)
                            addProperty("type", if (isNovel) "novel" else "manga")
                            val baseUrl = (src as? eu.kanade.tachiyomi.source.online.HttpSource)?.baseUrl ?: ""
                            addProperty("baseUrl", baseUrl)
                            addProperty("isNsfw", false)
                            addProperty("version", extractedVersion)
                            addProperty("pkgName", extractedPkgName)
                            addProperty("className", src.javaClass.name)
                            addProperty("itemType", if (isNovel) 2 else 0)
                            addProperty("hasUpdate", false)
                            addProperty("isObsolete", false)
                            addProperty("supportsLatest", (src as? eu.kanade.tachiyomi.source.CatalogueSource)?.supportsLatest ?: false)
                            addProperty("supportsPopular", src is eu.kanade.tachiyomi.source.CatalogueSource)
                        }
                        jsonArray.add(extObj)
                        DesktopExtensionLoader.loadedMangaSources[src.id.toString()] = src
                        classLoaders[src.id.toString()] = classLoader
                        System.err.println("    [OK] ${if (isNovel) "NovelSource" else "MangaSource"} (factory): ${src.name} (${src.lang})")
                    }
                } catch (e: Throwable) {
                    System.err.println("    [FACTORY ERROR] SourceFactory.createSources() failed: ${e.message}")
                }
            }
        }
    }

    fun loadExtensions(folderPath: String): String {
        initialize()
        val folder = java.io.File(folderPath)
        System.err.println("Scanning for JARs in: " + folder.absolutePath)
        
        if (!folder.exists() || !folder.isDirectory) {
            System.err.println("Folder does not exist or is not a directory!")
            return "[]"
        }

        val jsonArray = com.google.gson.JsonArray()
        val animeTargetNames = listOf(
            "eu.kanade.tachiyomi.animesource.AnimeSource",
            "eu.kanade.tachiyomi.animesource.AnimeCatalogueSource",
            "eu.kanade.tachiyomi.animesource.online.AnimeHttpSource"
        )
        val mangaTargetNames = listOf(
            "eu.kanade.tachiyomi.source.MangaSource",
            "eu.kanade.tachiyomi.source.Source",
            "eu.kanade.tachiyomi.source.NovelSource",
            "eu.kanade.tachiyomi.source.CatalogueSource",
            "eu.kanade.tachiyomi.source.online.HttpSource"
        )

        folder.listFiles { file -> file.extension == "jar" }?.forEach { jar ->
            System.err.println("Processing JAR: ${jar.name}")
            try {
                if (!JarFixer.isFixed(jar)) {
                    try {
                        JarFixer.fixStackmapFrames(jar)
                    } catch (e: Throwable) {
                        System.err.println("    [FIX ERROR] JarFixer failed on ${jar.name}: ${e.message}")
                    }
                }

                val tempJar = java.io.File.createTempFile("ext_${jar.nameWithoutExtension}_", ".jar")
                tempJar.deleteOnExit()
                jar.copyTo(tempJar, overwrite = true)

                val classLoader = com.anymex.desktop.ChildFirstURLClassLoader(arrayOf(tempJar.toURI().toURL()), DesktopExtensionLoader::class.java.classLoader)

                var extMeta: ExtensionMeta? = null
                try {
                    java.util.jar.JarFile(tempJar).use { jf ->
                        val entry = jf.getJarEntry("META-INF/anymex-extension.json")
                            ?: jf.getJarEntry("META-INF/miwayomi-extension.json")
                        if (entry != null) {
                            val text = jf.getInputStream(entry).bufferedReader().use { it.readText() }
                            extMeta = gson.fromJson(text, ExtensionMeta::class.java)
                        }
                    }
                } catch (_: Throwable) {}

                if (extMeta != null) {
                    val meta = extMeta!!
                    val classesToLoad = meta.sourceClasses + listOfNotNull(meta.factoryClass)
                    for (cName in classesToLoad) {
                        val fqcn = PackageTools.resolveClassName(cName, meta.pkgName)
                        try {
                            val clazz = Class.forName(fqcn, false, classLoader)
                            val instance = instantiateSource(clazz)
                            if (instance != null) {
                                registerLoadedSource(instance, meta.versionName, meta.pkgName, fqcn, classLoader, jsonArray)
                            }
                        } catch (e: Throwable) {
                            System.err.println("    [LOAD ERROR] $fqcn: ${e.message}")
                        }
                    }
                } else {
                    var extractedVersion = "1.0.0"
                    var extractedPkgName = jar.nameWithoutExtension

                    val zipFile1 = java.util.zip.ZipFile(jar)
                    for (entry in zipFile1.entries()) {
                        if (entry.name.endsWith("BuildConfig.class")) {
                            val className = entry.name.replace('/', '.').replace('\\', '.').removeSuffix(".class")
                            try {
                                val clazz = Class.forName(className, false, classLoader)
                                try { extractedVersion = clazz.getField("VERSION_NAME").get(null) as String } catch(_: Throwable) {}
                                try { 
                                    val appId = clazz.getField("APPLICATION_ID").get(null) as String 
                                    if (appId.isNotEmpty()) {
                                        extractedPkgName = appId
                                    }
                                } catch(_: Throwable) {}
                            } catch (e: Throwable) {
                                System.err.println("    [BUILDCONFIG] Could not parse BuildConfig: ${e.javaClass.simpleName}: ${e.message}")
                            }
                            break
                        }
                    }
                    zipFile1.close()

                    val zipFile = java.util.zip.ZipFile(jar)
                    val entries = zipFile.entries()
                    
                    while (entries.hasMoreElements()) {
                        val entry = entries.nextElement()
                        if (entry.name.endsWith(".class") && !entry.name.contains("$")) {
                            val className = entry.name.replace('/', '.').replace('\\', '.').removeSuffix(".class")

                            if (className.startsWith("kotlin.") || className.startsWith("kotlinx.") || className.startsWith("android.") || className.startsWith("androidx.")) continue
                            if (className.contains(".dto.")) continue

                            try {
                                val clazz = try {
                                    Class.forName(className, false, classLoader)
                                } catch (e: Throwable) {
                                    System.err.println("    [CLASS LOAD FAIL] $className: ${e.javaClass.simpleName}: ${e.message}")
                                    continue
                                }

                                if (clazz.isInterface || java.lang.reflect.Modifier.isAbstract(clazz.modifiers)) continue

                                val isAnimeType = try { isAssignableByClassName(clazz, animeTargetNames) } catch (e: Throwable) { false }
                                val isAnimeFactory = if (!isAnimeType) try { isAssignableByClassName(clazz, listOf("eu.kanade.tachiyomi.animesource.AnimeSourceFactory")) } catch (e: Throwable) { false } else false
                                val isMangaType = if (!isAnimeType && !isAnimeFactory) try { isAssignableByClassName(clazz, mangaTargetNames) } catch (e: Throwable) { false } else false
                                val isMangaFactory = if (!isAnimeType && !isAnimeFactory && !isMangaType) try { isAssignableByClassName(clazz, listOf("eu.kanade.tachiyomi.source.SourceFactory")) } catch (e: Throwable) { false } else false

                                if (isAnimeType || isAnimeFactory || isMangaType || isMangaFactory) {
                                    val instance = try { instantiateSource(clazz) } catch (e: Throwable) { null }
                                    if (instance != null) {
                                        registerLoadedSource(instance, extractedVersion, extractedPkgName, className, classLoader, jsonArray)
                                    }
                                }
                            } catch (e: Throwable) {
                                System.err.println("    [SKIP] $className: ${e.javaClass.simpleName}: ${e.message}")
                            }
                        }
                    }
                    zipFile.close()
                }
            } catch (e: Throwable) {
                System.err.println("    [JAR ERROR] Failed to process ${jar.name}: ${e.javaClass.simpleName}: ${e.message}")
                e.printStackTrace(System.err)
            }
        }
        
        return gson.toJson(jsonArray)
    }

    fun stopHttpServer(sourceId: String, isAnime: Boolean) {
        if (!isAnime) return
        try {
            val source = DesktopExtensionLoader.loadedAnimeSources[sourceId] as? eu.kanade.tachiyomi.animesource.online.AnimeHttpSource
            val server = activeHttpServers.remove(sourceId) ?: source?.server ?: return
            if (server.isRunning()) {
                server.stop()
                System.err.println("Successfully stopped HTTP server for source: $sourceId")
            }
        } catch (e: Exception) {
            System.err.println("Error stopping HTTP server for $sourceId: ${e.message}")
        }
    }

    fun getFilterList(className: String, isAnime: Boolean): String {
        return try {
            if (isAnime) {
                val source = DesktopExtensionLoader.loadedAnimeSources[className] as? AnimeCatalogueSource
                    ?: return "[]"
                val filterList = try { source.getFilterList() } catch (e: Throwable) {
                    System.err.println("[WARN] getFilterList failed for anime source '$className': ${e.javaClass.simpleName}: ${e.message}")
                    e.printStackTrace()
                    return "[]"
                }
                val serialized = filterList.list.map { serializeAnimeFilter(it) }
                gson.toJson(serialized)
            } else {
                val source = DesktopExtensionLoader.loadedMangaSources[className] as? CatalogueSource
                    ?: return "[]"
                val filterList = try { source.getFilterList() } catch (e: Throwable) {
                    System.err.println("[WARN] getFilterList failed for manga source '$className': ${e.javaClass.simpleName}: ${e.message}")
                    e.printStackTrace()
                    return "[]"
                }
                val serialized = filterList.list.map { serializeMangaFilter(it) }
                gson.toJson(serialized)
            }
        } catch (e: Exception) {
            e.printStackTrace()
            "[]"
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

    fun unloadExtension(sourceId: String) {
        DesktopExtensionLoader.loadedAnimeSources.remove(sourceId)
        DesktopExtensionLoader.loadedMangaSources.remove(sourceId)
        sourcePreferences.remove(sourceId)
        try {
            classLoaders.remove(sourceId)?.close()
            System.err.println("Successfully closed ClassLoader and unloaded extension: $sourceId")
        } catch (e: Exception) {
            System.err.println("Error closing classloader for $sourceId: ${e.message}")
        }
    }
}
