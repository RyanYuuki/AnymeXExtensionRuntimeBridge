package com.lagradost.cloudstream3.plugins

import kotlin.Throws

abstract class Plugin : BasePlugin() {
    companion object {
        const val `$stable`: Int = 0
    }

    @Throws(Throwable::class)
    open fun load(context: Any? = null) {
        load()
    }

    var openSettings: ((Any?) -> Unit)? = null
        set(value) { field = value }
}
