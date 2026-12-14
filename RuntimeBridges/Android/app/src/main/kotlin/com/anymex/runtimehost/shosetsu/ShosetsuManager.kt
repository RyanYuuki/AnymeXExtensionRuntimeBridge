package com.anymex.runtimehost.shosetsu

import okhttp3.FormBody
import okhttp3.Headers
import okhttp3.MediaType.Companion.toMediaTypeOrNull
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import org.jsoup.Jsoup
import org.jsoup.nodes.Document
import org.luaj.vm2.Globals
import org.luaj.vm2.LuaFunction
import org.luaj.vm2.LuaTable
import org.luaj.vm2.LuaUserdata
import org.luaj.vm2.LuaValue
import org.luaj.vm2.Varargs
import org.luaj.vm2.lib.OneArgFunction
import org.luaj.vm2.lib.ThreeArgFunction
import org.luaj.vm2.lib.TwoArgFunction
import org.luaj.vm2.lib.VarArgFunction
import org.luaj.vm2.lib.ZeroArgFunction
import org.luaj.vm2.lib.jse.CoerceJavaToLua
import org.luaj.vm2.lib.jse.JsePlatform
import java.io.File
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.TimeUnit

object ShosetsuManager {
    private val client: OkHttpClient = OkHttpClient.Builder()
        .connectTimeout(30, TimeUnit.SECONDS)
        .readTimeout(30, TimeUnit.SECONDS)
        .followRedirects(true)
        .build()

    private data class LoadedLuaSource(
        val id: String,
        val globals: Globals,
        val table: LuaTable,
        val baseUrl: String,
        val name: String,
    )

    private val loadedSources = ConcurrentHashMap<String, LoadedLuaSource>()

    private fun createGlobals(libDir: String?): Globals {
        val globals = JsePlatform.standardGlobals()

        globals.set("Require", object : OneArgFunction() {
            override fun call(arg: LuaValue): LuaValue {
                val libName = arg.checkjstring()
                if (!libDir.isNullOrBlank()) {
                    val file = File(libDir, "$libName.lua")
                    if (file.exists()) {
                        return globals.load(file.readText(), libName).call()
                    }
                }
                return LuaTable()
            }
        })

        globals.set("Document", object : OneArgFunction() {
            override fun call(arg: LuaValue): LuaValue {
                val html = arg.optjstring("")
                return CoerceJavaToLua.coerce(Jsoup.parse(html))
            }
        })

        globals.set("GETDocument", object : OneArgFunction() {
            override fun call(arg: LuaValue): LuaValue {
                val url = arg.checkjstring()
                val req = Request.Builder()
                    .url(url)
                    .header("User-Agent", "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36")
                    .build()
                client.newCall(req).execute().use { resp ->
                    val body = resp.body?.string() ?: ""
                    val doc: Document = Jsoup.parse(body, url)
                    return CoerceJavaToLua.coerce(doc)
                }
            }
        })

        globals.set("HeadersBuilder", object : ZeroArgFunction() {
            override fun call(): LuaValue {
                val builder = Headers.Builder()
                val t = LuaTable()
                t.set("add", object : ThreeArgFunction() {
                    override fun call(self: LuaValue, k: LuaValue, v: LuaValue): LuaValue {
                        builder.add(k.checkjstring(), v.checkjstring())
                        return self
                    }
                })
                t.set("build", object : OneArgFunction() {
                    override fun call(self: LuaValue): LuaValue = CoerceJavaToLua.coerce(builder.build())
                })
                return t
            }
        })

        globals.set("FormBodyBuilder", object : ZeroArgFunction() {
            override fun call(): LuaValue {
                val builder = FormBody.Builder()
                val t = LuaTable()
                t.set("add", object : ThreeArgFunction() {
                    override fun call(self: LuaValue, k: LuaValue, v: LuaValue): LuaValue {
                        builder.add(k.checkjstring(), v.checkjstring())
                        return self
                    }
                })
                t.set("build", object : OneArgFunction() {
                    override fun call(self: LuaValue): LuaValue = CoerceJavaToLua.coerce(builder.build())
                })
                return t
            }
        })

        globals.set("MediaType", object : OneArgFunction() {
            override fun call(arg: LuaValue): LuaValue =
                CoerceJavaToLua.coerce(arg.checkjstring().toMediaTypeOrNull())
        })

        globals.set("RequestBody", object : TwoArgFunction() {
            override fun call(data: LuaValue, mediaType: LuaValue): LuaValue {
                val mt = (mediaType.touserdata(okhttp3.MediaType::class.java) as? okhttp3.MediaType)
                    ?: "application/json; charset=utf-8".toMediaTypeOrNull()
                return CoerceJavaToLua.coerce(data.checkjstring().toRequestBody(mt))
            }
        })

        globals.set("RequestBuilder", object : ZeroArgFunction() {
            override fun call(): LuaValue {
                val builder = Request.Builder()
                    .header("User-Agent", "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36")
                val t = LuaTable()
                t.set("url", object : TwoArgFunction() {
                    override fun call(self: LuaValue, u: LuaValue): LuaValue {
                        builder.url(u.checkjstring())
                        return self
                    }
                })
                t.set("get", object : OneArgFunction() {
                    override fun call(self: LuaValue): LuaValue {
                        builder.get()
                        return self
                    }
                })
                t.set("post", object : TwoArgFunction() {
                    override fun call(self: LuaValue, body: LuaValue): LuaValue {
                        val rb = body.touserdata(okhttp3.RequestBody::class.java) as? okhttp3.RequestBody
                        if (rb != null) builder.post(rb)
                        return self
                    }
                })
                t.set("headers", object : TwoArgFunction() {
                    override fun call(self: LuaValue, headers: LuaValue): LuaValue {
                        val h = headers.touserdata(Headers::class.java) as? Headers
                        if (h != null) builder.headers(h)
                        return self
                    }
                })
                t.set("addHeader", object : ThreeArgFunction() {
                    override fun call(self: LuaValue, k: LuaValue, v: LuaValue): LuaValue {
                        builder.addHeader(k.checkjstring(), v.checkjstring())
                        return self
                    }
                })
                t.set("build", object : OneArgFunction() {
                    override fun call(self: LuaValue): LuaValue = CoerceJavaToLua.coerce(builder.build())
                })
                return t
            }
        })

        globals.set("GET", object : VarArgFunction() {
            override fun invoke(args: Varargs): LuaValue {
                val url = args.arg1().checkjstring()
                val reqBuilder = Request.Builder()
                    .url(url)
                    .header("User-Agent", "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36")
                val hArg = args.arg(2)
                if (hArg is LuaUserdata) {
                    (hArg.userdata() as? Headers)?.let { reqBuilder.headers(it) }
                } else if (hArg is LuaTable) {
                    var key = LuaValue.NIL
                    while (true) {
                        val next = hArg.next(key)
                        key = next.arg1()
                        if (key.isnil()) break
                        reqBuilder.header(key.tojstring(), next.arg(2).tojstring())
                    }
                }
                return CoerceJavaToLua.coerce(reqBuilder.build())
            }
        })

        globals.set("POST", object : VarArgFunction() {
            override fun invoke(args: Varargs): LuaValue {
                val url = args.arg1().checkjstring()
                val reqBuilder = Request.Builder()
                    .url(url)
                    .header("User-Agent", "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36")
                val hArg = args.arg(2)
                if (hArg is LuaUserdata) {
                    (hArg.userdata() as? Headers)?.let { reqBuilder.headers(it) }
                }
                val bArg = args.arg(3)
                val rb = (bArg.touserdata(okhttp3.RequestBody::class.java) as? okhttp3.RequestBody)
                    ?: FormBody.Builder().build()
                reqBuilder.post(rb)
                return CoerceJavaToLua.coerce(reqBuilder.build())
            }
        })

        globals.set("Request", object : OneArgFunction() {
            override fun call(arg: LuaValue): LuaValue {
                val req = arg.touserdata(Request::class.java) as? Request
                    ?: throw IllegalArgumentException("Expected Request")
                return CoerceJavaToLua.coerce(client.newCall(req).execute())
            }
        })

        val chapterType = LuaTable().apply {
            set("HTML", 0)
            set("STRING", 1)
            set("EPUB", 2)
            set("PDF", 3)
            set("MARKDOWN", 4)
        }
        globals.set("ChapterType", chapterType)

        val novelStatus = LuaTable().apply {
            set("PUBLISHING", 0)
            set("COMPLETED", 1)
            set("PAUSED", 2)
            set("UNKNOWN", 3)
        }

        val novelFn = object : OneArgFunction() {
            override fun call(arg: LuaValue): LuaValue = if (arg is LuaTable) arg else LuaTable()
        }
        val novelTable = LuaTable().apply {
            set("Status", novelStatus)
            set("Info", object : OneArgFunction() {
                override fun call(arg: LuaValue): LuaValue = if (arg is LuaTable) arg else LuaTable()
            })
            set("Chapter", object : OneArgFunction() {
                override fun call(arg: LuaValue): LuaValue = if (arg is LuaTable) arg else LuaTable()
            })
            setmetatable(LuaTable().apply {
                set("__call", object : TwoArgFunction() {
                    override fun call(self: LuaValue, arg: LuaValue): LuaValue = novelFn.call(arg)
                })
            })
        }
        globals.set("Novel", novelTable)

        globals.set("Listing", object : ThreeArgFunction() {
            override fun call(name: LuaValue, inc: LuaValue, fn: LuaValue): LuaValue {
                return LuaTable().apply {
                    set("name", name)
                    set("isIncrementing", inc)
                    set("getListing", fn)
                }
            }
        })

        globals.set("TextFilter", object : TwoArgFunction() {
            override fun call(id: LuaValue, name: LuaValue): LuaValue = LuaTable().apply {
                set("type", "text")
                set("id", id)
                set("name", name)
            }
        })
        globals.set("SwitchFilter", object : TwoArgFunction() {
            override fun call(id: LuaValue, name: LuaValue): LuaValue = LuaTable().apply {
                set("type", "switch")
                set("id", id)
                set("name", name)
            }
        })
        globals.set("CheckboxFilter", object : TwoArgFunction() {
            override fun call(id: LuaValue, name: LuaValue): LuaValue = LuaTable().apply {
                set("type", "checkbox")
                set("id", id)
                set("name", name)
            }
        })
        globals.set("TriStateFilter", object : TwoArgFunction() {
            override fun call(id: LuaValue, name: LuaValue): LuaValue = LuaTable().apply {
                set("type", "tristate")
                set("id", id)
                set("name", name)
            }
        })
        globals.set("DropdownFilter", object : ThreeArgFunction() {
            override fun call(id: LuaValue, name: LuaValue, options: LuaValue): LuaValue = LuaTable().apply {
                set("type", "dropdown")
                set("id", id)
                set("name", name)
                set("options", options)
            }
        })
        globals.set("FilterList", object : TwoArgFunction() {
            override fun call(name: LuaValue, filters: LuaValue): LuaValue = LuaTable().apply {
                set("type", "list")
                set("name", name)
                set("filters", filters)
            }
        })

        globals.set("map", object : TwoArgFunction() {
            override fun call(col: LuaValue, fn: LuaValue): LuaValue {
                val func = fn.checkfunction()
                val out = LuaTable()
                var idx = 1
                when (col) {
                    is LuaTable -> {
                        for (i in 1..col.length()) {
                            out.set(idx++, func.call(col.get(i)))
                        }
                    }
                    is LuaUserdata -> {
                        val ud = col.userdata()
                        if (ud is Iterable<*>) {
                            for (item in ud) {
                                out.set(idx++, func.call(CoerceJavaToLua.coerce(item)))
                            }
                        }
                    }
                }
                return out
            }
        })

        globals.set("mapNotNil", object : TwoArgFunction() {
            override fun call(col: LuaValue, fn: LuaValue): LuaValue {
                val func = fn.checkfunction()
                val out = LuaTable()
                var idx = 1
                when (col) {
                    is LuaTable -> {
                        for (i in 1..col.length()) {
                            val r = func.call(col.get(i))
                            if (!r.isnil()) out.set(idx++, r)
                        }
                    }
                    is LuaUserdata -> {
                        val ud = col.userdata()
                        if (ud is Iterable<*>) {
                            for (item in ud) {
                                val r = func.call(CoerceJavaToLua.coerce(item))
                                if (!r.isnil()) out.set(idx++, r)
                            }
                        }
                    }
                }
                return out
            }
        })

        globals.set("filter", object : TwoArgFunction() {
            override fun call(col: LuaValue, fn: LuaValue): LuaValue {
                val func = fn.checkfunction()
                val out = LuaTable()
                var idx = 1
                if (col is LuaTable) {
                    for (i in 1..col.length()) {
                        val item = col.get(i)
                        if (func.call(item).toboolean()) out.set(idx++, item)
                    }
                } else if (col is LuaUserdata && col.userdata() is Iterable<*>) {
                    for (item in col.userdata() as Iterable<*>) {
                        val coerced = CoerceJavaToLua.coerce(item)
                        if (func.call(coerced).toboolean()) out.set(idx++, coerced)
                    }
                }
                return out
            }
        })

        globals.set("first", object : TwoArgFunction() {
            override fun call(col: LuaValue, fn: LuaValue): LuaValue {
                val func = fn.checkfunction()
                if (col is LuaTable) {
                    for (i in 1..col.length()) {
                        val item = col.get(i)
                        if (func.call(item).toboolean()) return item
                    }
                } else if (col is LuaUserdata && col.userdata() is Iterable<*>) {
                    for (item in col.userdata() as Iterable<*>) {
                        val coerced = CoerceJavaToLua.coerce(item)
                        if (func.call(coerced).toboolean()) return coerced
                    }
                }
                return LuaValue.NIL
            }
        })

        globals.set("flatten", object : OneArgFunction() {
            override fun call(col: LuaValue): LuaValue {
                val out = LuaTable()
                var idx = 1
                if (col is LuaTable) {
                    for (i in 1..col.length()) {
                        val sub = col.get(i)
                        if (sub is LuaTable) {
                            for (j in 1..sub.length()) {
                                out.set(idx++, sub.get(j))
                            }
                        }
                    }
                }
                return out
            }
        })

        globals.set("AsList", object : OneArgFunction() {
            override fun call(col: LuaValue): LuaValue = col
        })

        return globals
    }

    fun loadExtension(id: String, luaCode: String, libDir: String? = null): Map<String, Any?> {
        val globals = createGlobals(libDir)
        val result = globals.load(luaCode, id).call()
        val table = result.checktable()
        val extId = if (!table.get("id").isnil()) table.get("id").tojstring() else id
        val name = if (!table.get("name").isnil()) table.get("name").tojstring() else extId
        val baseUrl = if (!table.get("baseURL").isnil()) table.get("baseURL").tojstring() else ""
        val imageUrl = if (!table.get("imageURL").isnil()) table.get("imageURL").tojstring() else ""
        val hasSearch = table.get("hasSearch").optboolean(true)

        loadedSources[extId] = LoadedLuaSource(extId, globals, table, baseUrl, name)
        return mapOf(
            "id" to extId,
            "name" to name,
            "baseUrl" to baseUrl,
            "iconUrl" to imageUrl,
            "hasSearch" to hasSearch,
            "itemType" to 2,
        )
    }

    fun unloadExtension(id: String) {
        loadedSources.remove(id)
    }

    private fun novelTableToList(res: LuaValue): List<Map<String, Any?>> {
        val list = mutableListOf<Map<String, Any?>>()
        if (res is LuaTable) {
            for (i in 1..res.length()) {
                val item = res.get(i)
                if (item is LuaTable) {
                    list.add(
                        mapOf(
                            "title" to item.get("title").optjstring(""),
                            "url" to item.get("link").optjstring(""),
                            "cover" to item.get("imageURL").optjstring(""),
                        )
                    )
                }
            }
        }
        return list
    }

    fun getListing(id: String, listingIndex: Int, page: Int): Map<String, Any?> {
        val src = loadedSources[id] ?: return mapOf("list" to emptyList<Any>(), "hasNextPage" to false)
        val listings = src.table.get("listings")
        if (listings !is LuaTable || listings.length() == 0) {
            return mapOf("list" to emptyList<Any>(), "hasNextPage" to false)
        }
        val idx = (listingIndex + 1).coerceIn(1, listings.length())
        val listing = listings.get(idx)
        val fn = listing.get("getListing")
        if (fn !is LuaFunction) {
            return mapOf("list" to emptyList<Any>(), "hasNextPage" to false)
        }
        val data = LuaTable().apply {
            set("PAGE", page)
        }
        val res = fn.call(data)
        val items = novelTableToList(res)
        val inc = listing.get("isIncrementing").optboolean(false)
        return mapOf(
            "list" to items,
            "hasNextPage" to (inc && items.isNotEmpty()),
        )
    }

    fun search(id: String, query: String, page: Int): Map<String, Any?> {
        val src = loadedSources[id] ?: return mapOf("list" to emptyList<Any>(), "hasNextPage" to false)
        val fn = src.table.get("search")
        if (fn !is LuaFunction) {
            return mapOf("list" to emptyList<Any>(), "hasNextPage" to false)
        }
        val data = LuaTable().apply {
            set("QUERY", query)
            set("PAGE", page)
        }
        val res = fn.call(data)
        val items = novelTableToList(res)
        val inc = src.table.get("isSearchIncrementing").optboolean(false)
        return mapOf(
            "list" to items,
            "hasNextPage" to (inc && items.isNotEmpty()),
        )
    }

    fun getDetail(id: String, url: String): Map<String, Any?> {
        val src = loadedSources[id] ?: return emptyMap()
        val fn = src.table.get("parseNovel")
        if (fn !is LuaFunction) return emptyMap()
        val info = fn.call(LuaValue.valueOf(url), LuaValue.TRUE)
        if (info !is LuaTable) return emptyMap()

        fun tableToStrings(key: String): List<String> {
            val t = info.get(key)
            if (t !is LuaTable) return emptyList()
            val out = mutableListOf<String>()
            for (i in 1..t.length()) {
                val s = t.get(i).optjstring("")
                if (s.isNotEmpty()) out.add(s)
            }
            return out
        }

        val chapters = mutableListOf<Map<String, Any?>>()
        val chTable = info.get("chapters")
        if (chTable is LuaTable) {
            for (i in 1..chTable.length()) {
                val c = chTable.get(i)
                if (c is LuaTable) {
                    val order = c.get("order").optdouble(i.toDouble())
                    chapters.add(
                        mapOf(
                            "name" to c.get("title").optjstring("Chapter $i"),
                            "url" to c.get("link").optjstring(""),
                            "episode_number" to order.toFloat(),
                            "date_upload" to c.get("release").optjstring(""),
                        )
                    )
                }
            }
        }

        return mapOf(
            "title" to info.get("title").optjstring(""),
            "url" to url,
            "cover" to info.get("imageURL").optjstring(""),
            "description" to info.get("description").optjstring(""),
            "author" to tableToStrings("authors").joinToString(", "),
            "artist" to tableToStrings("artists").joinToString(", "),
            "genre" to tableToStrings("genres"),
            "status" to info.get("status").optint(3),
            "episodes" to chapters,
        )
    }

    fun getPassage(id: String, chapterUrl: String): String {
        val src = loadedSources[id] ?: return ""
        val fn = src.table.get("getPassage")
        if (fn !is LuaFunction) return ""
        val res = fn.call(LuaValue.valueOf(chapterUrl))
        return res.optjstring("")
    }
}
