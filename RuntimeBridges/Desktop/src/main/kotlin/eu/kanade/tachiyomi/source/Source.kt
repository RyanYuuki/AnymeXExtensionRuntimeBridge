package eu.kanade.tachiyomi.source

interface Source : MangaSource {

    @Deprecated("Use the language API instead", ReplaceWith("language"))
    override val lang: String
        get() = ""

    @Suppress("DEPRECATION")
    val language: String
        get() = when (lang) {
            "all" -> "mul"
            "", "other" -> "und"
            else -> lang
        }
}
