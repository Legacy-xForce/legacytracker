package com.legacy.legacytracker.tracking

import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.os.Build
import androidx.core.app.NotificationCompat
import com.legacy.legacytracker.MainActivity
import com.legacy.legacytracker.R
import com.legacy.legacytracker.updates.AppUpdater
import com.legacy.legacytracker.updates.UpdateWorker

/**
 * Target of the engine's PendingIntents: geofence exits, activity
 * transitions, low-power location results and the trip backstop alarm. These
 * arrive even when the app process is not running — Android starts it just
 * for the event — which is what lets tracking survive the app being closed.
 */
class TrackingReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val engine = TrackingEngine.get(context)
        val pending = goAsync()
        engine.post(
            {
                when (intent.action) {
                    ACTION_GEOFENCE -> engine.onGeofenceIntent(intent)
                    ACTION_ACTIVITY -> engine.onActivityIntent(intent)
                    ACTION_LOW_POWER -> engine.onLowPowerIntent(intent)
                    ACTION_ALARM -> engine.onAlarm()
                }
            },
            { pending.finish() },
        )
    }

    companion object {
        const val ACTION_GEOFENCE = "com.legacy.legacytracker.tracking.GEOFENCE"
        const val ACTION_ACTIVITY = "com.legacy.legacytracker.tracking.ACTIVITY"
        const val ACTION_LOW_POWER = "com.legacy.legacytracker.tracking.LOW_POWER"
        const val ACTION_ALARM = "com.legacy.legacytracker.tracking.ALARM"
    }
}

/** Geofences and activity registrations do not survive reboots; re-arm them. */
class BootReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action == Intent.ACTION_MY_PACKAGE_REPLACED) {
            AppUpdater.get(context).onPackageReplaced()
        }
        when (intent.action) {
            Intent.ACTION_BOOT_COMPLETED,
            Intent.ACTION_MY_PACKAGE_REPLACED,
            "android.intent.action.QUICKBOOT_POWERON",
            -> {
                val engine = TrackingEngine.get(context)
                val pending = goAsync()
                engine.post({ engine.onBoot() }, { pending.finish() })
            }
        }
    }
}

/**
 * Receives the server's tracking commands (FCM data messages carrying
 * `lt_cmd`) natively, through the same broadcast firebase_messaging listens
 * to — so a "someone opened the map" wake-up needs no Flutter engine and
 * responds within the brief background-start window a high-priority message
 * grants.
 */
class PushCommandReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        if (intent.getStringExtra("type") == "checkpoint_arrival") {
            showCheckpointArrival(context, intent)
            return
        }
        val command = intent.getStringExtra("lt_cmd") ?: return
        if (command == "update") {
            // A new release is out; see updates/AppUpdater.kt.
            UpdateWorker.runNow(context, "release announced")
            return
        }
        val ttl = intent.getStringExtra("lt_ttl")?.toIntOrNull() ?: 0
        val engine = TrackingEngine.get(context)
        val pending = goAsync()
        engine.post({ engine.onCommand(command, ttl) }, { pending.finish() })
    }

    private fun showCheckpointArrival(context: Context, intent: Intent) {
        val recipient = intent.getStringExtra("recipient_id") ?: return
        // A delivery already in flight can arrive after an account switch or
        // an offline sign-out. The local engine discards its account at logout.
        if (EngineState(context).userId != recipient) return
        val title = intent.getStringExtra("arrival_title") ?: return
        val body = intent.getStringExtra("arrival_body") ?: return
        val manager = context.getSystemService(NotificationManager::class.java)
        if (!manager.areNotificationsEnabled()) return

        val channelId = "lt_checkpoint_arrivals"
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            manager.createNotificationChannel(
                NotificationChannel(channelId, "Checkpoint arrivals", NotificationManager.IMPORTANCE_DEFAULT),
            )
        }
        val openApp = PendingIntent.getActivity(
            context, 0,
            Intent(context, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
            PendingIntent.FLAG_IMMUTABLE,
        )
        val notification = NotificationCompat.Builder(context, channelId)
            .setSmallIcon(R.drawable.ic_stat_tracking)
            .setContentTitle(title)
            .setContentText(body)
            .setStyle(NotificationCompat.BigTextStyle().bigText(body))
            .setVisibility(NotificationCompat.VISIBILITY_PRIVATE)
            .setContentIntent(openApp)
            .setAutoCancel(true)
            .setOnlyAlertOnce(true)
            .build()
        val messageId = intent.getStringExtra("google.message_id") ?: return
        manager.notify(messageId, 1, notification)
    }
}
