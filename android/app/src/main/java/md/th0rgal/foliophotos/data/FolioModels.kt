package md.th0rgal.foliophotos.data

import org.json.JSONArray
import org.json.JSONObject
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.TimeZone
import java.util.TreeMap

/**
 * Capture origin / source category of an asset.
 *
 * Strictly separated from cloud storage location: all assets are archived to Backblaze B2
 * (tracked independently by `archivedB2` and `b2OriginalKey`).
 */
enum class PhotoSource(val wireName: String, val label: String) {
    FUJI("fuji", "FUJI"),
    CANON("canon", "CANON"),
    PHONE("phone", "PHONE"),
    SCREENSHOT("screenshot", "LOCAL"),
    OTHER("other", "OTHER");

    companion object {
        private val PHONE_TOKENS = listOf(
            "motorola",
            "moto ",
            "razr",
            "apple",
            "iphone",
            "ipad",
            "google",
            "pixel",
            "samsung",
            "sm-",
            "oneplus",
            "xiaomi",
            "redmi",
            "poco",
            "nothing",
            "huawei",
            "honor",
            "oppo",
            "vivo",
            "realme",
            "fairphone",
            "xperia",
        )

        private val OTHER_CAMERA_TOKENS = listOf(
            "sony",
            "nikon",
            "leica",
            "ricoh",
            "olympus",
            "om digital",
            "panasonic",
            "lumix",
            "hasselblad",
            "pentax",
            "sigma",
        )

        fun fromWire(raw: String?): PhotoSource = when (raw?.trim()?.lowercase(Locale.US)) {
            "fuji", "fujifilm" -> FUJI
            "canon" -> CANON
            "phone", "razr", "android", "dcim", "iphone" -> PHONE
            "screenshot", "screenshots", "screen" -> SCREENSHOT
            else -> OTHER
        }

        /**
         * Authoritative capture-source classifier matching Rust `folio_core::identity::classify_photo_source`.
         * Prefers real EXIF camera make/model over path/caller hints so Fuji or Canon shots saved
         * on the phone are classified as `FUJI`/`CANON` instead of `PHONE`.
         */
        fun classify(
            cameraMake: String?,
            cameraModel: String?,
            relativePath: String?,
            displayName: String,
            ext: String,
            fallbackHint: PhotoSource? = null,
        ): PhotoSource {
            val make = cameraMake?.trim()?.lowercase(Locale.US).orEmpty()
            val model = cameraModel?.trim()?.lowercase(Locale.US).orEmpty()
            val cam = "$make $model".trim()
            if (cam.isNotEmpty()) {
                if (cam.contains("fuji")) return FUJI
                if (cam.contains("canon")) return CANON
                if (PHONE_TOKENS.any { cam.contains(it) }) return PHONE
                if (!cam.contains("xperia") && OTHER_CAMERA_TOKENS.any { cam.contains(it) }) return OTHER
            }

            val cleanExt = ext.trim().trimStart('.').lowercase(Locale.US)
            if (cleanExt == "raf") return FUJI
            if (cleanExt == "cr3" || cleanExt == "cr2" || cleanExt == "crw") return CANON

            val pathLower = relativePath.orEmpty().replace('\\', '/').lowercase(Locale.US)
            val dotIdx = displayName.lastIndexOf('.')
            val stemLower = (if (dotIdx > 0) displayName.substring(0, dotIdx) else displayName)
                .trim()
                .lowercase(Locale.US)

            if (pathLower.contains("screenshot") ||
                pathLower.contains("screen_shot") ||
                pathLower.contains("screen shot") ||
                pathLower.contains("screen_recording") ||
                pathLower.contains("screenrecord") ||
                pathLower.contains("screencast") ||
                pathLower.startsWith("download/") ||
                pathLower.contains("/download/") ||
                pathLower.startsWith("downloads/") ||
                pathLower.contains("/downloads/") ||
                pathLower == "download" ||
                pathLower == "downloads" ||
                stemLower.startsWith("screenshot") ||
                stemLower.startsWith("screen_shot") ||
                stemLower.startsWith("screen shot") ||
                stemLower.startsWith("screen_recording") ||
                stemLower.startsWith("screenrecord") ||
                stemLower.startsWith("screencast") ||
                stemLower.startsWith("capture_") ||
                stemLower.startsWith("grim_") ||
                stemLower.startsWith("hyprshot")
            ) {
                return SCREENSHOT
            }

            if (hasPathToken(pathLower, "fuji") ||
                pathLower.contains("fujifilm") ||
                pathLower.contains("fujix") ||
                pathLower.contains("xapp") ||
                isFujiStem(stemLower)
            ) {
                return FUJI
            }
            if (hasPathToken(pathLower, "canon") ||
                pathLower.contains("100canon") ||
                isCanonVideoStem(stemLower)
            ) {
                return CANON
            }
            if (pathLower.contains("dcim/camera") ||
                pathLower.contains("dcim/opencamera") ||
                pathLower.contains("movies/camera") ||
                hasPathToken(pathLower, "phone") ||
                stemLower.startsWith("pxl_") ||
                stemLower.startsWith("mvimg_") ||
                isPhoneDatedStem(stemLower)
            ) {
                return PHONE
            }

            if (fallbackHint != null && fallbackHint != OTHER) {
                return fallbackHint
            }
            return OTHER
        }

        private fun hasPathToken(pathLower: String, token: String): Boolean =
            pathLower.split('/', '_', '-', ' ').any { it == token }

        private fun isFujiStem(stemLower: String): Boolean {
            val rest = when {
                stemLower.startsWith("dscf") -> stemLower.removePrefix("dscf")
                stemLower.startsWith("_dsf") -> stemLower.removePrefix("_dsf")
                else -> return false
            }
            return rest.firstOrNull()?.isDigit() == true
        }

        private fun isCanonVideoStem(stemLower: String): Boolean {
            if (!stemLower.startsWith("mvi_")) return false
            return stemLower.removePrefix("mvi_").firstOrNull()?.isDigit() == true
        }

        private fun isPhoneDatedStem(stemLower: String): Boolean {
            val rest = when {
                stemLower.startsWith("img_20") -> stemLower.removePrefix("img_20")
                stemLower.startsWith("vid_20") -> stemLower.removePrefix("vid_20")
                else -> return false
            }
            return rest.length >= 6 && rest.take(6).all { it.isDigit() }
        }
    }
}

enum class LibraryFilter(val label: String) {
    ALL("All"),
    VIDEOS("Videos"),
    PHONE("Phone"),
    SCREENSHOT("Local"),
    CAMERA("Camera"),
    OTHER("Other"),
    TRASH("Trash"),
}

enum class FolioTab(val label: String) {
    LIBRARY("Library"),
    FAVORITES("Favorites"),
    VAULT("Settings"),
}

enum class ViewerQuality(val wireName: String, val label: String, val summary: String) {
    DATA_SAVER("saver", "Saver", "Fast 512px preview · minimal bandwidth"),
    BALANCED("balanced", "Balanced", "Sharp 2048px preview · instant loading"),
    HIGH("high", "High", "2048px full-detail decode"),
    ORIGINAL("original", "Original", "Full camera original from hub when available");

    companion object {
        fun fromWire(raw: String?): ViewerQuality =
            entries.firstOrNull { it.wireName.equals(raw?.trim(), ignoreCase = true) } ?: BALANCED
    }
}

enum class ThumbCompression(
    val wireName: String,
    val label: String,
    val maxPx: Int,
    val quality: Int,
    val summary: String,
) {
    COMPACT("compact", "Compact", 256, 58, "WebP ~8 KB/photo · smallest footprint"),
    BALANCED("balanced", "Balanced", 320, 72, "WebP ~14 KB/photo · crisp & tiny"),
    SHARP("sharp", "Sharp", 420, 84, "WebP ~26 KB/photo · high detail");

    companion object {
        fun fromWire(raw: String?): ThumbCompression =
            entries.firstOrNull { it.wireName.equals(raw?.trim(), ignoreCase = true) } ?: BALANCED
    }
}

data class CropRect(
    val x: Float,
    val y: Float,
    val w: Float,
    val h: Float,
) {
    fun clamped(): CropRect? {
        val cx = x.coerceIn(0f, 0.99f)
        val cy = y.coerceIn(0f, 0.99f)
        val cw = w.coerceIn(0.01f, 1f - cx)
        val ch = h.coerceIn(0.01f, 1f - cy)
        if (!cw.isFinite() || !ch.isFinite() || (cx <= 0.001f && cy <= 0.001f && cw >= 0.999f && ch >= 0.999f)) {
            return null
        }
        return CropRect(cx, cy, cw, ch)
    }

    fun toJson(): JSONObject = JSONObject()
        .put("x", x.toDouble())
        .put("y", y.toDouble())
        .put("w", w.toDouble())
        .put("h", h.toDouble())

    fun signature(): String = String.format(Locale.US, "%.4f,%.4f,%.4f,%.4f", x, y, w, h)

    companion object {
        fun fromJson(obj: JSONObject?): CropRect? {
            if (obj == null) return null
            if (!obj.has("x") || !obj.has("y") || !obj.has("w") || !obj.has("h")) return null
            return CropRect(
                x = obj.optDouble("x", 0.0).toFloat(),
                y = obj.optDouble("y", 0.0).toFloat(),
                w = obj.optDouble("w", 1.0).toFloat(),
                h = obj.optDouble("h", 1.0).toFloat(),
            ).clamped()
        }

        fun fromJsonString(raw: String?): CropRect? {
            if (raw.isNullOrBlank()) return null
            return try {
                fromJson(JSONObject(raw))
            } catch (_: Throwable) {
                null
            }
        }
    }
}

data class FujiRecipe(
    val film: String,
    val dynamicRange: String? = null,
    val highlightTone: Int? = null,
    val shadowTone: Int? = null,
    val color: Int? = null,
    val sharpness: Int? = null,
    val grainEffect: String? = null,
) {
    fun toJson(): JSONObject = JSONObject().apply {
        put("film", film)
        dynamicRange?.let { put("dynamic_range", it) }
        highlightTone?.let { put("highlight_tone", it) }
        shadowTone?.let { put("shadow_tone", it) }
        color?.let { put("color", it) }
        sharpness?.let { put("sharpness", it) }
        grainEffect?.let { put("grain_effect", it) }
    }

    companion object {
        fun fromJson(obj: JSONObject?): FujiRecipe? {
            if (obj == null) return null
            val film = obj.optString("film", "").trim()
            if (film.isEmpty()) return null
            return FujiRecipe(
                film = film,
                dynamicRange = obj.optStringOrNull("dynamic_range"),
                highlightTone = obj.optIntOrNull("highlight_tone"),
                shadowTone = obj.optIntOrNull("shadow_tone"),
                color = obj.optIntOrNull("color"),
                sharpness = obj.optIntOrNull("sharpness"),
                grainEffect = obj.optStringOrNull("grain_effect"),
            )
        }

        fun fromJsonString(raw: String?): FujiRecipe? {
            if (raw.isNullOrBlank()) return null
            return try {
                fromJson(JSONObject(raw))
            } catch (_: Throwable) {
                null
            }
        }
    }
}

data class PhotoAsset(
    val sha256: String,
    val stem: String,
    val ext: String,
    val source: PhotoSource,
    val b2OriginalKey: String = "",
    val localPath: String? = null,
    val sizeBytes: Long = 0L,
    val width: Int = 0,
    val height: Int = 0,
    val capturedAt: Long = 0L,
    val monthKey: String = "1970-01",
    val cameraMake: String? = null,
    val cameraModel: String? = null,
    val focalLengthMm: Float? = null,
    val aperture: Float? = null,
    val shutter: String? = null,
    val iso: Int? = null,
    val recipeFilm: String? = null,
    val recipe: FujiRecipe? = null,
    val stackId: String? = null,
    val hasRawPair: Boolean = false,
    val tier0Ready: Boolean = false,
    val tier1Ready: Boolean = false,
    val archivedB2: Boolean = false,
    val favorite: Boolean = false,
    val rotateCw: Int = 0,
    val crop: CropRect? = null,
    val hidden: Boolean = false,
    val pinOriginal: Boolean = false,
    val caption: String? = null,
    val tags: List<String> = emptyList(),
    val albums: List<String> = emptyList(),
    val pinnedLocalPath: String? = null,
    val pinnedTier: String? = null,
    val gpsLat: Double? = null,
    val gpsLon: Double? = null,
    val mediaKind: String = "photo",
    val durationMs: Long = 0L,
) {
    val filename: String get() = if (ext.isBlank()) stem else "$stem.${ext.uppercase(Locale.US)}"

    val isVideo: Boolean
        get() = mediaKind.equals("video", ignoreCase = true) || isSupportedVideoExt(ext)

    val mimeType: String
        get() = mediaMimeType(ext, isVideo)

    val formattedDuration: String
        get() = formatDurationClock(durationMs)

    val editSignature: String
        get() = "r${normalizeRotate(rotateCw)}:${crop?.signature() ?: "none"}"

    val isPinnedOffline: Boolean
        get() = !pinnedLocalPath.isNullOrBlank() && java.io.File(pinnedLocalPath).exists()

    companion object {
        val VIDEO_EXTENSIONS = setOf("mp4", "mov", "m4v", "webm", "mkv", "avi", "3gp", "mts")

        fun isSupportedVideoExt(rawExt: String?): Boolean {
            val clean = rawExt?.trim()?.trimStart('.')?.lowercase(Locale.US) ?: return false
            return clean in VIDEO_EXTENSIONS
        }

        fun mediaMimeType(rawExt: String?, forceVideo: Boolean = false): String {
            return when (rawExt?.trim()?.trimStart('.')?.lowercase(Locale.US)) {
                "mp4", "m4v" -> "video/mp4"
                "mov" -> "video/quicktime"
                "webm" -> "video/webm"
                "mkv" -> "video/x-matroska"
                "avi" -> "video/x-msvideo"
                "3gp" -> "video/3gpp"
                "mts" -> "video/mp2t"
                "png" -> "image/png"
                "webp" -> "image/webp"
                "heic", "heif" -> "image/heic"
                else -> if (forceVideo) "video/mp4" else "image/jpeg"
            }
        }

        fun formatDurationClock(durationMs: Long): String {
            val totalSec = ((durationMs.coerceAtLeast(0L) + 500L) / 1000L)
            val hrs = totalSec / 3600L
            val mins = (totalSec % 3600L) / 60L
            val secs = totalSec % 60L
            return if (hrs > 0L) {
                String.format(Locale.US, "%d:%02d:%02d", hrs, mins, secs)
            } else {
                String.format(Locale.US, "%d:%02d", mins, secs)
            }
        }

        fun normalizeRotate(deg: Int): Int = (((deg % 360) + 360 + 45) / 90 * 90) % 360

        fun fromHubJson(obj: JSONObject): PhotoAsset {
            val tagsArr = obj.optJSONArray("tags")
            val tags = buildList {
                if (tagsArr != null) {
                    for (i in 0 until tagsArr.length()) {
                        val t = tagsArr.optString(i).trim()
                        if (t.isNotEmpty()) add(t)
                    }
                }
            }
            val albumsArr = obj.optJSONArray("albums")
            val albums = buildList {
                if (albumsArr != null) {
                    for (i in 0 until albumsArr.length()) {
                        val a = albumsArr.optString(i).trim()
                        if (a.isNotEmpty()) add(a)
                    }
                }
            }
            val extVal = obj.optString("ext", "jpg")
            val rawKind = obj.optString("media_kind", "").trim().lowercase(Locale.US)
            val resolvedKind = when {
                rawKind == "video" || isSupportedVideoExt(extVal) -> "video"
                else -> "photo"
            }
            return PhotoAsset(
                sha256 = obj.optString("sha256"),
                stem = obj.optString("stem", "IMG"),
                ext = extVal,
                source = PhotoSource.fromWire(obj.optString("source")),
                b2OriginalKey = obj.optString("b2_original_key", ""),
                localPath = obj.optStringOrNull("local_path"),
                sizeBytes = obj.optLong("size_bytes", 0L),
                width = obj.optInt("width", 0),
                height = obj.optInt("height", 0),
                capturedAt = obj.optLong("captured_at", 0L),
                monthKey = obj.optString("month_key", "1970-01"),
                cameraMake = obj.optStringOrNull("camera_make"),
                cameraModel = obj.optStringOrNull("camera_model"),
                focalLengthMm = obj.optFloatOrNull("focal_length_mm"),
                aperture = obj.optFloatOrNull("aperture"),
                shutter = obj.optStringOrNull("shutter"),
                iso = obj.optIntOrNull("iso"),
                recipeFilm = obj.optStringOrNull("recipe_film"),
                recipe = FujiRecipe.fromJson(obj.optJSONObject("recipe")),
                stackId = obj.optStringOrNull("stack_id"),
                hasRawPair = obj.optBoolean("has_raw_pair", false),
                tier0Ready = obj.optBoolean("tier0_ready", false),
                tier1Ready = obj.optBoolean("tier1_ready", false),
                archivedB2 = obj.optBoolean("archived_b2", false),
                favorite = obj.optBoolean("favorite", false),
                rotateCw = normalizeRotate(obj.optInt("rotate_cw", 0)),
                crop = CropRect.fromJson(obj.optJSONObject("crop")),
                hidden = obj.optBoolean("hidden", false),
                pinOriginal = obj.optBoolean("pin_original", false),
                caption = obj.optStringOrNull("caption"),
                tags = tags,
                albums = albums,
                pinnedLocalPath = null,
                pinnedTier = null,
                gpsLat = obj.optDoubleOrNull("gps_lat"),
                gpsLon = obj.optDoubleOrNull("gps_lon"),
                mediaKind = resolvedKind,
                durationMs = obj.optLong("duration_ms", 0L).coerceAtLeast(0L),
            )
        }
    }
}

data class Hlc(
    val wallMs: Long,
    val counter: Int,
    val deviceId: String,
) : Comparable<Hlc> {

    override fun compareTo(other: Hlc): Int {
        val c1 = wallMs.compareTo(other.wallMs)
        if (c1 != 0) return c1
        val c2 = counter.compareTo(other.counter)
        if (c2 != 0) return c2
        return deviceId.compareTo(other.deviceId)
    }

    fun canonicalString(): String {
        val fmt = SimpleDateFormat("yyyy-MM-dd'T'HH:mm:ss.SSS'Z'", Locale.US).apply {
            timeZone = TimeZone.getTimeZone("UTC")
        }
        val ts = fmt.format(Date(wallMs.coerceAtLeast(0L)))
        val hex = String.format(Locale.US, "%04x", counter and 0xFFFF)
        return "$ts-$hex-$deviceId"
    }

    fun toJson(): JSONObject = JSONObject()
        .put("wall_ms", wallMs)
        .put("counter", counter)
        .put("device_id", deviceId)

    companion object {
        val ZERO = Hlc(0L, 0, "")

        fun fromJson(obj: JSONObject): Hlc = Hlc(
            wallMs = obj.optLong("wall_ms", 0L),
            counter = obj.optInt("counter", 0),
            deviceId = obj.optString("device_id", ""),
        )

        fun parseCanonical(raw: String): Hlc? {
            val zIdx = raw.indexOf('Z')
            if (zIdx < 0 || zIdx + 2 >= raw.length) return null
            val tsStr = raw.substring(0, zIdx + 1)
            val rest = raw.substring(zIdx + 2)
            val dashIdx = rest.indexOf('-')
            if (dashIdx <= 0) return null
            val counterStr = rest.substring(0, dashIdx)
            val deviceId = rest.substring(dashIdx + 1)
            val fmt = SimpleDateFormat("yyyy-MM-dd'T'HH:mm:ss.SSS'Z'", Locale.US).apply {
                timeZone = TimeZone.getTimeZone("UTC")
            }
            val parsed = try {
                fmt.parse(tsStr)?.time ?: return null
            } catch (_: Throwable) {
                return null
            }
            val counter = counterStr.toIntOrNull(16) ?: return null
            return Hlc(parsed.coerceAtLeast(0L), counter, deviceId)
        }
    }
}

class HlcClock(
    private var deviceId: String,
    initial: Hlc = Hlc.ZERO,
) {
    private var lastWallMs: Long = initial.wallMs
    private var lastCounter: Int = initial.counter

    @Synchronized
    fun setDeviceId(id: String) {
        if (id.isNotBlank()) deviceId = id.trim()
    }

    @Synchronized
    fun tick(nowMs: Long = System.currentTimeMillis()): Hlc {
        if (nowMs > lastWallMs) {
            lastWallMs = nowMs
            lastCounter = 0
        } else {
            lastCounter = (lastCounter + 1).coerceAtMost(0xFFFF)
        }
        return Hlc(lastWallMs, lastCounter, deviceId)
    }

    @Synchronized
    fun observe(remote: Hlc, nowMs: Long = System.currentTimeMillis()) {
        when {
            nowMs > lastWallMs && nowMs > remote.wallMs -> {
                lastWallMs = nowMs
                lastCounter = 0
            }
            lastWallMs == remote.wallMs -> {
                lastCounter = (maxOf(lastCounter, remote.counter) + 1).coerceAtMost(0xFFFF)
            }
            remote.wallMs > lastWallMs -> {
                lastWallMs = remote.wallMs
                lastCounter = (remote.counter + 1).coerceAtMost(0xFFFF)
            }
            else -> {
                lastCounter = (lastCounter + 1).coerceAtMost(0xFFFF)
            }
        }
    }
}

sealed class OpKind {
    data class SetFavorite(val value: Boolean) : OpKind()
    data class SetEdit(val rotateCw: Int, val crop: CropRect?) : OpKind()
    data class AddTag(val tag: String) : OpKind()
    data class RemoveTag(val tag: String) : OpKind()
    data class AddAlbum(val album: String) : OpKind()
    data class RemoveAlbum(val album: String) : OpKind()
    data class SetHidden(val value: Boolean) : OpKind()
    data class SetPinOriginal(val value: Boolean) : OpKind()
    data class SetCaption(val caption: String?) : OpKind()
}

data class SyncOp(
    val hlc: Hlc,
    val asset: String,
    val kind: OpKind,
) {
    fun opId(): String {
        val prefix = "${hlc.canonicalString()}:$asset"
        return when (kind) {
            is OpKind.SetFavorite -> "$prefix:fav"
            is OpKind.SetEdit -> "$prefix:edit"
            is OpKind.AddTag -> "$prefix:+tag:${normalizeLabel(kind.tag)}"
            is OpKind.RemoveTag -> "$prefix:-tag:${normalizeLabel(kind.tag)}"
            is OpKind.AddAlbum -> "$prefix:+alb:${kind.album.trim()}"
            is OpKind.RemoveAlbum -> "$prefix:-alb:${kind.album.trim()}"
            is OpKind.SetHidden -> "$prefix:hid"
            is OpKind.SetPinOriginal -> "$prefix:pin"
            is OpKind.SetCaption -> "$prefix:cap"
        }
    }

    fun toJson(): JSONObject = JSONObject().apply {
        put("hlc", hlc.toJson())
        put("asset", asset)
        when (kind) {
            is OpKind.SetFavorite -> {
                put("op", "set_favorite")
                put("value", kind.value)
            }
            is OpKind.SetEdit -> {
                put("op", "set_edit")
                put("rotate_cw", PhotoAsset.normalizeRotate(kind.rotateCw))
                put("crop", kind.crop?.clamped()?.toJson() ?: JSONObject.NULL)
            }
            is OpKind.AddTag -> {
                put("op", "add_tag")
                put("tag", kind.tag)
            }
            is OpKind.RemoveTag -> {
                put("op", "remove_tag")
                put("tag", kind.tag)
            }
            is OpKind.AddAlbum -> {
                put("op", "add_album")
                put("album", kind.album)
            }
            is OpKind.RemoveAlbum -> {
                put("op", "remove_album")
                put("album", kind.album)
            }
            is OpKind.SetHidden -> {
                put("op", "set_hidden")
                put("value", kind.value)
            }
            is OpKind.SetPinOriginal -> {
                put("op", "set_pin_original")
                put("value", kind.value)
            }
            is OpKind.SetCaption -> {
                put("op", "set_caption")
                put("caption", kind.caption ?: JSONObject.NULL)
            }
        }
    }

    companion object {
        fun normalizeLabel(s: String): String = s.trim().trimStart('#').lowercase(Locale.US)

        fun fromJson(obj: JSONObject): SyncOp? {
            val hlcObj = obj.optJSONObject("hlc") ?: return null
            val hlc = Hlc.fromJson(hlcObj)
            val asset = obj.optString("asset", "").trim()
            if (asset.isEmpty()) return null
            val kind: OpKind = when (obj.optString("op")) {
                "set_favorite" -> OpKind.SetFavorite(obj.optBoolean("value", false))
                "set_edit" -> OpKind.SetEdit(
                    rotateCw = PhotoAsset.normalizeRotate(obj.optInt("rotate_cw", 0)),
                    crop = CropRect.fromJson(obj.optJSONObject("crop")),
                )
                "add_tag" -> OpKind.AddTag(obj.optString("tag", ""))
                "remove_tag" -> OpKind.RemoveTag(obj.optString("tag", ""))
                "add_album" -> OpKind.AddAlbum(obj.optString("album", ""))
                "remove_album" -> OpKind.RemoveAlbum(obj.optString("album", ""))
                "set_hidden" -> OpKind.SetHidden(obj.optBoolean("value", false))
                "set_pin_original" -> OpKind.SetPinOriginal(obj.optBoolean("value", false))
                "set_caption" -> OpKind.SetCaption(obj.optStringOrNull("caption"))
                else -> return null
            }
            return SyncOp(hlc = hlc, asset = asset, kind = kind)
        }
    }
}

data class EditRecipe(
    var favorite: Boolean = false,
    var favoriteHlc: Hlc? = null,
    var rotateCw: Int = 0,
    var crop: CropRect? = null,
    var editHlc: Hlc? = null,
    var hidden: Boolean = false,
    var hiddenHlc: Hlc? = null,
    var pinOriginal: Boolean = false,
    var pinOriginalHlc: Hlc? = null,
    var caption: String? = null,
    var captionHlc: Hlc? = null,
    val tagAdds: MutableMap<String, Hlc> = TreeMap(),
    val tagRemoves: MutableMap<String, Hlc> = TreeMap(),
    val albumAdds: MutableMap<String, Hlc> = TreeMap(),
    val albumRemoves: MutableMap<String, Hlc> = TreeMap(),
) {
    fun apply(op: SyncOp): Boolean {
        return when (val k = op.kind) {
            is OpKind.SetFavorite -> if (isNewer(op.hlc, favoriteHlc)) {
                favorite = k.value
                favoriteHlc = op.hlc
                true
            } else false

            is OpKind.SetEdit -> if (isNewer(op.hlc, editHlc)) {
                rotateCw = PhotoAsset.normalizeRotate(k.rotateCw)
                crop = k.crop?.clamped()
                editHlc = op.hlc
                true
            } else false

            is OpKind.AddTag -> {
                val norm = SyncOp.normalizeLabel(k.tag)
                if (norm.isEmpty()) false else updateMapMax(tagAdds, norm, op.hlc)
            }

            is OpKind.RemoveTag -> {
                val norm = SyncOp.normalizeLabel(k.tag)
                if (norm.isEmpty()) false else updateMapMax(tagRemoves, norm, op.hlc)
            }

            is OpKind.AddAlbum -> {
                val norm = k.album.trim()
                if (norm.isEmpty()) false else updateMapMax(albumAdds, norm, op.hlc)
            }

            is OpKind.RemoveAlbum -> {
                val norm = k.album.trim()
                if (norm.isEmpty()) false else updateMapMax(albumRemoves, norm, op.hlc)
            }

            is OpKind.SetHidden -> if (isNewer(op.hlc, hiddenHlc)) {
                hidden = k.value
                hiddenHlc = op.hlc
                true
            } else false

            is OpKind.SetPinOriginal -> if (isNewer(op.hlc, pinOriginalHlc)) {
                pinOriginal = k.value
                pinOriginalHlc = op.hlc
                true
            } else false

            is OpKind.SetCaption -> if (isNewer(op.hlc, captionHlc)) {
                caption = k.caption?.trim()?.takeIf { it.isNotEmpty() }
                captionHlc = op.hlc
                true
            } else false
        }
    }

    fun activeTags(): List<String> = tagAdds.entries
        .filter { (k, addTs) ->
            val rem = tagRemoves[k]
            rem == null || addTs >= rem
        }
        .map { it.key }
        .sorted()

    fun activeAlbums(): List<String> = albumAdds.entries
        .filter { (k, addTs) ->
            val rem = albumRemoves[k]
            rem == null || addTs >= rem
        }
        .map { it.key }
        .sorted()

    fun toJsonString(): String = JSONObject().apply {
        put("favorite", favorite)
        favoriteHlc?.let { put("favorite_hlc", it.toJson()) }
        put("rotate_cw", rotateCw)
        crop?.let { put("crop", it.toJson()) }
        editHlc?.let { put("edit_hlc", it.toJson()) }
        put("hidden", hidden)
        hiddenHlc?.let { put("hidden_hlc", it.toJson()) }
        put("pin_original", pinOriginal)
        pinOriginalHlc?.let { put("pin_original_hlc", it.toJson()) }
        caption?.let { put("caption", it) }
        captionHlc?.let { put("caption_hlc", it.toJson()) }
        put("tag_adds", mapToJson(tagAdds))
        put("tag_removes", mapToJson(tagRemoves))
        put("album_adds", mapToJson(albumAdds))
        put("album_removes", mapToJson(albumRemoves))
    }.toString()

    companion object {
        private fun isNewer(incoming: Hlc, current: Hlc?): Boolean =
            current == null || incoming > current

        private fun updateMapMax(map: MutableMap<String, Hlc>, key: String, ts: Hlc): Boolean {
            val cur = map[key]
            if (cur != null && cur >= ts) return false
            map[key] = ts
            return true
        }

        private fun mapToJson(m: Map<String, Hlc>): JSONObject = JSONObject().apply {
            for ((k, v) in m) put(k, v.toJson())
        }

        private fun jsonToMap(obj: JSONObject?): MutableMap<String, Hlc> {
            val out = TreeMap<String, Hlc>()
            if (obj == null) return out
            val keys = obj.keys()
            while (keys.hasNext()) {
                val k = keys.next()
                val h = obj.optJSONObject(k)?.let { Hlc.fromJson(it) } ?: continue
                out[k] = h
            }
            return out
        }

        fun fromJsonString(raw: String?): EditRecipe {
            if (raw.isNullOrBlank()) return EditRecipe()
            return try {
                val o = JSONObject(raw)
                EditRecipe(
                    favorite = o.optBoolean("favorite", false),
                    favoriteHlc = o.optJSONObject("favorite_hlc")?.let { Hlc.fromJson(it) },
                    rotateCw = PhotoAsset.normalizeRotate(o.optInt("rotate_cw", 0)),
                    crop = CropRect.fromJson(o.optJSONObject("crop")),
                    editHlc = o.optJSONObject("edit_hlc")?.let { Hlc.fromJson(it) },
                    hidden = o.optBoolean("hidden", false),
                    hiddenHlc = o.optJSONObject("hidden_hlc")?.let { Hlc.fromJson(it) },
                    pinOriginal = o.optBoolean("pin_original", false),
                    pinOriginalHlc = o.optJSONObject("pin_original_hlc")?.let { Hlc.fromJson(it) },
                    caption = o.optStringOrNull("caption"),
                    captionHlc = o.optJSONObject("caption_hlc")?.let { Hlc.fromJson(it) },
                    tagAdds = jsonToMap(o.optJSONObject("tag_adds")),
                    tagRemoves = jsonToMap(o.optJSONObject("tag_removes")),
                    albumAdds = jsonToMap(o.optJSONObject("album_adds")),
                    albumRemoves = jsonToMap(o.optJSONObject("album_removes")),
                )
            } catch (_: Throwable) {
                EditRecipe()
            }
        }
    }
}

data class VaultEntry(
    val assetSha: String,
    val tier: String,
    val localPath: String,
    val sizeBytes: Long,
    val updatedAt: Long,
    val editSignature: String,
    val galleryUri: String?,
)

data class VaultStats(
    val totalAssets: Int = 0,
    val videos: Int = 0,
    val archivedB2: Int = 0,
    val favorites: Int = 0,
    val pinnedFavorites: Int = 0,
    val pinnedBytes: Long = 0L,
    val pendingOps: Int = 0,
    val dcimUploadedCount: Int = 0,
    val localPhoneCount: Int = 0,
    val lastSyncAt: Long = 0L,
    val lastHlc: String = "",
)

data class SyncSettings(
    val hubUrl: String = "http://10.88.50.30:8742",
    val deviceId: String = "razr-60-ultra",
    val pinOriginalsOnWifi: Boolean = false,
    val mirrorFavoritesToGallery: Boolean = true,
    val autoBackupDcim: Boolean = true,
    val cacheMaxMb: Int = 512,
    val maxCachedPhotos: Int = 500,
    val viewerQuality: ViewerQuality = ViewerQuality.BALANCED,
    val autoCacheFavorites: Boolean = true,
    val keepLocalThumbnails: Boolean = true,
    val thumbCompression: ThumbCompression = ThumbCompression.BALANCED,
)

data class HubHealth(
    val ok: Boolean = false,
    val deviceId: String = "",
    val b2Remote: String = "",
    val hubTotalAssets: Int = 0,
    val hubVideos: Int = 0,
    val hubArchivedB2: Int = 0,
    val hubFavorites: Int = 0,
    val latencyMs: Long = 0L,
    val error: String? = null,
)

internal fun JSONObject.optStringOrNull(key: String): String? {
    if (!has(key) || isNull(key)) return null
    return optString(key, "").trim().takeIf { it.isNotEmpty() }
}

internal fun JSONObject.optIntOrNull(key: String): Int? {
    if (!has(key) || isNull(key)) return null
    return try {
        getInt(key)
    } catch (_: Throwable) {
        null
    }
}

internal fun JSONObject.optFloatOrNull(key: String): Float? {
    if (!has(key) || isNull(key)) return null
    return try {
        getDouble(key).toFloat()
    } catch (_: Throwable) {
        null
    }
}

internal fun JSONObject.optDoubleOrNull(key: String): Double? {
    if (!has(key) || isNull(key)) return null
    return try {
        val v = getDouble(key)
        if (v.isFinite()) v else null
    } catch (_: Throwable) {
        null
    }
}

internal fun listToJsonString(items: List<String>): String {
    val arr = JSONArray()
    items.forEach { arr.put(it) }
    return arr.toString()
}

internal fun jsonStringToList(raw: String?): List<String> {
    if (raw.isNullOrBlank()) return emptyList()
    return try {
        val arr = JSONArray(raw)
        buildList {
            for (i in 0 until arr.length()) {
                val s = arr.optString(i).trim()
                if (s.isNotEmpty()) add(s)
            }
        }
    } catch (_: Throwable) {
        emptyList()
    }
}
