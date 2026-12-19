package md.th0rgal.foliophotos.data

import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Test

class FolioVideoAndSyncTest {

    @Test
    fun videoExtensionsAndMimeTypes() {
        assertTrue(PhotoAsset.isSupportedVideoExt("mp4"))
        assertTrue(PhotoAsset.isSupportedVideoExt(".MOV"))
        assertTrue(PhotoAsset.isSupportedVideoExt("webm"))
        assertTrue(PhotoAsset.isSupportedVideoExt("mkv"))
        assertFalse(PhotoAsset.isSupportedVideoExt("jpg"))
        assertFalse(PhotoAsset.isSupportedVideoExt("raf"))

        assertEquals("video/mp4", PhotoAsset.mediaMimeType("mp4"))
        assertEquals("video/quicktime", PhotoAsset.mediaMimeType("MOV"))
        assertEquals("video/webm", PhotoAsset.mediaMimeType("webm"))
        assertEquals("image/jpeg", PhotoAsset.mediaMimeType("jpg"))
    }

    @Test
    fun formatDurationClockTabular() {
        assertEquals("0:00", PhotoAsset.formatDurationClock(0L))
        assertEquals("0:24", PhotoAsset.formatDurationClock(24_120L))
        assertEquals("1:05", PhotoAsset.formatDurationClock(64_800L))
        assertEquals("1:02:09", PhotoAsset.formatDurationClock(3_729_000L))
    }

    @Test
    fun classifyVideoCaptureSources() {
        assertEquals(
            PhotoSource.PHONE,
            PhotoSource.classify(
                cameraMake = null,
                cameraModel = null,
                relativePath = "DCIM/Camera/",
                displayName = "VID_20261124_201512.mp4",
                ext = "mp4",
            ),
        )
        assertEquals(
            PhotoSource.PHONE,
            PhotoSource.classify(
                cameraMake = null,
                cameraModel = null,
                relativePath = "Movies/Camera/",
                displayName = "clip.mp4",
                ext = "mp4",
            ),
        )
        assertEquals(
            PhotoSource.CANON,
            PhotoSource.classify(
                cameraMake = null,
                cameraModel = null,
                relativePath = "",
                displayName = "MVI_0419.MOV",
                ext = "mov",
            ),
        )
        assertEquals(
            PhotoSource.FUJI,
            PhotoSource.classify(
                cameraMake = "FUJIFILM",
                cameraModel = "X100VI",
                relativePath = "Movies/",
                displayName = "DSCF4708.MOV",
                ext = "mov",
            ),
        )
        assertEquals(
            PhotoSource.SCREENSHOT,
            PhotoSource.classify(
                cameraMake = null,
                cameraModel = null,
                relativePath = "Movies/Screenrecords/",
                displayName = "Screen_recording_20261201_101500.mp4",
                ext = "mp4",
            ),
        )
    }

    @Test
    fun hubJsonParsesVideoAndBackfillsLegacyVideoExt() {
        val explicitJson = JSONObject()
            .put("sha256", "a".repeat(64))
            .put("stem", "VID_20261124_Gion")
            .put("ext", "mp4")
            .put("source", "phone")
            .put("media_kind", "video")
            .put("duration_ms", 24_000L)
            .put("width", 3840)
            .put("height", 2160)
        val explicit = PhotoAsset.fromHubJson(explicitJson)
        assertTrue(explicit.isVideo)
        assertEquals("video", explicit.mediaKind)
        assertEquals(24_000L, explicit.durationMs)
        assertEquals("0:24", explicit.formattedDuration)
        assertEquals("video/mp4", explicit.mimeType)

        val legacyJson = JSONObject()
            .put("sha256", "b".repeat(64))
            .put("stem", "DSCF4708")
            .put("ext", "mov")
            .put("source", "fuji")
        val legacy = PhotoAsset.fromHubJson(legacyJson)
        assertTrue(legacy.isVideo)
        assertEquals("video", legacy.mediaKind)
        assertEquals("video/quicktime", legacy.mimeType)
    }

    @Test
    fun crdtFavoriteAndPinOriginalRoundTripOnVideo() {
        val clock = HlcClock("razr-60-ultra")
        val sha = "c".repeat(64)
        val favOp = SyncOp(clock.tick(1_700_000_000_000L), sha, OpKind.SetFavorite(true))
        val pinOp = SyncOp(clock.tick(1_700_000_000_001L), sha, OpKind.SetPinOriginal(true))

        val parsedFav = SyncOp.fromJson(favOp.toJson())
        val parsedPin = SyncOp.fromJson(pinOp.toJson())
        assertNotNull(parsedFav)
        assertNotNull(parsedPin)

        val recipe = EditRecipe()
        assertTrue(recipe.apply(parsedFav!!))
        assertTrue(recipe.apply(parsedPin!!))
        assertTrue(recipe.favorite)
        assertTrue(recipe.pinOriginal)
    }

    @Test
    fun batchShareMimeTypeResolution() {
        val photo1 = PhotoAsset(sha256 = "1".repeat(64), stem = "DSCF0001", ext = "jpg", source = PhotoSource.FUJI, mediaKind = "photo")
        val photo2 = PhotoAsset(sha256 = "2".repeat(64), stem = "DSCF0002", ext = "png", source = PhotoSource.PHONE, mediaKind = "photo")
        val video1 = PhotoAsset(sha256 = "3".repeat(64), stem = "VID_0001", ext = "mp4", source = PhotoSource.PHONE, mediaKind = "video")
        val video2 = PhotoAsset(sha256 = "4".repeat(64), stem = "DSCF0003", ext = "mov", source = PhotoSource.FUJI, mediaKind = "video")

        assertEquals("*/*", FolioRepository.resolveBatchShareMimeType(emptyList()))
        assertEquals("image/jpeg", FolioRepository.resolveBatchShareMimeType(listOf(photo1)))
        assertEquals("video/mp4", FolioRepository.resolveBatchShareMimeType(listOf(video1)))
        assertEquals("image/*", FolioRepository.resolveBatchShareMimeType(listOf(photo1, photo2)))
        assertEquals("video/*", FolioRepository.resolveBatchShareMimeType(listOf(video1, video2)))
        assertEquals("*/*", FolioRepository.resolveBatchShareMimeType(listOf(photo1, video1)))
    }
}
