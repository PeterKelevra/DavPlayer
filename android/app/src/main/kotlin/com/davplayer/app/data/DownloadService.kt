package com.davplayer.app.data

import android.Manifest
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.content.pm.ServiceInfo
import android.net.wifi.WifiManager
import android.os.Build
import android.os.IBinder
import android.os.PowerManager
import androidx.core.app.NotificationCompat
import androidx.core.app.NotificationManagerCompat
import androidx.core.app.ServiceCompat
import androidx.core.content.ContextCompat
import com.davplayer.app.MainActivity
import com.davplayer.app.ui.formatBytes

/**
 * Servicio en primer plano mientras hay descargas activas: evita que Android cierre la app
 * a mitad de descarga y muestra el progreso (con botón para pausarlas) en una notificación.
 */
class DownloadService : Service() {
    private var wakeLock: PowerManager.WakeLock? = null
    private var wifiLock: WifiManager.WifiLock? = null

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent?.action == ACTION_PAUSE_ALL) {
            Downloads.pauseAll()
            return START_NOT_STICKY
        }
        val type = if (Build.VERSION.SDK_INT >= 29) ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC else 0
        runCatching { ServiceCompat.startForeground(this, NOTIFICATION_ID, buildNotification(this), type) }
            .onFailure { stopSelf(); return START_NOT_STICKY }
        acquireLocks()
        if (Downloads.active.isEmpty()) stop()
        return START_NOT_STICKY
    }

    /** Android 15 limita el tiempo de los servicios «dataSync»: se pausa todo para poder reanudar luego. */
    override fun onTimeout(startId: Int, fgsType: Int) {
        Downloads.pauseAll("Pausada por el sistema. Pulsa reanudar para seguir.")
        stop()
    }

    override fun onDestroy() {
        releaseLocks()
        running = false
        super.onDestroy()
    }

    private fun stop() {
        releaseLocks()
        ServiceCompat.stopForeground(this, ServiceCompat.STOP_FOREGROUND_REMOVE)
        stopSelf()
        running = false
    }

    private fun acquireLocks() {
        if (wakeLock == null) {
            wakeLock = getSystemService(PowerManager::class.java)
                .newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "DavPlayer:downloads").apply { setReferenceCounted(false); acquire() }
        }
        if (wifiLock == null) {
            @Suppress("DEPRECATION")
            wifiLock = applicationContext.getSystemService(WifiManager::class.java)
                ?.createWifiLock(WifiManager.WIFI_MODE_FULL_HIGH_PERF, "DavPlayer:downloads")
                ?.apply { setReferenceCounted(false); acquire() }
        }
    }

    private fun releaseLocks() {
        wakeLock?.takeIf { it.isHeld }?.release(); wakeLock = null
        wifiLock?.takeIf { it.isHeld }?.release(); wifiLock = null
    }

    companion object {
        private const val CHANNEL = "downloads_progress"
        private const val NOTIFICATION_ID = 0x0D0A
        private const val ACTION_PAUSE_ALL = "com.davplayer.app.PAUSE_ALL_DOWNLOADS"
        private var running = false
        private var lastNotify = 0L

        /** Arranca, actualiza o para el servicio según haya o no descargas activas. */
        fun update(context: Context) {
            val active = Downloads.active
            if (active.isEmpty()) {
                if (running) {
                    running = false
                    context.stopService(Intent(context, DownloadService::class.java))
                }
                return
            }
            if (!running) {
                running = true
                lastNotify = 0
                runCatching { ContextCompat.startForegroundService(context, Intent(context, DownloadService::class.java)) }
                    .onFailure { running = false }
                return
            }
            val now = System.currentTimeMillis()
            if (now - lastNotify < 1000) return
            lastNotify = now
            if (Build.VERSION.SDK_INT >= 33 &&
                ContextCompat.checkSelfPermission(context, Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED
            ) return
            NotificationManagerCompat.from(context).notify(NOTIFICATION_ID, buildNotification(context))
        }

        private fun buildNotification(context: Context): android.app.Notification {
            val manager = context.getSystemService(NotificationManager::class.java)
            if (manager.getNotificationChannel(CHANNEL) == null) {
                manager.createNotificationChannel(
                    NotificationChannel(CHANNEL, "Descargas en curso", NotificationManager.IMPORTANCE_LOW)
                        .apply { description = "Progreso de las descargas" }
                )
            }
            val active = Downloads.active
            val total = active.sumOf { it.totalBytes }
            val written = active.sumOf { it.bytesWritten }
            val first = active.firstOrNull()
            val title = when {
                active.size > 1 -> "Descargando ${active.size} archivos"
                first != null -> first.title + (first.subtitle?.let { " · $it" } ?: "")
                else -> "Descargas"
            }
            val text = first?.errorMessage
                ?: if (total > 0) "${formatBytes(written)} de ${formatBytes(total)} · ${(written * 100 / total)}%" else "Preparando…"
            val open = PendingIntent.getActivity(
                context, NOTIFICATION_ID,
                Intent(context, MainActivity::class.java)
                    .putExtra(MainActivity.EXTRA_OPEN_DOWNLOADS, true)
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP),
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
            )
            val pause = PendingIntent.getService(
                context, 1, Intent(context, DownloadService::class.java).setAction(ACTION_PAUSE_ALL),
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
            )
            return NotificationCompat.Builder(context, CHANNEL)
                .setSmallIcon(android.R.drawable.stat_sys_download)
                .setContentTitle(title)
                .setContentText(text)
                .setProgress(100, if (total > 0) (written * 100 / total).toInt() else 0, total <= 0)
                .setOngoing(true)
                .setOnlyAlertOnce(true)
                .setSilent(true)
                .setContentIntent(open)
                .addAction(0, "Pausar", pause)
                .setForegroundServiceBehavior(NotificationCompat.FOREGROUND_SERVICE_IMMEDIATE)
                .build()
        }

    }
}
