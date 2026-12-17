package md.th0rgal.foliophotos.data

import android.content.Context
import android.net.Uri
import androidx.work.CoroutineWorker
import androidx.work.WorkerParameters
import androidx.work.workDataOf

/**
 * Background WorkManager worker:
 * 1. Always indexes the local camera roll (`DCIM/%`, `Pictures/%`) offline-first into SQLite so
 *    phone photos are immediately visible even when `dgx-spark` is unreachable.
 * 2. When `dgx-spark` is reachable and auto-backup is enabled, deduplicates and uploads new
 *    camera roll shots to `POST /v1/upload?source=phone&filename=...`.
 */
class DcimBackupWorker(
    appContext: Context,
    params: WorkerParameters,
) : CoroutineWorker(appContext, params) {

    override suspend fun doWork(): Result {
        val repo = FolioRepository.getInstance(applicationContext)
        val settings = repo.db.loadSettings()

        // 1. Offline-first camera roll indexing (never blocked by hub reachability!)
        val newlyIndexed = try {
            repo.scanDeviceCameraRoll(maxItems = MAX_SCAN_ITEMS)
        } catch (_: SecurityException) {
            return Result.failure(workDataOf("error" to "Missing media permission"))
        }

        if (!settings.autoBackupDcim) {
            return Result.success(workDataOf("indexed" to newlyIndexed, "uploaded" to 0))
        }

        // 2. Upload pending local camera roll shots when dgx-spark hub is reachable
        val health = repo.syncClient.checkHealth(settings.hubUrl)
        if (!health.ok) {
            return Result.success(workDataOf("indexed" to newlyIndexed, "uploaded" to 0, "offline" to true))
        }

        val pending = repo.db.listUnbackedUpLocalAssets(limit = MAX_UPLOAD_BATCH)
        var uploaded = 0
        for (asset in pending) {
            val localPath = asset.localPath ?: continue
            val uploadedAsset = repo.syncClient.uploadMediaStream(
                hubUrl = settings.hubUrl,
                openStream = { repo.vaultManager.openLocalPathStream(localPath) },
                contentLength = asset.sizeBytes,
                filename = asset.filename,
                source = asset.source.wireName,
            )
            if (uploadedAsset != null) {
                val rawMediaId = localPath
                    .takeIf { it.startsWith("content://") }
                    ?.let { runCatching { Uri.parse(it).lastPathSegment?.toLongOrNull() }.getOrNull() }
                    ?: 0L
                val mediaId = if (asset.isVideo && rawMediaId > 0L) -rawMediaId else rawMediaId
                repo.db.recordDcimUpload(uploadedAsset.sha256, mediaId, asset.filename)
                repo.db.upsertAsset(
                    uploadedAsset.copy(
                        localPath = asset.localPath,
                        durationMs = if (uploadedAsset.durationMs > 0L) uploadedAsset.durationMs else asset.durationMs,
                    ),
                )
                uploaded++
            }
        }

        if (uploaded > 0) {
            repo.reloadLocalState()
        }
        return Result.success(
            workDataOf(
                "indexed" to newlyIndexed,
                "uploaded" to uploaded,
            ),
        )
    }

    companion object {
        private const val MAX_SCAN_ITEMS = 600
        private const val MAX_UPLOAD_BATCH = 60
    }
}
