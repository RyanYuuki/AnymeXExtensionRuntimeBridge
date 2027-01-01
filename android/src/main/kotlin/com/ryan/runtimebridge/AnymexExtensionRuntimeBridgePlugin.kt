package com.ryan.runtimebridge

import android.app.Activity
import android.content.Context
import android.util.Log
import dalvik.system.DexClassLoader
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.embedding.engine.plugins.activity.ActivityAware
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.EventChannel.EventSink as MethodEventSink
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.MethodChannel.Result as MethodResult
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.isActive
import kotlinx.coroutines.cancel
import kotlinx.coroutines.delay
import android.net.Uri
import java.io.File
import java.io.FileOutputStream
import java.io.InputStream
import java.lang.reflect.Method
import java.lang.reflect.Proxy
import java.lang.reflect.InvocationHandler

class AnymexExtensionRuntimeBridgePlugin : FlutterPlugin, ActivityAware {

    private val TAG = "AnymeXBridge"
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)

    private lateinit var anymeXChannel: MethodChannel
    private lateinit var aniyomiChannel: MethodChannel
    private lateinit var tsundokuChannel: MethodChannel
    private lateinit var cloudStreamChannel: MethodChannel
    private lateinit var kotatsuChannel: MethodChannel
    private lateinit var shosetsuChannel: MethodChannel
    private lateinit var ireaderChannel: MethodChannel
    private lateinit var videoStreamEventChannel: EventChannel
    private lateinit var aniyomiVideoStreamEventChannel: EventChannel
    private lateinit var loggingChannel: MethodChannel

    private var context: Context? = null
    private var activity: Activity? = null

    private var runtimeBridge: Any? = null
    private var bridgeClass: Class<*>? = null
    private val methodCache = java.util.concurrent.ConcurrentHashMap<String, Method>()
    private var videoStreamJob: kotlinx.coroutines.Job? = null
    private var aniyomiVideoStreamJob: kotlinx.coroutines.Job? = null
    
    private var currentVideoStreamToken: String? = null
    private var currentVideoStreamUrl: String? = null
    private var currentAniyomiVideoStreamToken: String? = null
    private var currentAniyomiVideoStreamUrl: String? = null
    private var isDevLoad: Boolean = false

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        context = binding.applicationContext
        try {
            Class.forName("androidx.appcompat.app.AppCompatDelegate")
                .getMethod("setCompatVectorFromResourcesEnabled", Boolean::class.javaPrimitiveType)
                .invoke(null, true)
        } catch (_: Throwable) {
        }

        anymeXChannel = MethodChannel(binding.binaryMessenger, "anymeXBridge")
        anymeXChannel.setMethodCallHandler { call, result -> handleAnymeX(call, result) }

        aniyomiChannel = MethodChannel(binding.binaryMessenger, "aniyomiExtensionBridge")
        aniyomiChannel.setMethodCallHandler { call, result -> handleAniyomi(call, result) }

        tsundokuChannel = MethodChannel(binding.binaryMessenger, "tsundokuExtensionBridge")
        tsundokuChannel.setMethodCallHandler { call, result -> handleTsundoku(call, result) }

        cloudStreamChannel = MethodChannel(binding.binaryMessenger, "cloudstreamExtensionBridge")
        cloudStreamChannel.setMethodCallHandler { call, result -> handleCloudStream(call, result) }

        kotatsuChannel = MethodChannel(binding.binaryMessenger, "kotatsuExtensionBridge")
        kotatsuChannel.setMethodCallHandler { call, result -> handleKotatsu(call, result) }

        shosetsuChannel = MethodChannel(binding.binaryMessenger, "shosetsuExtensionBridge")
        shosetsuChannel.setMethodCallHandler { call, result -> handleShosetsu(call, result) }
        ireaderChannel = MethodChannel(binding.binaryMessenger, "ireaderExtensionBridge")
        ireaderChannel.setMethodCallHandler { call, result -> handleIReader(call, result) }

        videoStreamEventChannel = EventChannel(binding.binaryMessenger, "cloudstreamExtensionBridge/videoStream")
        videoStreamEventChannel.setStreamHandler(object : EventChannel.StreamHandler {
            override fun onListen(arguments: Any?, events: MethodEventSink?) {
                val args = arguments as? Map<*, *> ?: return
                val apiName = args["apiName"] as? String ?: return
                val url = args["url"] as? String ?: return
                val sessionToken = (args["parameters"] as? Map<String, Any?>)?.get("token") as? String
                val params = (args["parameters"] as? Map<String, Any?>)?.toMutableMap() ?: mutableMapOf()
                if (args.containsKey("token")) {
                    params["token"] = args["token"]
                }
                handleVideoStream(apiName, url, params, events, sessionToken)
            }
            override fun onCancel(arguments: Any?) {
                videoStreamJob?.cancel()
                videoStreamJob = null
            }
        })

        aniyomiVideoStreamEventChannel = EventChannel(binding.binaryMessenger, "aniyomiExtensionBridge/videoStream")
        aniyomiVideoStreamEventChannel.setStreamHandler(object : EventChannel.StreamHandler {
            override fun onListen(arguments: Any?, events: MethodEventSink?) {
                val args = arguments as? Map<*, *> ?: return
                val sourceId = args["sourceId"] as? String ?: return
                val episode = (args["episode"] as? Map<String, Any?>) ?: return
                val sessionToken = (args["parameters"] as? Map<String, Any?>)?.get("token") as? String
                val params = (args["parameters"] as? Map<String, Any?>)?.toMutableMap() ?: mutableMapOf()
                if (args.containsKey("token")) {
                    params["token"] = args["token"]
                }
                handleAniyomiVideoStream(sourceId, episode, params, events, sessionToken)
            }
            override fun onCancel(arguments: Any?) {
                aniyomiVideoStreamJob?.cancel()
                aniyomiVideoStreamJob = null
            }
        })

        loggingChannel = MethodChannel(binding.binaryMessenger, "anymexLogger")
        loggingChannel.setMethodCallHandler { call, result ->
            if (call.method == "ready") {
                flutterReady = true
                logQueue.forEach { logMap ->
                    try {
                        loggingChannel.invokeMethod("log", logMap)
                    } catch (e: Exception) {}
                }
                logQueue.clear()
                result.success(null)
            } else {
                result.notImplemented()
            }
        }
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        anymeXChannel.setMethodCallHandler(null)
        aniyomiChannel.setMethodCallHandler(null)
        cloudStreamChannel.setMethodCallHandler(null)
        kotatsuChannel.setMethodCallHandler(null)
        videoStreamEventChannel.setStreamHandler(null)
        videoStreamJob?.cancel()
        aniyomiVideoStreamEventChannel.setStreamHandler(null)
        aniyomiVideoStreamJob?.cancel()
        scope.cancel()
    }

    override fun onAttachedToActivity(binding: ActivityPluginBinding) {
        activity = binding.activity
        try {
            Class.forName("androidx.appcompat.app.AppCompatDelegate")
                .getMethod("setCompatVectorFromResourcesEnabled", Boolean::class.javaPrimitiveType)
                .invoke(null, true)
        } catch (_: Throwable) {
        }
    }

    override fun onDetachedFromActivityForConfigChanges() {
        activity = null
    }

    override fun onReattachedToActivityForConfigChanges(binding: ActivityPluginBinding) {
        activity = binding.activity
    }

    override fun onDetachedFromActivity() {
        activity = null
    }

    private fun loadAnymeXRuntimeHost(apkPath: String, settingsMap: Map<String, Any?>? = null): Boolean {
        Log.i(TAG, "loadAnymeXRuntimeHost called with: $apkPath")
        val ctx = context ?: run {
            Log.e(TAG, "loadAnymeXRuntimeHost: context is null")
            return false
        }

        return try {
            runtimeBridge = null
            bridgeClass = null
            methodCache.clear()

            val loaded = RuntimeLoader.loadRuntime(ctx, apkPath)
            bridgeClass = loaded.bridgeClass
            runtimeBridge = loaded.bridgeInstance

            try {
                val loggerClass = loaded.bridgeClass.classLoader?.loadClass("com.anymex.runtimehost.Logger")
                    ?: ctx.classLoader.loadClass("com.anymex.runtimehost.Logger")
                val setLogCallbackMethod = loggerClass.getMethod("setLogCallback", Any::class.java, Method::class.java)
                val ourLogMethod = AnymexExtensionRuntimeBridgePlugin::class.java.getMethod(
                    "logFromHost",
                    String::class.java,
                    String::class.java,
                    String::class.java
                )
                setLogCallbackMethod.invoke(null, this, ourLogMethod)
                Log.i(TAG, "Logger callback registered successfully.")
            } catch (e: Throwable) {
                Log.e(TAG, "Failed to register Logger callback: ${e.message}")
            }

            Log.i(TAG, "AnymeX Runtime Bridge initialized successfully")

            try {
                call("initialize", ctx, settingsMap)
            } catch (e: Throwable) {
                Log.e(TAG, "Failed to initialize RuntimeBridge: ${e.message}")
                logToFlutter("ERROR", "BRIDGE_INIT", "Failed to initialize RuntimeBridge: ${e.message}\n${Log.getStackTraceString(e)}")
            }

            Log.i(TAG, "Runtime Host loaded successfully")
            true
        } catch (e: Throwable) {
            Log.e(TAG, "Failed to load Runtime Host APK: ${e.message}")
            logToFlutter("ERROR", "BRIDGE_LOAD", "Failed to load Runtime Host APK: ${e.message}\n${Log.getStackTraceString(e)}")
            false
        }
    }

    private fun handleAnymeX(call: MethodCall, result: MethodResult) {
        when (call.method) {
            "getAbi" -> {
                val primaryAbi = RuntimeLoader.getProcessSupportedAbis(context).firstOrNull() ?: "arm64-v8a"
                result.success(primaryAbi)
            }
            "loadAnymeXRuntimeHost" -> {
                val path = call.argument<String>("path")
                val settingsMap = call.argument<Map<String, Any?>>("settings")
                if (path.isNullOrBlank()) {
                    result.error("INVALID_ARG", "path is required", null)
                    return
                }
                scope.launch {
                    try {
                        val ok = loadAnymeXRuntimeHost(path, settingsMap)
                        withContext(Dispatchers.Main) {
                            if (ok) result.success(true)
                            else result.error("LOAD_FAILED", "Failed to load runtime host APK", null)
                        }
                    } catch (e: Throwable) {
                        sendError(result, "loadAnymeXRuntimeHost", e)
                    }
                }
            }
            "isLoaded" -> {
                Log.d(TAG, "isLoaded check: runtimeBridge=$runtimeBridge, bridgeClass=$bridgeClass")
                result.success(runtimeBridge != null)
            }
            "cancelRequest" -> {
                val token = call.argument<String>("token")
                if (token != null) {
                    val ok = call("cancelRequest", token) as? Boolean ?: false
                    result.success(ok)
                } else {
                    result.error("INVALID_ARG", "token is required", null)
                }
            }
            "setCookies" -> {
                val url = call.argument<String>("url")
                val cookieString = call.argument<String>("cookieString")
                if (url.isNullOrBlank() || cookieString == null) {
                    result.error("INVALID_ARG", "url and cookieString are required", null)
                    return
                }
                try {
                    val mgr = android.webkit.CookieManager.getInstance()
                    mgr.setAcceptCookie(true)
                    cookieString.split(";").map { it.trim() }.filter { it.isNotEmpty() }.forEach { cookie ->
                        mgr.setCookie(url, cookie)
                    }
                    mgr.flush()
                    Log.d(TAG, "setCookies: applied ${cookieString.split(";").size} cookie(s) for $url")
                    result.success(null)
                } catch (e: Exception) {
                    Log.e(TAG, "setCookies failed: ${e.message}")
                    result.error("COOKIE_ERROR", e.message, null)
                }
            }
            "setUserAgent" -> {
                val url = call.argument<String>("url")
                val userAgent = call.argument<String>("userAgent")
                if (url.isNullOrBlank() || userAgent.isNullOrBlank()) {
                    result.error("INVALID_ARG", "url and userAgent are required", null)
                    return
                }
                try {
                    val host = android.net.Uri.parse(url).host ?: url
                    System.setProperty("anymex.ua.$host", userAgent)
                    Log.d(TAG, "setUserAgent: stored UA for host=$host")
                    result.success(null)
                } catch (e: Exception) {
                    Log.e(TAG, "setUserAgent failed: ${e.message}")
                    result.error("UA_ERROR", e.message, null)
                }
            }
            "setDns" -> {
                val mode = call.argument<String>("mode")
                val url = call.argument<String>("url")
                val ip = call.argument<String>("ip")
                try {
                    call("setDns", mode, url, ip)
                    result.success(true)
                } catch (e: Exception) {
                    Log.e(TAG, "setDns failed: ${e.message}")
                    result.error("DNS_ERROR", e.message, null)
                }
            }
            "clearCookies" -> {
                val url = call.argument<String>("url")
                try {
                    val mgr = android.webkit.CookieManager.getInstance()
                    if (url.isNullOrBlank()) {
                        mgr.removeAllCookies(null)
                        mgr.flush()
                    } else {
                        val host = android.net.Uri.parse(url).host ?: url
                        val hostUrl = if (url.startsWith("http")) url else "https://$host"
                        listOf(hostUrl, "https://$host", "https://www.$host").forEach { targetUrl ->
                            val cookies = mgr.getCookie(targetUrl)
                            if (!cookies.isNullOrEmpty()) {
                                cookies.split(";").map { it.trim() }.filter { it.isNotEmpty() }.forEach { cookie ->
                                    val name = cookie.substringBefore("=").trim()
                                    if (name.isNotEmpty()) {
                                        mgr.setCookie(targetUrl, "$name=; Max-Age=0; path=/")
                                        mgr.setCookie(targetUrl, "$name=; Max-Age=0; path=/; domain=.$host")
                                        mgr.setCookie(targetUrl, "$name=; Max-Age=0; path=/; domain=$host")
                                    }
                                }
                            }
                        }
                        mgr.flush()
                        System.clearProperty("anymex.ua.$host")
                        if (host.startsWith("www.")) {
                            System.clearProperty("anymex.ua.${host.removePrefix("www.")}")
                        }
                    }
                    result.success(null)
                } catch (e: Exception) {
                    Log.e(TAG, "clearCookies failed: ${e.message}")
                    result.error("COOKIE_ERROR", e.message, null)
                }
            }
            "clearCache" -> {
                try {
                    val ctx = effectiveContext() ?: context
                    if (ctx != null) {
                        File(ctx.externalCacheDir ?: ctx.cacheDir, "network_cache").deleteRecursively()
                        File(ctx.cacheDir, "manga_pages_cache").deleteRecursively()
                    }
                    result.success(null)
                } catch (e: Exception) {
                    Log.e(TAG, "clearCache failed: ${e.message}")
                    result.error("CACHE_ERROR", e.message, null)
                }
            }
            else -> result.notImplemented()

        }
    }

    @Suppress("UNCHECKED_CAST")
    private fun handleAniyomi(call: MethodCall, result: MethodResult) {
        if (!ensureLoaded(result)) return
        val ctx = effectiveContext() ?: return result.error("NO_CTX", "No context", null)

        scope.launch {
            try {
                val res: Any? = when (call.method) {
                    "getInstalledAnimeExtensions" -> {
                        val path = call.arguments as? String?
                        call("getInstalledAnimeExtensions", ctx, path)
                    }
                    "getInstalledMangaExtensions" -> {
                        val path = call.arguments as? String?
                        call("getInstalledMangaExtensions", ctx, path)
                    }
                    "installSourceInternal" -> {
                        val apkPath = call.argument<String>("apkPath")
                        val isAnime = call.argument<Boolean>("isAnime") ?: true
                        if (apkPath.isNullOrBlank()) {
                            result.error("INVALID_ARG", "apkPath is required", null)
                            return@launch
                        }
                        val success = installSourceInternal(ctx, apkPath, isAnime)
                        withContext(Dispatchers.Main) { result.success(success) }
                        return@launch
                    }
                    "uninstallSourceInternal" -> {
                        val packageName = call.argument<String>("packageName")
                        val isAnime = call.argument<Boolean>("isAnime") ?: true
                        if (packageName.isNullOrBlank()) {
                            result.error("INVALID_ARG", "packageName is required", null)
                            return@launch
                        }
                        val success = uninstallSourceInternal(ctx, packageName, isAnime)
                        withContext(Dispatchers.Main) { result.success(success) }
                        return@launch
                    }
                    "getPopular" -> {
                        val args = call.arguments as Map<*, *>
                        call("aniyomiGetPopular", ctx,
                            args["sourceId"] as String,
                            args["isAnime"] as Boolean,
                            args["page"] as Int,
                            args["parameters"] as? Map<String, Any?>)
                    }
                    "getLatestUpdates" -> {
                        val args = call.arguments as Map<*, *>
                        call("aniyomiGetLatestUpdates", ctx,
                            args["sourceId"] as String,
                            args["isAnime"] as Boolean,
                            args["page"] as Int,
                            args["parameters"] as? Map<String, Any?>)
                    }
                    "search" -> {
                        val args = call.arguments as Map<*, *>
                        call("aniyomiSearch", ctx,
                            args["sourceId"] as String,
                            args["isAnime"] as Boolean,
                            args["query"] as String,
                            args["page"] as Int,
                            args["filters"] as? List<*>,
                            args["parameters"] as? Map<String, Any?>)
                    }
                    "getFilterList" -> {
                        val args = call.arguments as Map<*, *>
                        call("aniyomiGetFilterList", ctx,
                            args["sourceId"] as String,
                            args["isAnime"] as Boolean)
                    }
                    "getDetail" -> {
                        val args = call.arguments as Map<*, *>
                        call("aniyomiGetDetail", ctx,
                            args["sourceId"] as String,
                            args["isAnime"] as Boolean,
                            args["media"] as Map<String, Any?>,
                            args["parameters"] as? Map<String, Any?>)
                    }
                    "getSeasonEpisodes" -> {
                        val args = call.arguments as Map<*, *>
                        call("getSeasonEpisodes", ctx,
                            args["sourceId"] as String,
                            args["season"] as Map<String, Any?>,
                            args["parameters"] as? Map<String, Any?>)
                    }
                    "getVideoList" -> {
                        val args = call.arguments as Map<*, *>
                        call("aniyomiGetVideoList", ctx,
                            args["sourceId"] as String,
                            args["isAnime"] as Boolean,
                            args["episode"] as Map<String, Any?>,
                            args["parameters"] as? Map<String, Any?>)
                    }
                    "stopHttpServer" -> {
                        val args = call.arguments as Map<*, *>
                        call("aniyomiStopHttpServer", ctx,
                            args["sourceId"] as String,
                            args["isAnime"] as Boolean)
                    }
                    "getImageBytes" -> {
                        val args = call.arguments as Map<*, *>
                        call("aniyomiGetImageBytes", ctx,
                            args["sourceId"] as String,
                            args["isAnime"] as Boolean,
                            args["url"] as String)
                    }
                    "getPageList" -> {
                        val args = call.arguments as Map<*, *>
                        call("aniyomiGetPageList", ctx,
                            args["sourceId"] as String,
                            args["isAnime"] as Boolean,
                            args["episode"] as Map<String, Any?>,
                            args["parameters"] as? Map<String, Any?>)
                    }
                    "getPreference" -> {
                        val args = call.arguments as Map<*, *>
                        call("aniyomiGetPreference", ctx,
                            args["sourceId"] as String,
                            args["isAnime"] as Boolean)
                    }
                    "saveSourcePreference" -> {
                        val args = call.arguments as Map<*, *>
                        call("aniyomiSavePreference", ctx,
                            args["sourceId"] as String,
                            args["key"] as String,
                            args["action"] as? String,
                            args["value"])
                    }
                    "resolveUrl" -> {
                        val args = call.arguments as Map<*, *>
                        call("aniyomiResolveUrl", ctx,
                            args["sourceId"] as String,
                            args["isAnime"] as? Boolean ?: false,
                            args["url"] as String)
                    }
                    else -> { withContext(Dispatchers.Main) { result.notImplemented() }; return@launch }
                }
                withContext(Dispatchers.Main) { result.success(res) }
            } catch (e: Throwable) {
                sendError(result, "Aniyomi.${call.method}", e)
            }
        }
    }

    @Suppress("UNCHECKED_CAST")
    private fun handleTsundoku(call: MethodCall, result: MethodResult) {
        if (!ensureLoaded(result)) return
        val ctx = effectiveContext() ?: return result.error("NO_CTX", "No context", null)

        scope.launch {
            try {
                val res: Any? = when (call.method) {
                    "getInstalledNovelExtensions" -> {
                        val path = call.arguments as? String?
                        call("getInstalledNovelExtensions", ctx, path)
                    }
                    "installSourceInternal" -> {
                        val apkPath = call.argument<String>("apkPath")
                        if (apkPath.isNullOrBlank()) {
                            result.error("INVALID_ARG", "apkPath is required", null)
                            return@launch
                        }
                        val success = installSourceInternal(ctx, apkPath, false)
                        withContext(Dispatchers.Main) { result.success(success) }
                        return@launch
                    }
                    "uninstallSourceInternal" -> {
                        val packageName = call.argument<String>("packageName")
                        if (packageName.isNullOrBlank()) {
                            result.error("INVALID_ARG", "packageName is required", null)
                            return@launch
                        }
                        val success = uninstallSourceInternal(ctx, packageName, false)
                        withContext(Dispatchers.Main) { result.success(success) }
                        return@launch
                    }
                    "getPopular" -> {
                        val args = call.arguments as Map<*, *>
                        call("aniyomiGetPopular", ctx,
                            args["sourceId"] as String,
                            false,
                            args["page"] as Int,
                            args["parameters"] as? Map<String, Any?>)
                    }
                    "getLatestUpdates" -> {
                        val args = call.arguments as Map<*, *>
                        call("aniyomiGetLatestUpdates", ctx,
                            args["sourceId"] as String,
                            false,
                            args["page"] as Int,
                            args["parameters"] as? Map<String, Any?>)
                    }
                    "search" -> {
                        val args = call.arguments as Map<*, *>
                        call("aniyomiSearch", ctx,
                            args["sourceId"] as String,
                            false,
                            args["query"] as String,
                            args["page"] as Int,
                            args["filters"] as? List<*>,
                            args["parameters"] as? Map<String, Any?>)
                    }
                    "getFilterList" -> {
                        val args = call.arguments as Map<*, *>
                        call("aniyomiGetFilterList", ctx,
                            args["sourceId"] as String,
                            false)
                    }
                    "getDetail" -> {
                        val args = call.arguments as Map<*, *>
                        call("aniyomiGetDetail", ctx,
                            args["sourceId"] as String,
                            false,
                            args["media"] as Map<String, Any?>,
                            args["parameters"] as? Map<String, Any?>)
                    }
                    "getPageList" -> {
                        val args = call.arguments as Map<*, *>
                        call("aniyomiGetPageList", ctx,
                            args["sourceId"] as String,
                            false,
                            args["episode"] as Map<String, Any?>,
                            args["parameters"] as? Map<String, Any?>)
                    }
                    "getNovelPageText" -> {
                        val args = call.arguments as Map<*, *>
                        call("aniyomiGetNovelPageText", ctx,
                            args["sourceId"] as String,
                            args["page"] as Map<String, Any?>,
                            args["parameters"] as? Map<String, Any?>)
                    }
                    "getPreference" -> {
                        val args = call.arguments as Map<*, *>
                        call("aniyomiGetPreference", ctx,
                            args["sourceId"] as String,
                            false)
                    }
                    "saveSourcePreference" -> {
                        val args = call.arguments as Map<*, *>
                        call("aniyomiSavePreference", ctx,
                            args["sourceId"] as String,
                            args["key"] as String,
                            args["action"] as? String,
                            args["value"])
                    }
                    "resolveUrl" -> {
                        val args = call.arguments as Map<*, *>
                        call("aniyomiResolveUrl", ctx,
                            args["sourceId"] as String,
                            args["isAnime"] as? Boolean ?: false,
                            args["url"] as String)
                    }
                    else -> { withContext(Dispatchers.Main) { result.notImplemented() }; return@launch }
                }
                withContext(Dispatchers.Main) { result.success(res) }
            } catch (e: Throwable) {
                sendError(result, "Tsundoku.${call.method}", e)
            }
        }
    }

    @Suppress("UNCHECKED_CAST")
    private fun handleShosetsu(call: MethodCall, result: MethodResult) {
        if (!ensureLoaded(result)) return
        scope.launch {
            try {
                val args = call.arguments as? Map<*, *> ?: emptyMap<Any?, Any?>()
                val res: Any? = when (call.method) {
                    "loadExtension" -> {
                        call("shosetsuLoadExtension",
                            args["id"] as String,
                            args["luaCode"] as String,
                            args["libDir"] as? String)
                    }
                    "unloadExtension" -> {
                        call("shosetsuUnloadExtension", args["id"] as String)
                        null
                    }
                    "getListing" -> {
                        call("shosetsuGetListing",
                            args["id"] as String,
                            (args["listingIndex"] as? Number)?.toInt() ?: 0,
                            (args["page"] as? Number)?.toInt() ?: 1)
                    }
                    "search" -> {
                        call("shosetsuSearch",
                            args["id"] as String,
                            args["query"] as? String ?: "",
                            (args["page"] as? Number)?.toInt() ?: 1)
                    }
                    "getDetail" -> {
                        call("shosetsuGetDetail",
                            args["id"] as String,
                            args["url"] as? String ?: "")
                    }
                    "getPassage" -> {
                        call("shosetsuGetPassage",
                            args["id"] as String,
                            args["chapterUrl"] as? String ?: "")
                    }
                    else -> { withContext(Dispatchers.Main) { result.notImplemented() }; return@launch }
                }
                withContext(Dispatchers.Main) { result.success(res) }
            } catch (e: Throwable) {
                sendError(result, "Shosetsu.${call.method}", e)
            }
        }
    }

    @Suppress("UNCHECKED_CAST")
    private fun handleIReader(call: MethodCall, result: MethodResult) {
        if (!ensureLoaded(result)) return
        val ctx = effectiveContext() ?: return result.error("NO_CTX", "No context", null)
        scope.launch {
            try {
                val args = call.arguments as? Map<*, *> ?: emptyMap<Any?, Any?>()
                val res: Any? = when (call.method) {
                    "loadExtension" -> {
                        call("ireaderLoadExtension",
                            ctx,
                            args["id"] as String,
                            args["path"] as String,
                            args["className"] as? String ?: "tachiyomix.extension.Extension")
                    }
                    "unloadExtension" -> {
                        call("ireaderUnloadExtension", args["id"] as String)
                        null
                    }
                    "getListing" -> {
                        call("ireaderGetListing",
                            args["id"] as String,
                            args["latest"] as? Boolean ?: false,
                            (args["page"] as? Number)?.toInt() ?: 1)
                    }
                    "search" -> {
                        call("ireaderSearch",
                            args["id"] as String,
                            args["query"] as? String ?: "",
                            (args["page"] as? Number)?.toInt() ?: 1)
                    }
                    "getDetail" -> {
                        call("ireaderGetDetail",
                            args["id"] as String,
                            args["key"] as? String ?: "",
                            args["title"] as? String ?: "")
                    }
                    "getChapterText" -> {
                        call("ireaderGetChapterText",
                            args["id"] as String,
                            args["chapterKey"] as? String ?: "",
                            args["chapterName"] as? String ?: "")
                    }
                    else -> { withContext(Dispatchers.Main) { result.notImplemented() }; return@launch }
                }
                withContext(Dispatchers.Main) { result.success(res) }
            } catch (e: Throwable) {
                sendError(result, "IReader.${call.method}", e)
            }
        }
    }

    private fun handleCloudStream(call: MethodCall, result: MethodResult) {
        if (!ensureLoaded(result)) return
        val ctx = effectiveContext() ?: return result.error("NO_CTX", "No context", null)

        when (call.method) {
            "initialize" -> {
                call("initialize", ctx)
                result.success(null)
                return
            }
            "getRegisteredProviders" -> {
                result.success(call("csGetRegisteredProviders"))
                return
            }
        }

        scope.launch {
            try {
                val res: Any? = when (call.method) {
                    "loadPlugin" -> {
                        val path = call.argument<String>("path")
                            ?: return@launch withContext(Dispatchers.Main) {
                                result.error("INVALID_ARG", "path required", null)
                            }
                        call("csLoadPlugin", ctx, path)
                    }
                    "getPopular" -> {
                        call("csGetPopular", ctx,
                            call.argument<String>("apiName") ?: "",
                            call.argument<Int>("page") ?: 1,
                            call.argument<Map<String, Any?>>("parameters"))
                    }
                    "getLatestUpdates" -> {
                        call("csGetLatestUpdates", ctx,
                            call.argument<String>("apiName") ?: "",
                            call.argument<Int>("page") ?: 1,
                            call.argument<Map<String, Any?>>("parameters"))
                    }
                    "getFilterList" -> {
                        call("csGetFilterList", ctx,
                            call.argument<String>("apiName") ?: "")
                    }
                    "search" -> {
                        call("csSearch", ctx,
                            call.argument<String>("query") ?: "",
                            call.argument<String>("apiName"),
                            call.argument<Int>("page") ?: 1,
                            call.argument<Map<String, Any?>>("parameters"),
                            call.argument<List<Any?>>("filters"))
                    }
                    "getDetail" -> {
                        call("csGetDetail", ctx,
                            call.argument<String>("apiName") ?: "",
                            call.argument<String>("url") ?: "",
                            call.argument<Map<String, Any?>>("parameters"))
                    }
                    "getVideoList" -> {
                        call("csGetVideoList", ctx,
                            call.argument<String>("apiName") ?: "",
                            call.argument<String>("url") ?: "",
                            call.argument<Map<String, Any?>>("parameters"))
                    }
                    "deletePlugin" -> {
                        val internalName = call.argument<String>("internalName")
                            ?: return@launch withContext(Dispatchers.Main) {
                                result.error("INVALID_ARG", "internalName required", null)
                            }
                        call("csUnloadPlugin", internalName)
                    }
                    "openSettings" -> {
                        val pluginName = call.argument<String>("pluginName") ?: ""
                        val settingsActivity = activity ?: ctx
                        withContext(Dispatchers.Main) {
                            try {
                                call("csOpenSettings", settingsActivity, pluginName)
                            } catch (e: LinkageError) {
                                throw IllegalStateException("CloudStream settings require an updated Runtime Host APK: ${e.message}", e)
                            }
                        }
                    }
                    else -> { withContext(Dispatchers.Main) { result.notImplemented() }; return@launch }
                }
                withContext(Dispatchers.Main) { result.success(res) }
            } catch (e: Throwable) {
                sendError(result, "CloudStream.${call.method}", e)
            }
        }
    }

    @Suppress("UNCHECKED_CAST")
    private fun handleVideoStream(apiName: String, url: String, parameters: Map<String, Any?>?, events: MethodEventSink?, sessionToken: String?) {
        val ctx = effectiveContext() ?: run {
            events?.error("NO_CTX", "No context available", null)
            events?.endOfStream()
            return
        }
        
        if (videoStreamJob?.isActive == true && currentVideoStreamToken == sessionToken && currentVideoStreamUrl == url) {
            Log.d(TAG, "Redundant stream request for token $sessionToken, ignoring.")
            return
        }

        videoStreamJob?.cancel()
        videoStreamJob = scope.launch {
            currentVideoStreamToken = sessionToken
            currentVideoStreamUrl = url
            val active = java.util.concurrent.atomic.AtomicBoolean(true)
            val mainHandler = android.os.Handler(android.os.Looper.getMainLooper())
            try {
                val cls = bridgeClass ?: throw IllegalStateException("Runtime Host not loaded")
                val loader = cls.classLoader ?: throw IllegalStateException("No Host ClassLoader")
                val function1Class = loader.loadClass("kotlin.jvm.functions.Function1")
                val unitClass = loader.loadClass("kotlin.Unit")
                val unitInstance = unitClass.getField("INSTANCE").get(null)

                val pendingVideos = java.util.concurrent.ConcurrentLinkedQueue<Any?>()
                val flushScheduled = java.util.concurrent.atomic.AtomicBoolean(false)

                val flushRunnable = object : Runnable {
                    override fun run() {
                        flushScheduled.set(false)
                        if (!active.get()) return
                        while (pendingVideos.isNotEmpty()) {
                            val item = pendingVideos.poll() ?: break
                            try { events?.success(item) } catch (_: Exception) {}
                        }
                    }
                }

                val proxyCallback = Proxy.newProxyInstance(
                    loader,
                    arrayOf(function1Class),
                    object : InvocationHandler {
                        override fun invoke(proxy: Any?, method: Method?, args: Array<out Any?>?): Any? {
                            if (method?.name == "invoke" && active.get()) {
                                val video = args?.get(0)
                                pendingVideos.add(video)
                                if (flushScheduled.compareAndSet(false, true)) {
                                    mainHandler.post(flushRunnable)
                                }
                                return unitInstance
                            }
                            return null
                        }
                    }
                )

                call("csGetVideoListStream", ctx, apiName, url, proxyCallback, parameters)

                active.set(false)
                mainHandler.post {
                    while (pendingVideos.isNotEmpty()) {
                        val item = pendingVideos.poll() ?: break
                        try { events?.success(item) } catch (_: Exception) {}
                    }
                    events?.endOfStream()
                }
            } catch (e: kotlinx.coroutines.CancellationException) {
                active.set(false)
                throw e
            } catch (e: Throwable) {
                active.set(false)
                sendError(result = object : MethodResult {
                    override fun success(res: Any?) {}
                    override fun error(code: String, msg: String?, details: Any?) {
                        events?.error(code, msg, details)
                    }
                    override fun notImplemented() {
                        events?.endOfStream()
                    }
                }, methodName = "videoStream", e = e)
                withContext(Dispatchers.Main) { events?.endOfStream() }
            }
        }
    }

    @Suppress("UNCHECKED_CAST")
    private fun handleAniyomiVideoStream(sourceId: String, episode: Map<String, Any?>, parameters: Map<String, Any?>?, events: MethodEventSink?, sessionToken: String?) {
        val ctx = effectiveContext() ?: run {
            events?.error("NO_CTX", "No context available", null)
            events?.endOfStream()
            return
        }

        val url = episode["url"] as? String ?: ""
        if (aniyomiVideoStreamJob?.isActive == true && currentAniyomiVideoStreamToken == sessionToken && currentAniyomiVideoStreamUrl == url) {
            Log.d(TAG, "Redundant aniyomi stream request for token $sessionToken, ignoring.")
            return
        }

        aniyomiVideoStreamJob?.cancel()
        aniyomiVideoStreamJob = scope.launch {
            currentAniyomiVideoStreamToken = sessionToken
            currentAniyomiVideoStreamUrl = url
            val active = java.util.concurrent.atomic.AtomicBoolean(true)
            val mainHandler = android.os.Handler(android.os.Looper.getMainLooper())
            try {
                val cls = bridgeClass ?: throw IllegalStateException("Runtime Host not loaded")
                val loader = cls.classLoader ?: throw IllegalStateException("No Host ClassLoader")
                val function1Class = loader.loadClass("kotlin.jvm.functions.Function1")
                val unitClass = loader.loadClass("kotlin.Unit")
                val unitInstance = unitClass.getField("INSTANCE").get(null)

                val pendingVideos = java.util.concurrent.ConcurrentLinkedQueue<Any?>()
                val flushScheduled = java.util.concurrent.atomic.AtomicBoolean(false)

                val flushRunnable = object : Runnable {
                    override fun run() {
                        flushScheduled.set(false)
                        if (!active.get()) return
                        while (pendingVideos.isNotEmpty()) {
                            val item = pendingVideos.poll() ?: break
                            try { events?.success(item) } catch (_: Exception) {}
                        }
                    }
                }

                val proxyCallback = Proxy.newProxyInstance(
                    loader,
                    arrayOf(function1Class),
                    object : InvocationHandler {
                        override fun invoke(proxy: Any?, method: Method?, args: Array<out Any?>?): Any? {
                            if (method?.name == "invoke" && active.get()) {
                                val video = args?.get(0)
                                pendingVideos.add(video)
                                if (flushScheduled.compareAndSet(false, true)) {
                                    mainHandler.post(flushRunnable)
                                }
                                return unitInstance
                            }
                            return null
                        }
                    }
                )

                call("aniyomiGetVideoListStream", ctx, sourceId, episode, proxyCallback, parameters)

                active.set(false)
                mainHandler.post {
                    while (pendingVideos.isNotEmpty()) {
                        val item = pendingVideos.poll() ?: break
                        try { events?.success(item) } catch (_: Exception) {}
                    }
                    events?.endOfStream()
                }
            } catch (e: kotlinx.coroutines.CancellationException) {
                active.set(false)
                throw e
            } catch (e: Throwable) {
                active.set(false)
                sendError(result = object : MethodResult {
                    override fun success(res: Any?) {}
                    override fun error(code: String, msg: String?, details: Any?) {
                        events?.error(code, msg, details)
                    }
                    override fun notImplemented() {
                        events?.endOfStream()
                    }
                }, methodName = "aniyomiVideoStream", e = e)
                withContext(Dispatchers.Main) { events?.endOfStream() }
            }
        }
    }

    private fun sendError(result: MethodResult, methodName: String, e: Throwable) {
        val realError = (e as? java.lang.reflect.InvocationTargetException)?.targetException ?: e
        
        val stackTrace = Log.getStackTraceString(e) 
        val errorMessage = realError.message ?: realError.toString()
        val detailedError = "Method: $methodName\nError: $errorMessage\n$stackTrace"
        
        Log.e(TAG, detailedError)
        logToFlutter("ERROR", "BRIDGE", detailedError)
        
        scope.launch(Dispatchers.Main) {
            result.error("BRIDGE_ERROR", errorMessage, detailedError)
        }
    }

    private fun call(methodName: String, vararg args: Any?): Any? {
        val bridge = runtimeBridge ?: throw IllegalStateException("Runtime Host not loaded")
        val cls = bridgeClass ?: throw IllegalStateException("Runtime Host class not loaded")

        val cacheKey = "$methodName:${args.size}"
        val method = methodCache.computeIfAbsent(cacheKey) {
            cls.methods.filter { it.name == methodName }
                .firstOrNull { it.parameterTypes.size == args.size }
                ?: cls.methods.firstOrNull { it.name == methodName }
                ?: throw NoSuchMethodException("No method '$methodName' in RuntimeBridge")
        }

        val effectiveArgs = if (method.parameterTypes.size != args.size) {
            logToFlutter("WARNING", "BRIDGE", "Argument count mismatch for $methodName. Expected ${method.parameterTypes.size}, got ${args.size}. Adjusting.")
            if (args.size > method.parameterTypes.size) {
                args.take(method.parameterTypes.size).toTypedArray()
            } else {
                val padded = args.toMutableList()
                while (padded.size < method.parameterTypes.size) padded.add(null)
                padded.toTypedArray()
            }
        } else {
            args
        }

        logToFlutter("INFO", "BRIDGE", "Calling Method: RuntimeBridge.$methodName")
        val result = method.invoke(bridge, *effectiveArgs)
        logToFlutter("INFO", "BRIDGE", "Method '$methodName' completed successfully")

        return result
    }

    private fun ensureLoaded(result: MethodResult): Boolean {
        if (runtimeBridge == null) {
            result.error("NOT_LOADED", "Runtime Host APK not loaded. Call loadAnymeXRuntimeHost first.", null)
            return false
        }
        return true
    }

    private fun effectiveContext(): Context? = activity ?: context

    private val logQueue = mutableListOf<Map<String, String>>()
    private var flutterReady = false

    fun logFromHost(level: String, tag: String, message: String) {
        logToFlutter(level, tag, message)
    }

    private fun logToFlutter(level: String, tag: String, message: String) {
        scope.launch(Dispatchers.Main) {
            val logMap = mapOf("level" to level, "tag" to tag, "message" to message)
            if (flutterReady) {
                try {
                    loggingChannel.invokeMethod("log", logMap)
                } catch (e: Exception) {}
            } else {
                logQueue.add(logMap)
                if (logQueue.size > 2000) logQueue.removeAt(0)
            }
        }
    }

    private fun handleKotatsu(call: MethodCall, result: MethodResult) {
        if (!ensureLoaded(result)) return
        val ctx = effectiveContext() ?: return result.error("NO_CTX", "No context", null)

        scope.launch {
            try {
                val res: Any? = when (call.method) {
                    "loadExtensions" -> {
                        val path = call.argument<String>("folderPath")
                        call("kotatsuLoadExtensions", ctx, path)
                    }
                    "getPopular" -> {
                        call("kotatsuGetPopular", ctx,
                            call.argument<String>("sourceId") ?: "",
                            call.argument<Int>("page") ?: 1)
                    }
                    "getLatestUpdates" -> {
                        call("kotatsuGetLatestUpdates", ctx,
                            call.argument<String>("sourceId") ?: "",
                            call.argument<Int>("page") ?: 1)
                    }
                    "search" -> {
                        call("kotatsuSearch", ctx,
                            call.argument<String>("sourceId") ?: "",
                            call.argument<String>("query") ?: "",
                            call.argument<Int>("page") ?: 1)
                    }
                    "getDetail" -> {
                        call("kotatsuGetDetail", ctx,
                            call.argument<String>("sourceId") ?: "",
                            call.argument<String>("url") ?: "",
                            call.argument<String>("title") ?: "",
                            call.argument<String>("cover") ?: "")
                    }
                    "getPageList" -> {
                        call("kotatsuGetPageList", ctx,
                            call.argument<String>("sourceId") ?: "",
                            call.argument<String>("url") ?: "",
                            call.argument<String>("name") ?: "")
                    }
                    else -> { withContext(Dispatchers.Main) { result.notImplemented() }; return@launch }
                }
                withContext(Dispatchers.Main) { result.success(res) }
            } catch (e: Throwable) {
                sendError(result, "Kotatsu.${call.method}", e)
            }
        }
    }

    private fun installSourceInternal(context: Context, apkPath: String, isAnime: Boolean): Boolean {
        return try {
            val pm = context.packageManager
            val packageInfo = pm.getPackageArchiveInfo(apkPath, 0)
                ?: throw IllegalArgumentException("Invalid APK file at $apkPath")
            val packageName = packageInfo.packageName

            val dirName = if (isAnime) "exts" else "exts_manga"
            val privateDir = File(context.filesDir, dirName)
            if (!privateDir.exists()) {
                privateDir.mkdirs()
            }

            val srcFile = File(apkPath)
            val dstFile = File(privateDir, "$packageName.apk")
            val tmpFile = File(privateDir, "$packageName.apk.tmp")

            srcFile.inputStream().use { input ->
                FileOutputStream(tmpFile).use { output ->
                    input.copyTo(output)
                }
            }

            if (dstFile.exists()) dstFile.delete()

            if (tmpFile.renameTo(dstFile)) {
                try {
                    dstFile.setReadOnly()
                } catch (_: Exception) {}
                Log.i(TAG, "Successfully installed internal extension: $packageName to ${dstFile.absolutePath}")
                true
            } else {
                tmpFile.delete()
                false
            }
        } catch (e: Exception) {
            Log.e(TAG, "Failed to install source internally: ${e.message}", e)
            false
        }
    }

    private fun uninstallSourceInternal(context: Context, packageName: String, isAnime: Boolean): Boolean {
        return try {
            val dirName = if (isAnime) "exts" else "exts_manga"
            val privateDir = File(context.filesDir, dirName)
            val apkFile = File(privateDir, "$packageName.apk")
            if (apkFile.exists()) {
                apkFile.delete()
            }
            val iconFile = File(context.cacheDir, "${packageName}_icon.png")
            if (iconFile.exists()) {
                iconFile.delete()
            }
            Log.i(TAG, "Successfully uninstalled internal extension: $packageName")
            true
        } catch (e: Exception) {
            Log.e(TAG, "Failed to uninstall source internally: ${e.message}", e)
            false
        }
    }
}