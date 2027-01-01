package com.vocahq.vocaphone.data

import com.vocahq.vocaphone.audio.UsableRecording
import com.vocahq.vocaphone.audio.WavWriter
import java.io.File
import java.io.IOException
import java.util.UUID
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext

/**
 * History plus the bounded audio-retention rule: audio survives only for a
 * failed, still-retryable attempt, and only until its expiry.
 */
class HistoryRepository(private val dao: DictationRecordDao) {

    /** Held while deciding who owns a dictation's recording, so a cancel and a failure cannot both. */
    private val audioOwnership = Mutex()

    fun observeRecent(): Flow<List<DictationRecordEntity>> = dao.observeRecent()

    suspend fun find(sessionId: String): DictationRecordEntity? = dao.find(sessionId)

    /** The newest non-empty transcript in History, or null when there is none. */
    suspend fun latestTranscript(): String? = dao.latestTranscript()?.takeIf { it.isNotBlank() }

    suspend fun recordSuccess(
        sessionId: String,
        language: String,
        style: String,
        transcript: String,
        targetPackage: String?,
        insertedIntoField: Boolean,
        transcriptWithoutGrammar: String? = null,
        now: Long = System.currentTimeMillis(),
    ) {
        val existing = dao.find(sessionId)
        // A dictation that succeeded has no reason to keep the recording.
        existing?.audioPath?.let { deleteFile(it) }
        dao.upsert(
            DictationRecordEntity(
                sessionId = sessionId,
                createdAt = existing?.createdAt ?: now,
                updatedAt = now,
                language = language,
                style = style,
                state = RECORD_STATE_COMPLETED,
                transcript = transcript,
                targetPackage = targetPackage ?: existing?.targetPackage,
                insertedIntoField = insertedIntoField,
                transcriptWithoutGrammar = transcriptWithoutGrammar?.takeIf { it != transcript },
            )
        )
    }

    /**
     * A saved transcript the user then inserted with the keyboard's Insert.
     * Only a completed record changes: one deleted or retried in the meantime
     * is not this transcript any more. A conditional update rather than read
     * then upsert, which could write a row back after the user deleted it.
     */
    suspend fun recordInserted(
        sessionId: String,
        targetPackage: String?,
        now: Long = System.currentTimeMillis(),
    ) {
        dao.markInserted(sessionId, targetPackage, now, RECORD_STATE_COMPLETED)
    }

    /** Returns whether the recording was kept, which is whether Retry has anything to send. */
    suspend fun recordFailure(
        sessionId: String,
        language: String,
        style: String,
        errorCode: String,
        errorMessage: String,
        recoverable: Boolean,
        audioFile: File?,
        retentionHours: Int,
        targetPackage: String?,
        now: Long = System.currentTimeMillis(),
    ): Boolean = audioOwnership.withLock {
        val existing = dao.find(sessionId)
        // Audio is only worth keeping for an attempt the user can actually retry.
        val retained = audioFile?.takeIf { recoverable && it.exists() }
        if (retained == null && audioFile != null) deleteFile(audioFile.path)

        dao.upsert(
            DictationRecordEntity(
                sessionId = sessionId,
                createdAt = existing?.createdAt ?: now,
                updatedAt = now,
                language = language,
                style = style,
                state = RECORD_STATE_FAILED,
                errorCode = errorCode,
                errorMessage = errorMessage,
                recoverable = recoverable,
                audioPath = retained?.path,
                // A failed Retry is not a new recording: it keeps the deadline it had.
                audioExpiresAt = retained?.let {
                    existing?.audioExpiresAt ?: (now + retentionHours * 3_600_000L)
                },
                targetPackage = targetPackage ?: existing?.targetPackage,
            )
        )
        retained != null
    }

    /** Deletes a cancelled dictation's recording, unless a failure has already kept it for Retry. */
    suspend fun discardUnclaimedAudio(sessionId: String, audioFile: File) = audioOwnership.withLock {
        if (dao.find(sessionId)?.audioPath == null) deleteFile(audioFile.path)
    }

    /** The recording a Retry of [record] may use; one past its window is deleted instead. */
    suspend fun audioForRetry(record: DictationRecordEntity, now: Long = System.currentTimeMillis()): File? {
        val audio = File(record.audioPath ?: return null)
        val expired = (record.audioExpiresAt ?: Long.MAX_VALUE) <= now
        if (expired) deleteFile(audio.path)
        if (expired || !audio.exists()) {
            dao.clearAudio(record.sessionId)
            return null
        }
        return audio
    }

    suspend fun delete(sessionId: String) {
        dao.find(sessionId)?.audioPath?.let { deleteFile(it) }
        dao.delete(sessionId)
    }

    suspend fun deleteAll() {
        dao.withAudio().forEach { record -> record.audioPath?.let { deleteFile(it) } }
        dao.deleteAll()
    }

    /** Drops audio past its retention window. */
    suspend fun purgeExpiredAudio(now: Long = System.currentTimeMillis()) = withContext(Dispatchers.IO) {
        dao.expiredAudio(now).forEach { record ->
            record.audioPath?.let { deleteFile(it) }
            dao.clearAudio(record.sessionId)
        }
    }

    /**
     * Gives the recordings a dead process left behind a History row with
     * Retry. A dictation is only written to History once it has ended, so a
     * process killed while recording or transcribing leaves nothing but the WAV.
     *
     * [leftBehind] must be what was on disk before this process could record
     * anything: a dictation under way has no row yet either. A session that has
     * a row ended there, and its stray file is only deleted. So is one with
     * nothing in it to transcribe, and one past [retentionHours], which count
     * from when the recording stopped, as the user chose for any kept audio.
     * One that cannot be read or repaired just now is left for the next start.
     */
    suspend fun recoverInterrupted(
        leftBehind: List<File>,
        language: String,
        style: String,
        retentionHours: Int,
        now: Long = System.currentTimeMillis(),
    ) = withContext(Dispatchers.IO) {
        val referenced = dao.withAudio().mapNotNull { it.audioPath }.toSet()
        for (file in leftBehind) {
            if (file.path in referenced || !file.exists()) continue
            val sessionId = file.name.removeSuffix(".wav").takeIf { id ->
                file.extension == "wav" && runCatching { UUID.fromString(id) }.isSuccess
            }
            val stoppedAt = file.lastModified()
            val expiresAt = stoppedAt + retentionHours * 3_600_000L
            val worthKeeping = try {
                sessionId != null && expiresAt > now && dao.find(sessionId) == null &&
                    WavWriter.repair(file) && UsableRecording.isWorthKeeping(file)
            } catch (_: IOException) {
                continue
            } finally {
                // Repairing it is not recording more of it.
                file.setLastModified(stoppedAt)
            }
            if (sessionId == null || !worthKeeping) {
                deleteFile(file.path)
                continue
            }
            dao.upsert(
                DictationRecordEntity(
                    sessionId = sessionId,
                    createdAt = stoppedAt,
                    updatedAt = now,
                    language = language,
                    style = style,
                    state = RECORD_STATE_FAILED,
                    errorCode = "interrupted",
                    errorMessage = "This dictation was interrupted before it finished. " +
                        "Retry to transcribe what was recorded.",
                    recoverable = true,
                    audioPath = file.path,
                    audioExpiresAt = expiresAt,
                )
            )
        }
    }

    private fun deleteFile(path: String) {
        runCatching { File(path).delete() }
    }
}
