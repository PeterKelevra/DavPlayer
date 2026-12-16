package com.davplayer.app.data

import android.Manifest
import android.app.DownloadManager
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import androidx.core.app.NotificationCompat
import androidx.core.app.NotificationManagerCompat
import androidx.core.content.ContextCompat
import com.davplayer.app.MainActivity

/** Notificaciones de descargas terminadas o fallidas (también con la app cerrada). */
object DownloadNotifier {
    private const val CHANNEL = "downloads"

    fun notify(context: Context, record: Downloads.Record) {
        if (Build.VERSION.SDK_INT >= 33 &&
            ContextCompat.checkSelfPermission(context, Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED
        ) return
        val manager = context.getSystemService(NotificationManager::class.java)
        if (manager.getNotificationChannel(CHANNEL) == null) {
            manager.createNotificationChannel(
                NotificationChannel(CHANNEL, "Descargas", NotificationManager.IMPORTANCE_DEFAULT)
                    .apply { description = "Aviso al terminar o fallar una descarga" }
            )
        }
        val name = record.title + (record.subtitle?.let { " · $it" } ?: "")
        val ok = record.state == Downloads.State.COMPLETED
        // Al tocarla se abre la app en la pestaña Descargas
        val open = PendingIntent.getActivity(
            context, record.id.hashCode(),
            Intent(context, MainActivity::class.java)
                .putExtra(MainActivity.EXTRA_OPEN_DOWNLOADS, true)
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
        val notification = NotificationCompat.Builder(context, CHANNEL)
            .setSmallIcon(if (ok) android.R.drawable.stat_sys_download_done else android.R.drawable.stat_notify_error)
            .setContentTitle(if (ok) "Descarga terminada" else "La descarga ha fallado")
            .setContentText(if (ok) "$name ya se puede ver sin conexión" else "$name: ${record.errorMessage ?: "error desconocido"}")
            .setStyle(NotificationCompat.BigTextStyle())
            .setContentIntent(open)
            .setAutoCancel(true)
            .build()
        NotificationManagerCompat.from(context).notify(record.id.hashCode(), notification)
    }
}

/** El gestor de descargas del sistema avisa al terminar (bien o mal), aunque la app esté cerrada. */
class DownloadCompleteReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action != DownloadManager.ACTION_DOWNLOAD_COMPLETE) return
        val id = intent.getLongExtra(DownloadManager.EXTRA_DOWNLOAD_ID, -1)
        if (id >= 0) Downloads.refreshSystemDownload(id)
    }
}
