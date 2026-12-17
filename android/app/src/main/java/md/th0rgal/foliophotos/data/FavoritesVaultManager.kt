package md.th0rgal.foliophotos.data

import android.content.ContentValues
import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Matrix
import android.media.ExifInterface
import android.media.MediaMetadataRetriever
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.provider.MediaStore
import androidx.core.content.FileProvider
import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.FileInputStream
import java.io.FileOutputStream
import java.io.InputStream
import java.util.Locale
import kotlin.math.max
import kotlin.math.roundToInt

class FavoritesVaultManager(
    private val context: Context,
    private val db: FolioDatabase,
) {
    val favoritesDir: File = File(context.filesDir, "favorites").apply { mkdirs() }
    val tier0Dir: File = File(context.filesDir, "deriv/t0").apply { mkdirs() }
    val tier1Dir: File = File(context.filesDir, "deriv/t1").apply { mkdirs() }
    val exportsDir: File = File(context.filesDir, "exports").apply { mkdirs() }

    fun tier0File(sha256: String): File = File(tier0Dir, "$sha256.webp")
    fun tier1File(sha256: String): File = File(tier1Dir, "$sha256.jpg")
    fun vaultFile(sha256: String, tier: String): File = File(favoritesDir, "${sha256}_${tier}.jpg")
    fun videoVaultFile(sha256: String, ext: String): File {
        val cleanExt = ext.trim().trimStart('.').lowercase(Locale.US).ifEmpty { "mp4" }
        return File(favoritesDir, "${sha256}_t2.$cleanExt")
    }
    fun videoPosterVaultFile(sha256: String): File = File(favoritesDir, "${sha256}_t1_poster.jpg")

    /**
     * Open a streaming InputStream for either a `content://` MediaStore URI or a filesystem path
     * without loading the entire file into memory.
     */
    fun openLocalPathStream(path: String?): InputStream? {
        if (path.isNullOrBlank()) return null
        return runCatching {
            if (path.startsWith("content://")) {
                context.contentResolver.openInputStream(Uri.parse(path))
            } else {
                val f = File(path)
                if (f.exists() && f.length() > 0L) FileInputStream(f) else null
            }
        }.getOrNull()
    }

    /**
     * Copy a local `content://` URI or filesystem path directly to `destFile` in 64 KiB chunks.
     */
    fun copyLocalPathToFile(path: String?, destFile: File): Boolean {
        val tmpFile = File(destFile.parentFile, "${destFile.name}.part")
        return try {
            destFile.parentFile?.mkdirs()
            val stream = openLocalPathStream(path) ?: return false
            var total = 0L
            stream.use { input ->
                FileOutputStream(tmpFile).use { out ->
                    val buf = ByteArray(64 * 1024)
                    while (true) {
                        val n = input.read(buf)
                        if (n <= 0) break
                        out.write(buf, 0, n)
                        total += n
                    }
                    out.flush()
                }
            }
            if (total <= 0L) {
                tmpFile.delete()
                false
            } else {
                if (destFile.exists()) destFile.delete()
                tmpFile.renameTo(destFile)
            }
        } catch (_: Throwable) {
            runCatching { tmpFile.delete() }
            false
        }
    }

    /**
     * Extract a hardware-decoded poster frame from a local `content://` or file video and encode
     * it downscaled to `maxEdge` so local videos render instant WebP/JPEG thumbnails offline.
     */
    fun extractLocalVideoFrame(
        path: String?,
        maxEdge: Int,
        format: Bitmap.CompressFormat = Bitmap.CompressFormat.JPEG,
        quality: Int = 86,
    ): ByteArray? {
        if (path.isNullOrBlank()) return null
        val retriever = MediaMetadataRetriever()
        return try {
            if (path.startsWith("content://")) {
                retriever.setDataSource(context, Uri.parse(path))
            } else {
                val f = File(path)
                if (!f.exists() || f.length() <= 0L) return null
                retriever.setDataSource(f.absolutePath)
            }
            var bmp = retriever.getFrameAtTime(500_000L, MediaMetadataRetriever.OPTION_CLOSEST_SYNC)
                ?: retriever.getFrameAtTime(0L)
                ?: return null
            val longest = max(bmp.width, bmp.height)
            if (longest > maxEdge && maxEdge > 0) {
                val scale = maxEdge.toFloat() / longest.toFloat()
                val dstW = (bmp.width * scale).roundToInt().coerceAtLeast(1)
                val dstH = (bmp.height * scale).roundToInt().coerceAtLeast(1)
                val scaled = Bitmap.createScaledBitmap(bmp, dstW, dstH, true)
                if (scaled !== bmp) {
                    bmp.recycle()
                    bmp = scaled
                }
            }
            val out = ByteArrayOutputStream()
            bmp.compress(format, quality.coerceIn(60, 100), out)
            bmp.recycle()
            out.toByteArray().takeIf { it.isNotEmpty() }
        } catch (_: Throwable) {
            null
        } finally {
            runCatching { retriever.release() }
        }
    }

    /**
     * Ensure local Tier-0 WebP and Tier-1 JPEG poster derivatives exist for a local phone video.
     */
    fun ensureLocalVideoDerivatives(
        asset: PhotoAsset,
        compression: ThumbCompression = ThumbCompression.BALANCED,
    ): Pair<Boolean, Boolean> {
        val t0 = tier0File(asset.sha256)
        val t1 = tier1File(asset.sha256)
        val webpFmt = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            Bitmap.CompressFormat.WEBP_LOSSY
        } else {
            @Suppress("DEPRECATION")
            Bitmap.CompressFormat.WEBP
        }
        val t0Ready = if (t0.exists() && t0.length() > 0L) {
            true
        } else {
            val bytes = extractLocalVideoFrame(
                path = asset.localPath,
                maxEdge = compression.maxPx,
                format = webpFmt,
                quality = compression.quality,
            )
            bytes != null && runCatching { t0.writeBytes(bytes) }.isSuccess
        }
        val t1Ready = if (t1.exists() && t1.length() > 0L) {
            true
        } else {
            val bytes = extractLocalVideoFrame(
                path = asset.localPath,
                maxEdge = 2048,
                format = Bitmap.CompressFormat.JPEG,
                quality = 88,
            )
            bytes != null && runCatching { t1.writeBytes(bytes) }.isSuccess
        }
        return t0Ready to t1Ready
    }

    /**
     * Transcodes and stores a high-compression local WebP Tier-0 thumbnail (`deriv/t0/<sha>.webp`)
     * according to the user's chosen compression preset (~8–26 KB per photo).
     */
    fun saveCompressedThumbnail(
        sha256: String,
        rawBytes: ByteArray,
        compression: ThumbCompression,
    ): Boolean {
        val target = tier0File(sha256)
        val encoded = encodeResized(
            rawBytes = rawBytes,
            maxEdge = compression.maxPx,
            format = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                Bitmap.CompressFormat.WEBP_LOSSY
            } else {
                @Suppress("DEPRECATION")
                Bitmap.CompressFormat.WEBP
            },
            quality = compression.quality,
        )
        val finalBytes = when {
            encoded != null && encoded.isNotEmpty() && encoded.size < rawBytes.size -> encoded
            else -> rawBytes
        }
        return runCatching { target.writeBytes(finalBytes) }.isSuccess
    }

    /**
     * Generate and persist local Tier-0 (400px WebP) and Tier-1 (2048px JPEG) cache derivatives
     * from raw photo bytes so newly ingested photos work offline immediately.
     */
    fun cacheLocalDerivatives(sha256: String, rawBytes: ByteArray): Pair<Boolean, Boolean> {
        val t0 = tier0File(sha256)
        val t1 = tier1File(sha256)
        val t0Ready = if (t0.exists() && t0.length() > 0L) {
            true
        } else {
            val encoded = encodeResized(
                rawBytes = rawBytes,
                maxEdge = 400,
                format = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                    Bitmap.CompressFormat.WEBP_LOSSY
                } else {
                    @Suppress("DEPRECATION")
                    Bitmap.CompressFormat.WEBP
                },
                quality = 80,
            )
            if (encoded != null && encoded.isNotEmpty()) {
                runCatching { t0.writeBytes(encoded) }.isSuccess
            } else {
                false
            }
        }
        val t1Ready = if (t1.exists() && t1.length() > 0L) {
            true
        } else {
            val encoded = encodeResized(
                rawBytes = rawBytes,
                maxEdge = 2048,
                format = Bitmap.CompressFormat.JPEG,
                quality = 88,
            )
            if (encoded != null && encoded.isNotEmpty()) {
                runCatching { t1.writeBytes(encoded) }.isSuccess
            } else {
                false
            }
        }
        return t0Ready to t1Ready
    }

    fun isOnWifi(): Boolean {
        val cm = context.getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager ?: return false
        val network = cm.activeNetwork ?: return false
        val caps = cm.getNetworkCapabilities(network) ?: return false
        return caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) ||
            caps.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET)
    }

    fun desiredTier(asset: PhotoAsset, settings: SyncSettings): String =
        if (asset.pinOriginal || (settings.pinOriginalsOnWifi && isOnWifi())) "t2" else "t1"

    /**
     * Pin a favorite photo locally in `filesDir/favorites/<sha>_<tier>.jpg` with non-destructive
     * rotate + crop materialized, and optionally mirror to `Pictures/Folio Favorites/`.
     */
    fun pinFavorite(
        asset: PhotoAsset,
        rawBytes: ByteArray,
        tier: String,
        mirrorToGallery: Boolean,
    ): VaultEntry? {
        val maxEdge = if (tier == "t2") null else 2048
        val editedBytes = materializeEditedJpeg(
            rawBytes = rawBytes,
            rotateCw = asset.rotateCw,
            crop = asset.crop,
            maxEdge = maxEdge,
            quality = if (tier == "t2") 95 else 88,
        ) ?: return null

        // Clean any previous tier file for this asset
        val existing = db.getVaultEntry(asset.sha256)
        if (existing != null && existing.tier != tier) {
            runCatching { File(existing.localPath).delete() }
        }

        val outFile = vaultFile(asset.sha256, tier)
        outFile.writeBytes(editedBytes)

        val galleryUri = if (mirrorToGallery) {
            upsertGalleryMirror(asset, editedBytes, existing?.galleryUri)
        } else {
            existing?.galleryUri?.let { deleteGalleryMirror(it) }
            null
        }

        val entry = VaultEntry(
            assetSha = asset.sha256,
            tier = tier,
            localPath = outFile.absolutePath,
            sizeBytes = editedBytes.size.toLong(),
            updatedAt = System.currentTimeMillis(),
            editSignature = asset.editSignature,
            galleryUri = galleryUri,
        )
        db.setVaultEntry(entry)
        return entry
    }

    /**
     * Pin a favorite video in `filesDir/favorites/`:
     * - When `targetTier == "t2"`, streams the playable video file (`<sha>_t2.<ext>`) from local
     *   MediaStore or `dgx-spark` and optionally mirrors it into `Movies/Folio Favorites`.
     * - Otherwise pins a crisp 2048px poster frame (`<sha>_t1_poster.jpg`) for instant offline cover display.
     */
    fun pinFavoriteVideoAsset(
        asset: PhotoAsset,
        syncClient: FolioSyncClient,
        settings: SyncSettings,
        allowNetwork: Boolean = true,
    ): VaultEntry? {
        val targetTier = desiredTier(asset, settings)
        val existing = db.getVaultEntry(asset.sha256)

        if (targetTier == "t2") {
            val outVideo = videoVaultFile(asset.sha256, asset.ext)
            val copied = (outVideo.exists() && outVideo.length() > 0L) ||
                copyLocalPathToFile(asset.localPath, outVideo) ||
                (allowNetwork && syncClient.streamOriginalToFile(settings.hubUrl, asset.sha256, outVideo))
            if (copied && outVideo.exists() && outVideo.length() > 0L) {
                if (existing != null && existing.localPath != outVideo.absolutePath) {
                    runCatching { File(existing.localPath).delete() }
                }
                ensureLocalVideoDerivatives(asset.copy(localPath = asset.localPath ?: outVideo.absolutePath), settings.thumbCompression)
                val galleryUri = if (settings.mirrorFavoritesToGallery) {
                    upsertVideoGalleryMirror(asset, outVideo, existing?.galleryUri)
                } else {
                    existing?.galleryUri?.let { deleteGalleryMirror(it) }
                    null
                }
                val entry = VaultEntry(
                    assetSha = asset.sha256,
                    tier = "t2",
                    localPath = outVideo.absolutePath,
                    sizeBytes = outVideo.length(),
                    updatedAt = System.currentTimeMillis(),
                    editSignature = asset.editSignature,
                    galleryUri = galleryUri,
                )
                db.setVaultEntry(entry)
                return entry
            }
        }

        // Poster fallback (`t1` or offline when original video isn't on device yet)
        val posterBytes: ByteArray = tier1File(asset.sha256).takeIf { it.exists() && it.length() > 0L }?.readBytes()
            ?: extractLocalVideoFrame(asset.localPath, maxEdge = 2048)
            ?: (if (allowNetwork) {
                syncClient.downloadTier1(settings.hubUrl, asset.sha256)?.also { bytes ->
                    runCatching { tier1File(asset.sha256).writeBytes(bytes) }
                }
            } else {
                null
            })
            ?: tier0File(asset.sha256).takeIf { it.exists() && it.length() > 0L }?.readBytes()
            ?: return null

        val outPoster = videoPosterVaultFile(asset.sha256)
        if (existing != null && existing.localPath != outPoster.absolutePath) {
            runCatching { File(existing.localPath).delete() }
        }
        outPoster.writeBytes(posterBytes)
        if (!settings.mirrorFavoritesToGallery) {
            existing?.galleryUri?.let { deleteGalleryMirror(it) }
        }
        val entry = VaultEntry(
            assetSha = asset.sha256,
            tier = "t1",
            localPath = outPoster.absolutePath,
            sizeBytes = posterBytes.size.toLong(),
            updatedAt = System.currentTimeMillis(),
            editSignature = asset.editSignature,
            galleryUri = if (settings.mirrorFavoritesToGallery) existing?.galleryUri else null,
        )
        db.setVaultEntry(entry)
        return entry
    }

    /**
     * Prepare a shareable FileProvider URI for a video asset (reusing a pinned playable vault copy
     * directly when present, or streaming from local MediaStore / hub into `exports/`).
     */
    fun prepareVideoShareUri(
        asset: PhotoAsset,
        syncClient: FolioSyncClient,
        hubUrl: String,
    ): Uri? {
        val pinned = asset.pinnedLocalPath?.let(::File)
        if (pinned != null && pinned.exists() && pinned.length() > 0L &&
            PhotoAsset.isSupportedVideoExt(pinned.extension)
        ) {
            return FileProvider.getUriForFile(
                context,
                "${context.packageName}.fileprovider",
                pinned,
            )
        }
        val cleanExt = asset.ext.trim().trimStart('.').lowercase(Locale.US).ifEmpty { "mp4" }
        val safeStem = asset.stem.replace(Regex("[^A-Za-z0-9._-]"), "_").ifBlank { asset.sha256.take(12) }
        val exportFile = File(exportsDir, "${safeStem}_folio.$cleanExt")
        val ok = copyLocalPathToFile(asset.localPath, exportFile) ||
            syncClient.streamOriginalToFile(hubUrl, asset.sha256, exportFile)
        if (!ok || !exportFile.exists() || exportFile.length() <= 0L) return null
        return FileProvider.getUriForFile(
            context,
            "${context.packageName}.fileprovider",
            exportFile,
        )
    }

    /**
     * Unpin a photo or video from the Offline Favorites Vault and clean any mirrored gallery copy.
     */
    fun unpinFavorite(sha256: String) {
        val existing = db.removeVaultEntry(sha256) ?: return
        runCatching { File(existing.localPath).delete() }
        existing.galleryUri?.let { deleteGalleryMirror(it) }
    }

    /**
     * Read bytes from either a `content://` MediaStore URI or a regular filesystem path.
     */
    fun readLocalPathBytes(path: String?): ByteArray? {
        if (path.isNullOrBlank()) return null
        if (path.startsWith("content://")) {
            return runCatching {
                context.contentResolver.openInputStream(Uri.parse(path))?.use { input ->
                    val out = ByteArrayOutputStream()
                    val buf = ByteArray(32 * 1024)
                    while (true) {
                        val n = input.read(buf)
                        if (n <= 0) break
                        out.write(buf, 0, n)
                    }
                    out.toByteArray().takeIf { it.isNotEmpty() }
                }
            }.getOrNull()
        }
        return runCatching {
            val f = File(path)
            if (f.exists() && f.length() > 0L) f.readBytes() else null
        }.getOrNull()
    }

    /**
     * Load best available local bytes for an asset without hitting the network.
     */
    fun loadBestLocalBytes(asset: PhotoAsset): ByteArray? {
        readLocalPathBytes(asset.localPath)?.let { return it }
        val t1 = tier1File(asset.sha256)
        if (t1.exists() && t1.length() > 0L) return runCatching { t1.readBytes() }.getOrNull()
        asset.pinnedLocalPath?.let { p ->
            val f = File(p)
            if (f.exists() && f.length() > 0L) return runCatching { f.readBytes() }.getOrNull()
        }
        val t0 = tier0File(asset.sha256)
        if (t0.exists() && t0.length() > 0L) return runCatching { t0.readBytes() }.getOrNull()
        return null
    }

    /**
     * Materialize a shareable edited JPEG into `filesDir/exports/` and return its FileProvider URI.
     */
    fun materializeForShare(asset: PhotoAsset, remoteBytes: ByteArray? = null): Uri? {
        val rawBytes = remoteBytes ?: loadBestLocalBytes(asset) ?: return null
        val alreadyMaterialized = remoteBytes == null &&
            asset.isPinnedOffline &&
            db.getVaultEntry(asset.sha256)?.editSignature == asset.editSignature &&
            asset.localPath == null &&
            !tier1File(asset.sha256).exists()

        val finalBytes = if (alreadyMaterialized) {
            rawBytes
        } else {
            materializeEditedJpeg(
                rawBytes = rawBytes,
                rotateCw = asset.rotateCw,
                crop = asset.crop,
                maxEdge = if (asset.pinOriginal) null else 2400,
                quality = 92,
            ) ?: rawBytes
        }

        val safeStem = asset.stem.replace(Regex("[^A-Za-z0-9._-]"), "_").ifBlank { asset.sha256.take(12) }
        val exportFile = File(exportsDir, "${safeStem}_folio.jpg")
        exportFile.writeBytes(finalBytes)
        return FileProvider.getUriForFile(
            context,
            "${context.packageName}.fileprovider",
            exportFile,
        )
    }

    /**
     * Reconcile the Offline Favorites Vault against current CRDT favorite & edit state:
     * - Unpin anything no longer favorited.
     * - Pin or re-materialize any favorite missing from disk, edited, or eligible for Tier-2 upgrade.
     */
    fun reconcile(
        syncClient: FolioSyncClient,
        settings: SyncSettings,
        allowNetwork: Boolean = true,
    ): Int {
        val favorites = db.listFavorites()
        val favSet = favorites.map { it.sha256 }.toSet()

        // 1. Prune removed favorites
        for (entry in db.listVaultEntries()) {
            if (entry.assetSha !in favSet) {
                unpinFavorite(entry.assetSha)
            }
        }

        // 2. Pin / update active favorites
        var updatedCount = 0
        for (asset in favorites) {
            val targetTier = desiredTier(asset, settings)
            val existing = db.getVaultEntry(asset.sha256)
            val fileExists = existing != null && File(existing.localPath).exists()
            val needsMirrorSync = settings.mirrorFavoritesToGallery && existing?.galleryUri.isNullOrBlank()
            val needsMirrorCleanup = !settings.mirrorFavoritesToGallery && !existing?.galleryUri.isNullOrBlank()
            val needsMaterialize = !fileExists ||
                existing?.tier != targetTier ||
                existing.editSignature != asset.editSignature

            if (!needsMaterialize && !needsMirrorSync && !needsMirrorCleanup) continue

            if (!needsMaterialize && existing != null) {
                if (needsMirrorCleanup) {
                    existing.galleryUri?.let { deleteGalleryMirror(it) }
                    db.setVaultEntry(existing.copy(galleryUri = null))
                } else if (asset.isVideo) {
                    val existingFile = File(existing.localPath)
                    if (existing.tier == "t2" && existingFile.exists()) {
                        val uri = upsertVideoGalleryMirror(asset, existingFile, null)
                        db.setVaultEntry(existing.copy(galleryUri = uri))
                    }
                } else {
                    val bytes = runCatching { File(existing.localPath).readBytes() }.getOrNull()
                    if (bytes != null) {
                        val uri = upsertGalleryMirror(asset, bytes, null)
                        db.setVaultEntry(existing.copy(galleryUri = uri))
                    }
                }
                continue
            }

            if (asset.isVideo) {
                if (pinFavoriteVideoAsset(asset, syncClient, settings, allowNetwork = allowNetwork) != null) {
                    updatedCount++
                }
                continue
            }

            // Obtain unedited source bytes (prefer raw local -> cached t1 -> hub download)
            val rawBytes: ByteArray? = when {
                targetTier == "t2" && allowNetwork -> {
                    readLocalPathBytes(asset.localPath)
                        ?: syncClient.downloadOriginal(settings.hubUrl, asset.sha256)
                        ?: syncClient.downloadTier1(settings.hubUrl, asset.sha256)
                        ?: tier1File(asset.sha256).takeIf(File::exists)?.readBytes()
                }
                else -> {
                    tier1File(asset.sha256).takeIf(File::exists)?.readBytes()
                        ?: readLocalPathBytes(asset.localPath)
                        ?: if (allowNetwork) {
                            syncClient.downloadTier1(settings.hubUrl, asset.sha256)?.also { bytes ->
                                runCatching { tier1File(asset.sha256).writeBytes(bytes) }
                            }
                        } else null
                        ?: tier0File(asset.sha256).takeIf(File::exists)?.readBytes()
                }
            }

            if (rawBytes != null) {
                val effectiveTier = if (targetTier == "t2" && rawBytes.size > 400_000) "t2" else "t1"
                if (pinFavorite(asset, rawBytes, effectiveTier, settings.mirrorFavoritesToGallery) != null) {
                    updatedCount++
                }
            }
        }
        return updatedCount
    }

    private fun upsertGalleryMirror(
        asset: PhotoAsset,
        jpegBytes: ByteArray,
        existingUriStr: String?,
    ): String? {
        val resolver = context.contentResolver
        val displayName = "${asset.stem}_${asset.sha256.take(6)}.jpg"

        // Update existing mirrored item in place if still present
        if (!existingUriStr.isNullOrBlank()) {
            try {
                val uri = Uri.parse(existingUriStr)
                resolver.openOutputStream(uri, "wt")?.use { out ->
                    out.write(jpegBytes)
                    out.flush()
                    return existingUriStr
                }
            } catch (_: Throwable) {
                // Fall through and recreate
            }
        }

        return try {
            val relPath = "${Environment.DIRECTORY_PICTURES}/Folio Favorites"
            val values = ContentValues().apply {
                put(MediaStore.Images.Media.DISPLAY_NAME, displayName)
                put(MediaStore.Images.Media.MIME_TYPE, "image/jpeg")
                put(MediaStore.Images.Media.RELATIVE_PATH, relPath)
                put(MediaStore.Images.Media.IS_PENDING, 1)
            }
            val uri = resolver.insert(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, values) ?: return null
            resolver.openOutputStream(uri)?.use { out ->
                out.write(jpegBytes)
                out.flush()
            }
            val doneValues = ContentValues().apply {
                put(MediaStore.Images.Media.IS_PENDING, 0)
            }
            resolver.update(uri, doneValues, null, null)
            uri.toString()
        } catch (_: Throwable) {
            null
        }
    }

    private fun upsertVideoGalleryMirror(
        asset: PhotoAsset,
        videoFile: File,
        existingUriStr: String?,
    ): String? {
        if (!videoFile.exists() || videoFile.length() <= 0L) return null
        val resolver = context.contentResolver
        val cleanExt = asset.ext.trim().trimStart('.').lowercase(Locale.US).ifEmpty { "mp4" }
        val displayName = "${asset.stem}_${asset.sha256.take(6)}.$cleanExt"

        if (!existingUriStr.isNullOrBlank()) {
            try {
                val uri = Uri.parse(existingUriStr)
                resolver.openOutputStream(uri, "wt")?.use { out ->
                    FileInputStream(videoFile).use { input ->
                        val buf = ByteArray(64 * 1024)
                        while (true) {
                            val n = input.read(buf)
                            if (n <= 0) break
                            out.write(buf, 0, n)
                        }
                    }
                    out.flush()
                    return existingUriStr
                }
            } catch (_: Throwable) {
                // Fall through and recreate
            }
        }

        return try {
            val relPath = "${Environment.DIRECTORY_MOVIES}/Folio Favorites"
            val values = ContentValues().apply {
                put(MediaStore.Video.Media.DISPLAY_NAME, displayName)
                put(MediaStore.Video.Media.MIME_TYPE, asset.mimeType)
                put(MediaStore.Video.Media.RELATIVE_PATH, relPath)
                put(MediaStore.Video.Media.IS_PENDING, 1)
            }
            val uri = resolver.insert(MediaStore.Video.Media.EXTERNAL_CONTENT_URI, values) ?: return null
            resolver.openOutputStream(uri)?.use { out ->
                FileInputStream(videoFile).use { input ->
                    val buf = ByteArray(64 * 1024)
                    while (true) {
                        val n = input.read(buf)
                        if (n <= 0) break
                        out.write(buf, 0, n)
                    }
                }
                out.flush()
            }
            val doneValues = ContentValues().apply {
                put(MediaStore.Video.Media.IS_PENDING, 0)
            }
            resolver.update(uri, doneValues, null, null)
            uri.toString()
        } catch (_: Throwable) {
            null
        }
    }

    private fun deleteGalleryMirror(uriStr: String) {
        runCatching {
            context.contentResolver.delete(Uri.parse(uriStr), null, null)
        }
    }

    companion object {
        private fun readExifRotationDegrees(rawBytes: ByteArray): Float = try {
            when (
                ExifInterface(ByteArrayInputStream(rawBytes)).getAttributeInt(
                    ExifInterface.TAG_ORIENTATION,
                    ExifInterface.ORIENTATION_NORMAL,
                )
            ) {
                ExifInterface.ORIENTATION_ROTATE_90 -> 90f
                ExifInterface.ORIENTATION_ROTATE_180 -> 180f
                ExifInterface.ORIENTATION_ROTATE_270 -> 270f
                else -> 0f
            }
        } catch (_: Throwable) {
            0f
        }

        private fun encodeResized(
            rawBytes: ByteArray,
            maxEdge: Int,
            format: Bitmap.CompressFormat,
            quality: Int,
        ): ByteArray? = try {
            val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
            BitmapFactory.decodeByteArray(rawBytes, 0, rawBytes.size, bounds)
            if (bounds.outWidth <= 0 || bounds.outHeight <= 0) {
                null
            } else {
                var sampleSize = 1
                val longest = max(bounds.outWidth, bounds.outHeight)
                while (longest / (sampleSize * 2) >= maxEdge) {
                    sampleSize *= 2
                }
                val opts = BitmapFactory.Options().apply {
                    inSampleSize = sampleSize
                    inPreferredConfig = Bitmap.Config.ARGB_8888
                }
                var bmp = BitmapFactory.decodeByteArray(rawBytes, 0, rawBytes.size, opts) ?: return null
                val exifDeg = readExifRotationDegrees(rawBytes)
                if (exifDeg != 0f) {
                    val m = Matrix().apply { postRotate(exifDeg) }
                    val rotated = Bitmap.createBitmap(bmp, 0, 0, bmp.width, bmp.height, m, true)
                    if (rotated !== bmp) {
                        bmp.recycle()
                        bmp = rotated
                    }
                }
                val curLongest = max(bmp.width, bmp.height)
                if (curLongest > maxEdge) {
                    val scale = maxEdge.toFloat() / curLongest.toFloat()
                    val dstW = (bmp.width * scale).roundToInt().coerceAtLeast(1)
                    val dstH = (bmp.height * scale).roundToInt().coerceAtLeast(1)
                    val scaled = Bitmap.createScaledBitmap(bmp, dstW, dstH, true)
                    if (scaled !== bmp) {
                        bmp.recycle()
                        bmp = scaled
                    }
                }
                val out = ByteArrayOutputStream()
                bmp.compress(format, quality.coerceIn(70, 100), out)
                bmp.recycle()
                out.toByteArray()
            }
        } catch (_: Throwable) {
            null
        }

        /**
         * Decode image bytes safely, apply non-destructive clockwise rotation + normalized crop
         * using BitmapFactory + Matrix, optionally downscale longest edge to `maxEdge`, and encode JPEG.
         */
        fun materializeEditedJpeg(
            rawBytes: ByteArray,
            rotateCw: Int,
            crop: CropRect?,
            maxEdge: Int?,
            quality: Int = 90,
        ): ByteArray? {
            return try {
                val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
                BitmapFactory.decodeByteArray(rawBytes, 0, rawBytes.size, bounds)
                if (bounds.outWidth <= 0 || bounds.outHeight <= 0) return null

                var sampleSize = 1
                if (maxEdge != null && crop == null) {
                    val longest = max(bounds.outWidth, bounds.outHeight)
                    while (longest / (sampleSize * 2) >= maxEdge) {
                        sampleSize *= 2
                    }
                }

                val opts = BitmapFactory.Options().apply {
                    inSampleSize = sampleSize
                    inPreferredConfig = Bitmap.Config.ARGB_8888
                }
                var bmp = BitmapFactory.decodeByteArray(rawBytes, 0, rawBytes.size, opts) ?: return null

                // 1. Apply EXIF orientation + user clockwise rotation
                val totalRot = PhotoAsset.normalizeRotate(rotateCw + readExifRotationDegrees(rawBytes).toInt())
                if (totalRot != 0) {
                    val m = Matrix().apply { postRotate(totalRot.toFloat()) }
                    val rotated = Bitmap.createBitmap(bmp, 0, 0, bmp.width, bmp.height, m, true)
                    if (rotated !== bmp) {
                        bmp.recycle()
                        bmp = rotated
                    }
                }

                // 2. Apply normalized crop relative to oriented dimensions
                val clamped = crop?.clamped()
                if (clamped != null) {
                    val cx = (clamped.x * bmp.width).roundToInt().coerceIn(0, (bmp.width - 1).coerceAtLeast(0))
                    val cy = (clamped.y * bmp.height).roundToInt().coerceIn(0, (bmp.height - 1).coerceAtLeast(0))
                    val cw = (clamped.w * bmp.width).roundToInt().coerceIn(1, (bmp.width - cx).coerceAtLeast(1))
                    val ch = (clamped.h * bmp.height).roundToInt().coerceIn(1, (bmp.height - cy).coerceAtLeast(1))
                    val cropped = Bitmap.createBitmap(bmp, cx, cy, cw, ch)
                    if (cropped !== bmp) {
                        bmp.recycle()
                        bmp = cropped
                    }
                }

                // 3. Apply max-edge scale if needed
                if (maxEdge != null) {
                    val longest = max(bmp.width, bmp.height)
                    if (longest > maxEdge) {
                        val scale = maxEdge.toFloat() / longest.toFloat()
                        val dstW = (bmp.width * scale).roundToInt().coerceAtLeast(1)
                        val dstH = (bmp.height * scale).roundToInt().coerceAtLeast(1)
                        val scaled = Bitmap.createScaledBitmap(bmp, dstW, dstH, true)
                        if (scaled !== bmp) {
                            bmp.recycle()
                            bmp = scaled
                        }
                    }
                }

                val out = ByteArrayOutputStream()
                bmp.compress(Bitmap.CompressFormat.JPEG, quality.coerceIn(70, 100), out)
                bmp.recycle()
                out.toByteArray()
            } catch (_: Throwable) {
                null
            }
        }
    }
}
