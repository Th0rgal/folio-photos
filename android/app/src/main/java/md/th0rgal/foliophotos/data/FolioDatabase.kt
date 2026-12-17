package md.th0rgal.foliophotos.data

import android.content.ContentValues
import android.content.Context
import android.database.Cursor
import android.database.sqlite.SQLiteDatabase
import android.database.sqlite.SQLiteOpenHelper
import org.json.JSONObject

class FolioDatabase(context: Context) : SQLiteOpenHelper(
    context.applicationContext,
    DB_NAME,
    null,
    DB_VERSION,
) {
    override fun onConfigure(db: SQLiteDatabase) {
        super.onConfigure(db)
        db.enableWriteAheadLogging()
    }

    override fun onCreate(db: SQLiteDatabase) {
        db.execSQL(
            """
            CREATE TABLE IF NOT EXISTS assets (
                sha256 TEXT PRIMARY KEY,
                stem TEXT NOT NULL,
                ext TEXT NOT NULL,
                source TEXT NOT NULL,
                b2_original_key TEXT NOT NULL DEFAULT '',
                local_path TEXT,
                size_bytes INTEGER NOT NULL DEFAULT 0,
                width INTEGER NOT NULL DEFAULT 0,
                height INTEGER NOT NULL DEFAULT 0,
                captured_at INTEGER NOT NULL DEFAULT 0,
                month_key TEXT NOT NULL DEFAULT '1970-01',
                camera_make TEXT,
                camera_model TEXT,
                focal_length_mm REAL,
                aperture REAL,
                shutter TEXT,
                iso INTEGER,
                recipe_film TEXT,
                recipe_json TEXT,
                stack_id TEXT,
                has_raw_pair INTEGER NOT NULL DEFAULT 0,
                tier0_ready INTEGER NOT NULL DEFAULT 0,
                tier1_ready INTEGER NOT NULL DEFAULT 0,
                archived_b2 INTEGER NOT NULL DEFAULT 0,
                gps_lat REAL,
                gps_lon REAL,
                media_kind TEXT NOT NULL DEFAULT 'photo',
                duration_ms INTEGER NOT NULL DEFAULT 0
            )
            """.trimIndent(),
        )
        db.execSQL("CREATE INDEX IF NOT EXISTS idx_assets_captured ON assets(captured_at DESC)")
        db.execSQL("CREATE INDEX IF NOT EXISTS idx_assets_source ON assets(source, captured_at DESC)")
        db.execSQL("CREATE INDEX IF NOT EXISTS idx_assets_month ON assets(month_key, captured_at DESC)")

        db.execSQL(
            """
            CREATE TABLE IF NOT EXISTS crdt_ops (
                op_id TEXT PRIMARY KEY,
                hlc TEXT NOT NULL,
                device_id TEXT NOT NULL,
                asset_sha TEXT NOT NULL,
                op_json TEXT NOT NULL,
                synced_hub INTEGER NOT NULL DEFAULT 0
            )
            """.trimIndent(),
        )
        db.execSQL("CREATE INDEX IF NOT EXISTS idx_crdt_ops_hlc ON crdt_ops(hlc ASC)")
        db.execSQL("CREATE INDEX IF NOT EXISTS idx_crdt_ops_synced ON crdt_ops(synced_hub, hlc ASC)")

        db.execSQL(
            """
            CREATE TABLE IF NOT EXISTS asset_edits (
                asset_sha TEXT PRIMARY KEY,
                favorite INTEGER NOT NULL DEFAULT 0,
                rotate_cw INTEGER NOT NULL DEFAULT 0,
                crop_json TEXT,
                hidden INTEGER NOT NULL DEFAULT 0,
                pin_original INTEGER NOT NULL DEFAULT 0,
                caption TEXT,
                tags_json TEXT NOT NULL DEFAULT '[]',
                albums_json TEXT NOT NULL DEFAULT '[]',
                state_json TEXT NOT NULL
            )
            """.trimIndent(),
        )
        db.execSQL("CREATE INDEX IF NOT EXISTS idx_asset_edits_fav ON asset_edits(favorite)")

        db.execSQL(
            """
            CREATE TABLE IF NOT EXISTS favorites_vault (
                asset_sha TEXT PRIMARY KEY,
                tier TEXT NOT NULL,
                local_path TEXT NOT NULL,
                size_bytes INTEGER NOT NULL DEFAULT 0,
                updated_at INTEGER NOT NULL DEFAULT 0,
                edit_signature TEXT NOT NULL DEFAULT '',
                gallery_uri TEXT
            )
            """.trimIndent(),
        )

        db.execSQL(
            """
            CREATE TABLE IF NOT EXISTS dcim_uploads (
                sha256 TEXT PRIMARY KEY,
                media_store_id INTEGER NOT NULL DEFAULT 0,
                display_name TEXT NOT NULL DEFAULT '',
                uploaded_at INTEGER NOT NULL DEFAULT 0
            )
            """.trimIndent(),
        )

        db.execSQL(
            """
            CREATE TABLE IF NOT EXISTS local_media_map (
                media_store_id INTEGER PRIMARY KEY,
                sha256 TEXT NOT NULL,
                size_bytes INTEGER NOT NULL DEFAULT 0,
                date_modified INTEGER NOT NULL DEFAULT 0,
                content_uri TEXT NOT NULL
            )
            """.trimIndent(),
        )
        db.execSQL("CREATE INDEX IF NOT EXISTS idx_local_media_sha ON local_media_map(sha256)")

        db.execSQL(
            """
            CREATE TABLE IF NOT EXISTS sync_state (
                key TEXT PRIMARY KEY,
                value TEXT NOT NULL
            )
            """.trimIndent(),
        )
    }

    override fun onUpgrade(db: SQLiteDatabase, oldVersion: Int, newVersion: Int) {
        onCreate(db)
        if (oldVersion < 3) {
            runCatching { db.execSQL("ALTER TABLE assets ADD COLUMN gps_lat REAL") }
            runCatching { db.execSQL("ALTER TABLE assets ADD COLUMN gps_lon REAL") }
        }
        if (oldVersion < 4) {
            runCatching { db.execSQL("ALTER TABLE assets ADD COLUMN media_kind TEXT NOT NULL DEFAULT 'photo'") }
            runCatching { db.execSQL("ALTER TABLE assets ADD COLUMN duration_ms INTEGER NOT NULL DEFAULT 0") }
            runCatching {
                db.execSQL(
                    "UPDATE assets SET media_kind = 'video' WHERE LOWER(ext) IN ('mp4','mov','m4v','webm','mkv','avi','3gp','mts')",
                )
            }
        }
    }

    @Synchronized
    fun upsertAssets(assets: List<PhotoAsset>) {
        if (assets.isEmpty()) return
        val db = writableDatabase
        db.beginTransaction()
        try {
            for (a in assets) {
                upsertAssetInternal(db, a)
            }
            db.setTransactionSuccessful()
        } finally {
            db.endTransaction()
        }
    }

    @Synchronized
    fun upsertAsset(asset: PhotoAsset) {
        val db = writableDatabase
        db.beginTransaction()
        try {
            upsertAssetInternal(db, asset)
            db.setTransactionSuccessful()
        } finally {
            db.endTransaction()
        }
    }

    private fun upsertAssetInternal(db: SQLiteDatabase, a: PhotoAsset) {
        db.execSQL(
            """
            INSERT INTO assets (
                sha256, stem, ext, source, b2_original_key, local_path, size_bytes,
                width, height, captured_at, month_key, camera_make, camera_model,
                focal_length_mm, aperture, shutter, iso, recipe_film, recipe_json,
                stack_id, has_raw_pair, tier0_ready, tier1_ready, archived_b2,
                gps_lat, gps_lon, media_kind, duration_ms
            ) VALUES (
                ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?
            )
            ON CONFLICT(sha256) DO UPDATE SET
                source = CASE
                    WHEN excluded.source != 'other' AND (
                        assets.source IN ('other', 'local', 'icloud', 'google')
                        OR excluded.source IN ('fuji', 'canon', 'screenshot')
                    ) THEN excluded.source
                    WHEN assets.source IN ('local', 'icloud', 'google') THEN excluded.source
                    ELSE assets.source
                END,
                local_path = COALESCE(excluded.local_path, assets.local_path),
                b2_original_key = CASE WHEN excluded.b2_original_key != '' THEN excluded.b2_original_key ELSE assets.b2_original_key END,
                size_bytes = CASE WHEN excluded.size_bytes > 0 THEN excluded.size_bytes ELSE assets.size_bytes END,
                width = CASE WHEN excluded.width > 0 THEN excluded.width ELSE assets.width END,
                height = CASE WHEN excluded.height > 0 THEN excluded.height ELSE assets.height END,
                captured_at = CASE WHEN excluded.captured_at > 0 THEN excluded.captured_at ELSE assets.captured_at END,
                month_key = CASE WHEN excluded.month_key != '1970-01' THEN excluded.month_key ELSE assets.month_key END,
                camera_make = COALESCE(excluded.camera_make, assets.camera_make),
                camera_model = COALESCE(excluded.camera_model, assets.camera_model),
                focal_length_mm = COALESCE(excluded.focal_length_mm, assets.focal_length_mm),
                aperture = COALESCE(excluded.aperture, assets.aperture),
                shutter = COALESCE(excluded.shutter, assets.shutter),
                iso = COALESCE(excluded.iso, assets.iso),
                recipe_film = COALESCE(excluded.recipe_film, assets.recipe_film),
                recipe_json = COALESCE(excluded.recipe_json, assets.recipe_json),
                stack_id = COALESCE(excluded.stack_id, assets.stack_id),
                has_raw_pair = MAX(assets.has_raw_pair, excluded.has_raw_pair),
                tier0_ready = MAX(assets.tier0_ready, excluded.tier0_ready),
                tier1_ready = MAX(assets.tier1_ready, excluded.tier1_ready),
                archived_b2 = MAX(assets.archived_b2, excluded.archived_b2),
                gps_lat = COALESCE(excluded.gps_lat, assets.gps_lat),
                gps_lon = COALESCE(excluded.gps_lon, assets.gps_lon),
                media_kind = CASE WHEN excluded.media_kind = 'video' OR assets.media_kind = 'video' THEN 'video' ELSE 'photo' END,
                duration_ms = CASE WHEN excluded.duration_ms > 0 THEN excluded.duration_ms ELSE assets.duration_ms END
            """.trimIndent(),
            arrayOf<Any?>(
                a.sha256,
                a.stem,
                a.ext,
                a.source.wireName,
                a.b2OriginalKey,
                a.localPath,
                a.sizeBytes,
                a.width,
                a.height,
                a.capturedAt,
                a.monthKey,
                a.cameraMake,
                a.cameraModel,
                a.focalLengthMm,
                a.aperture,
                a.shutter,
                a.iso,
                a.recipeFilm,
                a.recipe?.toJson()?.toString(),
                a.stackId,
                if (a.hasRawPair) 1 else 0,
                if (a.tier0Ready) 1 else 0,
                if (a.tier1Ready) 1 else 0,
                if (a.archivedB2) 1 else 0,
                a.gpsLat,
                a.gpsLon,
                if (a.isVideo) "video" else "photo",
                a.durationMs,
            ),
        )

        // Seed materialized edit state from hub snapshot only if no local CRDT edit state exists yet
        val hasEditRow = querySingleInt(
            db,
            "SELECT COUNT(*) FROM asset_edits WHERE asset_sha = ?",
            arrayOf(a.sha256),
        ) > 0
        if (!hasEditRow && (a.favorite || a.rotateCw != 0 || a.crop != null || a.tags.isNotEmpty() || a.pinOriginal || a.hidden || a.caption != null)) {
            val seed = EditRecipe(
                favorite = a.favorite,
                rotateCw = a.rotateCw,
                crop = a.crop,
                hidden = a.hidden,
                pinOriginal = a.pinOriginal,
                caption = a.caption,
            )
            a.tags.forEach { t -> seed.tagAdds[SyncOp.normalizeLabel(t)] = Hlc.ZERO }
            a.albums.forEach { alb -> seed.albumAdds[alb.trim()] = Hlc.ZERO }
            saveEditStateInternal(db, a.sha256, seed)
        }
    }

    @Synchronized
    fun applyOps(ops: List<SyncOp>, syncedHub: Boolean): Int {
        if (ops.isEmpty()) return 0
        val db = writableDatabase
        var inserted = 0
        db.beginTransaction()
        try {
            for (op in ops) {
                val cv = ContentValues().apply {
                    put("op_id", op.opId())
                    put("hlc", op.hlc.canonicalString())
                    put("device_id", op.hlc.deviceId)
                    put("asset_sha", op.asset)
                    put("op_json", op.toJson().toString())
                    put("synced_hub", if (syncedHub) 1 else 0)
                }
                val rowId = db.insertWithOnConflict("crdt_ops", null, cv, SQLiteDatabase.CONFLICT_IGNORE)
                if (rowId != -1L) {
                    inserted++
                }
                val state = loadEditStateInternal(db, op.asset)
                if (state.apply(op) || rowId != -1L) {
                    saveEditStateInternal(db, op.asset, state)
                }
            }
            db.setTransactionSuccessful()
        } finally {
            db.endTransaction()
        }
        return inserted
    }

    private fun loadEditStateInternal(db: SQLiteDatabase, assetSha: String): EditRecipe {
        val raw = querySingleString(
            db,
            "SELECT state_json FROM asset_edits WHERE asset_sha = ?",
            arrayOf(assetSha),
        )
        return EditRecipe.fromJsonString(raw)
    }

    private fun saveEditStateInternal(db: SQLiteDatabase, assetSha: String, state: EditRecipe) {
        val cv = ContentValues().apply {
            put("asset_sha", assetSha)
            put("favorite", if (state.favorite) 1 else 0)
            put("rotate_cw", state.rotateCw)
            put("crop_json", state.crop?.toJson()?.toString())
            put("hidden", if (state.hidden) 1 else 0)
            put("pin_original", if (state.pinOriginal) 1 else 0)
            put("caption", state.caption)
            put("tags_json", listToJsonString(state.activeTags()))
            put("albums_json", listToJsonString(state.activeAlbums()))
            put("state_json", state.toJsonString())
        }
        db.insertWithOnConflict("asset_edits", null, cv, SQLiteDatabase.CONFLICT_REPLACE)
    }

    @Synchronized
    fun listAssets(includeHidden: Boolean = false): List<PhotoAsset> {
        val db = readableDatabase
        val where = if (includeHidden) "" else "WHERE COALESCE(e.hidden, 0) = 0"
        val sql = "$ASSET_SELECT_SQL $where ORDER BY a.captured_at DESC, a.stem DESC"
        val out = mutableListOf<PhotoAsset>()
        db.rawQuery(sql, null).use { c ->
            while (c.moveToNext()) {
                out.add(readAssetRow(c))
            }
        }
        return out
    }

    @Synchronized
    fun listTrashedAssets(): List<PhotoAsset> {
        val db = readableDatabase
        val sql = "$ASSET_SELECT_SQL WHERE COALESCE(e.hidden, 0) = 1 ORDER BY a.captured_at DESC, a.stem DESC"
        val out = mutableListOf<PhotoAsset>()
        db.rawQuery(sql, null).use { c ->
            while (c.moveToNext()) {
                out.add(readAssetRow(c))
            }
        }
        return out
    }

    /**
     * Returns asset SHA-256s currently in Trash (`hidden = 1`) whose CRDT `hidden_hlc.wall_ms`
     * is older than `cutoffWallMs` (e.g. 30 days ago).
     */
    @Synchronized
    fun findExpiredTrashShas(cutoffWallMs: Long): List<String> {
        val out = mutableListOf<String>()
        readableDatabase.rawQuery(
            "SELECT asset_sha, state_json FROM asset_edits WHERE hidden = 1",
            null,
        ).use { c ->
            while (c.moveToNext()) {
                val sha = c.getString(0)
                val stateJson = if (c.isNull(1)) null else c.getString(1)
                val hiddenAt = EditRecipe.fromJsonString(stateJson).hiddenHlc?.wallMs ?: 0L
                if (hiddenAt in 1L..cutoffWallMs) {
                    out.add(sha)
                }
            }
        }
        return out
    }

    @Synchronized
    fun permanentlyDeleteAssets(shas: Collection<String>) {
        if (shas.isEmpty()) return
        val db = writableDatabase
        db.beginTransaction()
        try {
            for (sha in shas) {
                val args = arrayOf(sha)
                db.delete("assets", "sha256 = ?", args)
                db.delete("asset_edits", "asset_sha = ?", args)
                db.delete("favorites_vault", "asset_sha = ?", args)
                db.delete("dcim_uploads", "sha256 = ?", args)
                db.delete("local_media_map", "sha256 = ?", args)
            }
            db.setTransactionSuccessful()
        } finally {
            db.endTransaction()
        }
    }

    @Synchronized
    fun getAsset(sha256: String): PhotoAsset? {
        val db = readableDatabase
        db.rawQuery("$ASSET_SELECT_SQL WHERE a.sha256 = ?", arrayOf(sha256)).use { c ->
            return if (c.moveToFirst()) readAssetRow(c) else null
        }
    }

    @Synchronized
    fun listFavorites(): List<PhotoAsset> {
        val db = readableDatabase
        val sql = "$ASSET_SELECT_SQL WHERE COALESCE(e.favorite, 0) = 1 AND COALESCE(e.hidden, 0) = 0 ORDER BY a.captured_at DESC"
        val out = mutableListOf<PhotoAsset>()
        db.rawQuery(sql, null).use { c ->
            while (c.moveToNext()) {
                out.add(readAssetRow(c))
            }
        }
        return out
    }

    @Synchronized
    fun unsyncedOps(limit: Int = 2000): List<Pair<String, SyncOp>> {
        val db = readableDatabase
        val out = mutableListOf<Pair<String, SyncOp>>()
        db.rawQuery(
            "SELECT op_id, op_json FROM crdt_ops WHERE synced_hub = 0 ORDER BY hlc ASC LIMIT ?",
            arrayOf(limit.toString()),
        ).use { c ->
            while (c.moveToNext()) {
                val id = c.getString(0)
                val op = try {
                    SyncOp.fromJson(JSONObject(c.getString(1)))
                } catch (_: Throwable) {
                    null
                }
                if (op != null) out.add(id to op)
            }
        }
        return out
    }

    @Synchronized
    fun markOpsSynced(opIds: List<String>) {
        if (opIds.isEmpty()) return
        val db = writableDatabase
        db.beginTransaction()
        try {
            val cv = ContentValues().apply { put("synced_hub", 1) }
            for (id in opIds) {
                db.update("crdt_ops", cv, "op_id = ?", arrayOf(id))
            }
            db.setTransactionSuccessful()
        } finally {
            db.endTransaction()
        }
    }

    @Synchronized
    fun latestHlc(): Hlc {
        val raw = querySingleString(readableDatabase, "SELECT COALESCE(MAX(hlc), '') FROM crdt_ops", null)
        return raw?.takeIf { it.isNotBlank() }?.let { Hlc.parseCanonical(it) } ?: Hlc.ZERO
    }

    @Synchronized
    fun setVaultEntry(entry: VaultEntry) {
        val cv = ContentValues().apply {
            put("asset_sha", entry.assetSha)
            put("tier", entry.tier)
            put("local_path", entry.localPath)
            put("size_bytes", entry.sizeBytes)
            put("updated_at", entry.updatedAt)
            put("edit_signature", entry.editSignature)
            put("gallery_uri", entry.galleryUri)
        }
        writableDatabase.insertWithOnConflict("favorites_vault", null, cv, SQLiteDatabase.CONFLICT_REPLACE)
    }

    @Synchronized
    fun getVaultEntry(sha256: String): VaultEntry? {
        readableDatabase.rawQuery(
            "SELECT asset_sha, tier, local_path, size_bytes, updated_at, edit_signature, gallery_uri FROM favorites_vault WHERE asset_sha = ?",
            arrayOf(sha256),
        ).use { c ->
            return if (c.moveToFirst()) readVaultRow(c) else null
        }
    }

    @Synchronized
    fun listVaultEntries(): List<VaultEntry> {
        val out = mutableListOf<VaultEntry>()
        readableDatabase.rawQuery(
            "SELECT asset_sha, tier, local_path, size_bytes, updated_at, edit_signature, gallery_uri FROM favorites_vault",
            null,
        ).use { c ->
            while (c.moveToNext()) out.add(readVaultRow(c))
        }
        return out
    }

    @Synchronized
    fun removeVaultEntry(sha256: String): VaultEntry? {
        val existing = getVaultEntry(sha256)
        writableDatabase.delete("favorites_vault", "asset_sha = ?", arrayOf(sha256))
        return existing
    }

    @Synchronized
    fun isDcimUploaded(sha256: String): Boolean {
        val db = readableDatabase
        if (querySingleInt(db, "SELECT COUNT(*) FROM dcim_uploads WHERE sha256 = ?", arrayOf(sha256)) > 0) {
            return true
        }
        return querySingleInt(db, "SELECT COUNT(*) FROM assets WHERE sha256 = ? AND archived_b2 = 1", arrayOf(sha256)) > 0
    }

    @Synchronized
    fun recordDcimUpload(sha256: String, mediaStoreId: Long, displayName: String) {
        val cv = ContentValues().apply {
            put("sha256", sha256)
            put("media_store_id", mediaStoreId)
            put("display_name", displayName)
            put("uploaded_at", System.currentTimeMillis())
        }
        writableDatabase.insertWithOnConflict("dcim_uploads", null, cv, SQLiteDatabase.CONFLICT_REPLACE)
    }

    data class LocalMediaRecord(
        val mediaStoreId: Long,
        val sha256: String,
        val sizeBytes: Long,
        val dateModified: Long,
        val contentUri: String,
    )

    @Synchronized
    fun loadLocalMediaIndex(): Map<Long, LocalMediaRecord> {
        val out = HashMap<Long, LocalMediaRecord>()
        readableDatabase.rawQuery(
            "SELECT media_store_id, sha256, size_bytes, date_modified, content_uri FROM local_media_map",
            null,
        ).use { c ->
            while (c.moveToNext()) {
                val id = c.getLong(0)
                out[id] = LocalMediaRecord(
                    mediaStoreId = id,
                    sha256 = c.getString(1),
                    sizeBytes = c.getLong(2),
                    dateModified = c.getLong(3),
                    contentUri = c.getString(4),
                )
            }
        }
        return out
    }

    @Synchronized
    fun recordLocalMedia(rec: LocalMediaRecord) {
        val cv = ContentValues().apply {
            put("media_store_id", rec.mediaStoreId)
            put("sha256", rec.sha256)
            put("size_bytes", rec.sizeBytes)
            put("date_modified", rec.dateModified)
            put("content_uri", rec.contentUri)
        }
        writableDatabase.insertWithOnConflict("local_media_map", null, cv, SQLiteDatabase.CONFLICT_REPLACE)
    }

    @Synchronized
    fun clearLocalMediaCache() {
        writableDatabase.delete("local_media_map", null, null)
    }

    @Synchronized
    fun updateLocalAssetClassification(
        sha256: String,
        source: PhotoSource,
        cameraMake: String?,
        cameraModel: String?,
        focalLengthMm: Float?,
        aperture: Float?,
        shutter: String?,
        iso: Int?,
        capturedAt: Long,
        monthKey: String,
    ) {
        writableDatabase.execSQL(
            """
            UPDATE assets SET
                source = ?,
                camera_make = ?,
                camera_model = ?,
                focal_length_mm = COALESCE(?, focal_length_mm),
                aperture = COALESCE(?, aperture),
                shutter = COALESCE(?, shutter),
                iso = COALESCE(?, iso),
                captured_at = CASE WHEN ? > 0 THEN ? ELSE captured_at END,
                month_key = CASE WHEN ? != '1970-01' THEN ? ELSE month_key END
            WHERE sha256 = ?
            """.trimIndent(),
            arrayOf<Any?>(
                source.wireName,
                cameraMake,
                cameraModel,
                focalLengthMm,
                aperture,
                shutter,
                iso,
                capturedAt,
                capturedAt,
                monthKey,
                monthKey,
                sha256,
            ),
        )
    }

    @Synchronized
    fun listUnbackedUpLocalAssets(limit: Int = 80): List<PhotoAsset> {
        val sql = """
            $ASSET_SELECT_SQL
            WHERE a.local_path LIKE 'content://%'
              AND a.archived_b2 = 0
              AND a.source != 'screenshot'
              AND a.sha256 NOT IN (SELECT sha256 FROM dcim_uploads)
              AND COALESCE(e.hidden, 0) = 0
            ORDER BY a.captured_at DESC
            LIMIT ?
        """.trimIndent()
        val out = mutableListOf<PhotoAsset>()
        readableDatabase.rawQuery(sql, arrayOf(limit.toString())).use { c ->
            while (c.moveToNext()) out.add(readAssetRow(c))
        }
        return out
    }

    @Synchronized
    fun getSyncValue(key: String): String? =
        querySingleString(readableDatabase, "SELECT value FROM sync_state WHERE key = ?", arrayOf(key))

    @Synchronized
    fun setSyncValue(key: String, value: String) {
        val cv = ContentValues().apply {
            put("key", key)
            put("value", value)
        }
        writableDatabase.insertWithOnConflict("sync_state", null, cv, SQLiteDatabase.CONFLICT_REPLACE)
    }

    @Synchronized
    fun loadSettings(): SyncSettings = SyncSettings(
        hubUrl = getSyncValue(KEY_HUB_URL)
            ?.takeIf { it.isNotBlank() && it != "http://10.88.0.1:8742" }
            ?: "http://10.88.50.30:8742",
        deviceId = getSyncValue(KEY_DEVICE_ID)?.takeIf { it.isNotBlank() } ?: "razr-60-ultra",
        pinOriginalsOnWifi = getSyncValue(KEY_PIN_ORIGINALS_WIFI)?.toBooleanStrictOrNull() ?: false,
        mirrorFavoritesToGallery = getSyncValue(KEY_MIRROR_GALLERY)?.toBooleanStrictOrNull() ?: true,
        autoBackupDcim = getSyncValue(KEY_AUTO_BACKUP_DCIM)?.toBooleanStrictOrNull() ?: true,
        cacheMaxMb = (getSyncValue(KEY_CACHE_MAX_MB)?.toIntOrNull() ?: 512).coerceIn(128, 4096),
        maxCachedPhotos = (getSyncValue(KEY_MAX_CACHED_PHOTOS)?.toIntOrNull() ?: 500).coerceAtLeast(0),
        viewerQuality = ViewerQuality.fromWire(getSyncValue(KEY_VIEWER_QUALITY)),
        autoCacheFavorites = getSyncValue(KEY_AUTO_CACHE_FAVORITES)?.toBooleanStrictOrNull() ?: true,
        keepLocalThumbnails = getSyncValue(KEY_KEEP_LOCAL_THUMBS)?.toBooleanStrictOrNull() ?: true,
        thumbCompression = ThumbCompression.fromWire(getSyncValue(KEY_THUMB_COMPRESSION)),
    )

    @Synchronized
    fun saveSettings(settings: SyncSettings) {
        setSyncValue(KEY_HUB_URL, settings.hubUrl.trim().trimEnd('/'))
        setSyncValue(KEY_DEVICE_ID, settings.deviceId.trim().ifEmpty { "razr-60-ultra" })
        setSyncValue(KEY_PIN_ORIGINALS_WIFI, settings.pinOriginalsOnWifi.toString())
        setSyncValue(KEY_MIRROR_GALLERY, settings.mirrorFavoritesToGallery.toString())
        setSyncValue(KEY_AUTO_BACKUP_DCIM, settings.autoBackupDcim.toString())
        setSyncValue(KEY_CACHE_MAX_MB, settings.cacheMaxMb.coerceIn(128, 4096).toString())
        setSyncValue(KEY_MAX_CACHED_PHOTOS, settings.maxCachedPhotos.coerceAtLeast(0).toString())
        setSyncValue(KEY_VIEWER_QUALITY, settings.viewerQuality.wireName)
        setSyncValue(KEY_AUTO_CACHE_FAVORITES, settings.autoCacheFavorites.toString())
        setSyncValue(KEY_KEEP_LOCAL_THUMBS, settings.keepLocalThumbnails.toString())
        setSyncValue(KEY_THUMB_COMPRESSION, settings.thumbCompression.wireName)
    }

    @Synchronized
    fun computeVaultStats(): VaultStats {
        val db = readableDatabase
        val total = querySingleInt(db, "SELECT COUNT(*) FROM assets a LEFT JOIN asset_edits e ON e.asset_sha = a.sha256 WHERE COALESCE(e.hidden, 0) = 0", null)
        val videos = querySingleInt(db, "SELECT COUNT(*) FROM assets a LEFT JOIN asset_edits e ON e.asset_sha = a.sha256 WHERE COALESCE(e.hidden, 0) = 0 AND a.media_kind = 'video'", null)
        val archived = querySingleInt(db, "SELECT COUNT(*) FROM assets WHERE archived_b2 = 1", null)
        val favs = querySingleInt(db, "SELECT COUNT(*) FROM asset_edits WHERE favorite = 1 AND hidden = 0", null)
        var pinnedCount = 0
        var pinnedBytes = 0L
        db.rawQuery("SELECT COUNT(*), COALESCE(SUM(size_bytes), 0) FROM favorites_vault", null).use { c ->
            if (c.moveToFirst()) {
                pinnedCount = c.getInt(0)
                pinnedBytes = c.getLong(1)
            }
        }
        val pendingOps = querySingleInt(db, "SELECT COUNT(*) FROM crdt_ops WHERE synced_hub = 0", null)
        val dcimCount = querySingleInt(db, "SELECT COUNT(*) FROM dcim_uploads", null)
        val localPhoneCount = querySingleInt(
            db,
            "SELECT COUNT(*) FROM assets WHERE local_path LIKE 'content://%'",
            null,
        )
        val lastHlc = querySingleString(db, "SELECT COALESCE(MAX(hlc), '') FROM crdt_ops", null).orEmpty()
        val lastSyncAt = getSyncValue(KEY_LAST_SYNC_AT)?.toLongOrNull() ?: 0L
        return VaultStats(
            totalAssets = total,
            videos = videos,
            archivedB2 = archived,
            favorites = favs,
            pinnedFavorites = pinnedCount,
            pinnedBytes = pinnedBytes,
            pendingOps = pendingOps,
            dcimUploadedCount = dcimCount,
            localPhoneCount = localPhoneCount,
            lastSyncAt = lastSyncAt,
            lastHlc = lastHlc,
        )
    }

    private fun readVaultRow(c: Cursor): VaultEntry = VaultEntry(
        assetSha = c.getString(0),
        tier = c.getString(1),
        localPath = c.getString(2),
        sizeBytes = c.getLong(3),
        updatedAt = c.getLong(4),
        editSignature = c.getString(5),
        galleryUri = if (c.isNull(6)) null else c.getString(6),
    )

    private fun readAssetRow(c: Cursor): PhotoAsset = PhotoAsset(
        sha256 = c.getString(0),
        stem = c.getString(1),
        ext = c.getString(2),
        source = PhotoSource.fromWire(c.getString(3)),
        b2OriginalKey = c.getString(4),
        localPath = if (c.isNull(5)) null else c.getString(5),
        sizeBytes = c.getLong(6),
        width = c.getInt(7),
        height = c.getInt(8),
        capturedAt = c.getLong(9),
        monthKey = c.getString(10),
        cameraMake = if (c.isNull(11)) null else c.getString(11),
        cameraModel = if (c.isNull(12)) null else c.getString(12),
        focalLengthMm = if (c.isNull(13)) null else c.getFloat(13),
        aperture = if (c.isNull(14)) null else c.getFloat(14),
        shutter = if (c.isNull(15)) null else c.getString(15),
        iso = if (c.isNull(16)) null else c.getInt(16),
        recipeFilm = if (c.isNull(17)) null else c.getString(17),
        recipe = if (c.isNull(18)) null else FujiRecipe.fromJsonString(c.getString(18)),
        stackId = if (c.isNull(19)) null else c.getString(19),
        hasRawPair = c.getInt(20) != 0,
        tier0Ready = c.getInt(21) != 0,
        tier1Ready = c.getInt(22) != 0,
        archivedB2 = c.getInt(23) != 0,
        favorite = c.getInt(24) != 0,
        rotateCw = PhotoAsset.normalizeRotate(c.getInt(25)),
        crop = if (c.isNull(26)) null else CropRect.fromJsonString(c.getString(26)),
        hidden = c.getInt(27) != 0,
        pinOriginal = c.getInt(28) != 0,
        caption = if (c.isNull(29)) null else c.getString(29),
        tags = jsonStringToList(if (c.isNull(30)) null else c.getString(30)),
        albums = jsonStringToList(if (c.isNull(31)) null else c.getString(31)),
        pinnedLocalPath = if (c.isNull(32)) null else c.getString(32),
        pinnedTier = if (c.isNull(33)) null else c.getString(33),
        gpsLat = if (c.isNull(34)) null else c.getDouble(34),
        gpsLon = if (c.isNull(35)) null else c.getDouble(35),
        mediaKind = if (c.isNull(36)) "photo" else c.getString(36),
        durationMs = if (c.isNull(37)) 0L else c.getLong(37),
    )

    private fun querySingleString(db: SQLiteDatabase, sql: String, args: Array<String>?): String? {
        db.rawQuery(sql, args).use { c ->
            return if (c.moveToFirst() && !c.isNull(0)) c.getString(0) else null
        }
    }

    private fun querySingleInt(db: SQLiteDatabase, sql: String, args: Array<String>?): Int {
        db.rawQuery(sql, args).use { c ->
            return if (c.moveToFirst() && !c.isNull(0)) c.getInt(0) else 0
        }
    }

    companion object {
        private const val DB_NAME = "folio_photos.db"
        private const val DB_VERSION = 4

        const val KEY_HUB_URL = "settings.hub_url"
        const val KEY_DEVICE_ID = "settings.device_id"
        const val KEY_PIN_ORIGINALS_WIFI = "settings.pin_originals_wifi"
        const val KEY_MIRROR_GALLERY = "settings.mirror_gallery"
        const val KEY_AUTO_BACKUP_DCIM = "settings.auto_backup_dcim"
        const val KEY_CACHE_MAX_MB = "settings.cache_max_mb"
        const val KEY_MAX_CACHED_PHOTOS = "settings.max_cached_photos"
        const val KEY_VIEWER_QUALITY = "settings.viewer_quality"
        const val KEY_AUTO_CACHE_FAVORITES = "settings.auto_cache_favorites"
        const val KEY_KEEP_LOCAL_THUMBS = "settings.keep_local_thumbs"
        const val KEY_THUMB_COMPRESSION = "settings.thumb_compression"
        const val KEY_REMOTE_HLC_CURSOR = "sync.remote_hlc_cursor"
        const val KEY_LAST_SYNC_AT = "sync.last_sync_at"
        const val KEY_MEDIA_PERM_ASKED = "ui.media_perm_asked"

        private const val ASSET_SELECT_SQL = """
            SELECT
                a.sha256, a.stem, a.ext, a.source, a.b2_original_key, a.local_path,
                a.size_bytes, a.width, a.height, a.captured_at, a.month_key,
                a.camera_make, a.camera_model, a.focal_length_mm, a.aperture, a.shutter, a.iso,
                a.recipe_film, a.recipe_json, a.stack_id, a.has_raw_pair,
                a.tier0_ready, a.tier1_ready, a.archived_b2,
                COALESCE(e.favorite, 0), COALESCE(e.rotate_cw, 0), e.crop_json,
                COALESCE(e.hidden, 0), COALESCE(e.pin_original, 0), e.caption,
                COALESCE(e.tags_json, '[]'), COALESCE(e.albums_json, '[]'),
                v.local_path, v.tier, a.gps_lat, a.gps_lon, a.media_kind, a.duration_ms
            FROM assets a
            LEFT JOIN asset_edits e ON e.asset_sha = a.sha256
            LEFT JOIN favorites_vault v ON v.asset_sha = a.sha256
        """
    }
}
