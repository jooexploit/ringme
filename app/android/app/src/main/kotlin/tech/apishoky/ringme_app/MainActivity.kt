package tech.apishoky.ringme_app

import android.Manifest
import android.app.NotificationManager
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.PowerManager
import android.provider.Settings
import android.speech.RecognizerIntent
import android.view.WindowManager
import androidx.core.content.ContextCompat
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    companion object { const val SPEECH_REQUEST = 2001 }
    private var channel: MethodChannel? = null

    private val serviceReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) {
            val event = intent.getStringExtra("event") ?: return
            val data = intent.getStringExtra("data")
            val connected = intent.getBooleanExtra("connected", false)
            try {
                when (event) {
                    RingService.EVENT_INCOMING_CALL ->
                        channel?.invokeMethod("onIncomingCall", data)
                    RingService.EVENT_CALL_ENDED ->
                        channel?.invokeMethod("onCallEnded", null)
                    RingService.EVENT_STATUS ->
                        channel?.invokeMethod("onStatus", connected)
                }
            } catch (_: Exception) {}
        }
    }

    override fun onCreate(savedInstanceState: android.os.Bundle?) {
        super.onCreate(savedInstanceState)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O_MR1) {
            setShowWhenLocked(true)
            setTurnScreenOn(true)
        } else {
            @Suppress("DEPRECATION")
            window.addFlags(
                WindowManager.LayoutParams.FLAG_SHOW_WHEN_LOCKED or
                    WindowManager.LayoutParams.FLAG_TURN_SCREEN_ON or
                    WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON
            )
        }
        val filter = IntentFilter(RingService.ACTION_EVENT)
        if (Build.VERSION.SDK_INT >= 33) {
            registerReceiver(serviceReceiver, filter, Context.RECEIVER_NOT_EXPORTED)
        } else {
            registerReceiver(serviceReceiver, filter)
        }
    }

    override fun onDestroy() {
        try { unregisterReceiver(serviceReceiver) } catch (_: Exception) {}
        super.onDestroy()
    }

    @Deprecated("Deprecated in Java")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode == SPEECH_REQUEST) {
            val text = if (resultCode == RESULT_OK) {
                data?.getStringArrayListExtra(RecognizerIntent.EXTRA_RESULTS)
                    ?.firstOrNull()
            } else null
            try {
                if (!text.isNullOrBlank()) {
                    channel?.invokeMethod("onSpeechResult", text)
                } else {
                    channel?.invokeMethod("onSpeechError", resultCode)
                }
            } catch (_: Exception) {}
        }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        channel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "ringme/native")
        channel!!.setMethodCallHandler { call, result ->
            try {
                when (call.method) {
                    "requestPermissions" -> {
                        if (Build.VERSION.SDK_INT >= 33 &&
                            ContextCompat.checkSelfPermission(
                                this, Manifest.permission.POST_NOTIFICATIONS
                            ) != PackageManager.PERMISSION_GRANTED
                        ) {
                            requestPermissions(
                                arrayOf(Manifest.permission.POST_NOTIFICATIONS), 1001
                            )
                        }
                        result.success(true)
                    }
                    "startService" -> {
                        RingService.start(
                            this,
                            call.argument<String>("relay_url"),
                            call.argument<String>("token"),
                            call.argument<Boolean>("restart") ?: false
                        )
                        result.success(true)
                    }
                    "setAllowCalls" -> {
                        val allow = call.argument<Boolean>("allow") ?: true
                        RingService.setAllowCalls(this, allow)
                        if (allow) {
                            RingService.start(
                                this,
                                call.argument<String>("relay_url"),
                                call.argument<String>("token"),
                                true
                            )
                        } else {
                            stopService(Intent(this, RingService::class.java))
                        }
                        android.util.Log.i(RingService.TAG, "allowCalls=$allow")
                        result.success(true)
                    }
                    "shareText" -> {
                        val text = call.argument<String>("text") ?: ""
                        val send = Intent(Intent.ACTION_SEND).apply {
                            type = "text/plain"
                            putExtra(Intent.EXTRA_TEXT, text)
                        }
                        startActivity(Intent.createChooser(send, "شارك برومبت رنة"))
                        result.success(true)
                    }
                    "stopService" -> {
                        stopService(Intent(this, RingService::class.java))
                        result.success(true)
                    }
                    "getStatus" -> result.success(
                        RingService.instance?.isConnected() ?: false
                    )
                    "getPendingCall" -> result.success(RingService.pendingCallJson)
                    "respond" -> {
                        val callId = call.argument<String>("call_id") ?: ""
                        val status = call.argument<String>("status") ?: "accepted"
                        val reply = call.argument<String>("reply")
                        val svc = RingService.instance
                        val ok = svc?.sendResponse(callId, status, reply) ?: false
                        svc?.stopRinging()
                        val nm = getSystemService(Context.NOTIFICATION_SERVICE)
                            as NotificationManager
                        nm.cancel(RingService.CALL_NOTIFICATION_ID)
                        RingService.pendingCallJson = null
                        RingService.pendingCallId = null
                        result.success(ok)
                    }
                    "stopRinging" -> {
                        RingService.instance?.stopRinging()
                        val nm = getSystemService(Context.NOTIFICATION_SERVICE)
                            as NotificationManager
                        nm.cancel(RingService.CALL_NOTIFICATION_ID)
                        result.success(true)
                    }
                    "canUseFullScreenIntent" -> {
                        val nm = getSystemService(Context.NOTIFICATION_SERVICE)
                            as NotificationManager
                        result.success(
                            if (Build.VERSION.SDK_INT >= 34) nm.canUseFullScreenIntent()
                            else true
                        )
                    }
                    "openFullScreenSettings" -> {
                        if (Build.VERSION.SDK_INT >= 34) {
                            startActivity(
                                Intent(
                                    Settings.ACTION_MANAGE_APP_USE_FULL_SCREEN_INTENT,
                                    Uri.parse("package:$packageName")
                                )
                            )
                        }
                        result.success(true)
                    }
                    "startSpeechRecognition" -> {
                        val lang = call.argument<String>("language") ?: "ar-EG"
                        if (ContextCompat.checkSelfPermission(
                                this, Manifest.permission.RECORD_AUDIO
                            ) != PackageManager.PERMISSION_GRANTED
                        ) {
                            requestPermissions(
                                arrayOf(Manifest.permission.RECORD_AUDIO), 1002
                            )
                        }
                        val intent = Intent(RecognizerIntent.ACTION_RECOGNIZE_SPEECH).apply {
                            putExtra(RecognizerIntent.EXTRA_LANGUAGE_MODEL,
                                RecognizerIntent.LANGUAGE_MODEL_FREE_FORM)
                            putExtra(RecognizerIntent.EXTRA_LANGUAGE, lang)
                            putExtra(RecognizerIntent.EXTRA_LANGUAGE_PREFERENCE, lang)
                            putExtra(RecognizerIntent.EXTRA_ONLY_RETURN_LANGUAGE_PREFERENCE, false)
                            putExtra(RecognizerIntent.EXTRA_PROMPT, "اتكلم… عربي أو إنجليزي")
                            putExtra(RecognizerIntent.EXTRA_MAX_RESULTS, 1)
                            // Prefer on-device recognition when available.
                            if (Build.VERSION.SDK_INT >= 33) {
                                putExtra(RecognizerIntent.EXTRA_PREFER_OFFLINE, true)
                            }
                        }
                        @Suppress("DEPRECATION")
                        startActivityForResult(intent, SPEECH_REQUEST)
                        result.success(true)
                    }
                    "getPermissionStatus" -> {
                        val nm = getSystemService(Context.NOTIFICATION_SERVICE)
                            as NotificationManager
                        val pm = getSystemService(Context.POWER_SERVICE) as PowerManager
                        result.success(mapOf(
                            "notifications" to (Build.VERSION.SDK_INT < 33 ||
                                ContextCompat.checkSelfPermission(this,
                                    Manifest.permission.POST_NOTIFICATIONS) ==
                                    PackageManager.PERMISSION_GRANTED),
                            "fullScreen" to (Build.VERSION.SDK_INT < 34 ||
                                nm.canUseFullScreenIntent()),
                            "microphone" to (ContextCompat.checkSelfPermission(this,
                                Manifest.permission.RECORD_AUDIO) ==
                                PackageManager.PERMISSION_GRANTED),
                            "battery" to pm.isIgnoringBatteryOptimizations(packageName)
                        ))
                    }
                    "openNotificationSettings" -> {
                        if (Build.VERSION.SDK_INT >= 33 &&
                            ContextCompat.checkSelfPermission(this,
                                Manifest.permission.POST_NOTIFICATIONS) !=
                                PackageManager.PERMISSION_GRANTED
                        ) {
                            requestPermissions(
                                arrayOf(Manifest.permission.POST_NOTIFICATIONS), 1001)
                        } else if (Build.VERSION.SDK_INT >= 26) {
                            startActivity(Intent(
                                Settings.ACTION_APP_NOTIFICATION_SETTINGS
                            ).putExtra(Settings.EXTRA_APP_PACKAGE, packageName))
                        }
                        result.success(true)
                    }
                    "requestMicrophone" -> {
                        if (ContextCompat.checkSelfPermission(this,
                                Manifest.permission.RECORD_AUDIO) !=
                                PackageManager.PERMISSION_GRANTED
                        ) {
                            requestPermissions(
                                arrayOf(Manifest.permission.RECORD_AUDIO), 1002)
                        }
                        result.success(true)
                    }
                    "isIgnoringBatteryOptimizations" -> {
                        val pm = getSystemService(Context.POWER_SERVICE) as PowerManager
                        result.success(pm.isIgnoringBatteryOptimizations(packageName))
                    }
                    "requestIgnoreBatteryOptimizations" -> {
                        val pm = getSystemService(Context.POWER_SERVICE) as PowerManager
                        if (!pm.isIgnoringBatteryOptimizations(packageName)) {
                            startActivity(
                                Intent(
                                    Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS,
                                    Uri.parse("package:$packageName")
                                )
                            )
                        }
                        result.success(true)
                    }
                    else -> result.notImplemented()
                }
            } catch (e: Exception) {
                try { result.error("native_error", e.message, null) } catch (_: Exception) {}
            }
        }
    }
}
