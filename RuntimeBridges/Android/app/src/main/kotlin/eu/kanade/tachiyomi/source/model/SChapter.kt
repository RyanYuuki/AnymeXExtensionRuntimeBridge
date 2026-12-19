@file:Suppress("PropertyName")

package eu.kanade.tachiyomi.source.model

import kotlinx.serialization.json.JsonObject
import java.io.Serializable
import kotlin.time.Instant

interface SChapter : Serializable {

    var url: String

    var name: String

    var thumbnail: Thumbnail?

    var volume: String?

    @Deprecated("Provide SChapter.number instead")
    var chapter_number: Float

    var number: String?

    @Deprecated("Provide SChapter.scanlators instead")
    var scanlator: String?

    var scanlators: List<String>

    var date_upload: Long

    var language: String?

    var contentAccess: ContentAccess

    var note: String?

    var stats: Stats

    var hasMusic: Boolean

    var memo: JsonObject?

    @Suppress("DEPRECATION")
    fun copyFrom(other: SChapter) {
        name = other.name
        url = other.url
        date_upload = other.date_upload
        volume = other.volume
        chapter_number = other.chapter_number
        number = other.number
        scanlator = other.scanlator
        scanlators = other.scanlators
        language = other.language
        contentAccess = other.contentAccess
        note = other.note
        stats = other.stats
        hasMusic = other.hasMusic
        memo = other.memo
        thumbnail = other.thumbnail
    }

    class Thumbnail(
        val url: String,
        val aspectRatio: Double = 1.0,
    )

    data class Stats(
        val views: Long? = null,
        val likes: Long? = null,
    )

    sealed interface ContentAccess {
        data object Open : ContentAccess
        data object Unlocked : ContentAccess
        data object Locked : ContentAccess
        data class Scheduled(val unlockAt: Instant) : ContentAccess
    }

    companion object {
        fun create(): SChapter {
            return SChapterImpl()
        }
    }
}
