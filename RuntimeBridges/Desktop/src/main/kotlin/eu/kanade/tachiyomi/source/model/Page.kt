package eu.kanade.tachiyomi.source.model

import android.net.Uri
import eu.kanade.tachiyomi.network.ProgressListener
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import kotlinx.serialization.Transient

@Serializable
open class Page(
    val url: String = "",
    var imageUrl: String? = null,
    var musicKey: String? = null,
) : ProgressListener {

    @SerialName("index")
    private var legacyIndex: Int? = null

    @Deprecated("Not used by the app")
    open val index: Int
        get() = legacyIndex ?: 0

    val number: Int
        get() = index + 1

    @Deprecated("Not used by sources")
    @Transient
    var uri: Uri? = null

    constructor(index: Int, url: String, imageUrl: String?, musicKey: String?) : this(url, imageUrl, musicKey) {
        legacyIndex = index
    }

    @Suppress("DEPRECATION")
    @Deprecated("The app doesn't utilize the index and uri fields", ReplaceWith("Page(url, imageUrl)"))
    constructor(
        index: Int,
        url: String = "",
        imageUrl: String? = null,
        uri: Uri? = null,
    ) : this(url, imageUrl) {
        legacyIndex = index
        this.uri = uri
    }

    @Transient
    private val _statusFlow = MutableStateFlow(State.QUEUE)

    @Transient
    val statusFlow = _statusFlow.asStateFlow()
    var status: State
        get() = _statusFlow.value
        set(value) {
            _statusFlow.value = value
        }

    @Transient
    private val _progressFlow = MutableStateFlow(0)

    @Transient
    val progressFlow = _progressFlow.asStateFlow()
    var progress: Int
        get() = _progressFlow.value
        set(value) {
            _progressFlow.value = value
        }

    override fun update(bytesRead: Long, contentLength: Long, done: Boolean) {
        progress = if (contentLength > 0) {
            (100 * bytesRead / contentLength).toInt()
        } else {
            -1
        }
    }

    enum class State {
        QUEUE,
        LOAD_PAGE,
        DOWNLOAD_IMAGE,
        READY,
        ERROR,
    }
}
