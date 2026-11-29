package md.th0rgal.foliophotos

import android.app.Application
import coil.ImageLoader
import coil.ImageLoaderFactory
import coil.disk.DiskCache
import coil.memory.MemoryCache

/**
 * Configures a high-throughput Coil ImageLoader tuned for 120 Hz photo grid scrolling:
 * - 30% heap memory cache so bidirectional scrolling stays 100% RAM-resident
 * - 192 MiB disk cache for decoded/fetched thumbnails
 * - Hardware bitmaps + RGB_565 for opaque thumbnails (50% GPU texture bandwidth)
 * - No crossfade animation overhead during fast grid flings
 */
class FolioApplication : Application(), ImageLoaderFactory {
    override fun newImageLoader(): ImageLoader {
        return ImageLoader.Builder(this)
            .memoryCache {
                MemoryCache.Builder(this)
                    .maxSizePercent(0.30)
                    .build()
            }
            .diskCache {
                DiskCache.Builder()
                    .directory(cacheDir.resolve("coil_thumbs"))
                    .maxSizeBytes(192L * 1024L * 1024L)
                    .build()
            }
            .allowHardware(true)
            .allowRgb565(true)
            .respectCacheHeaders(false)
            .crossfade(false)
            .build()
    }
}
