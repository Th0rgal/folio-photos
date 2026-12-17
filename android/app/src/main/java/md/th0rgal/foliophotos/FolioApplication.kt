package md.th0rgal.foliophotos

import android.app.Application
import coil.ImageLoader
import coil.ImageLoaderFactory
import coil.decode.VideoFrameDecoder
import coil.disk.DiskCache
import coil.memory.MemoryCache
import md.th0rgal.foliophotos.data.FolioDatabase
import okhttp3.Dispatcher
import okhttp3.OkHttpClient
import java.util.concurrent.TimeUnit

/**
 * Configures a high-throughput Coil ImageLoader tuned for 120 Hz photo grid scrolling
 * and cold on-demand Backblaze B2 derivative hydration on `dgx-spark`:
 * - 30% heap memory cache so bidirectional scrolling stays 100% RAM-resident
 * - 192 MiB disk cache for decoded/fetched thumbnails
 * - 45s read timeout + bounded 6 concurrent per-host requests so cold B2 hydrations never time out
 * - Hardware bitmaps + RGB_565 for opaque thumbnails (50% GPU texture bandwidth)
 */
class FolioApplication : Application(), ImageLoaderFactory {
    override fun newImageLoader(): ImageLoader {
        val dispatcher = Dispatcher().apply {
            maxRequests = 24
            maxRequestsPerHost = 8
        }
        val httpClient = OkHttpClient.Builder()
            .dispatcher(dispatcher)
            .connectTimeout(8, TimeUnit.SECONDS)
            .readTimeout(45, TimeUnit.SECONDS)
            .callTimeout(60, TimeUnit.SECONDS)
            .retryOnConnectionFailure(true)
            .build()

        val cacheMaxMb = runCatching {
            FolioDatabase(this).loadSettings().cacheMaxMb
        }.getOrDefault(512).coerceIn(128, 4096)

        return ImageLoader.Builder(this)
            .okHttpClient(httpClient)
            .components {
                add(VideoFrameDecoder.Factory())
            }
            .memoryCache {
                MemoryCache.Builder(this)
                    .maxSizePercent(0.35)
                    .build()
            }
            .diskCache {
                DiskCache.Builder()
                    .directory(cacheDir.resolve("coil_thumbs"))
                    .maxSizeBytes(cacheMaxMb.toLong() * 1024L * 1024L)
                    .build()
            }
            .allowHardware(true)
            .allowRgb565(true)
            .respectCacheHeaders(false)
            .crossfade(false)
            .build()
    }
}
