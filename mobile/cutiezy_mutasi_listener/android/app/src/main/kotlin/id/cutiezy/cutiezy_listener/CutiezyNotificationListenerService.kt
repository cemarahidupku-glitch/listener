package id.cutiezy.cutiezy_listener

import android.app.Notification
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.service.notification.NotificationListenerService
import android.service.notification.StatusBarNotification
import org.json.JSONArray
import org.json.JSONObject
import java.net.HttpURLConnection
import java.net.URL
import java.security.MessageDigest
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.TimeZone
import java.util.concurrent.Executors

private data class ActiveListenerRequest(val id: Long, val packageName: String)

class CutiezyNotificationListenerService : NotificationListenerService() {
    companion object {
        const val ACTION_CONFIG_CHANGED = "id.cutiezy.listener.CONFIG_CHANGED"
    }

    private val mainHandler = Handler(Looper.getMainLooper())
    private val io = Executors.newSingleThreadExecutor()
    @Volatile private var activeRequests: List<ActiveListenerRequest> = emptyList()
    @Volatile private var lastHeartbeatAt = 0L
    private var pollingStarted = false
    private var receiverRegistered = false

    private val pollTask = object : Runnable {
        override fun run() {
            refreshFromServer()
            mainHandler.postDelayed(this, 20_000L)
        }
    }

    private val configReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context?, intent: Intent?) {
            refreshFromServer()
        }
    }

    override fun onCreate() {
        super.onCreate()
        val filter = IntentFilter(ACTION_CONFIG_CHANGED)
        if (Build.VERSION.SDK_INT >= 33) registerReceiver(configReceiver, filter, Context.RECEIVER_NOT_EXPORTED)
        else {
            @Suppress("DEPRECATION")
            registerReceiver(configReceiver, filter)
        }
        receiverRegistered = true
    }

    override fun onListenerConnected() {
        super.onListenerConnected()
        if (!pollingStarted) {
            pollingStarted = true
            mainHandler.post(pollTask)
        }
    }

    override fun onListenerDisconnected() {
        pollingStarted = false
        mainHandler.removeCallbacks(pollTask)
        activeRequests = emptyList()
        super.onListenerDisconnected()
    }

    override fun onDestroy() {
        mainHandler.removeCallbacks(pollTask)
        if (receiverRegistered) unregisterReceiver(configReceiver)
        io.shutdown()
        super.onDestroy()
    }

    override fun onNotificationPosted(sbn: StatusBarNotification) {
        val config = ListenerSecureStore.read(this)
        if (config["enabled"] != true) return
        val selectedPackage = config["package_name"] as? String ?: return
        // Package and active-request checks happen before notification extras are read.
        if (sbn.packageName != selectedPackage) return
        val cachedRequest = activeRequests.firstOrNull { it.packageName == selectedPackage } ?: return
        val deviceId = config["device_id"] as? String ?: return
        val token = config["token"] as? String ?: return
        val base = config["api_base"] as? String ?: "https://api.cutiezy.id"

        io.execute {
            // The local list can be stale after the user cancels on the web. Confirm with
            // the server before opening the notification text or sending any content.
            val status = getJson("$base/api/app/listener/status?device_id=$deviceId", token) ?: return@execute
            val rows = status.optJSONArray("requests") ?: JSONArray()
            val activeRequest = (0 until rows.length())
                .mapNotNull { rows.optJSONObject(it) }
                .firstOrNull { it.optLong("id") == cachedRequest.id && it.optString("status") == "pending" }
                ?: return@execute
            val text = notificationText(sbn.notification) ?: return@execute
            if (looksLikeSecurityCode(text)) return@execute

            val eventKey = "${sbn.packageName}|${sbn.key}|${sbn.postTime}|${sha256(text)}"
            postJson(
                "$base/api/app/listener/event",
                token,
                JSONObject()
                    .put("device_id", deviceId)
                    .put("package_name", selectedPackage)
                    .put("request_id", activeRequest.optLong("id"))
                    .put("event_id", sha256(eventKey))
                    .put("notification_text", text)
                    .put("occurred_at", isoTimestamp(sbn.postTime)),
            )
            refreshFromServer()
        }
    }

    private fun refreshFromServer() {
        val config = ListenerSecureStore.read(this)
        if (config["enabled"] != true) {
            activeRequests = emptyList()
            return
        }
        val token = config["token"] as? String ?: run { activeRequests = emptyList(); return }
        val deviceId = config["device_id"] as? String ?: run { activeRequests = emptyList(); return }
        val base = config["api_base"] as? String ?: "https://api.cutiezy.id"
        io.execute {
            val now = SystemClock.elapsedRealtime()
            if (now - lastHeartbeatAt >= 5 * 60 * 1000L) {
                postJson("$base/api/app/listener/heartbeat", token, JSONObject().put("device_id", deviceId))
                lastHeartbeatAt = now
            }
            val response = getJson("$base/api/app/listener/status?device_id=$deviceId", token)
            val rows = response?.optJSONArray("requests") ?: JSONArray()
            val pending = ArrayList<ActiveListenerRequest>()
            for (index in 0 until rows.length()) {
                val row = rows.optJSONObject(index) ?: continue
                if (row.optString("status") != "pending") continue
                val id = row.optLong("id", 0L)
                val packageName = row.optString("package_name")
                if (id > 0 && packageName.isNotBlank()) pending.add(ActiveListenerRequest(id, packageName))
            }
            activeRequests = pending
        }
    }

    private fun getJson(address: String, token: String): JSONObject? {
        var connection: HttpURLConnection? = null
        return try {
            connection = URL(address).openConnection() as HttpURLConnection
            connection.requestMethod = "GET"
            connection.connectTimeout = 10_000
            connection.readTimeout = 12_000
            connection.setRequestProperty("X-User-Token", token)
            connection.setRequestProperty("Accept", "application/json")
            if (connection.responseCode !in 200..299) null
            else JSONObject(connection.inputStream.bufferedReader().use { it.readText() })
        } catch (_: Exception) {
            null
        } finally {
            connection?.disconnect()
        }
    }

    private fun postJson(address: String, token: String, body: JSONObject): Boolean {
        var connection: HttpURLConnection? = null
        return try {
            connection = URL(address).openConnection() as HttpURLConnection
            connection.requestMethod = "POST"
            connection.connectTimeout = 10_000
            connection.readTimeout = 45_000
            connection.doOutput = true
            connection.setRequestProperty("X-User-Token", token)
            connection.setRequestProperty("Accept", "application/json")
            connection.setRequestProperty("Content-Type", "application/json; charset=utf-8")
            connection.outputStream.bufferedWriter(Charsets.UTF_8).use { it.write(body.toString()) }
            connection.responseCode in 200..299
        } catch (_: Exception) {
            false
        } finally {
            connection?.disconnect()
        }
    }

    private fun notificationText(notification: Notification): String? {
        val extras = notification.extras ?: return null
        val pieces = ArrayList<String>()
        listOf(
            Notification.EXTRA_TITLE,
            Notification.EXTRA_TEXT,
            Notification.EXTRA_BIG_TEXT,
            Notification.EXTRA_SUB_TEXT,
        ).forEach { key -> extras.getCharSequence(key)?.toString()?.takeIf { it.isNotBlank() }?.let(pieces::add) }
        extras.getCharSequenceArray(Notification.EXTRA_TEXT_LINES)?.forEach { line ->
            line?.toString()?.takeIf { it.isNotBlank() }?.let(pieces::add)
        }
        return pieces.joinToString(" ").take(3_000).takeIf { it.isNotBlank() }
    }

    private fun looksLikeSecurityCode(text: String): Boolean = Regex(
        "(?i)\\b(?:otp|one[ -]?time password|verification code|kode verifikasi|kode otp|pin|password|kata sandi|login code)\\b",
    ).containsMatchIn(text)

    private fun sha256(value: String): String = MessageDigest.getInstance("SHA-256")
        .digest(value.toByteArray(Charsets.UTF_8))
        .joinToString("") { byte -> "%02x".format(byte.toInt() and 0xff) }

    private fun isoTimestamp(timestamp: Long): String = SimpleDateFormat("yyyy-MM-dd'T'HH:mm:ss'Z'", Locale.US)
        .apply { timeZone = TimeZone.getTimeZone("UTC") }
        .format(Date(timestamp))
}
