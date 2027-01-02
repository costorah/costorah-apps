package com.costorah.phone.push

import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import androidx.core.app.NotificationCompat
import androidx.core.app.NotificationManagerCompat
import com.costorah.phone.MainActivity
import com.costorah.phone.R

/** Lock-screen alerts. The text is always generic; nothing from the push payload is shown. */
object Alerts {
    const val CHANNEL = "laptop-decisions"
    const val EXTRA_OPEN_APPROVALS = "open_approvals"
    private const val ID = 1

    fun ensureChannel(context: Context) {
        val manager = context.getSystemService(NotificationManager::class.java) ?: return
        manager.createNotificationChannel(
            NotificationChannel(CHANNEL, "Laptop decisions", NotificationManager.IMPORTANCE_HIGH).apply {
                description = "When a laptop is waiting for you to approve or deny."
            },
        )
    }

    fun showLaptopNeedsDecision(context: Context) {
        ensureChannel(context)
        val open = Intent(context, MainActivity::class.java).apply {
            flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
            putExtra(EXTRA_OPEN_APPROVALS, true)
        }
        val pending = PendingIntent.getActivity(
            context,
            1,
            open,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
        val notification = NotificationCompat.Builder(context, CHANNEL)
            .setSmallIcon(R.drawable.ic_stat_costorah)
            .setContentTitle(PushRegistration.TITLE)
            .setContentText(PushRegistration.BODY)
            .setStyle(NotificationCompat.BigTextStyle().bigText(PushRegistration.BODY))
            .setAutoCancel(true)
            .setContentIntent(pending)
            .setPriority(NotificationCompat.PRIORITY_HIGH)
            .setCategory(NotificationCompat.CATEGORY_STATUS)
            .build()
        try {
            NotificationManagerCompat.from(context).notify(ID, notification)
        } catch (_: SecurityException) {
        }
    }

    fun wantsApprovals(intent: Intent?): Boolean =
        intent?.getBooleanExtra(EXTRA_OPEN_APPROVALS, false) == true
}
