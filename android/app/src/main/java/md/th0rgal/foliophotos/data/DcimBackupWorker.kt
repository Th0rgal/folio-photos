package md.th0rgal.foliophotos.data

import android.content.ContentUris
import android.content.Context
import android.provider.MediaStore
import androidx.work.CoroutineWorker
import androidx.work.WorkerParameters
import androidx.work.workDataOf
import java.io.ByteArrayOutputStream
import java.security.MessageDigest

/**
 * Background WorkManager worker scanning `DCIM/Camera` via MediaStore,
 * computing SHA-256 content hashes, deduplicating against already-uploaded assets,
 * and uploading new Razr shots to `POST /v1/upload?source=phone&filename=...` on `dgx-spark`.
 */
class DcimBackupWorker(
    appContext: Context,
    params: WorkerParameters,
) : CoroutineWorker(appContext, params) {

    override suspend fun doWork(): Result {
        val repo = FolioRepository.getInstance(applicationContext)
        val settings = repo.db.loadSettings()

        // Verify dgx-spark hub reachability before reading full photo buffers
        val health = repo.syncClient.checkHealth(settings.hubUrl)
        if (!health.ok) {
            return Result.retry()
        }

        val resolver = applicationContext.contentResolver
        val projection = arrayOf(
            MediaStore.Images.Media._ID,
            MediaStore.Images.Media.DISPLAY_NAME,
            MediaStore.Images.Media.RELATIVE_PATH,
            MediaStore.Images.Media.DATE_TAKEN,
        )
        val selection = "${MediaStore.Images.Media.RELATIVE_PATH} LIKE ?"
        val selectionArgs = arrayOf("%DCIM/Camera%")
        val sortOrder = "${MediaStore.Images.Media.DATE_TAKEN} DESC"

        var scanned = 0
        var uploaded = 0
        var skipped = 0

        try {
            resolver.query(
                MediaStore.Images.Media.EXTERNAL_CONTENT_URI,
                projection,
                selection,
                selectionArgs,
                sortOrder,
            )?.use { cursor ->
                val idCol = cursor.getColumnIndexOrThrow(MediaStore.Images.Media._ID)
                val nameCol = cursor.getColumnIndexOrThrow(MediaStore.Images.Media.DISPLAY_NAME)

                while (cursor.moveToNext() && scanned < MAX_BATCH_SCAN) {
                    scanned++
                    val id = cursor.getLong(idCol)
                    val displayName = cursor.getString(nameCol)?.takeIf { it.isNotBlank() } ?: "IMG_$id.jpg"
                    val uri = ContentUris.withAppendedId(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, id)

                    val bytes = readUriBytes(uri) ?: continue
                    if (bytes.isEmpty()) continue

                    val sha = sha256Hex(bytes)
                    if (repo.db.isDcimUploaded(sha)) {
                        skipped++
                        continue
                    }

                    val uploadedAsset = repo.syncClient.uploadPhoto(
                        hubUrl = settings.hubUrl,
                        bytes = bytes,
                        filename = displayName,
                        source = "phone",
                    )
                    if (uploadedAsset != null) {
                        repo.db.recordDcimUpload(sha, id, displayName)
                        repo.db.upsertAsset(uploadedAsset)
                        // Also cache a local Tier-0 micro-thumbnail immediately if available
                        repo.syncClient.downloadTier0(settings.hubUrl, uploadedAsset.sha256)?.let { t0 ->
                            runCatching { repo.vaultManager.tier0File(uploadedAsset.sha256).writeBytes(t0) }
                        }
                        uploaded++
                    }
                }
            }
        } catch (_: SecurityException) {
            return Result.failure(workDataOf("error" to "Missing media permission"))
        } catch (_: Throwable) {
            return Result.retry()
        }

        repo.reloadLocalState()
        return Result.success(
            workDataOf(
                "scanned" to scanned,
                "uploaded" to uploaded,
                "skipped" to skipped,
            ),
        )
    }

    private fun readUriBytes(uri: android.net.Uri): ByteArray? = try {
        applicationContext.contentResolver.openInputStream(uri)?.use { input ->
            val out = ByteArrayOutputStream()
            val buf = ByteArray(32 * 1024)
            while (true) {
                val n = input.read(buf)
                if (n <= 0) break
                out.write(buf, 0, n)
            }
            out.toByteArray()
        }
    } catch (_: Throwable) {
        null
    }

    private fun sha256Hex(bytes: ByteArray): String {
        val digest = MessageDigest.getInstance("SHA-256").digest(bytes)
        val hex = CharArray(digest.size * 2)
        val chars = "0123456789abcdef"
        for (i in digest.indices) {
            val v = digest[i].toInt() and 0xFF
            hex[i * 2] = chars[v ushr 4]
            hex[i * 2 + 1] = chars[v and 0x0F]
        }
        return String(hex)
    }

    companion object {
        private const val MAX_BATCH_SCAN = 120
    }
}
