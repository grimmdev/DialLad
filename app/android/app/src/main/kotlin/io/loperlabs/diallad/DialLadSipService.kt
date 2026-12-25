package io.loperlabs.diallad

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.IBinder
import android.os.PowerManager
import androidx.core.app.NotificationCompat

class DialLadSipService : Service() {
    companion object {
        const val CHANNEL_STATUS = "diallad_sip_status"
        const val CHANNEL_CALLS = "diallad_incoming_calls"
        const val ACTION_START = "io.loperlabs.diallad.action.START"
        const val ACTION_STOP = "io.loperlabs.diallad.action.STOP"
        const val ACTION_INCOMING = "io.loperlabs.diallad.action.INCOMING"
        const val EXTRA_CALLER = "caller"
        private const val STATUS_NOTIF_ID = 1001
        private const val CALL_NOTIF_ID = 1002
    }

    private var wakeLock: PowerManager.WakeLock? = null

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        super.onCreate()
        ensureChannels()
        val pm = getSystemService(POWER_SERVICE) as PowerManager
        wakeLock = pm.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "DialLad::SipKeepAlive").apply {
            setReferenceCounted(false)
        }
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        when (intent?.action) {
            ACTION_STOP -> {
                releaseWakeLock()
                stopForeground(STOP_FOREGROUND_REMOVE)
                stopSelf()
                return START_NOT_STICKY
            }
            ACTION_INCOMING -> {
                val caller = intent.getStringExtra(EXTRA_CALLER) ?: "Unknown"
                postIncomingCallNotification(caller)
            }
            else -> {
                acquireWakeLock()
                val notif = buildStatusNotification("Ready for incoming calls")
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                    startForeground(
                        STATUS_NOTIF_ID,
                        notif,
                        ServiceInfo.FOREGROUND_SERVICE_TYPE_PHONE_CALL
                    )
                } else {
                    startForeground(STATUS_NOTIF_ID, notif)
                }
            }
        }
        return START_STICKY
    }

    private fun acquireWakeLock() {
        if (wakeLock?.isHeld != true) {
            wakeLock?.acquire(10 * 60 * 1000L) // renewed when app interacts
        }
    }

    private fun releaseWakeLock() {
        if (wakeLock?.isHeld == true) {
            wakeLock?.release()
        }
    }

    private fun ensureChannels() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val nm = getSystemService(NotificationManager::class.java)
        nm.createNotificationChannel(
            NotificationChannel(
                CHANNEL_STATUS,
                "Phone Service Status",
                NotificationManager.IMPORTANCE_LOW
            ).apply {
                description = "Keeps DialLad connected for incoming calls"
            }
        )
        nm.createNotificationChannel(
            NotificationChannel(
                CHANNEL_CALLS,
                "Incoming Calls",
                NotificationManager.IMPORTANCE_HIGH
            ).apply {
                description = "Alerts for incoming Ooma calls"
                enableVibration(true)
            }
        )
    }

    private fun launchIntent(): PendingIntent {
        val intent = Intent(this, MainActivity::class.java).apply {
            flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
        }
        return PendingIntent.getActivity(
            this,
            0,
            intent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )
    }

    private fun buildStatusNotification(text: String): Notification {
        return NotificationCompat.Builder(this, CHANNEL_STATUS)
            .setSmallIcon(R.mipmap.ic_launcher)
            .setContentTitle("DialLad")
            .setContentText(text)
            .setOngoing(true)
            .setContentIntent(launchIntent())
            .setPriority(NotificationCompat.PRIORITY_LOW)
            .build()
    }

    private fun postIncomingCallNotification(caller: String) {
        val nm = getSystemService(NotificationManager::class.java)
        val pending = launchIntent()
        val notif = NotificationCompat.Builder(this, CHANNEL_CALLS)
            .setSmallIcon(R.mipmap.ic_launcher)
            .setContentTitle("Incoming call")
            .setContentText(caller)
            .setCategory(NotificationCompat.CATEGORY_CALL)
            .setPriority(NotificationCompat.PRIORITY_MAX)
            .setAutoCancel(true)
            .setContentIntent(pending)
            .setFullScreenIntent(pending, true)
            .build()
        nm.notify(CALL_NOTIF_ID, notif)
    }

    override fun onDestroy() {
        releaseWakeLock()
        super.onDestroy()
    }
}
