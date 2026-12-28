package tech.apishoky.ringme_app

import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.media.AudioAttributes
import android.media.MediaPlayer
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.PowerManager
import android.os.VibrationEffect
import android.os.Vibrator
import android.os.VibratorManager
import android.util.Log
import androidx.core.app.NotificationCompat
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.Response
import okhttp3.WebSocket
import okhttp3.WebSocketListener
import org.json.JSONObject
import java.net.URLEncoder
import java.util.concurrent.TimeUnit

/**
 * Foreground service that OWNS the relay WebSocket, independent of the
 * Flutter activity. Closing/swiping away the app UI does not disconnect:
 * this service stays up (START_STICKY + persistent notification),
 * auto-reconnects with backoff, and on an incoming call rings
 * (ringtone + vibration) with a full-screen notification.
 * Only a force-stop (or OEM killing despite FGS) stops it; that case
 * needs FCM wake-up, a later production step.
 */
class RingService : Service() {
    private val handler = Handler(Looper.getMainLooper())
    private var client: OkHttpClient? = null
    private var socket: WebSocket? = null
    @Volatile private var connected = false
    private var backoffMs = 2_000L
    private var relayUrl = ""
    private var token = ""
    private var player: MediaPlayer? = null
    private var wakeLock: PowerManager.WakeLock? = null

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        super.onCreate()
        instance = this
        createChannels()
        startForegroundSafely("بيتصل…")
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        try {
            when (intent?.action) {
                ACTION_RESPOND -> {
                    val callId = intent.getStringExtra("call_id") ?: pendingCallId
                    val status = intent.getStringExtra("status") ?: "rejected"
                    val reply = intent.getStringExtra("reply")
                    if (callId != null) sendResponse(callId, status, reply)
                    stopRinging()
                    cancelCallNotification()
                    pendingCallJson = null; pendingCallId = null
                    broadcast(EVENT_CALL_ENDED, null)
                }
                ACTION_STOP_RINGING -> { stopRinging(); cancelCallNotification() }
                else -> {
                    val newUrl = intent?.getStringExtra("relay_url")
                    val newToken = intent?.getStringExtra("token")
                    if (!newUrl.isNullOrBlank() && !newToken.isNullOrBlank()) {
                        saveNativePrefs(this, newUrl, newToken)
                    }
                    loadSettings()
                    if (!allowCalls(this)) {
                        updateStatusNotification("الرنين موقوف — افتح الزرار في التطبيق عشان تستقبل مكالمات")
                    } else if (relayUrl.isBlank() || token.isBlank()) {
                        updateStatusNotification("افتح التطبيق وحط التوكن عشان تتصل")
                    } else if (!connected && socket == null) {
                        connect()
                    } else if (intent?.getBooleanExtra("restart", false) == true) {
                        socket?.close(1000, "settings changed"); socket = null
                        connected = false; backoffMs = 2_000L; connect()
                    }
                }
            }
        } catch (e: Exception) {
            Log.e(TAG, "onStartCommand failed", e)
        }
        return START_STICKY
    }

    override fun onDestroy() {
        // System is killing us despite FGS: START_STICKY will restart us.
        connected = false
        socket?.close(1000, "service destroyed"); socket = null
        stopRinging()
        if (instance === this) instance = null
        super.onDestroy()
    }

    private fun loadSettings() {
        val native = getSharedPreferences(NATIVE_PREFS, Context.MODE_PRIVATE)
        relayUrl = native.getString("relay_url", "") ?: ""
        token = native.getString("token", "") ?: ""
        if (relayUrl.isBlank() || token.isBlank()) {
            // Flutter shared_preferences: file FlutterSharedPreferences,
            // keys prefixed with "flutter.".
            val flutter = getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE)
            if (relayUrl.isBlank()) relayUrl = flutter.getString("flutter.relay_url", "") ?: ""
            if (token.isBlank()) token = flutter.getString("flutter.token", "") ?: ""
            if (relayUrl.isNotBlank() && token.isNotBlank()) saveNativePrefs(this, relayUrl, token)
        }
    }

    private fun connect() {
        if (!allowCalls(this)) {
            Log.i(TAG, "allowCalls=false, not connecting")
            updateStatusNotification("الرنين موقوف — افتح الزرار في التطبيق عشان تستقبل مكالمات")
            return
        }
        if (token.isBlank() || relayUrl.isBlank()) return
        try {
            val base = relayUrl.trim().trimEnd('/')
            val url = "$base/ws?token=" + URLEncoder.encode(token.trim(), "UTF-8")
            val c = client ?: OkHttpClient.Builder()
                .pingInterval(20, TimeUnit.SECONDS)
                .connectTimeout(15, TimeUnit.SECONDS)
                .readTimeout(0, TimeUnit.MILLISECONDS)
                .build().also { client = it }
            Log.i(TAG, "connecting to relay")
            socket = c.newWebSocket(Request.Builder().url(url).build(), listener)
        } catch (e: Exception) {
            Log.e(TAG, "connect failed", e)
            scheduleReconnect()
        }
    }

    private val listener = object : WebSocketListener() {
        override fun onOpen(ws: WebSocket, response: Response) {
            connected = true; backoffMs = 2_000L
            Log.i(TAG, "relay socket OPEN")
            handler.post {
                updateStatusNotification("متصلة وجاهزة — الـ agent يقدر يرن عليك")
                broadcast(EVENT_STATUS, null)
            }
        }

        override fun onMessage(ws: WebSocket, text: String) {
            try {
                val msg = JSONObject(text)
                when (msg.optString("type")) {
                    "incoming_call" -> handler.post { onIncomingCall(text, msg) }
                    "call_handled" -> handler.post {
                        if (msg.optString("call_id") == pendingCallId) {
                            stopRinging(); cancelCallNotification()
                            pendingCallJson = null; pendingCallId = null
                            broadcast(EVENT_CALL_ENDED, null)
                        }
                    }
                    "connected" -> {
                        connected = true
                        handler.post { broadcast(EVENT_STATUS, null) }
                    }
                }
            } catch (e: Exception) { Log.e(TAG, "bad message", e) }
        }

        override fun onClosing(ws: WebSocket, code: Int, reason: String) {
            ws.close(1000, null)
        }

        override fun onClosed(ws: WebSocket, code: Int, reason: String) {
            Log.i(TAG, "relay socket CLOSED $code $reason")
            onDisconnected()
        }

        override fun onFailure(ws: WebSocket, t: Throwable, response: Response?) {
            Log.e(TAG, "relay socket FAILURE ${t.message}")
            onDisconnected()
        }
    }

    private fun onDisconnected() {
        connected = false; socket = null
        handler.post {
            updateStatusNotification("الاتصال وقع — بيحاول يوصل تاني…")
            broadcast(EVENT_STATUS, null)
            scheduleReconnect()
        }
    }

    private fun scheduleReconnect() {
        handler.removeCallbacks(reconnectRunnable)
        handler.postDelayed(reconnectRunnable, backoffMs)
        backoffMs = (backoffMs * 2).coerceAtMost(60_000L)
    }

    private val reconnectRunnable = Runnable {
        loadSettings()
        if (!connected && socket == null) connect()
    }

    private fun onIncomingCall(rawJson: String, msg: JSONObject) {
        pendingCallJson = rawJson
        pendingCallId = msg.optString("call_id")
        val agent = msg.optString("agent_name", "AI Agent")
        val reason = msg.optString("reason", "")
        Log.i(TAG, "incoming call from $agent")
        startRinging()
        showCallNotification(agent, reason, pendingCallId ?: "")
        broadcast(EVENT_INCOMING_CALL, rawJson)
    }

    fun sendResponse(callId: String, status: String, reply: String?): Boolean {
        val payload = JSONObject()
            .put("type", "call_response")
            .put("call_id", callId)
            .put("status", status)
            .put("reply", reply ?: JSONObject.NULL)
            .toString()
        val ok = socket?.send(payload) == true
        Log.i(TAG, "response sent=$ok status=$status")
        return ok
    }

    fun isConnected() = connected

    // ---- ringing -------------------------------------------------------

    private fun startRinging() {
        try {
            val pm = getSystemService(Context.POWER_SERVICE) as PowerManager
            @Suppress("DEPRECATION")
            wakeLock = pm.newWakeLock(
                PowerManager.SCREEN_BRIGHT_WAKE_LOCK or PowerManager.ACQUIRE_CAUSES_WAKEUP,
                "ringme:incoming"
            ).apply { acquire(60_000) }
        } catch (_: Exception) {}
        try {
            stopPlayer()
            val afd = assets.openFd("flutter_assets/assets/ringtone.wav")
            player = MediaPlayer().apply {
                setAudioAttributes(
                    AudioAttributes.Builder()
                        .setUsage(AudioAttributes.USAGE_NOTIFICATION_RINGTONE)
                        .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION)
                        .build()
                )
                setDataSource(afd.fileDescriptor, afd.startOffset, afd.length)
                isLooping = true
                prepare(); start()
            }
            afd.close()
        } catch (e: Exception) { Log.e(TAG, "ringtone failed", e) }
        try {
            val vibrator: Vibrator? = if (Build.VERSION.SDK_INT >= 31) {
                (getSystemService(Context.VIBRATOR_MANAGER_SERVICE) as VibratorManager).defaultVibrator
            } else {
                @Suppress("DEPRECATION")
                getSystemService(Context.VIBRATOR_SERVICE) as Vibrator
            }
            val pattern = longArrayOf(0, 600, 400, 600, 1200)
            if (Build.VERSION.SDK_INT >= 26) {
                vibrator?.vibrate(VibrationEffect.createWaveform(pattern, 0))
            } else {
                @Suppress("DEPRECATION") vibrator?.vibrate(pattern, 0)
            }
        } catch (_: Exception) {}
        // Safety: never ring forever if nobody answers (relay times out 60s).
        handler.removeCallbacks(stopRingingRunnable)
        handler.postDelayed(stopRingingRunnable, 65_000)
    }

    private val stopRingingRunnable = Runnable {
        stopRinging(); cancelCallNotification()
    }

    fun stopRinging() {
        handler.removeCallbacks(stopRingingRunnable)
        stopPlayer()
        try {
            val vibrator: Vibrator? = if (Build.VERSION.SDK_INT >= 31) {
                (getSystemService(Context.VIBRATOR_MANAGER_SERVICE) as VibratorManager).defaultVibrator
            } else {
                @Suppress("DEPRECATION")
                getSystemService(Context.VIBRATOR_SERVICE) as Vibrator
            }
            vibrator?.cancel()
        } catch (_: Exception) {}
        try { wakeLock?.let { if (it.isHeld) it.release() } } catch (_: Exception) {}
    }

    private fun stopPlayer() {
        try { player?.stop() } catch (_: Exception) {}
        try { player?.release() } catch (_: Exception) {}
        player = null
    }

    // ---- notifications -------------------------------------------------

    private fun createChannels() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val nm = getSystemService(NOTIFICATION_SERVICE) as NotificationManager
        nm.createNotificationChannel(
            NotificationChannel(STATUS_CHANNEL_ID, "حالة الاتصال",
                NotificationManager.IMPORTANCE_LOW)
                .apply { description = "رنة متصلة وجاهزة تستقبل مكالمات" }
        )
        nm.createNotificationChannel(
            NotificationChannel(CALL_CHANNEL_ID, "مكالمات واردة",
                NotificationManager.IMPORTANCE_HIGH).apply {
                description = "تنبيهات المكالمات الواردة من الـ agent"
                enableVibration(true)
                lockscreenVisibility = android.app.Notification.VISIBILITY_PUBLIC
            }
        )
    }

    private fun statusNotification(text: String): android.app.Notification {
        val openApp = PendingIntent.getActivity(
            this, 1, Intent(this, MainActivity::class.java),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )
        return NotificationCompat.Builder(this, STATUS_CHANNEL_ID)
            .setSmallIcon(R.drawable.ic_stat_ringme)
            .setContentTitle("رنة 🌵")
            .setContentText(text)
            .setPriority(NotificationCompat.PRIORITY_LOW)
            .setOngoing(true)
            .setContentIntent(openApp)
            .build()
    }

    private fun startForegroundSafely(text: String) {
        try {
            if (Build.VERSION.SDK_INT >= 34) {
                startForeground(STATUS_NOTIFICATION_ID, statusNotification(text),
                    ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE)
            } else {
                startForeground(STATUS_NOTIFICATION_ID, statusNotification(text))
            }
        } catch (e: Exception) {
            Log.e(TAG, "startForeground failed", e)
        }
    }

    private fun updateStatusNotification(text: String) {
        try {
            val nm = getSystemService(NOTIFICATION_SERVICE) as NotificationManager
            nm.notify(STATUS_NOTIFICATION_ID, statusNotification(text))
        } catch (_: Exception) {}
    }

    private fun showCallNotification(agent: String, reason: String, callId: String) {
        val openIntent = Intent(this, MainActivity::class.java).apply {
            flags = Intent.FLAG_ACTIVITY_NEW_TASK or
                Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_SINGLE_TOP
            putExtra("incoming_call", true)
        }
        val fullScreen = PendingIntent.getActivity(
            this, 0, openIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )
        fun actionIntent(code: Int, status: String): PendingIntent {
            val i = Intent(this, RingService::class.java).apply {
                action = ACTION_RESPOND
                putExtra("call_id", callId); putExtra("status", status)
            }
            return PendingIntent.getService(
                this, code, i,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
            )
        }
        val notification = NotificationCompat.Builder(this, CALL_CHANNEL_ID)
            .setSmallIcon(R.drawable.ic_stat_ringme)
            .setContentTitle("📞 $agent بيرن عليك")
            .setContentText(if (reason.isEmpty()) "مكالمة واردة من رنة" else reason)
            .setPriority(NotificationCompat.PRIORITY_MAX)
            .setCategory(NotificationCompat.CATEGORY_CALL)
            .setVisibility(NotificationCompat.VISIBILITY_PUBLIC)
            .setOngoing(true)
            .setAutoCancel(false)
            .setFullScreenIntent(fullScreen, true)
            .setContentIntent(fullScreen)
            .addAction(0, "رد", fullScreen)
            .addAction(0, "بعدين", actionIntent(11, "snoozed"))
            .addAction(0, "رفض", actionIntent(12, "rejected"))
            .build()
        val nm = getSystemService(NOTIFICATION_SERVICE) as NotificationManager
        nm.notify(CALL_NOTIFICATION_ID, notification)
    }

    private fun cancelCallNotification() {
        try {
            val nm = getSystemService(NOTIFICATION_SERVICE) as NotificationManager
            nm.cancel(CALL_NOTIFICATION_ID)
        } catch (_: Exception) {}
    }

    private fun broadcast(event: String, data: String?) {
        val i = Intent(ACTION_EVENT).setPackage(packageName)
        i.putExtra("event", event)
        if (data != null) i.putExtra("data", data)
        i.putExtra("connected", connected)
        sendBroadcast(i)
    }

    companion object {
        const val TAG = "RingmeService"
        const val STATUS_CHANNEL_ID = "ringme_status"
        const val CALL_CHANNEL_ID = "ringme_calls"
        const val STATUS_NOTIFICATION_ID = 2002
        const val CALL_NOTIFICATION_ID = 2001
        const val ACTION_RESPOND = "tech.apishoky.ringme_app.RESPOND"
        const val ACTION_STOP_RINGING = "tech.apishoky.ringme_app.STOP_RINGING"
        const val ACTION_EVENT = "tech.apishoky.ringme_app.EVENT"
        const val EVENT_INCOMING_CALL = "incoming_call"
        const val EVENT_CALL_ENDED = "call_ended"
        const val EVENT_STATUS = "status"
        const val NATIVE_PREFS = "ringme_native"

        @Volatile var instance: RingService? = null
        @Volatile var pendingCallJson: String? = null
        @Volatile var pendingCallId: String? = null

        fun allowCalls(context: Context): Boolean =
            context.getSharedPreferences(NATIVE_PREFS, Context.MODE_PRIVATE)
                .getBoolean("allow_calls", true)

        fun setAllowCalls(context: Context, allow: Boolean) {
            context.getSharedPreferences(NATIVE_PREFS, Context.MODE_PRIVATE).edit()
                .putBoolean("allow_calls", allow).apply()
        }

        fun saveNativePrefs(context: Context, url: String, token: String) {
            context.getSharedPreferences(NATIVE_PREFS, Context.MODE_PRIVATE).edit()
                .putString("relay_url", url.trim())
                .putString("token", token.trim())
                .apply()
        }

        fun start(context: Context, url: String? = null, token: String? = null,
                  restart: Boolean = false) {
            val i = Intent(context, RingService::class.java)
            if (url != null) i.putExtra("relay_url", url)
            if (token != null) i.putExtra("token", token)
            i.putExtra("restart", restart)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                context.startForegroundService(i)
            } else {
                context.startService(i)
            }
        }
    }
}
