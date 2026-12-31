package com.ryan.runtimebridge

import android.annotation.SuppressLint
import android.content.Context
import android.os.Build
import android.os.Process
import android.system.Os
import android.system.OsConstants
import dalvik.system.DexClassLoader
import java.io.File
import java.io.RandomAccessFile
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.security.MessageDigest
import java.util.zip.ZipEntry
import java.util.zip.ZipFile

object RuntimeLoader {

    private const val ZIP_EOCD_MIN_SIZE = 22
    private const val ZIP_EOCD_MAX_SEARCH = 65535 + ZIP_EOCD_MIN_SIZE
    private const val ZIP_EOCD_SIGNATURE = 0x06054b50
    private const val ZIP_CD_SIGNATURE = 0x02014b50
    private const val ZIP_LFH_SIGNATURE = 0x04034b50

    private class ChildFirstClassLoader(
        dexPath: String,
        optimizedDirectory: String?,
        librarySearchPath: String?,
        parent: ClassLoader
    ) : DexClassLoader(dexPath, optimizedDirectory, librarySearchPath, parent) {

        private val systemClassLoader: ClassLoader? = getSystemClassLoader()
        private val parentHasKotlinReflect: Boolean = try {
            parent.loadClass("kotlin.reflect.jvm.internal.ReflectionFactoryImpl")
            true
        } catch (_: Throwable) {
            false
        }

        private fun shouldDelegateToParent(name: String?): Boolean {
            if (name == null) return false
            return name.startsWith("android.") ||
                name.startsWith("androidx.") ||
                name.startsWith("java.") ||
                name.startsWith("javax.") ||
                (parentHasKotlinReflect && name.startsWith("kotlin.")) ||
                name.startsWith("io.flutter.") ||
                name.startsWith("com.ryan.runtimebridge.")
        }

        override fun loadClass(name: String?, resolve: Boolean): Class<*> {
            var c = findLoadedClass(name)

            if (c == null && systemClassLoader != null) {
                try {
                    c = systemClassLoader.loadClass(name)
                } catch (_: ClassNotFoundException) {}
            }

            if (c == null && shouldDelegateToParent(name)) {
                try {
                    c = parent.loadClass(name)
                } catch (_: ClassNotFoundException) {}
            }

            if (c == null) {
                try {
                    c = findClass(name)
                } catch (_: ClassNotFoundException) {
                    c = super.loadClass(name, resolve)
                }
            }

            if (resolve) {
                resolveClass(c)
            }

            return c
        }
    }

    private fun is64BitProcess(): Boolean {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            return Process.is64Bit()
        }
        return try {
            val vmRuntimeClass = Class.forName("dalvik.system.VMRuntime")
            val getRuntime = vmRuntimeClass.getMethod("getRuntime")
            val vmRuntime = getRuntime.invoke(null)
            val is64BitMethod = vmRuntimeClass.getMethod("is64Bit")
            is64BitMethod.invoke(vmRuntime) as Boolean
        } catch (_: Throwable) {
            System.getProperty("os.arch")?.contains("64") == true
        }
    }

    private fun getHintedProcessAbis(context: Context?, is64Bit: Boolean): List<String> {
        val nativeDirName = context?.applicationInfo?.nativeLibraryDir?.let { File(it).name }
        val osArch = System.getProperty("os.arch")?.lowercase() ?: ""
        return if (is64Bit) {
            when {
                nativeDirName == "arm64" || osArch.contains("aarch64") -> listOf("arm64-v8a")
                nativeDirName == "x86_64" || osArch == "x86_64" || osArch == "amd64" -> listOf("x86_64")
                else -> emptyList()
            }
        } else {
            when {
                nativeDirName == "arm" || osArch.startsWith("arm") -> listOf("armeabi-v7a", "armeabi")
                nativeDirName == "x86" || osArch == "x86" || osArch == "i686" || osArch == "i386" -> listOf("x86")
                else -> emptyList()
            }
        }
    }

    fun getProcessSupportedAbis(context: Context? = null): List<String> {
        val is64Bit = is64BitProcess()
        val bitAbis = (if (is64Bit) Build.SUPPORTED_64_BIT_ABIS else Build.SUPPORTED_32_BIT_ABIS).toList()
        val hinted = getHintedProcessAbis(context, is64Bit)
        val combined = (hinted + bitAbis).distinct()
        return combined.ifEmpty { Build.SUPPORTED_ABIS.toList() }
    }

    private fun deleteFileForce(file: File) {
        try {
            file.setWritable(true, false)
            if (file.isDirectory) {
                file.deleteRecursively()
            } else {
                file.delete()
            }
        } catch (_: Throwable) {}
    }

    private fun findMatchedAbi(apkFile: File, abiList: List<String>): String? {
        return ZipFile(apkFile).use { zip ->
            val entries = zip.entries().asSequence()
                .filter { it.name.startsWith("lib/") && it.name.endsWith(".so") }
                .map { it.name }
                .toList()
            abiList.firstOrNull { abi ->
                val prefix = "lib/$abi/"
                entries.any { it.startsWith(prefix) }
            }
        }
    }

    private fun canLoadNativeLibsDirectlyFromApk(apkFile: File, matchedAbi: String): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.M) return false
        val pageSize = try {
            Os.sysconf(OsConstants._SC_PAGESIZE).coerceAtLeast(4096L)
        } catch (_: Throwable) {
            4096L
        }
        val targetPrefix = "lib/$matchedAbi/"
        return try {
            RandomAccessFile(apkFile, "r").use { raf ->
                val fileLength = raf.length()
                if (fileLength < ZIP_EOCD_MIN_SIZE) return false

                val searchLen = minOf(fileLength, ZIP_EOCD_MAX_SEARCH.toLong()).toInt()
                val tailStart = fileLength - searchLen
                val tail = ByteArray(searchLen)
                raf.seek(tailStart)
                raf.readFully(tail)
                val tailBuf = ByteBuffer.wrap(tail).order(ByteOrder.LITTLE_ENDIAN)

                var eocdOffset = -1
                for (pos in (searchLen - ZIP_EOCD_MIN_SIZE) downTo 0) {
                    if (tailBuf.getInt(pos) == ZIP_EOCD_SIGNATURE) {
                        val commentLen = tailBuf.getShort(pos + 20).toInt() and 0xFFFF
                        if (pos + ZIP_EOCD_MIN_SIZE + commentLen == searchLen) {
                            eocdOffset = pos
                            break
                        }
                    }
                }
                if (eocdOffset < 0) return false

                val totalEntries = tailBuf.getShort(eocdOffset + 10).toInt() and 0xFFFF
                val cdSize = tailBuf.getInt(eocdOffset + 12).toLong() and 0xFFFFFFFFL
                val cdOffset = tailBuf.getInt(eocdOffset + 16).toLong() and 0xFFFFFFFFL
                if (totalEntries == 0xFFFF || cdSize == 0xFFFFFFFFL || cdOffset == 0xFFFFFFFFL) {
                    return false
                }
                if (cdOffset + cdSize > tailStart + eocdOffset) return false
                if (cdSize > 16L * 1024L * 1024L) return false

                val cdBytes = ByteArray(cdSize.toInt())
                raf.seek(cdOffset)
                raf.readFully(cdBytes)
                val cdBuf = ByteBuffer.wrap(cdBytes).order(ByteOrder.LITTLE_ENDIAN)
                val lfhBytes = ByteArray(30)
                val lfhBuf = ByteBuffer.wrap(lfhBytes).order(ByteOrder.LITTLE_ENDIAN)

                var pos = 0
                var matchedCount = 0
                for (i in 0 until totalEntries) {
                    if (pos + 46 > cdBytes.size) return false
                    if (cdBuf.getInt(pos) != ZIP_CD_SIGNATURE) return false

                    val method = cdBuf.getShort(pos + 10).toInt() and 0xFFFF
                    val nameLen = cdBuf.getShort(pos + 28).toInt() and 0xFFFF
                    val extraLen = cdBuf.getShort(pos + 30).toInt() and 0xFFFF
                    val commentLen = cdBuf.getShort(pos + 32).toInt() and 0xFFFF
                    val lfhOffset = cdBuf.getInt(pos + 42).toLong() and 0xFFFFFFFFL

                    if (pos + 46 + nameLen > cdBytes.size) return false
                    val entryName = String(cdBytes, pos + 46, nameLen, Charsets.UTF_8)
                    pos += 46 + nameLen + extraLen + commentLen

                    if (entryName.startsWith(targetPrefix) && entryName.endsWith(".so")) {
                        if (method != ZipEntry.STORED) return false
                        if (lfhOffset + 30 > fileLength) return false
                        raf.seek(lfhOffset)
                        raf.readFully(lfhBytes)
                        if (lfhBuf.getInt(0) != ZIP_LFH_SIGNATURE) return false

                        val localNameLen = lfhBuf.getShort(26).toInt() and 0xFFFF
                        val localExtraLen = lfhBuf.getShort(28).toInt() and 0xFFFF
                        val dataOffset = lfhOffset + 30L + localNameLen + localExtraLen
                        if (dataOffset % pageSize != 0L) return false
                        matchedCount++
                    }
                }
                matchedCount > 0
            }
        } catch (_: Throwable) {
            false
        }
    }

    private fun extractNativeLibrariesFallback(
        context: Context,
        apkFile: File,
        matchedAbi: String,
        apkUpdated: Boolean
    ): String {
        val outDir = File(context.codeCacheDir, "plugin_libs/$matchedAbi").apply {
            mkdirs()
        }
        if (apkUpdated) {
            outDir.listFiles()?.forEach { deleteFileForce(it) }
        }

        val prefix = "lib/$matchedAbi/"
        ZipFile(apkFile).use { zip ->
            zip.entries().asSequence()
                .filter { it.name.startsWith(prefix) && it.name.endsWith(".so") }
                .forEach { entry ->
                    val libName = entry.name.substringAfterLast('/')
                    val out = File(outDir, libName)
                    if (!out.exists() || out.length() != entry.size) {
                        if (out.exists()) {
                            deleteFileForce(out)
                        }
                        zip.getInputStream(entry).use { input ->
                            out.outputStream().use(input::copyTo)
                        }
                        out.setReadable(true, false)
                        out.setExecutable(true, false)
                        out.setWritable(false, false)
                    }
                }
        }
        return outDir.absolutePath
    }

    private fun resolveNativeLibrarySearchPath(
        context: Context,
        apkFile: File,
        apkUpdated: Boolean
    ): String? {
        val rootPluginLibs = File(context.codeCacheDir, "plugin_libs")
        if (rootPluginLibs.exists()) {
            rootPluginLibs.listFiles()?.filter { it.isFile }?.forEach { deleteFileForce(it) }
        }

        val matchedAbi = findMatchedAbi(apkFile, getProcessSupportedAbis(context)) ?: return null
        if (canLoadNativeLibsDirectlyFromApk(apkFile, matchedAbi)) {
            if (rootPluginLibs.exists()) {
                deleteFileForce(rootPluginLibs)
            }
            return "${apkFile.absolutePath}!/lib/$matchedAbi"
        }

        return extractNativeLibrariesFallback(context, apkFile, matchedAbi, apkUpdated)
    }

    private fun sha256(file: File): String {
        val digest = MessageDigest.getInstance("SHA-256")
        val buffer = ByteArray(8192)
        file.inputStream().use { input ->
            var read = input.read(buffer)
            while (read != -1) {
                digest.update(buffer, 0, read)
                read = input.read(buffer)
            }
        }
        return digest.digest().joinToString("") { "%02x".format(it) }
    }

    @SuppressLint("SetWorldReadable")
    fun loadRuntime(
        context: Context,
        path: String,
        className: String = "com.anymex.runtimehost.RuntimeBridge"
    ): LoadedBridge {
        val externalFile = File(path)
        if (!externalFile.exists()) {
            throw IllegalArgumentException("Runtime APK not found at $path")
        }

        val privateDir = File(context.filesDir, "plugins").apply {
            if (!exists()) mkdirs()
        }

        val dst = File(privateDir, externalFile.name)
        val hashFile = File(privateDir, "${externalFile.name}.sha256")
        val externalHash = sha256(externalFile)
        val storedHash = try {
            if (hashFile.exists()) hashFile.readText().trim() else null
        } catch (_: Exception) {
            null
        }
        val shouldCopy = !dst.exists() ||
                externalFile.length() != dst.length() ||
                storedHash != externalHash

        if (shouldCopy) {
            val tmp = File(privateDir, "${externalFile.name}.tmp")
            externalFile.inputStream().use { input ->
                tmp.outputStream().use { output ->
                    input.copyTo(output)
                }
            }
            tmp.setLastModified(externalFile.lastModified())
            if (dst.exists()) {
                dst.setWritable(true, false)
                dst.delete()
            }
            if (!tmp.renameTo(dst)) {
                tmp.inputStream().use { input ->
                    dst.outputStream().use { output ->
                        input.copyTo(output)
                    }
                }
                tmp.delete()
            }
            try {
                val tmpHash = File(privateDir, "${externalFile.name}.sha256.tmp")
                tmpHash.writeText(externalHash)
                if (hashFile.exists()) hashFile.delete()
                if (!tmpHash.renameTo(hashFile)) {
                    hashFile.writeText(externalHash)
                    tmpHash.delete()
                }
            } catch (_: Exception) {}
            val optimizedDir = File(context.codeCacheDir, "plugin_opt")
            if (optimizedDir.exists()) {
                optimizedDir.deleteRecursively()
                optimizedDir.mkdirs()
            }
            val oatDir = File(privateDir, "oat")
            if (oatDir.exists()) {
                oatDir.deleteRecursively()
            }
        }

        dst.setReadable(true, false)
        dst.setWritable(false, false)
        dst.setExecutable(false)

        val optimizedDir = File(context.codeCacheDir, "plugin_opt").apply {
            if (!exists()) mkdirs()
        }

        val librarySearchPath = resolveNativeLibrarySearchPath(context, dst, shouldCopy)
        val loader = ChildFirstClassLoader(
            dst.absolutePath,
            optimizedDir.absolutePath,
            librarySearchPath,
            context.classLoader
        )

        val clazz = loader.loadClass(className)
        val instance = try {
            clazz.getField("INSTANCE").get(null)
        } catch (_: Exception) {
            clazz.getDeclaredConstructor().newInstance()
        }

        return LoadedBridge(clazz, instance)
    }
}

data class LoadedBridge(
    val bridgeClass: Class<*>,
    val bridgeInstance: Any
)
