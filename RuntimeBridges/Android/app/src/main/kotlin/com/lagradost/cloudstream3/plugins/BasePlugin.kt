package com.lagradost.cloudstream3.plugins

import com.fasterxml.jackson.annotation.JsonProperty
import com.google.gson.annotations.SerializedName
import com.lagradost.cloudstream3.APIHolder
import com.lagradost.cloudstream3.MainAPI
import com.lagradost.cloudstream3.utils.ExtractorApi
import android.util.Log
import com.lagradost.cloudstream3.utils.extractorApis

const val PLUGIN_TAG = "PluginInstance"

abstract class BasePlugin {
    companion object {
        const val `$stable`: Int = 0
    }

    fun registerMainAPI(element: MainAPI) {
        Log.i(PLUGIN_TAG, "Adding ${element.name} (${element.mainUrl}) MainAPI")
        element.sourcePlugin = this.filename
        synchronized(APIHolder.allProviders) {
            APIHolder.allProviders.add(element)
        }
        APIHolder.addPluginMapping(element)
    }

    fun registerExtractorAPI(element: ExtractorApi) {
        Log.i(PLUGIN_TAG, "Adding ${element.name} (${element.mainUrl}) ExtractorApi")
        element.sourcePlugin = this.filename
        extractorApis.add(element)
    }

    @Throws(Throwable::class)
    open fun beforeUnload() {
    }

    @Throws(Throwable::class)
    open fun load() {
    }

    /** Full file path to the plugin. */
    @Deprecated(
        "Renamed to `filename` to follow conventions",
        replaceWith = ReplaceWith("filename"),
        level = DeprecationLevel.ERROR
    )
    var __filename: String?
        get() = filename
        set(value) {
            filename = value
        }
    var filename: String? = null


    class Manifest {
        @JsonProperty("name")
        @SerializedName("name")
        var name: String = ""

        @JsonProperty("pluginClassName")
        @SerializedName("pluginClassName")
        var pluginClassName: String = ""

        @JsonProperty("version")
        @SerializedName("version")
        var version: Int = 0

        @JsonProperty("requiresResources")
        @SerializedName("requiresResources")
        var requiresResources: Boolean = false
        
        @JsonProperty("tvTypes")
        @SerializedName("tvTypes")
        var tvTypes: List<String>? = null
    }
}
