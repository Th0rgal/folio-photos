package md.th0rgal.foliophotos.data

import org.json.JSONArray
import org.json.JSONObject
import java.io.BufferedInputStream
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.FileOutputStream
import java.io.InputStream
import java.net.HttpURLConnection
import java.net.URL
import java.net.URLEncoder

/**
 * Zero-bloat HTTP client talking directly to `folio-daemon` on `dgx-spark` over `lean-mesh`.
 */
class FolioSyncClient {

    private fun normalizeBase(hubUrl: String): String = hubUrl.trim().trimEnd('/')

    fun checkHealth(hubUrl: String): HubHealth {
        val base = normalizeBase(hubUrl)
        val started = System.currentTimeMillis()
        return try {
            val conn = openConn("$base/v1/health", "GET", connectMs = 3500, readMs = 5000)
            try {
                val code = conn.responseCode
                val latency = System.currentTimeMillis() - started
                if (code !in 200..299) {
                    return HubHealth(ok = false, latencyMs = latency, error = "HTTP $code")
                }
                val body = readString(conn)
                val json = JSONObject(body)
                val stats = json.optJSONObject("stats")
                HubHealth(
                    ok = json.optBoolean("ok", false),
                    deviceId = json.optString("device_id", "dgx-spark"),
                    b2Remote = json.optString("b2_remote", ""),
                    hubTotalAssets = stats?.optInt("total_assets", 0) ?: 0,
                    hubVideos = stats?.optInt("videos", 0) ?: 0,
                    hubArchivedB2 = stats?.optInt("archived_b2", 0) ?: 0,
                    hubFavorites = stats?.optInt("favorites", 0) ?: 0,
                    latencyMs = latency,
                )
            } finally {
                conn.disconnect()
            }
        } catch (t: Throwable) {
            val friendly = when (t) {
                is java.net.SocketTimeoutException -> "Hub timed out (check lean-mesh)"
                is java.net.ConnectException -> "Hub unreachable (check lean-mesh)"
                is java.net.UnknownHostException -> "Host not found"
                else -> t.message?.take(60) ?: t.javaClass.simpleName
            }
            HubHealth(
                ok = false,
                latencyMs = System.currentTimeMillis() - started,
                error = friendly,
            )
        }
    }

    /**
     * Ask `dgx-spark` hub to index any newly archived Backblaze B2 prefixes (`pictures/fuji`,
     * `pictures/canon`, `canon`, etc.) before pulling the catalog. Safe to ignore on older hubs.
     */
    fun triggerB2Index(hubUrl: String): Boolean {
        val base = normalizeBase(hubUrl)
        return try {
            val conn = openConn("$base/v1/index-b2", "POST", connectMs = 4000, readMs = 25000)
            try {
                conn.doOutput = true
                conn.setFixedLengthStreamingMode(0)
                conn.outputStream.use { }
                conn.responseCode in 200..299
            } finally {
                conn.disconnect()
            }
        } catch (_: Throwable) {
            false
        }
    }

    /**
     * Pull the complete remote asset catalog across all pages so large Backblaze B2 archives
     * (4,000+ Fuji/Canon photos) are never truncated.
     */
    fun fetchAllAssets(
        hubUrl: String,
        pageSize: Int = 1000,
        onPage: ((loaded: Int) -> Unit)? = null,
    ): List<PhotoAsset>? {
        val all = mutableListOf<PhotoAsset>()
        var offset = 0
        while (true) {
            val page = fetchAssets(hubUrl, limit = pageSize, offset = offset) ?: return if (all.isEmpty()) null else all
            all.addAll(page)
            onPage?.invoke(all.size)
            if (page.size < pageSize) break
            offset += page.size
            if (offset >= 100_000) break
        }
        return all
    }

    fun fetchAssets(hubUrl: String, limit: Int = 1500, offset: Int = 0): List<PhotoAsset>? {
        val base = normalizeBase(hubUrl)
        return try {
            val conn = openConn("$base/v1/assets?limit=$limit&offset=$offset", "GET", connectMs = 5000, readMs = 15000)
            try {
                if (conn.responseCode !in 200..299) return null
                val root = JSONObject(readString(conn))
                val arr = root.optJSONArray("assets") ?: return emptyList()
                buildList(arr.length()) {
                    for (i in 0 until arr.length()) {
                        val o = arr.optJSONObject(i) ?: continue
                        val asset = PhotoAsset.fromHubJson(o)
                        if (asset.sha256.isNotBlank()) add(asset)
                    }
                }
            } finally {
                conn.disconnect()
            }
        } catch (_: Throwable) {
            null
        }
    }

    fun pullOps(hubUrl: String, sinceHlc: String): List<SyncOp>? {
        val base = normalizeBase(hubUrl)
        val encoded = URLEncoder.encode(sinceHlc, "UTF-8")
        val url = if (sinceHlc.isBlank()) "$base/v1/ops" else "$base/v1/ops?since=$encoded"
        return try {
            val conn = openConn(url, "GET", connectMs = 5000, readMs = 15000)
            try {
                if (conn.responseCode !in 200..299) return null
                val root = JSONObject(readString(conn))
                val arr = root.optJSONArray("ops") ?: return emptyList()
                buildList(arr.length()) {
                    for (i in 0 until arr.length()) {
                        val o = arr.optJSONObject(i) ?: continue
                        SyncOp.fromJson(o)?.let(::add)
                    }
                }
            } finally {
                conn.disconnect()
            }
        } catch (_: Throwable) {
            null
        }
    }

    fun pushOps(hubUrl: String, ops: List<SyncOp>): Boolean {
        if (ops.isEmpty()) return true
        val base = normalizeBase(hubUrl)
        val payload = JSONObject().apply {
            val arr = JSONArray()
            ops.forEach { arr.put(it.toJson()) }
            put("ops", arr)
        }.toString().toByteArray(Charsets.UTF_8)

        return try {
            val conn = openConn("$base/v1/ops", "POST", connectMs = 5000, readMs = 15000)
            try {
                conn.doOutput = true
                conn.setRequestProperty("Content-Type", "application/json")
                conn.setFixedLengthStreamingMode(payload.size)
                conn.outputStream.use { it.write(payload) }
                conn.responseCode in 200..299
            } finally {
                conn.disconnect()
            }
        } catch (_: Throwable) {
            false
        }
    }

    fun downloadTier0(hubUrl: String, sha256: String): ByteArray? =
        downloadBytes("${normalizeBase(hubUrl)}/v1/deriv/t0/$sha256")

    fun downloadTier1(hubUrl: String, sha256: String): ByteArray? =
        downloadBytes("${normalizeBase(hubUrl)}/v1/deriv/t1/$sha256")

    fun downloadOriginal(hubUrl: String, sha256: String): ByteArray? =
        downloadBytes("${normalizeBase(hubUrl)}/v1/original/$sha256", readMs = 45000)

    /**
     * Streams a potentially large original file (e.g. 4K video) directly to `destFile` via an
     * atomic sibling `.tmp` file without ever allocating a heap ByteArray.
     */
    fun streamOriginalToFile(hubUrl: String, sha256: String, destFile: File): Boolean {
        val urlStr = "${normalizeBase(hubUrl)}/v1/original/$sha256"
        val tmpFile = File(destFile.parentFile, "${destFile.name}.part")
        return try {
            destFile.parentFile?.mkdirs()
            val conn = openConn(urlStr, "GET", connectMs = 6000, readMs = 180_000)
            try {
                if (conn.responseCode !in 200..299) return false
                var total = 0L
                BufferedInputStream(conn.inputStream).use { input ->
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
                    return false
                }
                if (destFile.exists()) destFile.delete()
                tmpFile.renameTo(destFile)
            } finally {
                conn.disconnect()
            }
        } catch (_: Throwable) {
            runCatching { tmpFile.delete() }
            false
        }
    }

    /**
     * Streams a photo or large video directly from `openStream()` to `POST /v1/upload` in 64 KiB
     * chunks so 4K camera roll videos never allocate a full-file ByteArray on Android's heap.
     */
    fun uploadMediaStream(
        hubUrl: String,
        openStream: () -> InputStream?,
        contentLength: Long,
        filename: String,
        source: String = "phone",
    ): PhotoAsset? {
        val base = normalizeBase(hubUrl)
        val qSource = URLEncoder.encode(source, "UTF-8")
        val qFile = URLEncoder.encode(filename, "UTF-8")
        return try {
            val input = openStream() ?: return null
            input.use { stream ->
                val conn = openConn(
                    "$base/v1/upload?source=$qSource&filename=$qFile",
                    "POST",
                    connectMs = 6000,
                    readMs = 180_000,
                )
                try {
                    conn.doOutput = true
                    conn.setRequestProperty("Content-Type", "application/octet-stream")
                    if (contentLength in 1L..Int.MAX_VALUE.toLong()) {
                        conn.setFixedLengthStreamingMode(contentLength.toInt())
                    } else if (contentLength > Int.MAX_VALUE.toLong()) {
                        conn.setFixedLengthStreamingMode(contentLength)
                    } else {
                        conn.setChunkedStreamingMode(64 * 1024)
                    }
                    var written = 0L
                    conn.outputStream.use { out ->
                        val buf = ByteArray(64 * 1024)
                        while (true) {
                            val n = stream.read(buf)
                            if (n <= 0) break
                            out.write(buf, 0, n)
                            written += n
                        }
                        out.flush()
                    }
                    if (written <= 0L || conn.responseCode !in 200..299) return null
                    val root = JSONObject(readString(conn))
                    val assetObj = root.optJSONObject("asset") ?: return null
                    PhotoAsset.fromHubJson(assetObj)
                } finally {
                    conn.disconnect()
                }
            }
        } catch (_: Throwable) {
            null
        }
    }

    fun uploadPhoto(
        hubUrl: String,
        bytes: ByteArray,
        filename: String,
        source: String = "phone",
    ): PhotoAsset? {
        val base = normalizeBase(hubUrl)
        val qSource = URLEncoder.encode(source, "UTF-8")
        val qFile = URLEncoder.encode(filename, "UTF-8")
        return try {
            val conn = openConn(
                "$base/v1/upload?source=$qSource&filename=$qFile",
                "POST",
                connectMs = 6000,
                readMs = 60000,
            )
            try {
                conn.doOutput = true
                conn.setRequestProperty("Content-Type", "application/octet-stream")
                conn.setFixedLengthStreamingMode(bytes.size)
                conn.outputStream.use { it.write(bytes) }
                if (conn.responseCode !in 200..299) return null
                val root = JSONObject(readString(conn))
                val assetObj = root.optJSONObject("asset") ?: return null
                PhotoAsset.fromHubJson(assetObj)
            } finally {
                conn.disconnect()
            }
        } catch (_: Throwable) {
            null
        }
    }

    private fun downloadBytes(urlStr: String, readMs: Int = 20000): ByteArray? {
        return try {
            val conn = openConn(urlStr, "GET", connectMs = 5000, readMs = readMs)
            try {
                if (conn.responseCode !in 200..299) return null
                val out = ByteArrayOutputStream()
                BufferedInputStream(conn.inputStream).use { input ->
                    val buf = ByteArray(16 * 1024)
                    while (true) {
                        val n = input.read(buf)
                        if (n <= 0) break
                        out.write(buf, 0, n)
                    }
                }
                out.toByteArray()
            } finally {
                conn.disconnect()
            }
        } catch (_: Throwable) {
            null
        }
    }

    private fun openConn(
        urlStr: String,
        method: String,
        connectMs: Int,
        readMs: Int,
    ): HttpURLConnection {
        val conn = URL(urlStr).openConnection() as HttpURLConnection
        conn.requestMethod = method
        conn.connectTimeout = connectMs
        conn.readTimeout = readMs
        conn.useCaches = false
        conn.setRequestProperty("Accept", "application/json, image/*, */*")
        return conn
    }

    private fun readString(conn: HttpURLConnection): String {
        val stream = if (conn.responseCode in 200..299) conn.inputStream else conn.errorStream
        return stream?.bufferedReader(Charsets.UTF_8)?.use { it.readText() }.orEmpty()
    }
}
