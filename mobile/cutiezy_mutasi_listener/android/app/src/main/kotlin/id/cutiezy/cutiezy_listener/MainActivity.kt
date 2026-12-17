package id.cutiezy.cutiezy_listener

import android.content.ComponentName
import android.content.Intent
import android.net.Uri
import android.os.Bundle
import android.provider.Settings
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

class MainActivity : FlutterActivity() {
    private val channelName = "id.cutiezy.listener/native"
    private var bridge: MethodChannel? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        bridge = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, channelName)
        bridge?.setMethodCallHandler { call, result ->
            try {
                when (call.method) {
                    "getInitialLink" -> result.success(intent?.dataString)
                    "openConnectPage" -> {
                        val base = (call.arguments as? String ?: "https://api.cutiezy.id").trimEnd('/')
                        startActivity(Intent(Intent.ACTION_VIEW, Uri.parse("$base/connect")))
                        result.success(null)
                    }
                    "openListenerPage" -> {
                        val base = (call.arguments as? String ?: "https://api.cutiezy.id").trimEnd('/')
                        startActivity(Intent(Intent.ACTION_VIEW, Uri.parse("$base/mutasi/listener")))
                        result.success(null)
                    }
                    "hasNotificationAccess" -> {
                        val component = ComponentName(this, CutiezyNotificationListenerService::class.java).flattenToString()
                        val enabled = Settings.Secure.getString(contentResolver, "enabled_notification_listeners")
                            ?.split(':')?.any { value ->
                                val parsed = ComponentName.unflattenFromString(value)
                                (parsed != null && parsed.packageName == packageName && parsed.className == CutiezyNotificationListenerService::class.java.name) ||
                                    value.equals(component, ignoreCase = true)
                            } == true
                        result.success(enabled)
                    }
                    "openNotificationSettings" -> {
                        startActivity(Intent(Settings.ACTION_NOTIFICATION_LISTENER_SETTINGS))
                        result.success(null)
                    }
                    "getLaunchableApps" -> {
                        val launchIntent = Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_LAUNCHER)
                        val rows = packageManager.queryIntentActivities(launchIntent, 0)
                            .asSequence()
                            .filter { it.activityInfo.packageName != packageName }
                            .distinctBy { it.activityInfo.packageName }
                            .map {
                                mapOf(
                                    "label" to it.loadLabel(packageManager).toString(),
                                    "package_name" to it.activityInfo.packageName,
                                )
                            }
                            .sortedBy { (it["label"] as String).lowercase() }
                            .toList()
                        result.success(rows)
                    }
                    "getConfig" -> result.success(ListenerSecureStore.read(this))
                    "saveConfig" -> {
                        @Suppress("UNCHECKED_CAST")
                        val values = call.arguments as? Map<String, Any?> ?: emptyMap()
                        ListenerSecureStore.write(this, values)
                        sendBroadcast(Intent(CutiezyNotificationListenerService.ACTION_CONFIG_CHANGED).setPackage(packageName))
                        result.success(true)
                    }
                    "refreshListener" -> {
                        sendBroadcast(Intent(CutiezyNotificationListenerService.ACTION_CONFIG_CHANGED).setPackage(packageName))
                        result.success(true)
                    }
                    else -> result.notImplemented()
                }
            } catch (error: Exception) {
                result.error("NATIVE_ERROR", error.message ?: "Android operation failed", null)
            }
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        intent.dataString?.let { bridge?.invokeMethod("authLink", it) }
    }
}

/** The long-lived user token is encrypted with an AES key kept in Android Keystore. */
object ListenerSecureStore {
    private const val FILE = "cutiezy_listener_config"
    private const val TOKEN = "encrypted_user_token"
    private const val KEY_ALIAS = "cutiezy_listener_token_key_v1"

    private fun prefs(context: android.content.Context) = context.getSharedPreferences(FILE, android.content.Context.MODE_PRIVATE)

    private fun key(): SecretKey {
        val keyStore = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        (keyStore.getKey(KEY_ALIAS, null) as? SecretKey)?.let { return it }
        val generator = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore")
        generator.init(
            KeyGenParameterSpec.Builder(KEY_ALIAS, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                .setRandomizedEncryptionRequired(true)
                .build(),
        )
        return generator.generateKey()
    }

    private fun encrypt(value: String): String {
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.ENCRYPT_MODE, key())
        val encrypted = cipher.doFinal(value.toByteArray(Charsets.UTF_8))
        return Base64.encodeToString(cipher.iv + encrypted, Base64.NO_WRAP)
    }

    private fun decrypt(value: String?): String? {
        if (value.isNullOrBlank()) return null
        return try {
            val packed = Base64.decode(value, Base64.NO_WRAP)
            if (packed.size <= 12) return null
            val cipher = Cipher.getInstance("AES/GCM/NoPadding")
            cipher.init(Cipher.DECRYPT_MODE, key(), GCMParameterSpec(128, packed.copyOfRange(0, 12)))
            String(cipher.doFinal(packed.copyOfRange(12, packed.size)), Charsets.UTF_8)
        } catch (_: Exception) {
            null
        }
    }

    fun read(context: android.content.Context): Map<String, Any?> {
        val prefs = prefs(context)
        return mapOf(
            "token" to decrypt(prefs.getString(TOKEN, null)),
            "api_base" to prefs.getString("api_base", "https://api.cutiezy.id"),
            "device_id" to prefs.getString("device_id", null),
            "device_name" to prefs.getString("device_name", "Android Listener"),
            "package_name" to prefs.getString("package_name", ""),
            "enabled" to prefs.getBoolean("enabled", false),
        )
    }

    fun write(context: android.content.Context, values: Map<String, Any?>) {
        val prefs = prefs(context)
        val editor = prefs.edit()
            .putString("api_base", values["api_base"] as? String ?: "https://api.cutiezy.id")
            .putString("device_id", values["device_id"] as? String ?: prefs.getString("device_id", null))
            .putString("device_name", values["device_name"] as? String ?: "Android Listener")
            .putString("package_name", values["package_name"] as? String ?: "")
            .putBoolean("enabled", values["enabled"] as? Boolean ?: false)
        (values["token"] as? String)?.takeIf { it.isNotBlank() }?.let { editor.putString(TOKEN, encrypt(it)) }
        editor.apply()
    }
}
