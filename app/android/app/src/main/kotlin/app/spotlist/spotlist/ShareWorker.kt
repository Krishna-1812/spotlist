package app.spotlist.spotlist

import android.content.Context
import android.content.Intent
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.os.Handler
import android.os.Looper
import android.widget.Toast
import androidx.work.BackoffPolicy
import androidx.work.Constraints
import androidx.work.NetworkType
import androidx.work.OneTimeWorkRequestBuilder
import androidx.work.WorkManager
import androidx.work.Worker
import androidx.work.WorkerParameters
import androidx.work.workDataOf
import org.json.JSONObject
import java.io.IOException
import java.net.HttpURLConnection
import java.net.URL
import java.util.concurrent.TimeUnit

/**
 * Sends one shared link to the server (POST /api/links, the same call the app makes) in the background. WorkManager
 * keeps it until it has gone: with no connection it waits for one, and a server hiccup is tried again later, even
 * if the phone restarts in between. The sign-in and the server's address are the ones the app keeps in its
 * settings (Flutter's shared_preferences file); the app writes the address there each time it starts.
 */
class ShareWorker(context: Context, params: WorkerParameters) : Worker(context, params) {

    override fun doWork(): Result {
        val text = inputData.getString(KEY_TEXT) ?: return Result.failure()
        val (server, token) = signIn(applicationContext)
            ?: return done("Open Spotlist and sign in to save links.")
        return try {
            val conn = (URL("$server/api/links").openConnection() as HttpURLConnection).apply {
                requestMethod = "POST"
                connectTimeout = 15_000
                readTimeout = 30_000
                doOutput = true
                setRequestProperty("Content-Type", "application/json")
                setRequestProperty("Authorization", "Bearer $token")
            }
            // as the app does: the whole shared text as the link (the server finds the link in it), no caption,
            // so a reel shared twice is the save already made rather than read again
            val body = JSONObject().put("url", if (text.length <= 2000) text else linkIn(text))
            conn.outputStream.use { it.write(body.toString().toByteArray()) }
            val code = conn.responseCode
            val answer = (if (code < 400) conn.inputStream else conn.errorStream)
                ?.bufferedReader()?.use { it.readText() }.orEmpty()
            conn.disconnect()
            when {
                code in 200..299 -> Result.success()
                code == 401 -> done("Open Spotlist and sign in again to save links.")
                code == 408 || code == 429 -> again() // busy for now: try again a little later
                code in 400..499 -> done(detail(answer) ?: "Spotlist couldn't save that link.")
                else -> again()
            }
        } catch (e: IOException) {
            again()
        }
    }

    private fun again(): Result =
        if (runAttemptCount < MAX_TRIES) Result.retry()
        else done("Spotlist couldn't reach its server. Share the link again later.")

    /** Gives up on this link, telling the person why (a short toast over whatever they're doing). */
    private fun done(why: String): Result {
        toast(applicationContext, why)
        return Result.failure()
    }

    companion object {
        private const val KEY_TEXT = "text"
        private const val MAX_TRIES = 8
        private const val PREFS = "FlutterSharedPreferences"
        private val LINK = Regex("""https?://\S+""")

        /** The words and link someone shared, or null if there's nothing to save. */
        fun sharedText(intent: Intent?): String? {
            if (intent?.action != Intent.ACTION_SEND) return null
            val text = listOfNotNull(
                intent.getStringExtra(Intent.EXTRA_TEXT),
                intent.getCharSequenceExtra(Intent.EXTRA_TEXT)?.toString(),
            ).firstOrNull { it.isNotBlank() } ?: return null
            val subject = intent.getStringExtra(Intent.EXTRA_SUBJECT).orEmpty().trim()
            val all = if (subject.isNotEmpty() && !text.contains(subject)) "$subject\n$text" else text
            return all.trim().ifEmpty { null }
        }

        /** The server's address and this phone's sign-in, as the app saved them, or null when signed out. */
        private fun signIn(context: Context): Pair<String, String>? {
            val prefs = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
            val token = prefs.getString("flutter.token", null)?.takeIf { it.isNotBlank() } ?: return null
            val server = prefs.getString("flutter.share_server", null)?.trimEnd('/')
                ?.takeIf { it.startsWith("http") } ?: return null
            return server to token
        }

        /** The first link in what was shared (Instagram sends just the link; some apps add a caption). */
        private fun linkIn(text: String): String = LINK.find(text)?.value?.take(2000) ?: text.take(2000)

        /**
         * Queues the link and says so. False when the app has to handle it instead: signed out, no link in it,
         * or a Spotlist link (a friend's add-me page, a list invite or a vote), which the app opens.
         */
        fun enqueue(context: Context, text: String): Boolean {
            val (server, _) = signIn(context) ?: return false
            if (!LINK.containsMatchIn(text)) return false
            val host = runCatching { URL(server).host }.getOrNull()
            if (text.contains("spotlist:") || (host != null && text.contains(host))) return false

            val work = OneTimeWorkRequestBuilder<ShareWorker>()
                .setInputData(workDataOf(KEY_TEXT to text.take(10_000)))
                .setConstraints(Constraints.Builder().setRequiredNetworkType(NetworkType.CONNECTED).build())
                .setBackoffCriteria(BackoffPolicy.EXPONENTIAL, 30, TimeUnit.SECONDS)
                .build()
            WorkManager.getInstance(context).enqueue(work)
            toast(
                context,
                if (online(context)) "Saved to Spotlist"
                else "Saved. Spotlist will send it when you're back online.",
            )
            return true
        }

        private fun online(context: Context): Boolean {
            val cm = context.getSystemService(ConnectivityManager::class.java) ?: return true
            val caps = cm.getNetworkCapabilities(cm.activeNetwork) ?: return false
            return caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)
        }

        private fun detail(answer: String): String? =
            runCatching { JSONObject(answer).optString("detail") }.getOrNull()?.takeIf { it.isNotBlank() }

        private fun toast(context: Context, text: String) {
            Handler(Looper.getMainLooper()).post {
                Toast.makeText(context.applicationContext, text, Toast.LENGTH_SHORT).show()
            }
        }
    }
}
