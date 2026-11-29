package md.th0rgal.foliophotos.data

import android.content.Context
import android.net.Uri
import androidx.work.Constraints
import androidx.work.ExistingPeriodicWorkPolicy
import androidx.work.ExistingWorkPolicy
import androidx.work.NetworkType
import androidx.work.OneTimeWorkRequestBuilder
import androidx.work.PeriodicWorkRequestBuilder
import androidx.work.WorkManager
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.io.File
import java.util.concurrent.TimeUnit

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

    private val _stats = MutableStateFlow(VaultStats())
    val stats: StateFlow<VaultStats> = _stats.asStateFlow()

    private val _settings = MutableStateFlow(db.loadSettings())
    val settings: StateFlow<SyncSettings> = _settings.asStateFlow()

    private val _hubHealth = MutableStateFlow(HubHealth())
    val hubHealth: StateFlow<HubHealth> = _hubHealth.asStateFlow()

    private val _isSyncing = MutableStateFlow(false)
    val isSyncing: StateFlow<Boolean> = _isSyncing.asStateFlow()

    private val _syncMessage = MutableStateFlow("Offline ready")
    val syncMessage: StateFlow<String> = _syncMessage.asStateFlow()

    init {
        reloadLocalState()
        if (_settings.value.autoBackupDcim) {
            schedulePeriodicDcimBackup()
        }
    }

    fun reloadLocalState() {
        _assets.value = db.listAssets()
        _stats.value = db.computeVaultStats()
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
     * Resolve best image model for Coil grid tile (prefers local disk for Airplane Mode!).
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
            val f = File(p)
            if (f.exists() && f.length() > 0L) return f
        }
        val base = _settings.value.hubUrl.trimEnd('/')
        return "$base/v1/deriv/t0/${asset.sha256}"
    }

    /**
     * Resolve best high-res image model for Lightbox / Cover Screen viewer (prefers pinned vault or Tier-1 cache).
     */
    fun resolveViewerModel(asset: PhotoAsset): Any {
        if (asset.isPinnedOffline && !asset.pinnedLocalPath.isNullOrBlank()) {
            val entry = db.getVaultEntry(asset.sha256)
            if (entry != null && entry.editSignature == asset.editSignature) {
                return File(asset.pinnedLocalPath)
            }
        }
        val t1 = vaultManager.tier1File(asset.sha256)
        if (t1.exists() && t1.length() > 0L) return t1
        asset.localPath?.let { p ->
            val f = File(p)
            if (f.exists() && f.length() > 0L) return f
        }
        if (asset.isPinnedOffline && !asset.pinnedLocalPath.isNullOrBlank()) {
            return File(asset.pinnedLocalPath)
        }
        val base = _settings.value.hubUrl.trimEnd('/')
        return "$base/v1/deriv/t1/${asset.sha256}"
    }

    /**
     * True if the file returned by `resolveViewerModel` already has rotate/crop baked in.
     */
    fun isViewerModelAlreadyEdited(asset: PhotoAsset, model: Any): Boolean {
        if (model !is File) return false
        val pinned = asset.pinnedLocalPath ?: return false
        return model.absolutePath == pinned
    }

    fun toggleFavorite(sha256: String) {
        scope.launch {
            val current = db.getAsset(sha256) ?: return@launch
            val nextFav = !current.favorite
            val op = SyncOp(
                hlc = clock.tick(),
                asset = sha256,
                kind = OpKind.SetFavorite(nextFav),
            )
            db.applyOps(listOf(op), syncedHub = false)
            if (!nextFav) {
                vaultManager.unpinFavorite(sha256)
            } else {
                val updated = db.getAsset(sha256)
                if (updated != null) {
                    val settings = _settings.value
                    val tier = vaultManager.desiredTier(updated, settings)
                    val bytes = if (tier == "t2") {
                        updated.localPath?.let { File(it).takeIf(File::exists)?.readBytes() }
                            ?: syncClient.downloadOriginal(settings.hubUrl, sha256)
                            ?: syncClient.downloadTier1(settings.hubUrl, sha256)
                            ?: vaultManager.loadBestLocalBytes(updated)
                    } else {
                        vaultManager.tier1File(sha256).takeIf(File::exists)?.readBytes()
                            ?: updated.localPath?.let { File(it).takeIf(File::exists)?.readBytes() }
                            ?: syncClient.downloadTier1(settings.hubUrl, sha256)?.also { downloaded ->
                                runCatching { vaultManager.tier1File(sha256).writeBytes(downloaded) }
                            }
                            ?: vaultManager.loadBestLocalBytes(updated)
                    }
                    if (bytes != null) {
                        vaultManager.pinFavorite(
                            asset = updated,
                            rawBytes = bytes,
                            tier = if (tier == "t2" && bytes.size > 400_000) "t2" else "t1",
                            mirrorToGallery = settings.mirrorFavoritesToGallery,
                        )
                    }
                }
            }
            reloadLocalState()
            pushPendingOpsQuietly()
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
        val local = vaultManager.loadBestLocalBytes(asset)
        val raw = local ?: syncClient.downloadTier1(_settings.value.hubUrl, asset.sha256)?.also { bytes ->
            runCatching { vaultManager.tier1File(asset.sha256).writeBytes(bytes) }
        }
        vaultManager.materializeForShare(asset, remoteBytes = raw)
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
            val settings = _settings.value
            try {
                _syncMessage.value = "Checking ${settings.hubUrl}…"
                val health = syncClient.checkHealth(settings.hubUrl)
                _hubHealth.value = health
                if (!health.ok) {
                    vaultManager.reconcile(syncClient, settings, allowNetwork = false)
                    reloadLocalState()
                    _syncMessage.value = "Offline mode · ${health.error ?: "dgx-spark unreachable"}"
                    return@launch
                }

                // 1. Push pending local CRDT ops
                val pending = db.unsyncedOps()
                if (pending.isNotEmpty()) {
                    _syncMessage.value = "Pushing ${pending.size} CRDT ops…"
                    if (syncClient.pushOps(settings.hubUrl, pending.map { it.second })) {
                        db.markOpsSynced(pending.map { it.first })
                    }
                }

                // 2. Pull remote CRDT ops since last cursor
                val cursor = db.getSyncValue(FolioDatabase.KEY_REMOTE_HLC_CURSOR).orEmpty()
                _syncMessage.value = "Pulling CRDT ops…"
                val remoteOps = syncClient.pullOps(settings.hubUrl, cursor)
                if (remoteOps != null && remoteOps.isNotEmpty()) {
                    remoteOps.forEach { clock.observe(it.hlc) }
                    db.applyOps(remoteOps, syncedHub = true)
                    val maxHlc = remoteOps.maxOfOrNull { it.hlc.canonicalString() }
                    if (!maxHlc.isNullOrBlank()) {
                        db.setSyncValue(FolioDatabase.KEY_REMOTE_HLC_CURSOR, maxHlc)
                    }
                }

                // 3. Pull catalog metadata from dgx-spark
                _syncMessage.value = "Syncing catalog…"
                val remoteAssets = syncClient.fetchAssets(settings.hubUrl, limit = 1500)
                if (remoteAssets != null) {
                    db.upsertAssets(remoteAssets)
                }

                reloadLocalState()

                // 4. Prefetch missing Tier-0 micro-thumbnails for instant offline scrolling (up to 80 recent)
                val currentAssets = _assets.value
                val missingT0 = currentAssets
                    .filter { !vaultManager.tier0File(it.sha256).exists() }
                    .take(80)
                if (missingT0.isNotEmpty()) {
                    _syncMessage.value = "Caching ${missingT0.size} micro-thumbnails…"
                    for (a in missingT0) {
                        val bytes = syncClient.downloadTier0(settings.hubUrl, a.sha256)
                        if (bytes != null && bytes.isNotEmpty()) {
                            runCatching { vaultManager.tier0File(a.sha256).writeBytes(bytes) }
                        }
                    }
                }

                // 5. Reconcile Offline Favorites Vault (Tier-1 2048px or Tier-2 Original + Gallery mirror)
                _syncMessage.value = "Pinning offline favorites…"
                val pinned = vaultManager.reconcile(syncClient, settings, allowNetwork = true)

                db.setSyncValue(FolioDatabase.KEY_LAST_SYNC_AT, System.currentTimeMillis().toString())
                reloadLocalState()
                _syncMessage.value = "Synced · ${_stats.value.totalAssets} photos · $pinned vault updates"
            } catch (t: Throwable) {
                _syncMessage.value = "Sync error · ${t.message ?: t.javaClass.simpleName}"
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
            reloadLocalState()
        }
    }

    fun triggerDcimBackupNow() {
        val req = OneTimeWorkRequestBuilder<DcimBackupWorker>().build()
        WorkManager.getInstance(appContext).enqueueUniqueWork(
            ONESHOT_DCIM_WORK,
            ExistingWorkPolicy.REPLACE,
            req,
        )
        _syncMessage.value = "Scanning DCIM/Camera in background…"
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

        @Volatile
        private var instance: FolioRepository? = null

        fun get(context: Context): FolioRepository =
            instance ?: synchronized(this) {
                instance ?: FolioRepository(context.applicationContext).also { instance = it }
            }
    }
}
