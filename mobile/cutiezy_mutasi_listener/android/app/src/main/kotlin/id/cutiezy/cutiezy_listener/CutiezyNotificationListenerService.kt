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

private data class PendingMatch(val amount: Long, val packageName: String)

class CutiezyNotificationListenerService : NotificationListenerService() {
    companion object {
        const val ACTION_CONFIG_CHANGED = "id.cutiezy.listener.CONFIG_CHANGED"
    }

    private val mainHandler = Handler(Looper.getMainLooper())
    private val io = Executors.newSingleThreadExecutor()
    @Volatile private var pendingMatches: List<PendingMatch> = emptyList()
    @Volatile private var lastHeartbeatAt = 0L
    private var pollingStarted = false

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
        super.onListenerDisconnected()
    }

    override fun onDestroy() {
        mainHandler.removeCallbacks(pollTask)
        unregisterReceiver(configReceiver)
        io.shutdown()
        super.onDestroy()
    }

    override fun onNotificationPosted(sbn: StatusBarNotification) {
        val config = ListenerSecureStore.read(this)
        if (config["enabled"] != true) return
        val selectedPackage = config["package_name"] as? String ?: return
        // Check the chosen source before reading any notification content.
        if (sbn.packageName != selectedPackage) return
        if (pendingMatches.none { it.packageName == selectedPackage }) return
        val text = notificationText(sbn.notification) ?: return
        if (!isIncomingCredit(text)) return
        val amounts = parseRupiahAmounts(text)
        val matchedAmounts = pendingMatches
            .asSequence()
            .filter { it.packageName == selectedPackage && it.amount in amounts }
            .map { it.amount }
            .distinct()
            .toList()
        if (matchedAmounts.isEmpty()) return

        val deviceId = config["device_id"] as? String ?: return
        val token = config["token"] as? String ?: return
        val base = config["api_base"] as? String ?: "https://api.cutiezy.id"
        matchedAmounts.forEach { amount ->
            val hashSource = "${sbn.packageName}|${sbn.key}|${sbn.postTime}|$amount"
            val eventId = sha256(hashSource)
            io.execute {
                postJson(
                    "$base/api/app/listener/event",
                    token,
                    JSONObject()
                        .put("device_id", deviceId)
                        .put("package_name", selectedPackage)
                        .put("event_id", eventId)
                        .put("amount", amount)
                        .put("direction", "credit")
                        .put("occurred_at", isoTimestamp(sbn.postTime)),
                )
            }
        }
    }

    private fun refreshFromServer() {
        val config = ListenerSecureStore.read(this)
        if (config["enabled"] != true) {
            pendingMatches = emptyList()
            return
        }
        val token = config["token"] as? String ?: return
        val deviceId = config["device_id"] as? String ?: return
        val base = config["api_base"] as? String ?: "https://api.cutiezy.id"
        io.execute {
            val now = SystemClock.elapsedRealtime()
            if (now - lastHeartbeatAt >= 5 * 60 * 1000L) {
                postJson("$base/api/app/listener/heartbeat", token, JSONObject().put("device_id", deviceId))
                lastHeartbeatAt = now
            }
            val response = getJson("$base/api/app/listener/status?device_id=$deviceId", token)
            val rows = response?.optJSONArray("requests") ?: JSONArray()
            val matches = ArrayList<PendingMatch>()
            for (index in 0 until rows.length()) {
                val row = rows.optJSONObject(index) ?: continue
                if (row.optString("status") != "pending") continue
                val amount = row.optLong("amount", 0L)
                val packageName = row.optString("package_name")
                if (amount > 0 && packageName.isNotBlank()) matches.add(PendingMatch(amount, packageName))
            }
            pendingMatches = matches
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
            connection.readTimeout = 12_000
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
        return pieces.joinToString(" ").take(2_000).takeIf { it.isNotBlank() }
    }

    private fun isIncomingCredit(text: String): Boolean {
        val lower = text.lowercase()
        val positive = listOf("diterima", "masuk", "menerima", "kredit", "credit", "saldo bertambah", "uang bertambah", "transfer masuk", "top up", "top-up", "incoming", "received", "credited")
            .any(lower::contains)
        val negative = listOf("keluar", "dibayar", "mengirim", "dikirim", "transfer keluar", "penarikan", "withdraw", "debit", "pembelian", "payment to", "sent", "gagal", "failed", "dibatalkan")
            .any(lower::contains)
        return positive && !negative
    }

    private fun parseRupiahAmounts(text: String): Set<Long> {
        val amounts = LinkedHashSet<Long>()
        Regex("(?i)(?:rp\\.?|idr)\\s*([0-9][0-9.,]*)").findAll(text).forEach { match ->
            var raw = match.groupValues[1]
            val decimal = Regex("[,.]([0-9]{2})$").find(raw)
            if (decimal != null) {
                if (decimal.groupValues[1] != "00") return@forEach
                raw = raw.dropLast(3)
            }
            raw.filter(Char::isDigit).toLongOrNull()?.takeIf { it > 0L }?.let(amounts::add)
        }
        return amounts
    }

    private fun sha256(value: String): String = MessageDigest.getInstance("SHA-256")
        .digest(value.toByteArray(Charsets.UTF_8))
        .joinToString("") { byte -> "%02x".format(byte.toInt() and 0xff) }

    private fun isoTimestamp(timestamp: Long): String = SimpleDateFormat("yyyy-MM-dd'T'HH:mm:ss'Z'", Locale.US)
        .apply { timeZone = TimeZone.getTimeZone("UTC") }
        .format(Date(timestamp))
}
