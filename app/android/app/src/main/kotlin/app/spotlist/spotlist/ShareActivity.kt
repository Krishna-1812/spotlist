package app.spotlist.spotlist

import android.app.Activity
import android.content.Intent
import android.os.Bundle

/**
 * "Spotlist" in the Android share sheet. It has no screen of its own: it hands the shared link to [ShareWorker],
 * which sends it to the server with this phone's sign-in, and closes at once, so whoever shared it stays in
 * Instagram (or wherever they were). The server reads the link and pins the places while they carry on.
 *
 * When it can't save quietly (signed out, a Spotlist friend or list link, or nothing to save) it opens Spotlist
 * with the share, as before.
 */
class ShareActivity : Activity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val text = ShareWorker.sharedText(intent)
        if (text == null || !ShareWorker.enqueue(applicationContext, text)) {
            startActivity(
                Intent(intent)
                    .setClass(this, MainActivity::class.java)
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            )
        }
        finish()
    }
}
