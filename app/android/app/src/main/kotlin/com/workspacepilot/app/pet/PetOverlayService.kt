package com.workspacepilot.app.pet

import com.workspacepilot.app.i18n.AppStrings
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.IBinder
import android.util.Log
import com.workspacepilot.app.MainActivity
import com.workspacepilot.app.R

/**
 * Keeps the process (and with it Dart's connection to a remote host) up while the pet is out and
 * WorkspacePilotService isn't running — someone who only uses remote hosts. With the local engine running,
 * WorkspacePilotService already does this and the pet rides on it. Not sticky: without the app's Dart side
 * there is nothing to show, so it isn't brought back after the process dies.
 */
class PetOverlayService : Service() {
    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent?.action == ACTION_SNOOZE) {
            PetOverlay.snoozeToday()
            return START_NOT_STICKY
        }
        ensureChannel(this)
        val n = notification(this)
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
                startForeground(NOTIFICATION_ID, n, ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE)
            } else {
                startForeground(NOTIFICATION_ID, n)
            }
            startPending = false
            if (!wantRunning) {
                running = false
                stopForeground(STOP_FOREGROUND_REMOVE)
                stopSelf(startId)
                return START_NOT_STICKY
            }
            running = true
        } catch (e: Exception) {
            Log.w("WorkspacePilotPet", "pet service could not go foreground", e)
            startPending = false
            running = false
            stopSelf(startId)
        }
        return START_NOT_STICKY
    }

    override fun onDestroy() {
        startPending = false
        running = false
        super.onDestroy()
    }

    companion object {
        private const val ACTION_SNOOZE = "com.workspacepilot.app.PET_SNOOZE"
        private const val CHANNEL_ID = "dsh-pet"
        private const val NOTIFICATION_ID = 3090

        @Volatile var running = false
            private set
        @Volatile private var startPending = false
        @Volatile private var wantRunning = false

        /** Starts or stops the service to match [on]; defers stop while startForeground is pending. */
        fun ensure(context: Context, on: Boolean) {
            wantRunning = on
            if (on) {
                if (running || startPending) return
                try {
                    startPending = true
                    context.startForegroundService(Intent(context, PetOverlayService::class.java))
                } catch (e: Exception) {
                    startPending = false
                    running = false
                    Log.w("WorkspacePilotPet", "pet service start refused", e)
                }
            } else {
                if (startPending) return // onStartCommand will call startForeground() then stopSelf()
                if (!running) return
                try {
                    context.stopService(Intent(context, PetOverlayService::class.java))
                    running = false
                } catch (e: Exception) {
                    Log.w("WorkspacePilotPet", "pet service stop refused", e)
                    running = false
                }
            }
        }

        private fun ensureChannel(context: Context) {
            val nm = context.getSystemService(NotificationManager::class.java) ?: return
            nm.createNotificationChannel(
                NotificationChannel(CHANNEL_ID, AppStrings.get(context, R.string.pet_channel), NotificationManager.IMPORTANCE_MIN).apply {
                    setShowBadge(false)
                },
            )
        }

        private fun notification(context: Context): Notification {
            val open = PendingIntent.getActivity(
                context, NOTIFICATION_ID,
                Intent(context, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP),
                PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
            )
            val snooze = PendingIntent.getService(
                context, NOTIFICATION_ID + 1,
                Intent(context, PetOverlayService::class.java).setAction(ACTION_SNOOZE),
                PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
            )
            return Notification.Builder(context, CHANNEL_ID)
                .setSmallIcon(R.drawable.ic_stat_workspace_pilot)
                .setContentTitle(AppStrings.APP_NAME)
                .setContentText(AppStrings.get(context, R.string.pet_running))
                .setOngoing(true)
                .setContentIntent(open)
                .addAction(Notification.Action.Builder(null, AppStrings.get(context, R.string.pet_snooze), snooze).build())
                .build()
        }
    }
}
