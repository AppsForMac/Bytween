package io.github.appsformac.bytween

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.Bundle
import android.os.IBinder
import android.os.PowerManager

internal data class TransferStatus(
    val state: String,
    val count: Int = 0,
    val percent: Int? = null,
    val etaSeconds: Long? = null,
) {
    val active get() = state in setOf("waiting", "sending", "receiving", "transferring")

    val title: String get() = when (state) {
        "waiting" -> "Waiting for approval"
        "sending" -> "Sending with Bytween"
        "receiving" -> "Receiving with Bytween"
        "transferring" -> "Bytween transfers"
        "complete" -> "Bytween transfer complete"
        "paused" -> "Bytween transfer paused"
        "interrupted" -> "Bytween transfer interrupted"
        "declined" -> "Bytween transfer declined"
        else -> "Bytween transfer stopped"
    }

    val detail: String get() {
        val eta = etaSeconds?.let { seconds ->
            when {
                seconds >= 3600 -> "${seconds / 3600} h ${seconds / 60 % 60} min left"
                seconds >= 60 -> "${seconds / 60} min ${seconds % 60} sec left"
                else -> "$seconds sec left"
            }
        }
        return listOfNotNull(
            if (count > 1) "$count transfers" else null,
            percent?.let { "$it%" },
            eta,
        ).joinToString(" · ").ifEmpty {
            if (state == "waiting") "Confirm on the receiving device." else "Open Bytween for details."
        }
    }
}

class TransferService : Service() {
    private var awake: PowerManager.WakeLock? = null
    private var foreground = false
    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent?.action == PAUSE) {
            if (instance === this) pauseTransfers?.invoke() else stopSelf(startId)
            return START_NOT_STICKY
        }
        starting = false
        instance = this
        val status = latest
        pendingFinal = null
        // Even a transfer that finished during startup must enter the foreground first.
val wanted=status?.takeIf {it.active} ?: TransferStatus("transferring")
        // Android can refuse the foreground (started from the background, or
        // the dataSync time limit is used up). An uncaught exception here
val shown=runCatching { present(wanted) }.isSuccess
        if (!shown) {
            instance = null
            stopSelf()
            return START_NOT_STICKY
        }
if(status?.active!=true){
            finish(status)
            return START_NOT_STICKY
        }
        return START_NOT_STICKY
    }

private fun present(status: TransferStatus) {
val shown=notification(this,status)
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
val type = ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC
                startForeground(NOTIFICATION, shown, type)
            } else {
                startForeground(NOTIFICATION, shown)
            }
            foreground = true
        } catch (error: RuntimeException) {
            // Android may refuse a type change from the background; keep the
            // current type and still show what is happening.
if(!foreground) throw error
            getSystemService(NotificationManager::class.java).notify(NOTIFICATION, shown)
        }
        if (awake?.isHeld != true) {
            awake = getSystemService(PowerManager::class.java)
                .newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "Bytween:transfer")
                .apply { acquire(6L * 60 * 60 * 1000) }
        }
    }

    override fun onTimeout(startId: Int, fgsType: Int) {
        pauseTransfers?.invoke()
            stopSelf()
    }

    override fun onDestroy() {
        if (instance === this) instance = null
        awake?.takeIf { it.isHeld }?.release()
        awake = null
        super.onDestroy()
    }

    private fun finish(status: TransferStatus?) {
        instance = null
        stopForeground(STOP_FOREGROUND_REMOVE)
        stopSelf()
        if (status != null) notifyFinal(this, status)
    }

    companion object {
        private const val CHANNEL = "bytween-transfer"
        private const val NOTIFICATION = 4101
        private const val FINAL_NOTIFICATION = 4102
        private const val PAUSE = "io.github.appsformac.bytween.PAUSE_TRANSFERS"
        // The platform extra is exposed through AndroidX NotificationCompat.
        private const val REQUEST_PROMOTION = "android.requestPromotedOngoing"
        internal const val OPEN = "io.github.appsformac.bytween.OPEN_TRANSFERS"
        private var instance: TransferService? = null
        private var latest: TransferStatus? = null
        private var starting = false
        private var pendingFinal: TransferStatus? = null
        var pauseTransfers: (() -> Unit)? = null

        internal fun update(context: Context, status: TransferStatus?) {
            latest = status
            refresh(context, status)
        }


        private fun refresh(context: Context, finished: TransferStatus?) {
            val status = latest
val wanted = status?.active==true
            val manager = context.getSystemService(NotificationManager::class.java)
            if (status?.active == true) manager.cancel(FINAL_NOTIFICATION)
            val service = instance
            when {
                starting -> if (finished != null && !finished.active) pendingFinal = finished
                wanted && service != null -> {
runCatching { service.present(requireNotNull(status)) }
                }
                wanted -> {
                    starting = runCatching {
                        val intent = Intent(context, TransferService::class.java)
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                            context.startForegroundService(intent)
                        } else {
                            context.startService(intent)
                        }
                        true
                    }.getOrDefault(false)
                }
                service != null -> service.finish(finished)
                finished != null -> notifyFinal(context, finished)
            }
        }

        private fun notifyFinal(context: Context, status: TransferStatus) {
            val manager = context.getSystemService(NotificationManager::class.java)
            manager.notify(FINAL_NOTIFICATION, notification(context, status))
        }

        private fun openIntent(context: Context) = PendingIntent.getActivity(
            context, 0, Intent(context, MainActivity::class.java).setAction(OPEN)
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_SINGLE_TOP),
            PendingIntent.FLAG_IMMUTABLE,
        )

        @Suppress("DEPRECATION")
        private fun channelBuilder(context: Context, id: String, title: String): Notification.Builder {
            if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return Notification.Builder(context)
            val manager = context.getSystemService(NotificationManager::class.java)
            manager.createNotificationChannel(NotificationChannel(id, title, NotificationManager.IMPORTANCE_LOW))
            return Notification.Builder(context, id)
        }

        private fun notification(context: Context, status: TransferStatus): Notification {
            val open = openIntent(context)
            val builder = channelBuilder(context, CHANNEL, "File transfers")
                .setSmallIcon(if (status.state == "receiving") android.R.drawable.stat_sys_download else android.R.drawable.stat_sys_upload)
                .setContentTitle(status.title)
                .setContentText(status.detail)
                .setContentIntent(open)
                .setVisibility(Notification.VISIBILITY_PRIVATE)
                .setOnlyAlertOnce(true)
                .setShowWhen(false)
                .setOngoing(status.active)
            if (status.active) {
                val pause = PendingIntent.getService(
                    context, 1, Intent(context, TransferService::class.java).setAction(PAUSE),
                    PendingIntent.FLAG_IMMUTABLE,
                )
                builder.addAction(Notification.Action.Builder(null, "Pause transfers", pause).build())
                if (Build.VERSION.SDK_INT >= 36 && status.state != "waiting") {
                    builder.setStyle(Notification.ProgressStyle()
                        .setProgressSegments(listOf(Notification.ProgressStyle.Segment(100)))
                        .setProgress(status.percent ?: 0)
                        .setProgressIndeterminate(status.percent == null))
                    status.percent?.let { builder.setShortCriticalText("$it%") }
                    builder.addExtras(Bundle().apply {
                        putBoolean(REQUEST_PROMOTION, true)
                    })
                } else {
                    builder.setProgress(100, status.percent ?: 0, status.percent == null)
                }
            } else {
                builder.setAutoCancel(true)
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) builder.setTimeoutAfter(2 * 60 * 1000L)
            }
            return builder.build()
        }
    }
}
