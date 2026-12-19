package eu.kanade.tachiyomi.source

import eu.kanade.tachiyomi.source.model.SChapter
import eu.kanade.tachiyomi.source.model.SManga

interface ResolvableSource {

    fun isResolvable(url: String): Boolean

    suspend fun resolve(url: String): Resource

    sealed interface Resource {
        class Manga(
            val manga: SManga,
            val chapter: SChapter? = null,
        ) : Resource
    }
}
