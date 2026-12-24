package com.vocahq.vocaphone.settings

import android.content.Context
import androidx.datastore.core.DataStore
import androidx.datastore.preferences.core.Preferences
import androidx.datastore.preferences.core.edit
import androidx.datastore.preferences.core.stringPreferencesKey
import androidx.datastore.preferences.preferencesDataStore
import com.vocahq.vocaphone.ime.AutocorrectMemory
import com.vocahq.vocaphone.ime.WordUsage
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock

private val Context.typingFixStore: DataStore<Preferences> by preferencesDataStore(name = "typing_fixes")

/**
 * The keyboard's autocorrect memory ([AutocorrectMemory]): typed → fix pairs
 * and how often each was picked or undone. Word pairs only, never the text
 * around them; on this phone only, and "Forget learned fixes" clears it.
 *
 * The same store and the same reset hold [words], how often each known word is
 * typed. It is counted in memory and written when the keyboard leaves a field,
 * not on every word.
 */
internal class TypingFixStore(private val context: Context) {
    val memory: Flow<AutocorrectMemory> = context.typingFixStore.data.map { AutocorrectMemory.decode(it[KEY]) }

    val words = WordUsage()
    private val wordsLock = Mutex()
    private var wordsLoaded = false

    /** The saved counts, read once in the life of the process. */
    suspend fun loadWords() = wordsLock.withLock {
        if (wordsLoaded) return@withLock
        words.load(context.typingFixStore.data.first()[WORDS])
        wordsLoaded = true
    }

    /** Writes the counts if a word was typed since the last time. */
    suspend fun saveWords() = wordsLock.withLock {
        // Before they are read back, saving would write today's words over the rest.
        if (!wordsLoaded) return@withLock
        val changed = words.takeUnsaved() ?: return@withLock
        var saved = false
        try {
            context.typingFixStore.edit { it[WORDS] = changed }
            saved = true
        } finally {
            if (!saved) words.saveFailed()
        }
    }

    suspend fun recordPick(typed: String, picked: String) = update { it.withPick(typed, picked) }

    suspend fun recordRejection(typed: String, fix: String) = update { it.withRejection(typed, fix) }

    suspend fun learnedFixes(): List<Pair<String, String>> = memory.first().learnedFixes()

    suspend fun room(): Int = memory.first().room

    suspend fun typos(): Set<String> = memory.first().typos

    /** Imported fixes, each learned unless this phone already has a history for the typo. */
    suspend fun importFixes(fixes: List<Pair<String, String>>) = update { memory ->
        fixes.fold(memory) { next, (typed, fix) -> next.withLearnedFix(typed, fix) }
    }

    suspend fun clear() = wordsLock.withLock {
        words.clear()
        wordsLoaded = true
        context.typingFixStore.edit {
            it.remove(KEY)
            it.remove(WORDS)
        }
        Unit
    }

    private suspend fun update(change: (AutocorrectMemory) -> AutocorrectMemory) {
        context.typingFixStore.edit { preferences ->
            preferences[KEY] = change(AutocorrectMemory.decode(preferences[KEY])).encode()
        }
    }

    private companion object {
        val KEY = stringPreferencesKey("pairs")
        val WORDS = stringPreferencesKey("words")
    }
}
