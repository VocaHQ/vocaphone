package com.vocahq.vocaphone.data

import com.vocahq.vocaphone.audio.WavWriter
import com.vocahq.vocaphone.audio.readWavDurationMillis
import com.vocahq.vocaphone.local.readPcm16WavSamples
import java.io.File
import java.util.UUID
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.async
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.emptyFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.yield
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

class HistoryRepositoryTest {

    @get:Rule
    val folder = TemporaryFolder()

    private class MemoryDao : DictationRecordDao {
        val records = linkedMapOf<String, DictationRecordEntity>()
        override fun observeRecent(limit: Int): Flow<List<DictationRecordEntity>> = emptyFlow()
        override suspend fun find(sessionId: String) = records[sessionId]
        // Mirrors the SQL: newest by creation, empty transcripts skipped.
        override suspend fun latestTranscript() = records.values
            .filter { !it.transcript.isNullOrEmpty() }
            .maxByOrNull { it.createdAt }
            ?.transcript
        override suspend fun upsert(record: DictationRecordEntity) {
            records[record.sessionId] = record
        }
        override suspend fun delete(sessionId: String) {
            records.remove(sessionId)
        }
        override suspend fun deleteAll() = records.clear()
        override suspend fun expiredAudio(now: Long) =
            records.values.filter { it.audioPath != null && (it.audioExpiresAt ?: 0) <= now }
        override suspend fun withAudio() = records.values.filter { it.audioPath != null }
        override suspend fun clearAudio(sessionId: String) {
            records[sessionId]?.let { records[sessionId] = it.copy(audioPath = null, audioExpiresAt = null) }
        }
        // Mirrors the SQL: changes a matching row in place, never inserts one.
        override suspend fun markInserted(sessionId: String, targetPackage: String?, now: Long, state: String) {
            val existing = records[sessionId]?.takeIf { it.state == state } ?: return
            records[sessionId] = existing.copy(
                insertedIntoField = true,
                targetPackage = targetPackage ?: existing.targetPackage,
                updatedAt = now,
            )
        }
    }

    @Test
    fun `copy last reads the newest transcript and nothing when there is none`() = runBlocking {
        val dao = MemoryDao()
        val history = HistoryRepository(dao)
        assertNull(history.latestTranscript())
        history.recordSuccess("a", "en", "clean", "first", null, insertedIntoField = true, now = 1)
        history.recordSuccess("b", "en", "clean", "second", null, insertedIntoField = false, now = 2)
        assertEquals("second", history.latestTranscript())
        dao.upsert(dao.records.getValue("b").copy(transcript = "   "))
        // Blank is not something to copy.
        assertNull(history.latestTranscript())
    }

    @Test
    fun `an explicit insert of a saved transcript is recorded with where it went`() = runBlocking {
        val dao = MemoryDao()
        val history = HistoryRepository(dao)
        history.recordSuccess(
            sessionId = "s",
            language = "en",
            style = "clean",
            transcript = "hello",
            targetPackage = "com.example.notes",
            insertedIntoField = false,
            now = 1,
        )

        history.recordInserted("s", targetPackage = "com.example.chat", now = 2)

        val record = dao.records.getValue("s")
        assertTrue(record.insertedIntoField)
        assertEquals("com.example.chat", record.targetPackage)
        assertEquals(2L, record.updatedAt)
        assertEquals("hello", record.transcript)
    }

    @Test
    fun `an insert does not resurrect a deleted record or mark a failure inserted`() = runBlocking {
        val dao = MemoryDao()
        val history = HistoryRepository(dao)

        history.recordInserted("gone", targetPackage = "com.example.chat")
        assertNull(dao.records["gone"])

        history.recordFailure(
            sessionId = "failed",
            language = "en",
            style = "clean",
            errorCode = "network",
            errorMessage = "offline",
            recoverable = false,
            audioFile = null,
            retentionHours = 6,
            targetPackage = null,
        )
        history.recordInserted("failed", targetPackage = "com.example.chat")
        assertFalse(dao.records.getValue("failed").insertedIntoField)
    }

    @Test
    fun `the transcript without Fix grammar is kept only when the model changed it`() = runBlocking {
        val dao = MemoryDao()
        val history = HistoryRepository(dao)
        history.recordSuccess("a", "en", "clean", "He doesn't know.", null, false, transcriptWithoutGrammar = "He don't know.")
        history.recordSuccess("b", "en", "clean", "Fine.", null, false, transcriptWithoutGrammar = "Fine.")

        assertEquals("He don't know.", dao.records.getValue("a").transcriptWithoutGrammar)
        assertNull(dao.records.getValue("b").transcriptWithoutGrammar)
    }

    // A process that dies while recording or transcribing leaves only a WAV.

    private val stoppedAt = 1_700_000_000_000L
    private val hour = 3_600_000L

    /** What a killed capture leaves: samples on disk under a header that says there are none. */
    private fun killedCapture(id: String = UUID.randomUUID().toString(), samples: Int = 16_000, level: Short = 900) =
        File(folder.root, "$id.wav").also { file ->
            WavWriter(file).write(ShortArray(samples) { level })
            file.setLastModified(stoppedAt)
        }

    private fun HistoryRepository.recover(vararg files: File, retentionHours: Int = 6, now: Long = stoppedAt + 60_000) =
        runBlocking { recoverInterrupted(files.toList(), "hi", "casual", retentionHours, now) }

    @Test
    fun `a recording whose process died becomes a retryable dictation`() {
        val dao = MemoryDao()
        val wav = killedCapture()

        HistoryRepository(dao).recover(wav)

        val record = dao.records.values.single()
        assertEquals(wav.nameWithoutExtension, record.sessionId)
        assertEquals(RECORD_STATE_FAILED, record.state)
        assertEquals("interrupted", record.errorCode)
        assertTrue(record.recoverable)
        assertEquals(wav.path, record.audioPath)
        assertEquals("hi", record.language)
        assertEquals("casual", record.style)
        assertEquals(stoppedAt, record.createdAt)
        // The user's own retention, from when the recording stopped.
        assertEquals(stoppedAt + 6 * hour, record.audioExpiresAt)
        // Every sample, under a header a gateway can read.
        assertEquals(1_000L, wav.inputStream().use { readWavDurationMillis(it) })
        assertEquals(16_000, readPcm16WavSamples(wav).size)
    }

    @Test
    fun `recovering twice changes nothing`() {
        val dao = MemoryDao()
        val wav = killedCapture()
        HistoryRepository(dao).recover(wav)
        val first = dao.records.toMap()

        HistoryRepository(dao).recover(wav, now = stoppedAt + hour)

        assertEquals(first, dao.records.toMap())
        assertTrue(wav.exists())
    }

    @Test
    fun `a session that ended keeps its row and loses the stray file`() = runBlocking {
        val dao = MemoryDao()
        val history = HistoryRepository(dao)
        val done = killedCapture()
        history.recordSuccess(done.nameWithoutExtension, "en", "clean", "hello", null, insertedIntoField = true, now = 1)
        val before = dao.records.toMap()

        history.recover(done)

        assertEquals(before, dao.records.toMap())
        assertFalse(done.exists())
    }

    @Test
    fun `audio kept for a failed dictation is left alone`() = runBlocking {
        val dao = MemoryDao()
        val history = HistoryRepository(dao)
        val kept = killedCapture()
        history.recordFailure(
            sessionId = kept.nameWithoutExtension,
            language = "en",
            style = "clean",
            errorCode = "gateway_unreachable",
            errorMessage = "offline",
            recoverable = true,
            audioFile = kept,
            retentionHours = 6,
            targetPackage = null,
        )
        val before = dao.records.toMap()

        history.recover(kept)

        assertEquals(before, dao.records.toMap())
        assertTrue(kept.exists())
    }

    @Test
    fun `a recording past the chosen retention is deleted, not offered`() {
        val dao = MemoryDao()
        val wav = killedCapture()

        HistoryRepository(dao).recover(wav, retentionHours = 1, now = stoppedAt + hour)

        assertTrue(dao.records.isEmpty())
        assertFalse(wav.exists())
    }

    @Test
    fun `files with nothing to transcribe are deleted and one already gone is ignored`() {
        val dao = MemoryDao()
        val tooShort = killedCapture(samples = 1_600)
        val silent = killedCapture(level = 0)
        val foreign = killedCapture(id = "not-a-session")
        val cancelled = killedCapture().also { it.delete() }

        HistoryRepository(dao).recover(tooShort, silent, foreign, cancelled)

        assertTrue(dao.records.isEmpty())
        listOf(tooShort, silent, foreign).forEach { assertFalse(it.name, it.exists()) }
    }

    @Test
    fun `audio past its window is dropped and the row stays`() = runBlocking {
        val dao = MemoryDao()
        val wav = killedCapture()
        val history = HistoryRepository(dao)
        history.recover(wav)

        history.purgeExpiredAudio(now = stoppedAt + 6 * hour)

        assertNull(dao.records.values.single().audioPath)
        assertFalse(wav.exists())
    }

    private suspend fun HistoryRepository.fail(wav: File, now: Long) = recordFailure(
        sessionId = wav.nameWithoutExtension,
        language = "en",
        style = "clean",
        errorCode = "gateway_unreachable",
        errorMessage = "offline",
        recoverable = true,
        audioFile = wav,
        retentionHours = 6,
        targetPackage = null,
        now = now,
    )

    @Test
    fun `a recording that cannot be read just now is left for the next start`() {
        val dao = MemoryDao()
        val wav = killedCapture()
        assumeTrue(wav.setWritable(false) && !wav.canWrite())

        HistoryRepository(dao).recover(wav)
        assertTrue(dao.records.isEmpty())
        assertTrue(wav.exists())

        wav.setWritable(true)
        HistoryRepository(dao).recover(wav)
        assertEquals("interrupted", dao.records.values.single().errorCode)
    }

    @Test
    fun `a failed retry keeps the deadline the recording had`() = runBlocking {
        val dao = MemoryDao()
        val history = HistoryRepository(dao)
        val wav = killedCapture()
        assertTrue(history.fail(wav, now = stoppedAt))

        assertTrue(history.fail(wav, now = stoppedAt + 5 * hour))

        assertEquals(stoppedAt + 6 * hour, dao.records.values.single().audioExpiresAt)
    }

    @Test
    fun `a recording past its window is deleted at Retry, not sent`() = runBlocking {
        val dao = MemoryDao()
        val history = HistoryRepository(dao)
        val wav = killedCapture()
        history.fail(wav, now = stoppedAt)
        val record = dao.records.values.single()

        assertEquals(wav, history.audioForRetry(record, now = stoppedAt + 6 * hour - 1))
        assertNull(history.audioForRetry(record, now = stoppedAt + 6 * hour))

        assertFalse(wav.exists())
        assertNull(dao.records.values.single().audioPath)
    }

    @Test
    fun `a cancel takes the recording unless a failure has kept it`() = runBlocking {
        val dao = MemoryDao()
        val history = HistoryRepository(dao)
        val kept = killedCapture()
        history.fail(kept, now = stoppedAt)
        history.discardUnclaimedAudio(kept.nameWithoutExtension, kept)
        assertTrue(kept.exists())

        // The cancel first: the failure must not offer Retry for a deleted file.
        val cancelled = killedCapture()
        history.discardUnclaimedAudio(cancelled.nameWithoutExtension, cancelled)
        assertFalse(cancelled.exists())
        assertFalse(history.fail(cancelled, now = stoppedAt))
        assertNull(dao.records.getValue(cancelled.nameWithoutExtension).audioPath)
    }

    @Test
    fun `a cancel waits for a failure that is being written`() = runBlocking {
        val dao = MemoryDao()
        val writing = CompletableDeferred<Unit>()
        val commit = CompletableDeferred<Unit>()
        val slow = object : DictationRecordDao by dao {
            override suspend fun upsert(record: DictationRecordEntity) {
                writing.complete(Unit)
                commit.await()
                dao.upsert(record)
            }
        }
        val history = HistoryRepository(slow)
        val wav = killedCapture()
        val failure = async { history.fail(wav, now = stoppedAt) }
        writing.await()
        val cancel = launch { history.discardUnclaimedAudio(wav.nameWithoutExtension, wav) }
        yield()
        commit.complete(Unit)
        cancel.join()

        assertTrue(failure.await())
        assertTrue(wav.exists())
    }
}
