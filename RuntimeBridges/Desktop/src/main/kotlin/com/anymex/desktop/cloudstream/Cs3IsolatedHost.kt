package com.anymex.desktop.cloudstream

import java.io.File
import java.lang.reflect.Proxy
import java.net.URL
import java.net.URLClassLoader
import java.security.MessageDigest
import java.util.concurrent.CompletableFuture
import java.util.concurrent.ConcurrentLinkedQueue
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean

object Cs3IsolatedHost {
    private const val RESOURCE_PREFIX = "cs3_runtime/"
    private const val MANIFEST_PATH = "cs3_runtime/manifest.txt"
    private const val COMPOSE_RESOURCE_PREFIX = "cs3_runtime/compose/"
    private const val COMPOSE_MANIFEST_PATH = "cs3_runtime/compose/manifest.txt"

    private val COMPOSE_PREFIXES = listOf(
        "androidx.compose.",
        "androidx.activity.compose.",
        "com.streamlah.compose.",
        "org.jetbrains.skia.",
        "org.jetbrains.skiko.",
    )
    private val COMPOSE_OWN_PREFIXES = COMPOSE_PREFIXES + listOf(
        "androidx.lifecycle.",
        "androidx.savedstate.",
        "androidx.collection.",
        "androidx.navigationevent.",
        "androidx.arch.core.",
    )

    private class ComposeClassLoader(
        urls: Array<URL>,
        private val engine: EngineClassLoader,
    ) : URLClassLoader(urls, engine) {
        fun own(name: String): Class<*>? = synchronized(getClassLoadingLock(name)) {
            findLoadedClass(name) ?: runCatching { findClass(name) }.getOrNull()
        }

        override fun loadClass(name: String, resolve: Boolean): Class<*> {
            if (COMPOSE_OWN_PREFIXES.any { name.startsWith(it) }) {
                own(name)?.let {
                    if (resolve) resolveClass(it)
                    return it
                }
            }
            return engine.loadClass(name)
        }

        override fun getResource(name: String): URL? = findResource(name) ?: engine.getResource(name)
    }

    private class EngineClassLoader(
        urls: Array<URL>,
        parent: ClassLoader?,
    ) : URLClassLoader(urls, parent) {
        @Volatile
        var compose: ComposeClassLoader? = null

        override fun loadClass(name: String, resolve: Boolean): Class<*> {
            if (COMPOSE_PREFIXES.any { name.startsWith(it) }) {
                compose?.own(name)?.let {
                    if (resolve) resolveClass(it)
                    return it
                }
            }
            return super.loadClass(name, resolve)
        }
    }

    private val initialized = AtomicBoolean(false)
    private val events = ConcurrentLinkedQueue<String>()

    @Volatile
    private var classLoader: URLClassLoader? = null

    @Volatile
    private var engineInstance: Any? = null

    @Volatile
    private var respondMethod: java.lang.reflect.Method? = null

    @Volatile
    private var emptyContextInstance: Any? = null

    @Volatile
    private var continuationClass: Class<*>? = null

    @Volatile
    private var intrinsicsSingleArg: Any? = null

    private fun sha256(file: File): String {
        val digest = MessageDigest.getInstance("SHA-256")
        val buf = ByteArray(8192)
        file.inputStream().use { input ->
            var read = input.read(buf)
            while (read != -1) {
                digest.update(buf, 0, read)
                read = input.read(buf)
            }
        }
        return digest.digest().joinToString("") { "%02x".format(it) }
    }

    private fun sha256Text(text: String): String {
        val digest = MessageDigest.getInstance("SHA-256")
        return digest.digest(text.toByteArray(Charsets.UTF_8)).joinToString("") { "%02x".format(it) }
    }

    private fun skikoPlatformTag(): String {
        val os = System.getProperty("os.name").lowercase()
        val arch = System.getProperty("os.arch").lowercase()
        val osName = when {
            os.contains("win") -> "windows"
            os.contains("mac") || os.contains("darwin") -> "macos"
            else -> "linux"
        }
        val archName = when {
            arch.contains("aarch64") || arch.contains("arm64") -> "arm64"
            else -> "x64"
        }
        return "$osName-$archName"
    }

    private fun extractRuntimeJars(
        resourcePrefix: String,
        manifestPath: String,
        cacheSubDir: String,
        optional: Boolean = false,
        filterFile: (String) -> Boolean = { true },
    ): List<File> {
        val ownLoader = Cs3IsolatedHost::class.java.classLoader
        val manifestStream = ownLoader.getResourceAsStream(manifestPath)
        if (manifestStream == null) {
            if (optional) return emptyList()
            error("Embedded $manifestPath not found inside desktop_bridge.jar")
        }
        val manifestText = manifestStream.use {
            it.readBytes().toString(Charsets.UTF_8)
        }

        val bundleHash = sha256Text(manifestText).take(16)
        val rootDir = File(System.getProperty("user.home"), ".anymex/$cacheSubDir/$bundleHash")
        rootDir.mkdirs()

        val entries = manifestText.removePrefix("\uFEFF").lineSequence()
            .map { it.trim().removePrefix("\uFEFF") }
            .filter { it.isNotEmpty() }
            .mapNotNull { line ->
                val parts = line.split(Regex("\\s+"), limit = 2)
                if (parts.size == 2 && filterFile(parts[1])) parts[0].lowercase() to parts[1] else null
            }
            .toList()

        val jarFiles = ArrayList<File>(entries.size)
        for ((expectedHash, fileName) in entries) {
            val outFile = File(rootDir, fileName)
            val needsExtract = !outFile.exists() || sha256(outFile) != expectedHash
            if (needsExtract) {
                val tmp = File(rootDir, "$fileName.tmp")
                val stream = ownLoader.getResourceAsStream("$resourcePrefix$fileName")
                    ?: error("Missing embedded JAR: $resourcePrefix$fileName")
                stream.use { input ->
                    tmp.outputStream().use { output -> input.copyTo(output) }
                }
                if (outFile.exists()) outFile.delete()
                try {
                    if (!tmp.renameTo(outFile)) {
                        tmp.copyTo(outFile, overwrite = true)
                    }
                } finally {
                    tmp.delete()
                }
            }
            jarFiles.add(outFile)
        }
        return jarFiles
    }

    @Synchronized
    fun ensureInitialized(dataDir: File = File(System.getProperty("user.home"), ".anymex/cs3_data")) {
        if (initialized.get()) return
        val jars = extractRuntimeJars(RESOURCE_PREFIX, MANIFEST_PATH, "cs3_runtime")
        val urls = jars.map { it.toURI().toURL() }.toTypedArray()
        val platformTag = skikoPlatformTag()
        val composeJars = extractRuntimeJars(
            COMPOSE_RESOURCE_PREFIX,
            COMPOSE_MANIFEST_PATH,
            "cs3_runtime/compose",
            optional = true,
            filterFile = { name ->
                !name.startsWith("skiko-awt-runtime-") || name.startsWith("skiko-awt-runtime-$platformTag-")
            },
        )
        val platformParent = try {
            ClassLoader.getPlatformClassLoader()
        } catch (_: Throwable) {
            null
        }
        val loader = EngineClassLoader(urls, platformParent)
        val composeLoader = if (composeJars.isNotEmpty()) {
            ComposeClassLoader(composeJars.map { it.toURI().toURL() }.toTypedArray(), loader).also {
                loader.compose = it
            }
        } else {
            null
        }
        val prevTccl = Thread.currentThread().contextClassLoader
        Thread.currentThread().contextClassLoader = loader
        var succeeded = false
        try {
            val hostHooksClass = loader.loadClass("dev.akash.cs3engine.host.HostHooks")
            val hostHooksInstance = hostHooksClass.getField("INSTANCE").get(null)
            val function1Class = loader.loadClass("kotlin.jvm.functions.Function1")
            val unitInstance = loader.loadClass("kotlin.Unit").getField("INSTANCE").get(null)
            val eventCallback = Proxy.newProxyInstance(loader, arrayOf(function1Class)) { _, method, args ->
                if (method.name == "invoke" && args != null && args.isNotEmpty()) {
                    events.add(args[0]?.toString() ?: "")
                }
                unitInstance
            }
            hostHooksClass.getMethod("setEvent", function1Class).invoke(hostHooksInstance, eventCallback)

            val jvmEngineClass = loader.loadClass("dev.akash.cs3engine.jvm.JvmEngine")
            val jvmEngineInstance = jvmEngineClass.getField("INSTANCE").get(null)
            dataDir.mkdirs()
            val engine = jvmEngineClass
                .getMethod("create", File::class.java, String::class.java)
                .invoke(jvmEngineInstance, dataDir, "desktop")

            val contCls = loader.loadClass("kotlin.coroutines.Continuation")
            val emptyCtx = loader.loadClass("kotlin.coroutines.EmptyCoroutineContext")
                .getField("INSTANCE").get(null)
            val coroutineSingletons = loader.loadClass("kotlin.coroutines.intrinsics.CoroutineSingletons")
            val suspendedMarker = coroutineSingletons.getField("COROUTINE_SUSPENDED").get(null)

            val respond = engine.javaClass.getMethod("respond", String::class.java, contCls)

            classLoader = loader
            engineInstance = engine
            respondMethod = respond
            continuationClass = contCls
            emptyContextInstance = emptyCtx
            intrinsicsSingleArg = suspendedMarker
            initialized.set(true)
            succeeded = true
        } finally {
            Thread.currentThread().contextClassLoader = prevTccl
            if (!succeeded) {
                runCatching { composeLoader?.close() }
                runCatching { loader.close() }
            }
        }
    }

    fun request(requestJson: String, timeoutSeconds: Long = 120): String {
        ensureInitialized()
        val loader = classLoader ?: error("Cs3IsolatedHost not initialized")
        val engine = engineInstance ?: error("Cs3IsolatedHost engine missing")
        val respond = respondMethod ?: error("Cs3IsolatedHost respond method missing")
        val contCls = continuationClass ?: error("Cs3IsolatedHost Continuation missing")
        val emptyCtx = emptyContextInstance ?: error("Cs3IsolatedHost EmptyCoroutineContext missing")
        val suspendedMarker = intrinsicsSingleArg

        val future = CompletableFuture<String>()
        val resultKt = loader.loadClass("kotlin.Result")
        val exceptionOrNull = resultKt.getMethod("exceptionOrNull-impl", Any::class.java)
        val unboxImpl = try {
            resultKt.getMethod("unbox-impl")
        } catch (_: Throwable) {
            null
        }

        val continuation = Proxy.newProxyInstance(loader, arrayOf(contCls)) { _, method, args ->
            when (method.name) {
                "getContext" -> emptyCtx
                "resumeWith" -> {
                    val boxed = args?.firstOrNull()
                    val raw = if (boxed != null && unboxImpl != null && resultKt.isInstance(boxed)) {
                        try {
                            unboxImpl.invoke(boxed)
                        } catch (_: Throwable) {
                            boxed
                        }
                    } else {
                        boxed
                    }
                    val ex = try {
                        exceptionOrNull.invoke(null, raw) as? Throwable
                    } catch (_: Throwable) {
                        null
                    }
                    if (ex != null) {
                        future.completeExceptionally(ex)
                    } else {
                        future.complete(raw?.toString() ?: "{}")
                    }
                    null
                }
                else -> null
            }
        }

        val prevTccl = Thread.currentThread().contextClassLoader
        Thread.currentThread().contextClassLoader = loader
        try {
            val immediate = respond.invoke(engine, requestJson, continuation)
            if (immediate !== suspendedMarker) {
                future.complete(immediate?.toString() ?: "{}")
            }
        } catch (t: Throwable) {
            future.completeExceptionally(t.cause ?: t)
        } finally {
            Thread.currentThread().contextClassLoader = prevTccl
        }
        return future.get(timeoutSeconds, TimeUnit.SECONDS)
    }

    fun pollEvents(): List<String> {
        val out = ArrayList<String>()
        while (true) {
            val ev = events.poll() ?: break
            out.add(ev)
        }
        return out
    }
}
