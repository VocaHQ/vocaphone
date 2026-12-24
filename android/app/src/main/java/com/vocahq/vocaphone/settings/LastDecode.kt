package com.vocahq.vocaphone.settings

/**
 * [decode], remembering its last answer. DataStore hands every collector the
 * same immutable value until something is written, so a match is by identity,
 * and a write is always decoded afresh.
 */
internal class LastDecode<K : Any, V : Any>(private val decode: (K) -> V) {
    private class Entry<K, V>(val key: K, val value: V)

    @Volatile
    private var last: Entry<K, V>? = null

    fun of(key: K): V {
        last?.let { if (it.key === key) return it.value }
        return decode(key).also { last = Entry(key, it) }
    }
}

/**
 * These settings without the clips whose time has run out since they were
 * decoded. Expiry is the one part of a decode that depends on the clock, so it
 * is asked again on every read rather than remembered.
 */
internal fun VocaPhoneSettings.withoutExpiredClips(nowMillis: Long): VocaPhoneSettings {
    val kept = ClipboardEntries.prune(clipboardEntries, nowMillis, clipboardRetention)
    if (kept.size == clipboardEntries.size) return this
    return copy(clipboardEntries = kept, clipboardHistory = kept.map { it.text })
}
