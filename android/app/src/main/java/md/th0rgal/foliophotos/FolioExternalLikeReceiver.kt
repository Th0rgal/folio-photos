package md.th0rgal.foliophotos

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.launch
import md.th0rgal.foliophotos.data.FolioRepository

/**
 * Receives instant favorite / unfavorite broadcasts from Fuji Bridge
 * (`md.th0rgal.foliophotos.ACTION_FAVORITE_SYNCED`) so newly starred Fujifilm photos
 * appear immediately in Folio Photos & the Offline Favorites Vault even in Airplane Mode.
 */
class FolioExternalLikeReceiver : BroadcastReceiver() {

    override fun onReceive(context: Context, intent: Intent?) {
        if (intent?.action != ACTION_FAVORITE_SYNCED) return

        val sha256 = intent.getStringExtra(EXTRA_SHA256)
        val stem = intent.getStringExtra(EXTRA_STEM)
        val filename = intent.getStringExtra(EXTRA_FILENAME)
        val localPath = intent.getStringExtra(EXTRA_LOCAL_PATH)
        val mediaUri = intent.getStringExtra(EXTRA_MEDIA_URI)
        val favorite = intent.getBooleanExtra(EXTRA_FAVORITE, true)
        val source = intent.getStringExtra(EXTRA_SOURCE)?.takeIf { it.isNotBlank() } ?: "fuji"
        val film = intent.getStringExtra(EXTRA_FILM)

        val pendingResult = goAsync()
        val appContext = context.applicationContext
        receiverScope.launch {
            try {
                val repo = FolioRepository.getInstance(appContext)
                repo.handleExternalFavoriteSync(
                    sha256Extra = sha256,
                    stemExtra = stem,
                    filenameExtra = filename,
                    localPathExtra = localPath,
                    mediaUriExtra = mediaUri,
                    favorite = favorite,
                    sourceExtra = source,
                    filmExtra = film,
                )
            } finally {
                pendingResult.finish()
            }
        }
    }

    companion object {
        const val ACTION_FAVORITE_SYNCED = "md.th0rgal.foliophotos.ACTION_FAVORITE_SYNCED"

        const val EXTRA_SHA256 = "sha256"
        const val EXTRA_STEM = "stem"
        const val EXTRA_FILENAME = "filename"
        const val EXTRA_LOCAL_PATH = "local_path"
        const val EXTRA_MEDIA_URI = "media_uri"
        const val EXTRA_FAVORITE = "favorite"
        const val EXTRA_SOURCE = "source"
        const val EXTRA_FILM = "film"

        private val receiverScope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    }
}
