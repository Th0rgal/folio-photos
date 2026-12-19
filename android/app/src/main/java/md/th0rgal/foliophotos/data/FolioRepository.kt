package md.th0rgal.foliophotos.data

import android.Manifest
import android.content.ContentUris
import android.content.Context
import android.content.pm.PackageManager
import android.graphics.BitmapFactory
import android.media.ExifInterface
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.net.Uri
import android.os.Build
import android.provider.MediaStore
import androidx.core.content.ContextCompat
import androidx.work.Constraints
import androidx.work.ExistingPeriodicWorkPolicy
import androidx.work.ExistingWorkPolicy
import androidx.work.NetworkType
import androidx.work.OneTimeWorkRequestBuilder
import androidx.work.PeriodicWorkRequestBuilder
import androidx.work.WorkManager
import coil.Coil
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.io.File
import java.security.MessageDigest
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.TimeZone
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicLong

class FolioRepository private constructor(private val appContext: Context) {

    val db = FolioDatabase(appContext)
    val syncClient = FolioSyncClient()
    val vaultManager = FavoritesVaultManager(appContext, db)

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val clock: HlcClock = HlcClock(
        deviceId = db.loadSettings().deviceId,
        initial = db.latestHlc(),
    )

    private val _assets = MutableStateFlow<List<PhotoAsset>>(emptyList())
    val assets: StateFlow<List<PhotoAsset>> = _assets.asStateFlow()

    private val _trashedAssets = MutableStateFlow<List<PhotoAsset>>(emptyList())
    val trashedAssets: StateFlow<List<PhotoAsset>> = _trashedAssets.asStateFlow()

    private val _stats = MutableStateFlow(VaultStats())
    val stats: StateFlow<VaultStats> = _stats.asStateFlow()

    private val _settings = MutableStateFlow(db.loadSettings())
    val settings: StateFlow<SyncSettings> = _settings.asStateFlow()

    private val _hubHealth = MutableStateFlow(HubHealth())
    val hubHealth: StateFlow<HubHealth> = _hubHealth.asStateFlow()

    private val _isSyncing = MutableStateFlow(false)
    val isSyncing: StateFlow<Boolean> = _isSyncing.asStateFlow()

    private val _syncMessage = MutableStateFlow("Ready")
    val syncMessage: StateFlow<String> = _syncMessage.asStateFlow()

    private val isScanningCameraRoll = AtomicBoolean(false)
    private val lastAutoSyncMs = AtomicLong(0L)
    private val pendingFavorites = ConcurrentHashMap<String, Boolean>()
    private val pendingFavoriteSeq = ConcurrentHashMap<String, Long>()
    private val favoriteSeq = AtomicLong(0L)
    private val favoriteMutex = Mutex()

    init {
        reloadLocalState()
        scope.launch { purgeExpiredTrashInternal() }
        scanDeviceCameraRollAsync()
        registerNetworkReconnectSync()
        if (_settings.value.autoBackupDcim) {
            schedulePeriodicDcimBackup()
        }
    }

    /**
     * Automatically resumes syncing whenever the phone regains internet or switches networks
     * (e.g. cellular -> home Wi-Fi), pushing any offline CRDT ops and pulling remote changes.
     */
    private fun registerNetworkReconnectSync() {
        runCatching {
            val cm = appContext.getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager
                ?: return
            cm.registerDefaultNetworkCallback(object : ConnectivityManager.NetworkCallback() {
                override fun onAvailable(network: Network) {
                    maybeTriggerReconnectSync()
                }

                override fun onCapabilitiesChanged(network: Network, caps: NetworkCapabilities) {
                    if (caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)) {
                        maybeTriggerReconnectSync()
                    }
                }
            })
        }
    }

    private fun maybeTriggerReconnectSync() {
        val now = System.currentTimeMillis()
        val prev = lastAutoSyncMs.get()
        if (now - prev < 8_000L) return
        if (!lastAutoSyncMs.compareAndSet(prev, now)) return
        if (_isSyncing.value) return
        scope.launch {
            val hasPending = db.unsyncedOps(limit = 1).isNotEmpty()
            if (hasPending || !_hubHealth.value.ok) {
                syncNow()
            }
        }
    }

    fun hasMediaPermission(): Boolean {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            val hasImg = ContextCompat.checkSelfPermission(
                appContext,
                Manifest.permission.READ_MEDIA_IMAGES,
            ) == PackageManager.PERMISSION_GRANTED
            val hasVid = ContextCompat.checkSelfPermission(
                appContext,
                Manifest.permission.READ_MEDIA_VIDEO,
            ) == PackageManager.PERMISSION_GRANTED
            if (hasImg || hasVid) return true
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
                return ContextCompat.checkSelfPermission(
                    appContext,
                    Manifest.permission.READ_MEDIA_VISUAL_USER_SELECTED,
                ) == PackageManager.PERMISSION_GRANTED
            }
            return false
        }
        return ContextCompat.checkSelfPermission(
            appContext,
            Manifest.permission.READ_EXTERNAL_STORAGE,
        ) == PackageManager.PERMISSION_GRANTED
    }

    fun hasVideoMediaPermission(): Boolean {
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            ContextCompat.checkSelfPermission(
                appContext,
                Manifest.permission.READ_MEDIA_VIDEO,
            ) == PackageManager.PERMISSION_GRANTED ||
                (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE &&
                    ContextCompat.checkSelfPermission(
                        appContext,
                        Manifest.permission.READ_MEDIA_VISUAL_USER_SELECTED,
                    ) == PackageManager.PERMISSION_GRANTED)
        } else {
            ContextCompat.checkSelfPermission(
                appContext,
                Manifest.permission.READ_EXTERNAL_STORAGE,
            ) == PackageManager.PERMISSION_GRANTED
        }
    }

    fun scanDeviceCameraRollAsync(maxItems: Int = 500) {
        if (!hasMediaPermission()) return
        scope.launch {
            val added = scanDeviceCameraRoll(maxItems)
            if (added > 0 && !_isSyncing.value) {
                _syncMessage.value = "Loaded ${_stats.value.localPhoneCount} camera roll items"
            }
        }
    }

    /**
     * Fast, offline-first indexer for the phone's camera roll (`DCIM/%`, `Pictures/%`, excluding
     * `Pictures/Folio Favorites`). Runs locally with zero hub dependency so phone photos are
     * immediately browsable even in Airplane Mode or off lean-mesh.
     */
    suspend fun scanDeviceCameraRoll(maxItems: Int = 500): Int = withContext(Dispatchers.IO) {
        if (!hasMediaPermission()) return@withContext 0
        if (!isScanningCameraRoll.compareAndSet(false, true)) return@withContext 0

        try {
            val needsReclassify = db.getSyncValue(KEY_SOURCE_CLASSIFIER_V2) != "1"
            if (needsReclassify) {
                db.clearLocalMediaCache()
            }

            val resolver = appContext.contentResolver
            val projection = arrayOf(
                MediaStore.Images.Media._ID,
                MediaStore.Images.Media.DISPLAY_NAME,
                MediaStore.Images.Media.RELATIVE_PATH,
                MediaStore.Images.Media.SIZE,
                MediaStore.Images.Media.WIDTH,
                MediaStore.Images.Media.HEIGHT,
                MediaStore.Images.Media.ORIENTATION,
                MediaStore.Images.Media.DATE_TAKEN,
                MediaStore.Images.Media.DATE_ADDED,
                MediaStore.Images.Media.DATE_MODIFIED,
            )
            val selection =
                "(${MediaStore.Images.Media.RELATIVE_PATH} LIKE ? OR " +
                    "${MediaStore.Images.Media.RELATIVE_PATH} LIKE ? OR " +
                    "${MediaStore.Images.Media.RELATIVE_PATH} LIKE ? OR " +
                    "${MediaStore.Images.Media.RELATIVE_PATH} LIKE ?) " +
                    "AND ${MediaStore.Images.Media.RELATIVE_PATH} NOT LIKE ?"
            val selectionArgs = arrayOf("DCIM/%", "Pictures/%", "Download/%", "Downloads/%", "%Folio Favorites%")
            val sortOrder = "${MediaStore.Images.Media.DATE_ADDED} DESC"

            val cachedIndex = db.loadLocalMediaIndex()
            val pendingBatch = ArrayList<PhotoAsset>(24)
            var newlyIndexed = 0
            var scanned = 0

            resolver.query(
                MediaStore.Images.Media.EXTERNAL_CONTENT_URI,
                projection,
                selection,
                selectionArgs,
                sortOrder,
            )?.use { cursor ->
                val idCol = cursor.getColumnIndexOrThrow(MediaStore.Images.Media._ID)
                val nameCol = cursor.getColumnIndexOrThrow(MediaStore.Images.Media.DISPLAY_NAME)
                val relPathCol = cursor.getColumnIndexOrThrow(MediaStore.Images.Media.RELATIVE_PATH)
                val sizeCol = cursor.getColumnIndexOrThrow(MediaStore.Images.Media.SIZE)
                val widthCol = cursor.getColumnIndexOrThrow(MediaStore.Images.Media.WIDTH)
                val heightCol = cursor.getColumnIndexOrThrow(MediaStore.Images.Media.HEIGHT)
                val orientCol = cursor.getColumnIndexOrThrow(MediaStore.Images.Media.ORIENTATION)
                val takenCol = cursor.getColumnIndexOrThrow(MediaStore.Images.Media.DATE_TAKEN)
                val addedCol = cursor.getColumnIndexOrThrow(MediaStore.Images.Media.DATE_ADDED)
                val modCol = cursor.getColumnIndexOrThrow(MediaStore.Images.Media.DATE_MODIFIED)

                while (cursor.moveToNext() && scanned < maxItems) {
                    scanned++
                    val id = cursor.getLong(idCol)
                    val size = cursor.getLong(sizeCol).coerceAtLeast(0L)
                    if (size == 0L) continue
                    val dateMod = cursor.getLong(modCol)
                    val uri = ContentUris.withAppendedId(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, id)
                    val uriStr = uri.toString()

                    val cached = cachedIndex[id]
                    if (cached != null && cached.sizeBytes == size && cached.dateModified == dateMod) {
                        val existingAsset = db.getAsset(cached.sha256)
                        if (existingAsset != null) {
                            if (existingAsset.localPath != uriStr) {
                                pendingBatch.add(existingAsset.copy(localPath = uriStr))
                            }
                            continue
                        }
                    }

                    val sha = cached
                        ?.takeIf { it.sizeBytes == size && it.dateModified == dateMod }
                        ?.sha256
                        ?: sha256UriStream(uri)
                        ?: continue

                    val displayName = cursor.getString(nameCol)?.takeIf { it.isNotBlank() } ?: "IMG_$id.jpg"
                    val relativePath = cursor.getString(relPathCol).orEmpty()
                    val dotIdx = displayName.lastIndexOf('.')
                    val stem = if (dotIdx > 0) displayName.substring(0, dotIdx) else displayName
                    val ext = if (dotIdx > 0 && dotIdx < displayName.lastIndex) {
                        displayName.substring(dotIdx + 1).lowercase(Locale.US)
                    } else {
                        "jpg"
                    }

                    var width = cursor.getInt(widthCol).coerceAtLeast(0)
                    var height = cursor.getInt(heightCol).coerceAtLeast(0)
                    val orient = cursor.getInt(orientCol)
                    if (orient == 90 || orient == 270) {
                        val tmp = width
                        width = height
                        height = tmp
                    }

                    val exif = readLocalExif(uri)
                    val dateTakenMs = cursor.getLong(takenCol)
                    val dateAddedSec = cursor.getLong(addedCol)
                    val capturedAtSec = when {
                        exif.capturedAtSec != null && exif.capturedAtSec > 0L -> exif.capturedAtSec
                        dateTakenMs > 0L -> dateTakenMs / 1000L
                        dateAddedSec > 0L -> dateAddedSec
                        dateMod > 0L -> dateMod
                        else -> System.currentTimeMillis() / 1000L
                    }
                    val monthKey = formatMonthKey(capturedAtSec)

                    val classifiedSource = PhotoSource.classify(
                        cameraMake = exif.cameraMake,
                        cameraModel = exif.cameraModel,
                        relativePath = relativePath,
                        displayName = displayName,
                        ext = ext,
                        fallbackHint = null,
                    )
                    // Never fabricate the phone's Build.MODEL onto Fuji/Canon/Screenshot/Other files.
                    val resolvedMake = exif.cameraMake
                    val resolvedModel = exif.cameraModel

                    val existing = db.getAsset(sha)
                    val asset = if (existing != null) {
                        if (needsReclassify) {
                            db.updateLocalAssetClassification(
                                sha256 = sha,
                                source = classifiedSource,
                                cameraMake = resolvedMake,
                                cameraModel = resolvedModel,
                                focalLengthMm = exif.focalLengthMm,
                                aperture = exif.aperture,
                                shutter = exif.shutter,
                                iso = exif.iso,
                                capturedAt = capturedAtSec,
                                monthKey = monthKey,
                            )
                        }
                        existing.copy(
                            source = if (needsReclassify) classifiedSource else existing.source,
                            localPath = uriStr,
                            width = if (existing.width > 0) existing.width else width,
                            height = if (existing.height > 0) existing.height else height,
                            sizeBytes = if (existing.sizeBytes > 0L) existing.sizeBytes else size,
                            cameraMake = if (needsReclassify) resolvedMake else (existing.cameraMake ?: resolvedMake),
                            cameraModel = if (needsReclassify) resolvedModel else (existing.cameraModel ?: resolvedModel),
                            focalLengthMm = existing.focalLengthMm ?: exif.focalLengthMm,
                            aperture = existing.aperture ?: exif.aperture,
                            shutter = existing.shutter ?: exif.shutter,
                            iso = existing.iso ?: exif.iso,
                            gpsLat = existing.gpsLat ?: exif.gpsLat,
                            gpsLon = existing.gpsLon ?: exif.gpsLon,
                        )
                    } else {
                        PhotoAsset(
                            sha256 = sha,
                            stem = stem,
                            ext = ext,
                            source = classifiedSource,
                            localPath = uriStr,
                            sizeBytes = size,
                            width = width,
                            height = height,
                            capturedAt = capturedAtSec,
                            monthKey = monthKey,
                            cameraMake = resolvedMake,
                            cameraModel = resolvedModel,
                            focalLengthMm = exif.focalLengthMm,
                            aperture = exif.aperture,
                            shutter = exif.shutter,
                            iso = exif.iso,
                            gpsLat = exif.gpsLat,
                            gpsLon = exif.gpsLon,
                        )
                    }

                    db.recordLocalMedia(
                        FolioDatabase.LocalMediaRecord(
                            mediaStoreId = id,
                            sha256 = sha,
                            sizeBytes = size,
                            dateModified = dateMod,
                            contentUri = uriStr,
                        ),
                    )
                    pendingBatch.add(asset)
                    newlyIndexed++

                    if (pendingBatch.size >= 24) {
                        db.upsertAssets(pendingBatch)
                        pendingBatch.clear()
                        reloadLocalState()
                    }
                }
            }

            if (pendingBatch.isNotEmpty()) {
                db.upsertAssets(pendingBatch)
                pendingBatch.clear()
                reloadLocalState()
            }

            // Index local camera roll & screen-recorded videos (`DCIM/%`, `Movies/%`, `Pictures/%`, `Download/%`)
            if (hasVideoMediaPermission()) {
                val videoProjection = arrayOf(
                    MediaStore.Video.Media._ID,
                    MediaStore.Video.Media.DISPLAY_NAME,
                    MediaStore.Video.Media.RELATIVE_PATH,
                    MediaStore.Video.Media.SIZE,
                    MediaStore.Video.Media.WIDTH,
                    MediaStore.Video.Media.HEIGHT,
                    MediaStore.Video.Media.DURATION,
                    MediaStore.Video.Media.DATE_TAKEN,
                    MediaStore.Video.Media.DATE_ADDED,
                    MediaStore.Video.Media.DATE_MODIFIED,
                )
                val videoSelection =
                    "(${MediaStore.Video.Media.RELATIVE_PATH} LIKE ? OR " +
                        "${MediaStore.Video.Media.RELATIVE_PATH} LIKE ? OR " +
                        "${MediaStore.Video.Media.RELATIVE_PATH} LIKE ? OR " +
                        "${MediaStore.Video.Media.RELATIVE_PATH} LIKE ? OR " +
                        "${MediaStore.Video.Media.RELATIVE_PATH} LIKE ?) " +
                        "AND ${MediaStore.Video.Media.RELATIVE_PATH} NOT LIKE ?"
                val videoArgs = arrayOf(
                    "DCIM/%",
                    "Movies/%",
                    "Pictures/%",
                    "Download/%",
                    "Downloads/%",
                    "%Folio Favorites%",
                )
                val videoSort = "${MediaStore.Video.Media.DATE_ADDED} DESC"
                var scannedVideos = 0
                val maxVideoItems = (maxItems / 2).coerceAtLeast(150)

                runCatching {
                    resolver.query(
                        MediaStore.Video.Media.EXTERNAL_CONTENT_URI,
                        videoProjection,
                        videoSelection,
                        videoArgs,
                        videoSort,
                    )?.use { cursor ->
                        val idCol = cursor.getColumnIndexOrThrow(MediaStore.Video.Media._ID)
                        val nameCol = cursor.getColumnIndexOrThrow(MediaStore.Video.Media.DISPLAY_NAME)
                        val relPathCol = cursor.getColumnIndexOrThrow(MediaStore.Video.Media.RELATIVE_PATH)
                        val sizeCol = cursor.getColumnIndexOrThrow(MediaStore.Video.Media.SIZE)
                        val widthCol = cursor.getColumnIndexOrThrow(MediaStore.Video.Media.WIDTH)
                        val heightCol = cursor.getColumnIndexOrThrow(MediaStore.Video.Media.HEIGHT)
                        val durCol = cursor.getColumnIndexOrThrow(MediaStore.Video.Media.DURATION)
                        val takenCol = cursor.getColumnIndexOrThrow(MediaStore.Video.Media.DATE_TAKEN)
                        val addedCol = cursor.getColumnIndexOrThrow(MediaStore.Video.Media.DATE_ADDED)
                        val modCol = cursor.getColumnIndexOrThrow(MediaStore.Video.Media.DATE_MODIFIED)

                        while (cursor.moveToNext() && scannedVideos < maxVideoItems) {
                            scannedVideos++
                            val rawId = cursor.getLong(idCol)
                            if (rawId <= 0L) continue
                            // Negative namespace in `local_media_map` prevents collision with MediaStore.Images._ID
                            val mapKey = -rawId
                            val size = cursor.getLong(sizeCol).coerceAtLeast(0L)
                            if (size == 0L) continue
                            val dateMod = cursor.getLong(modCol)
                            val uri = ContentUris.withAppendedId(MediaStore.Video.Media.EXTERNAL_CONTENT_URI, rawId)
                            val uriStr = uri.toString()
                            val durationMs = cursor.getLong(durCol).coerceAtLeast(0L)

                            val cached = cachedIndex[mapKey]
                            if (cached != null && cached.sizeBytes == size && cached.dateModified == dateMod) {
                                val existingAsset = db.getAsset(cached.sha256)
                                if (existingAsset != null) {
                                    if (existingAsset.localPath != uriStr ||
                                        !existingAsset.isVideo ||
                                        (durationMs > 0L && existingAsset.durationMs == 0L)
                                    ) {
                                        pendingBatch.add(
                                            existingAsset.copy(
                                                localPath = uriStr,
                                                mediaKind = "video",
                                                durationMs = if (existingAsset.durationMs > 0L) existingAsset.durationMs else durationMs,
                                            ),
                                        )
                                    }
                                    continue
                                }
                            }

                            val sha = cached
                                ?.takeIf { it.sizeBytes == size && it.dateModified == dateMod }
                                ?.sha256
                                ?: sha256UriStream(uri)
                                ?: continue

                            val displayName = cursor.getString(nameCol)?.takeIf { it.isNotBlank() } ?: "VID_$rawId.mp4"
                            val relativePath = cursor.getString(relPathCol).orEmpty()
                            val dotIdx = displayName.lastIndexOf('.')
                            val stem = if (dotIdx > 0) displayName.substring(0, dotIdx) else displayName
                            val ext = if (dotIdx > 0 && dotIdx < displayName.lastIndex) {
                                displayName.substring(dotIdx + 1).lowercase(Locale.US)
                            } else {
                                "mp4"
                            }
                            if (!PhotoAsset.isSupportedVideoExt(ext)) continue

                            val width = cursor.getInt(widthCol).coerceAtLeast(0)
                            val height = cursor.getInt(heightCol).coerceAtLeast(0)
                            val dateTakenMs = cursor.getLong(takenCol)
                            val dateAddedSec = cursor.getLong(addedCol)
                            val capturedAtSec = when {
                                dateTakenMs > 0L -> dateTakenMs / 1000L
                                dateAddedSec > 0L -> dateAddedSec
                                dateMod > 0L -> dateMod
                                else -> System.currentTimeMillis() / 1000L
                            }
                            val monthKey = formatMonthKey(capturedAtSec)

                            val classifiedSource = PhotoSource.classify(
                                cameraMake = null,
                                cameraModel = null,
                                relativePath = relativePath,
                                displayName = displayName,
                                ext = ext,
                                fallbackHint = PhotoSource.PHONE,
                            )

                            val existing = db.getAsset(sha)
                            val asset = if (existing != null) {
                                existing.copy(
                                    source = if (needsReclassify) classifiedSource else existing.source,
                                    localPath = uriStr,
                                    width = if (existing.width > 0) existing.width else width,
                                    height = if (existing.height > 0) existing.height else height,
                                    sizeBytes = if (existing.sizeBytes > 0L) existing.sizeBytes else size,
                                    mediaKind = "video",
                                    durationMs = if (existing.durationMs > 0L) existing.durationMs else durationMs,
                                )
                            } else {
                                PhotoAsset(
                                    sha256 = sha,
                                    stem = stem,
                                    ext = ext,
                                    source = classifiedSource,
                                    localPath = uriStr,
                                    sizeBytes = size,
                                    width = width,
                                    height = height,
                                    capturedAt = capturedAtSec,
                                    monthKey = monthKey,
                                    mediaKind = "video",
                                    durationMs = durationMs,
                                )
                            }

                            db.recordLocalMedia(
                                FolioDatabase.LocalMediaRecord(
                                    mediaStoreId = mapKey,
                                    sha256 = sha,
                                    sizeBytes = size,
                                    dateModified = dateMod,
                                    contentUri = uriStr,
                                ),
                            )
                            pendingBatch.add(asset)
                            newlyIndexed++

                            if (pendingBatch.size >= 16) {
                                db.upsertAssets(pendingBatch)
                                pendingBatch.clear()
                                reloadLocalState()
                            }
                        }
                    }
                }
            }

            if (pendingBatch.isNotEmpty()) {
                db.upsertAssets(pendingBatch)
                pendingBatch.clear()
                reloadLocalState()
            }
            if (needsReclassify) {
                db.setSyncValue(KEY_SOURCE_CLASSIFIER_V2, "1")
                reloadLocalState()
            }
            newlyIndexed
        } catch (_: SecurityException) {
            0
        } catch (_: Throwable) {
            0
        } finally {
            isScanningCameraRoll.set(false)
        }
    }

    private data class LocalExifInfo(
        val cameraMake: String? = null,
        val cameraModel: String? = null,
        val focalLengthMm: Float? = null,
        val aperture: Float? = null,
        val shutter: String? = null,
        val iso: Int? = null,
        val capturedAtSec: Long? = null,
        val gpsLat: Double? = null,
        val gpsLon: Double? = null,
    )

    private fun readLocalExif(uri: Uri): LocalExifInfo = runCatching {
        appContext.contentResolver.openInputStream(uri)?.use { input ->
            val exif = ExifInterface(input)
            val make = exif.getAttribute(ExifInterface.TAG_MAKE)?.trim()?.takeIf { it.isNotEmpty() }
            val model = exif.getAttribute(ExifInterface.TAG_MODEL)?.trim()?.takeIf { it.isNotEmpty() }
            val focal = exif.getAttributeDouble(ExifInterface.TAG_FOCAL_LENGTH, -1.0)
                .takeIf { it > 0.0 }?.toFloat()
            val fNum = exif.getAttributeDouble(ExifInterface.TAG_F_NUMBER, -1.0)
                .takeIf { it > 0.0 }?.toFloat()
            val expSec = exif.getAttributeDouble(ExifInterface.TAG_EXPOSURE_TIME, -1.0)
                .takeIf { it > 0.0 }
            val shutterStr = expSec?.let { formatExposureTime(it) }
            @Suppress("DEPRECATION")
            val iso = (exif.getAttribute("PhotographicSensitivity")
                ?: exif.getAttribute(ExifInterface.TAG_ISO_SPEED_RATINGS))
                ?.trim()?.split(' ', ',')?.firstOrNull()?.toIntOrNull()
                ?.takeIf { it > 0 }
            val dtStr = exif.getAttribute(ExifInterface.TAG_DATETIME_ORIGINAL)
                ?: exif.getAttribute(ExifInterface.TAG_DATETIME)
            val dtEpoch = parseExifDateEpoch(dtStr)
            val latLng = FloatArray(2)
            @Suppress("DEPRECATION")
            val hasGps = exif.getLatLong(latLng) &&
                (latLng[0] != 0f || latLng[1] != 0f)
            LocalExifInfo(
                cameraMake = make,
                cameraModel = model,
                focalLengthMm = focal,
                aperture = fNum,
                shutter = shutterStr,
                iso = iso,
                capturedAtSec = dtEpoch,
                gpsLat = if (hasGps) latLng[0].toDouble() else null,
                gpsLon = if (hasGps) latLng[1].toDouble() else null,
            )
        } ?: LocalExifInfo()
    }.getOrDefault(LocalExifInfo())

    private fun formatExposureTime(sec: Double): String = when {
        sec >= 1.0 -> String.format(Locale.US, "%.1fs", sec).removeSuffix(".0s") +
            if (String.format(Locale.US, "%.1fs", sec).endsWith(".0s")) "s" else ""
        sec > 0.0 -> "1/${Math.round(1.0 / sec).coerceAtLeast(1)}s"
        else -> ""
    }.ifEmpty { "" }

    private fun parseExifDateEpoch(raw: String?): Long? {
        val clean = raw?.trim()?.takeIf { it.length >= 19 } ?: return null
        return runCatching {
            val fmt = SimpleDateFormat("yyyy:MM:dd HH:mm:ss", Locale.US).apply {
                timeZone = TimeZone.getDefault()
            }
            fmt.parse(clean.substring(0, 19))?.time?.div(1000L)
        }.getOrNull()
    }

    private fun sha256UriStream(uri: Uri): String? = runCatching {
        val md = MessageDigest.getInstance("SHA-256")
        appContext.contentResolver.openInputStream(uri)?.use { input ->
            val buf = ByteArray(64 * 1024)
            var total = 0L
            while (true) {
                val n = input.read(buf)
                if (n <= 0) break
                md.update(buf, 0, n)
                total += n
            }
            if (total == 0L) return null
        } ?: return null
        val digest = md.digest()
        val hex = CharArray(digest.size * 2)
        val chars = "0123456789abcdef"
        for (i in digest.indices) {
            val v = digest[i].toInt() and 0xFF
            hex[i * 2] = chars[v ushr 4]
            hex[i * 2 + 1] = chars[v and 0x0F]
        }
        String(hex)
    }.getOrNull()

    fun reloadLocalState() {
        val rawAssets = db.listAssets()
        val rawTrashed = db.listTrashedAssets()
        val rawStats = db.computeVaultStats()
        if (pendingFavorites.isEmpty()) {
            _assets.value = rawAssets
            _trashedAssets.value = rawTrashed
            _stats.value = rawStats
        } else {
            var favDelta = 0
            val patchedAssets = rawAssets.map { a ->
                val override = pendingFavorites[a.sha256]
                if (override != null && override != a.favorite) {
                    favDelta += if (override) 1 else -1
                    a.copy(favorite = override)
                } else {
                    a
                }
            }
            val patchedTrashed = rawTrashed.map { a ->
                val override = pendingFavorites[a.sha256]
                if (override != null && override != a.favorite) a.copy(favorite = override) else a
            }
            _assets.value = patchedAssets
            _trashedAssets.value = patchedTrashed
            _stats.value = rawStats.copy(favorites = (rawStats.favorites + favDelta).coerceAtLeast(0))
        }
        _settings.value = db.loadSettings()
    }

    fun updateSettings(transform: (SyncSettings) -> SyncSettings) {
        val next = transform(_settings.value)
        db.saveSettings(next)
        clock.setDeviceId(next.deviceId)
        _settings.value = next
        if (next.autoBackupDcim) {
            schedulePeriodicDcimBackup()
        } else {
            WorkManager.getInstance(appContext).cancelUniqueWork(PERIODIC_DCIM_WORK)
        }
        scope.launch {
            vaultManager.reconcile(syncClient, next, allowNetwork = _hubHealth.value.ok)
            reloadLocalState()
        }
    }

    /**
     * Resolve best image model for Coil grid tile (prefers local disk or MediaStore `content://` URI
     * for instant offline display!).
     */
    fun resolveThumbnailModel(asset: PhotoAsset): Any {
        val t0 = vaultManager.tier0File(asset.sha256)
        if (t0.exists() && t0.length() > 0L) return t0
        if (asset.isPinnedOffline && !asset.pinnedLocalPath.isNullOrBlank()) {
            return File(asset.pinnedLocalPath)
        }
        val t1 = vaultManager.tier1File(asset.sha256)
        if (t1.exists() && t1.length() > 0L) return t1
        asset.localPath?.let { p ->
            if (p.startsWith("content://")) return Uri.parse(p)
            val f = File(p)
            if (f.exists() && f.length() > 0L) return f
        }
        val base = _settings.value.hubUrl.trimEnd('/')
        return "$base/v1/deriv/t0/${asset.sha256}"
    }

    /**
     * Resolve best playable Uri for ExoPlayer video playback:
     * 1. Local MediaStore `content://` or local filesystem path (`0ms` start, offline-capable)
     * 2. Offline Favorites Vault Tier-2 playable video copy (`<sha>_t2.<ext>`)
     * 3. Direct HTTP Range stream (`206 Partial Content`) from `dgx-spark` over `lean-mesh`
     */
    fun resolveVideoPlaybackUri(asset: PhotoAsset): Uri {
        asset.localPath?.let { p ->
            if (p.startsWith("content://")) return Uri.parse(p)
            val f = File(p)
            if (f.exists() && f.length() > 0L) return Uri.fromFile(f)
        }
        val pinned = asset.pinnedLocalPath?.let(::File)
        if (pinned != null && pinned.exists() && pinned.length() > 0L &&
            PhotoAsset.isSupportedVideoExt(pinned.extension)
        ) {
            return Uri.fromFile(pinned)
        }
        val base = _settings.value.hubUrl.trimEnd('/')
        return Uri.parse("$base/v1/original/${asset.sha256}")
    }

    /**
     * Resolve best high-res image model for Lightbox / Cover Screen viewer (prefers pinned vault,
     * Tier-1 cache, or local MediaStore `content://` URI). For videos, resolves the poster frame
     * rather than a remote raw `.mp4` URL so ambient backdrops and transitions stay lightweight.
     */
    fun resolveViewerModel(asset: PhotoAsset): Any {
        if (asset.isVideo) {
            val t1 = vaultManager.tier1File(asset.sha256)
            if (t1.exists() && t1.length() > 0L) return t1
            asset.localPath?.let { p ->
                if (p.startsWith("content://")) return Uri.parse(p)
                val f = File(p)
                if (f.exists() && f.length() > 0L) return f
            }
            if (asset.isPinnedOffline && !asset.pinnedLocalPath.isNullOrBlank()) {
                return File(asset.pinnedLocalPath)
            }
            val t0 = vaultManager.tier0File(asset.sha256)
            if (t0.exists() && t0.length() > 0L) return t0
            val base = _settings.value.hubUrl.trimEnd('/')
            return "$base/v1/deriv/t1/${asset.sha256}"
        }
        if (asset.isPinnedOffline && !asset.pinnedLocalPath.isNullOrBlank()) {
            val entry = db.getVaultEntry(asset.sha256)
            if (entry != null && entry.editSignature == asset.editSignature) {
                return File(asset.pinnedLocalPath)
            }
        }
        val t1 = vaultManager.tier1File(asset.sha256)
        if (t1.exists() && t1.length() > 0L) return t1
        asset.localPath?.let { p ->
            if (p.startsWith("content://")) return Uri.parse(p)
            val f = File(p)
            if (f.exists() && f.length() > 0L) return f
        }
        if (asset.isPinnedOffline && !asset.pinnedLocalPath.isNullOrBlank()) {
            return File(asset.pinnedLocalPath)
        }
        val base = _settings.value.hubUrl.trimEnd('/')
        return when (_settings.value.viewerQuality) {
            ViewerQuality.DATA_SAVER -> "$base/v1/deriv/t0/${asset.sha256}"
            ViewerQuality.BALANCED, ViewerQuality.HIGH -> "$base/v1/deriv/t1/${asset.sha256}"
            ViewerQuality.ORIGINAL -> "$base/v1/original/${asset.sha256}"
        }
    }

    /**
     * Computes total disk bytes used by Coil's thumbnail/viewer disk cache plus local
     * non-favorite derivative cache (`files/deriv`).
     */
    fun computeCacheUsageBytes(): Long {
        fun dirSize(dir: File): Long {
            if (!dir.exists()) return 0L
            var total = 0L
            dir.walkTopDown().forEach { f ->
                if (f.isFile) total += f.length()
            }
            return total
        }
        return dirSize(appContext.cacheDir.resolve("coil_thumbs")) +
            dirSize(appContext.filesDir.resolve("deriv"))
    }

    /**
     * Clears Coil memory + disk caches and temporary non-favorite derivatives while
     * keeping all pinned offline Favorites untouched.
     */
    @OptIn(coil.annotation.ExperimentalCoilApi::class)
    fun clearImageCache(onDone: ((Long) -> Unit)? = null) {
        scope.launch {
            runCatching {
                val loader = Coil.imageLoader(appContext)
                loader.memoryCache?.clear()
                loader.diskCache?.clear()
            }
            runCatching {
                appContext.filesDir.resolve("deriv").walkBottomUp().forEach { f ->
                    if (f.isFile) f.delete()
                }
            }
            val remaining = computeCacheUsageBytes()
            withContext(Dispatchers.Main) {
                onDone?.invoke(remaining)
            }
        }
    }

    /**
     * True if the file returned by `resolveViewerModel` already has rotate/crop baked in.
     */
    fun isViewerModelAlreadyEdited(asset: PhotoAsset, model: Any): Boolean {
        if (model !is File) return false
        val pinned = asset.pinnedLocalPath ?: return false
        return model.absolutePath == pinned
    }

    /**
     * Ingest (if not yet present) and apply an instant offline favorite toggle coming from
     * an external trusted companion app such as Fuji Bridge (`ACTION_FAVORITE_SYNCED`).
     */
    suspend fun handleExternalFavoriteSync(
        sha256Extra: String?,
        stemExtra: String?,
        filenameExtra: String?,
        localPathExtra: String?,
        mediaUriExtra: String?,
        favorite: Boolean,
        sourceExtra: String?,
        filmExtra: String?,
    ) = withContext(Dispatchers.IO) {
        val rawBytes = readExternalPhotoBytes(mediaUriExtra, localPathExtra)
        val computedSha = rawBytes?.let { sha256Hex(it) }
        val providedSha = sha256Extra?.trim()?.lowercase(Locale.US)?.takeIf { it.isNotEmpty() }

        val sha = when {
            providedSha != null && db.getAsset(providedSha) != null -> providedSha
            computedSha != null && db.getAsset(computedSha) != null -> computedSha
            computedSha != null -> computedSha
            providedSha != null -> providedSha
            else -> return@withContext
        }

        val film = filmExtra?.trim()?.takeIf { it.isNotEmpty() }
        val (t0Ready, t1Ready) = if (rawBytes != null && rawBytes.isNotEmpty()) {
            vaultManager.cacheLocalDerivatives(sha, rawBytes)
        } else {
            val t0 = vaultManager.tier0File(sha).let { it.exists() && it.length() > 0L }
            val t1 = vaultManager.tier1File(sha).let { it.exists() && it.length() > 0L }
            t0 to t1
        }

        val readableLocalPath = localPathExtra?.trim()?.takeIf { path ->
            path.isNotEmpty() && runCatching {
                val f = File(path)
                f.exists() && f.canRead() && f.length() > 0L
            }.getOrDefault(false)
        }

        val existing = db.getAsset(sha)
        if (existing == null) {
            val fallbackName = filenameExtra?.trim()?.takeIf { it.isNotEmpty() }
                ?: readableLocalPath?.let { File(it).name }
                ?: stemExtra?.trim()?.takeIf { it.isNotEmpty() }?.let { "$it.JPG" }
                ?: "IMG_${sha.take(8)}.JPG"
            val dotIdx = fallbackName.lastIndexOf('.')
            val derivedStem = if (dotIdx > 0) fallbackName.substring(0, dotIdx) else fallbackName
            val derivedExt = if (dotIdx > 0 && dotIdx < fallbackName.lastIndex) {
                fallbackName.substring(dotIdx + 1).lowercase(Locale.US)
            } else {
                "jpg"
            }
            val resolvedStem = stemExtra?.trim()?.takeIf { it.isNotEmpty() } ?: derivedStem

            var width = 0
            var height = 0
            var cameraMake: String? = null
            var cameraModel: String? = null
            var focalLengthMm: Float? = null
            var aperture: Float? = null
            var shutter: String? = null
            var iso: Int? = null
            var capturedAtSec = readableLocalPath?.let {
                runCatching { File(it).lastModified() / 1000L }.getOrNull()?.takeIf { ts -> ts > 0L }
            } ?: (System.currentTimeMillis() / 1000L)

            if (rawBytes != null && rawBytes.isNotEmpty()) {
                val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
                runCatching { BitmapFactory.decodeByteArray(rawBytes, 0, rawBytes.size, bounds) }
                width = bounds.outWidth.coerceAtLeast(0)
                height = bounds.outHeight.coerceAtLeast(0)

                runCatching {
                    val exif = ExifInterface(ByteArrayInputStream(rawBytes))
                    val orientation = exif.getAttributeInt(
                        ExifInterface.TAG_ORIENTATION,
                        ExifInterface.ORIENTATION_NORMAL,
                    )
                    if (orientation == ExifInterface.ORIENTATION_ROTATE_90 ||
                        orientation == ExifInterface.ORIENTATION_ROTATE_270
                    ) {
                        val tmp = width
                        width = height
                        height = tmp
                    }
                    cameraMake = exif.getAttribute(ExifInterface.TAG_MAKE)?.trim()?.takeIf { it.isNotEmpty() }
                    cameraModel = exif.getAttribute(ExifInterface.TAG_MODEL)?.trim()?.takeIf { it.isNotEmpty() }
                    focalLengthMm = parseRationalFloat(exif.getAttribute(ExifInterface.TAG_FOCAL_LENGTH))
                    aperture = exif.getAttribute(ExifInterface.TAG_F_NUMBER)?.toFloatOrNull()
                        ?: parseRationalFloat(exif.getAttribute(ExifInterface.TAG_APERTURE_VALUE))
                    shutter = formatShutter(exif.getAttribute(ExifInterface.TAG_EXPOSURE_TIME))
                    @Suppress("DEPRECATION")
                    val isoRaw = exif.getAttribute(ExifInterface.TAG_ISO_SPEED_RATINGS)
                        ?: exif.getAttribute("PhotographicSensitivity")
                    iso = isoRaw?.split(" ", ",")?.firstOrNull()?.toIntOrNull()
                    val dtStr = exif.getAttribute(ExifInterface.TAG_DATETIME_ORIGINAL)
                        ?: exif.getAttribute(ExifInterface.TAG_DATETIME)
                    parseExifDateSeconds(dtStr)?.let { capturedAtSec = it }
                }
            }

            val monthKey = formatMonthKey(capturedAtSec)
            val resolvedSource = PhotoSource.fromWire(
                sourceExtra?.trim()?.takeIf { it.isNotEmpty() } ?: "fuji",
            )
            val newAsset = PhotoAsset(
                sha256 = sha,
                stem = resolvedStem,
                ext = derivedExt,
                source = resolvedSource,
                localPath = readableLocalPath,
                sizeBytes = rawBytes?.size?.toLong() ?: 0L,
                width = width,
                height = height,
                capturedAt = capturedAtSec,
                monthKey = monthKey,
                cameraMake = cameraMake,
                cameraModel = cameraModel,
                focalLengthMm = focalLengthMm,
                aperture = aperture,
                shutter = shutter,
                iso = iso,
                recipeFilm = film,
                recipe = film?.let { FujiRecipe(film = it) },
                tier0Ready = t0Ready,
                tier1Ready = t1Ready,
            )
            db.upsertAsset(newAsset)
        } else {
            val needsEnrich = (film != null && existing.recipeFilm.isNullOrBlank()) ||
                (t0Ready && !existing.tier0Ready) ||
                (t1Ready && !existing.tier1Ready) ||
                (readableLocalPath != null && existing.localPath.isNullOrBlank())
            if (needsEnrich) {
                db.upsertAsset(
                    existing.copy(
                        localPath = existing.localPath ?: readableLocalPath,
                        recipeFilm = existing.recipeFilm ?: film,
                        recipe = existing.recipe ?: film?.let { FujiRecipe(film = it) },
                        tier0Ready = existing.tier0Ready || t0Ready,
                        tier1Ready = existing.tier1Ready || t1Ready,
                    ),
                )
            }
        }

        val currentSettings = db.loadSettings()
        clock.setDeviceId(currentSettings.deviceId)
        val op = SyncOp(
            hlc = clock.tick(),
            asset = sha,
            kind = OpKind.SetFavorite(favorite),
        )
        db.applyOps(listOf(op), syncedHub = false)

        if (!favorite) {
            vaultManager.unpinFavorite(sha)
        } else {
            val updated = db.getAsset(sha)
            if (updated != null) {
                val tier = vaultManager.desiredTier(updated, currentSettings)
                val pinBytes = rawBytes
                    ?: updated.localPath?.let { File(it).takeIf(File::exists)?.readBytes() }
                    ?: vaultManager.loadBestLocalBytes(updated)
                if (pinBytes != null && pinBytes.isNotEmpty()) {
                    vaultManager.pinFavorite(
                        asset = updated,
                        rawBytes = pinBytes,
                        tier = if (tier == "t2" && pinBytes.size > 400_000) "t2" else "t1",
                        mirrorToGallery = currentSettings.mirrorFavoritesToGallery,
                    )
                }
            }
        }

        reloadLocalState()
        syncNow()
    }

    private fun readExternalPhotoBytes(mediaUriExtra: String?, localPathExtra: String?): ByteArray? {
        if (!mediaUriExtra.isNullOrBlank()) {
            val fromUri = runCatching {
                appContext.contentResolver.openInputStream(Uri.parse(mediaUriExtra))?.use { input ->
                    val out = ByteArrayOutputStream()
                    val buf = ByteArray(32 * 1024)
                    while (true) {
                        val n = input.read(buf)
                        if (n <= 0) break
                        out.write(buf, 0, n)
                    }
                    out.toByteArray()
                }
            }.getOrNull()
            if (fromUri != null && fromUri.isNotEmpty()) return fromUri
        }
        if (!localPathExtra.isNullOrBlank()) {
            val fromFile = runCatching {
                val f = File(localPathExtra)
                if (f.exists() && f.canRead() && f.length() > 0L) f.readBytes() else null
            }.getOrNull()
            if (fromFile != null && fromFile.isNotEmpty()) return fromFile
        }
        return null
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

    private fun parseRationalFloat(raw: String?): Float? {
        val s = raw?.trim()?.takeIf { it.isNotEmpty() } ?: return null
        val slash = s.indexOf('/')
        return if (slash > 0) {
            val num = s.substring(0, slash).toFloatOrNull() ?: return null
            val den = s.substring(slash + 1).toFloatOrNull() ?: return null
            if (den == 0f) null else num / den
        } else {
            s.toFloatOrNull()
        }
    }

    private fun formatShutter(raw: String?): String? {
        val sec = raw?.trim()?.toDoubleOrNull() ?: return null
        if (sec <= 0.0) return null
        return if (sec >= 1.0) {
            if (sec % 1.0 == 0.0) "${sec.toInt()}s" else String.format(Locale.US, "%.1fs", sec)
        } else {
            val denom = Math.round(1.0 / sec).coerceAtLeast(1L)
            "1/${denom}s"
        }
    }

    private fun parseExifDateSeconds(raw: String?): Long? {
        val s = raw?.trim()?.takeIf { it.isNotEmpty() } ?: return null
        return runCatching {
            val fmt = SimpleDateFormat("yyyy:MM:dd HH:mm:ss", Locale.US)
            fmt.parse(s)?.time?.div(1000L)
        }.getOrNull()
    }

    private fun formatMonthKey(epochSeconds: Long): String {
        val fmt = SimpleDateFormat("yyyy-MM", Locale.US).apply {
            timeZone = TimeZone.getDefault()
        }
        return fmt.format(Date(epochSeconds.coerceAtLeast(0L) * 1000L))
    }

    /**
     * Optimistic 0ms favorite toggle: updates in-memory StateFlow immediately and records a
     * pending override so concurrent background reloads never revert the heart state, then
     * serializes CRDT persistence in tap order and pushes to the hub asynchronously.
     */
    fun toggleFavorite(sha256: String) {
        val currentList = _assets.value
        val idx = currentList.indexOfFirst { it.sha256 == sha256 }
        val nextFav = if (idx >= 0) {
            val next = !currentList[idx].favorite
            val mutable = currentList.toMutableList()
            mutable[idx] = currentList[idx].copy(favorite = next)
            _assets.value = mutable
            val s = _stats.value
            _stats.value = s.copy(favorites = (s.favorites + if (next) 1 else -1).coerceAtLeast(0))
            next
        } else {
            val trashedList = _trashedAssets.value
            val tIdx = trashedList.indexOfFirst { it.sha256 == sha256 }
            if (tIdx >= 0) {
                val next = !trashedList[tIdx].favorite
                val mutable = trashedList.toMutableList()
                mutable[tIdx] = trashedList[tIdx].copy(favorite = next)
                _trashedAssets.value = mutable
                next
            } else {
                !(pendingFavorites[sha256] ?: false)
            }
        }

        val seq = favoriteSeq.incrementAndGet()
        pendingFavorites[sha256] = nextFav
        pendingFavoriteSeq[sha256] = seq

        scope.launch {
            favoriteMutex.withLock {
                // If a newer tap already superseded this one, skip writing the stale value.
                if (pendingFavoriteSeq[sha256] != seq) return@withLock
                val op = SyncOp(
                    hlc = clock.tick(),
                    asset = sha256,
                    kind = OpKind.SetFavorite(nextFav),
                )
                db.applyOps(listOf(op), syncedHub = false)
                if (pendingFavoriteSeq[sha256] == seq) {
                    pendingFavorites.remove(sha256, nextFav)
                    pendingFavoriteSeq.remove(sha256, seq)
                }
            }
            if (!nextFav) {
                vaultManager.unpinFavorite(sha256)
            } else if (_settings.value.autoCacheFavorites) {
                ensureFavoriteCached(sha256)
            }
            pushPendingOpsQuietly()
        }
    }

    /**
     * Optimistically moves a batch of photos into Trash via CRDT `SetHidden(true)` ops
     * (with HLC timestamp for 30-day cross-device retention) and syncs to the hub in background.
     */
    fun deleteAssets(sha256s: Collection<String>) {
        if (sha256s.isEmpty()) return
        val targets = sha256s.distinct()
        val targetSet = targets.toHashSet()
        // Instant optimistic UI update
        val removed = _assets.value.filter { it.sha256 in targetSet }
        if (removed.isNotEmpty()) {
            _assets.value = _assets.value.filterNot { it.sha256 in targetSet }
            _trashedAssets.value = removed.map { it.copy(hidden = true) } + _trashedAssets.value
        }
        scope.launch {
            val ops = targets.map { sha ->
                SyncOp(
                    hlc = clock.tick(),
                    asset = sha,
                    kind = OpKind.SetHidden(true),
                )
            }
            db.applyOps(ops, syncedHub = false)
            for (sha in targets) {
                vaultManager.unpinFavorite(sha)
            }
            reloadLocalState()
            pushPendingOpsQuietly()
        }
    }

    /**
     * Optimistically restores a batch of photos from Trash via CRDT `SetHidden(false)` ops
     * and syncs to the hub in background.
     */
    fun restoreAssets(sha256s: Collection<String>) {
        if (sha256s.isEmpty()) return
        val targets = sha256s.distinct()
        val targetSet = targets.toHashSet()
        val restored = _trashedAssets.value.filter { it.sha256 in targetSet }
        if (restored.isNotEmpty()) {
            _trashedAssets.value = _trashedAssets.value.filterNot { it.sha256 in targetSet }
            _assets.value = (restored.map { it.copy(hidden = false) } + _assets.value)
                .sortedByDescending { it.capturedAt }
        }
        scope.launch {
            val ops = targets.map { sha ->
                SyncOp(
                    hlc = clock.tick(),
                    asset = sha,
                    kind = OpKind.SetHidden(false),
                )
            }
            db.applyOps(ops, syncedHub = false)
            reloadLocalState()
            pushPendingOpsQuietly()
        }
    }

    /**
     * Permanently removes photos from local storage & catalog immediately (keeping the CRDT
     * `SetHidden(true)` tombstone synced across devices).
     */
    fun permanentlyDeleteAssets(sha256s: Collection<String>) {
        if (sha256s.isEmpty()) return
        val targets = sha256s.distinct()
        scope.launch {
            for (sha in targets) {
                vaultManager.unpinFavorite(sha)
                runCatching { vaultManager.tier0File(sha).delete() }
                runCatching { vaultManager.tier1File(sha).delete() }
            }
            db.permanentlyDeleteAssets(targets)
            reloadLocalState()
            pushPendingOpsQuietly()
        }
    }

    /**
     * Auto-purges Trash items whose CRDT `hidden_hlc.wall_ms` is older than 30 days.
     */
    private fun purgeExpiredTrashInternal(retentionDays: Long = TRASH_RETENTION_DAYS): Int {
        val cutoffMs = System.currentTimeMillis() - retentionDays * 86_400_000L
        val expired = db.findExpiredTrashShas(cutoffMs)
        if (expired.isEmpty()) return 0
        for (sha in expired) {
            vaultManager.unpinFavorite(sha)
            runCatching { vaultManager.tier0File(sha).delete() }
            runCatching { vaultManager.tier1File(sha).delete() }
        }
        db.permanentlyDeleteAssets(expired)
        reloadLocalState()
        return expired.size
    }

    /**
     * Ensures a liked/favorited photo is downloaded and pinned locally in the offline vault
     * so reopening or browsing favorites is always instant even without network.
     */
    fun ensureFavoriteCached(sha256: String) {
        if (!_settings.value.autoCacheFavorites) return
        scope.launch {
            val asset = db.getAsset(sha256) ?: return@launch
            if (!asset.favorite) return@launch
            val existing = db.getVaultEntry(sha256)
            if (existing != null && File(existing.localPath).exists() && existing.editSignature == asset.editSignature) {
                return@launch
            }
            val settings = _settings.value
            if (asset.isVideo) {
                if (vaultManager.pinFavoriteVideoAsset(asset, syncClient, settings, allowNetwork = true) != null) {
                    reloadLocalState()
                }
                return@launch
            }
            val tier = vaultManager.desiredTier(asset, settings)
            val bytes = if (tier == "t2") {
                vaultManager.readLocalPathBytes(asset.localPath)
                    ?: syncClient.downloadOriginal(settings.hubUrl, sha256)
                    ?: syncClient.downloadTier1(settings.hubUrl, sha256)
                    ?: vaultManager.loadBestLocalBytes(asset)
            } else {
                vaultManager.tier1File(sha256).takeIf(File::exists)?.readBytes()
                    ?: vaultManager.readLocalPathBytes(asset.localPath)
                    ?: syncClient.downloadTier1(settings.hubUrl, sha256)?.also { downloaded ->
                        runCatching { vaultManager.tier1File(sha256).writeBytes(downloaded) }
                    }
                    ?: vaultManager.loadBestLocalBytes(asset)
            }
            if (bytes != null) {
                vaultManager.pinFavorite(
                    asset = asset,
                    rawBytes = bytes,
                    tier = if (tier == "t2" && bytes.size > 400_000) "t2" else "t1",
                    mirrorToGallery = settings.mirrorFavoritesToGallery,
                )
                reloadLocalState()
            }
        }
    }

    fun setEdit(sha256: String, rotateCw: Int, crop: CropRect?) {
        scope.launch {
            val op = SyncOp(
                hlc = clock.tick(),
                asset = sha256,
                kind = OpKind.SetEdit(
                    rotateCw = PhotoAsset.normalizeRotate(rotateCw),
                    crop = crop?.clamped(),
                ),
            )
            db.applyOps(listOf(op), syncedHub = false)
            val updated = db.getAsset(sha256)
            if (updated != null && updated.favorite) {
                vaultManager.reconcile(syncClient, _settings.value, allowNetwork = _hubHealth.value.ok)
            }
            reloadLocalState()
            pushPendingOpsQuietly()
        }
    }

    fun addTag(sha256: String, rawTag: String) {
        val norm = SyncOp.normalizeLabel(rawTag)
        if (norm.isEmpty()) return
        scope.launch {
            val op = SyncOp(
                hlc = clock.tick(),
                asset = sha256,
                kind = OpKind.AddTag(norm),
            )
            db.applyOps(listOf(op), syncedHub = false)
            reloadLocalState()
            pushPendingOpsQuietly()
        }
    }

    fun removeTag(sha256: String, rawTag: String) {
        val norm = SyncOp.normalizeLabel(rawTag)
        if (norm.isEmpty()) return
        scope.launch {
            val op = SyncOp(
                hlc = clock.tick(),
                asset = sha256,
                kind = OpKind.RemoveTag(norm),
            )
            db.applyOps(listOf(op), syncedHub = false)
            reloadLocalState()
            pushPendingOpsQuietly()
        }
    }

    fun setPinOriginal(sha256: String, pin: Boolean) {
        scope.launch {
            val op = SyncOp(
                hlc = clock.tick(),
                asset = sha256,
                kind = OpKind.SetPinOriginal(pin),
            )
            db.applyOps(listOf(op), syncedHub = false)
            val updated = db.getAsset(sha256)
            if (updated != null && updated.favorite) {
                vaultManager.reconcile(syncClient, _settings.value, allowNetwork = true)
            }
            reloadLocalState()
            pushPendingOpsQuietly()
        }
    }

    suspend fun prepareShareUri(asset: PhotoAsset): Uri? = withContext(Dispatchers.IO) {
        if (asset.isVideo) {
            return@withContext vaultManager.prepareVideoShareUri(
                asset = asset,
                syncClient = syncClient,
                hubUrl = _settings.value.hubUrl,
            )
        }
        val local = vaultManager.loadBestLocalBytes(asset)
        val raw = local ?: syncClient.downloadTier1(_settings.value.hubUrl, asset.sha256)?.also { bytes ->
            runCatching { vaultManager.tier1File(asset.sha256).writeBytes(bytes) }
        }
        vaultManager.materializeForShare(asset, remoteBytes = raw)
    }

    /**
     * Prepare shareable FileProvider URIs for one or more selected photos/videos in order.
     */
    suspend fun prepareShareUris(assets: List<PhotoAsset>): List<Pair<PhotoAsset, Uri>> =
        withContext(Dispatchers.IO) {
            assets.mapNotNull { asset ->
                val uri = prepareShareUri(asset)
                if (uri != null) asset to uri else null
            }
        }

    fun testHubConnection() {
        scope.launch {
            val health = syncClient.checkHealth(_settings.value.hubUrl)
            _hubHealth.value = health
            _syncMessage.value = if (health.ok) {
                "Connected to ${health.deviceId} (${health.latencyMs}ms)"
            } else {
                "Offline · ${health.error ?: "Hub unreachable"}"
            }
        }
    }

    fun reconcileVaultNow() {
        scope.launch {
            if (_isSyncing.value) return@launch
            _isSyncing.value = true
            _syncMessage.value = "Reconciling offline Favorites Vault…"
            try {
                val updated = vaultManager.reconcile(syncClient, _settings.value, allowNetwork = true)
                reloadLocalState()
                _syncMessage.value = "Vault reconciled · $updated updated"
            } finally {
                _isSyncing.value = false
            }
        }
    }

    fun syncNow() {
        scope.launch {
            if (_isSyncing.value) return@launch
            _isSyncing.value = true
            var settings = _settings.value
            try {
                // 0. Always index local camera roll first so phone photos show up even offline
                if (hasMediaPermission()) {
                    _syncMessage.value = "Scanning camera roll…"
                    scanDeviceCameraRoll(maxItems = 500)
                }

                val primaryUrl = settings.hubUrl.trim().trimEnd('/')
                val candidateUrls = buildList {
                    if (primaryUrl.isNotEmpty()) add(primaryUrl)
                    // Automatic failover between dgx-spark's two mesh addresses
                    // (`wg-homemesh0` 10.88.50.30 and `wg-leanmesh0` 10.88.0.2).
                    val alternates = listOf("http://10.88.50.30:8742", "http://10.88.0.2:8742")
                    for (alt in alternates) {
                        if (alt != primaryUrl && (primaryUrl.contains("10.88.50.30") || primaryUrl.contains("10.88.0.2") || primaryUrl.isEmpty())) {
                            add(alt)
                        }
                    }
                }

                var health = HubHealth(ok = false, error = "No hub URL configured")
                var activeHubUrl = primaryUrl
                for (candidate in candidateUrls) {
                    val hostLabel = candidate.removePrefix("http://").removePrefix("https://")
                    _syncMessage.value = "Connecting to $hostLabel…"
                    val res = syncClient.checkHealth(candidate)
                    health = res
                    if (res.ok) {
                        activeHubUrl = candidate
                        break
                    }
                }
                _hubHealth.value = health
                if (!health.ok) {
                    vaultManager.reconcile(syncClient, settings, allowNetwork = false)
                    reloadLocalState()
                    val localCount = _stats.value.totalAssets
                    val err = health.error ?: "Hub unreachable"
                    _syncMessage.value = if (localCount > 0) {
                        "Offline ($localCount local) · $err"
                    } else {
                        "Offline · $err"
                    }
                    return@launch
                }

                // Persist the working mesh address so thumbnails/viewer use the reachable hub immediately.
                if (activeHubUrl != settings.hubUrl) {
                    settings = settings.copy(hubUrl = activeHubUrl)
                    db.saveSettings(settings)
                    _settings.value = settings
                }

                // 1. Push pending local CRDT ops
                val pending = db.unsyncedOps()
                if (pending.isNotEmpty()) {
                    _syncMessage.value = "Pushing ${pending.size} changes…"
                    if (syncClient.pushOps(activeHubUrl, pending.map { it.second })) {
                        db.markOpsSynced(pending.map { it.first })
                    }
                }

                // 2. Pull remote CRDT ops since last cursor
                val cursor = db.getSyncValue(FolioDatabase.KEY_REMOTE_HLC_CURSOR).orEmpty()
                val remoteOps = syncClient.pullOps(activeHubUrl, cursor)
                if (remoteOps != null && remoteOps.isNotEmpty()) {
                    remoteOps.forEach { clock.observe(it.hlc) }
                    db.applyOps(remoteOps, syncedHub = true)
                    val maxHlc = remoteOps.maxOfOrNull { it.hlc.canonicalString() }
                    if (!maxHlc.isNullOrBlank()) {
                        db.setSyncValue(FolioDatabase.KEY_REMOTE_HLC_CURSOR, maxHlc)
                    }
                }

                // 3. Paginate ALL remote catalog metadata IMMEDIATELY (do not stall on B2 re-index!)
                val expectedTotal = health.hubTotalAssets
                _syncMessage.value = if (expectedTotal > 0) {
                    "Syncing $expectedTotal photos…"
                } else {
                    "Syncing catalog…"
                }
                val remoteAssets = syncClient.fetchAllAssets(activeHubUrl, pageSize = 1000) { loaded ->
                    _syncMessage.value = if (expectedTotal > 0) {
                        "Syncing catalog ($loaded / $expectedTotal)…"
                    } else {
                        "Syncing catalog ($loaded)…"
                    }
                }
                if (remoteAssets != null) {
                    _syncMessage.value = "Saving ${remoteAssets.size} photos…"
                    db.upsertAssets(remoteAssets)
                }

                db.setSyncValue(FolioDatabase.KEY_LAST_SYNC_AT, System.currentTimeMillis().toString())
                purgeExpiredTrashInternal()
                reloadLocalState()
                _syncMessage.value = "Synced · ${_stats.value.totalAssets} photos (${_stats.value.archivedB2} in B2)"

                // 4. Non-blocking background pass: trigger B2 index if hub had 0 B2 items, warm recent
                //    micro-thumbs, reconcile Favorites Vault, and upload unbacked-up local shots.
                val snapshotAssets = _assets.value
                scope.launch {
                    if (health.hubArchivedB2 == 0) {
                        if (syncClient.triggerB2Index(activeHubUrl)) {
                            syncClient.fetchAllAssets(activeHubUrl, pageSize = 1000)?.let { refreshed ->
                                db.upsertAssets(refreshed)
                                reloadLocalState()
                            }
                        }
                    }
                    if (settings.keepLocalThumbnails) {
                        val warmLimit = when (val maxPhotos = settings.maxCachedPhotos) {
                            0 -> 250
                            else -> maxPhotos.coerceAtMost(250)
                        }
                        val missingT0 = snapshotAssets
                            .filter { !vaultManager.tier0File(it.sha256).exists() }
                            .take(warmLimit)
                        for (a in missingT0) {
                            if (a.isVideo && !a.localPath.isNullOrBlank()) {
                                vaultManager.ensureLocalVideoDerivatives(a, settings.thumbCompression)
                                continue
                            }
                            val bytes = if (!a.localPath.isNullOrBlank() && !a.isVideo) {
                                vaultManager.readLocalPathBytes(a.localPath)
                            } else {
                                syncClient.downloadTier0(activeHubUrl, a.sha256)
                            }
                            if (bytes != null && bytes.isNotEmpty()) {
                                vaultManager.saveCompressedThumbnail(
                                    sha256 = a.sha256,
                                    rawBytes = bytes,
                                    compression = settings.thumbCompression,
                                )
                            }
                        }
                    }
                    if (settings.autoCacheFavorites) {
                        vaultManager.reconcile(syncClient, settings, allowNetwork = true)
                    }
                    reloadLocalState()
                }
                if (settings.autoBackupDcim && hasMediaPermission()) {
                    triggerDcimBackupNow(quiet = true)
                }
            } catch (t: Throwable) {
                _syncMessage.value = "Sync failed · ${t.message ?: t.javaClass.simpleName}"
            } finally {
                _isSyncing.value = false
            }
        }
    }

    private fun pushPendingOpsQuietly() {
        val pending = db.unsyncedOps()
        if (pending.isEmpty()) return
        val hubUrl = _settings.value.hubUrl
        if (syncClient.pushOps(hubUrl, pending.map { it.second })) {
            db.markOpsSynced(pending.map { it.first })
            val rawStats = db.computeVaultStats()
            _stats.value = rawStats.copy(favorites = _stats.value.favorites)
        }
    }

    fun triggerDcimBackupNow(quiet: Boolean = false) {
        val req = OneTimeWorkRequestBuilder<DcimBackupWorker>().build()
        WorkManager.getInstance(appContext).enqueueUniqueWork(
            ONESHOT_DCIM_WORK,
            ExistingWorkPolicy.REPLACE,
            req,
        )
        if (!quiet) {
            _syncMessage.value = "Scanning camera roll…"
        }
    }

    fun schedulePeriodicDcimBackup() {
        val constraints = Constraints.Builder()
            .setRequiredNetworkType(NetworkType.CONNECTED)
            .build()
        val req = PeriodicWorkRequestBuilder<DcimBackupWorker>(30, TimeUnit.MINUTES)
            .setConstraints(constraints)
            .build()
        WorkManager.getInstance(appContext).enqueueUniquePeriodicWork(
            PERIODIC_DCIM_WORK,
            ExistingPeriodicWorkPolicy.KEEP,
            req,
        )
    }

    companion object {
        private const val PERIODIC_DCIM_WORK = "folio_dcim_periodic_backup"
        private const val ONESHOT_DCIM_WORK = "folio_dcim_oneshot_backup"
        private const val KEY_SOURCE_CLASSIFIER_V2 = "migration.source_classifier_v4_video"
        const val TRASH_RETENTION_DAYS = 30L

        @Volatile
        private var instance: FolioRepository? = null

        fun getInstance(context: Context): FolioRepository =
            instance ?: synchronized(this) {
                instance ?: FolioRepository(context.applicationContext).also { instance = it }
            }

        fun get(context: Context): FolioRepository = getInstance(context)

        /**
         * Resolve the optimal Android share-intent MIME type for a selection of photos and/or videos.
         */
        fun resolveBatchShareMimeType(assets: List<PhotoAsset>): String {
            if (assets.isEmpty()) return "*/*"
            if (assets.size == 1) return assets.first().mimeType
            val anyVideo = assets.any { it.isVideo }
            val anyPhoto = assets.any { !it.isVideo }
            return when {
                anyVideo && !anyPhoto -> "video/*"
                anyPhoto && !anyVideo -> "image/*"
                else -> "*/*"
            }
        }
    }
}
