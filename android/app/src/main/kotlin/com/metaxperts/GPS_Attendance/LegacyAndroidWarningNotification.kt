package com.metaxperts.GPS_Workforce_Monitor

import android.app.NotificationChannel
import android.app.NotificationManager
import android.content.Context
import android.os.Build
import androidx.core.app.NotificationCompat

object LegacyAndroidWarningNotification {
    private const val CHANNEL_ID = "legacy_android_warning"
    private const val NOTIFICATION_ID = 4814

    fun showIfLegacy(context: Context) {
        // v10.5 (audit MEDIUM): only phones below Android 10 (background-location model the app needs);
        // before, every phone up to Android 14 — i.e. nearly all — got this warning
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) return
        val manager = context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            manager.createNotificationChannel(NotificationChannel(
                CHANNEL_ID, "Device Compatibility Warnings", NotificationManager.IMPORTANCE_HIGH
            ).apply { description = "Warnings about Android version compatibility" })
        }
        manager.notify(NOTIFICATION_ID, NotificationCompat.Builder(context, CHANNEL_ID)
            .setSmallIcon(android.R.drawable.ic_dialog_alert)
            .setContentTitle("Device compatibility warning")
            .setContentText("Your device is not compatible with the latest app features.")
            .setStyle(NotificationCompat.BigTextStyle().bigText(
                "Your device is not compatible with the latest app features. Please update Android for the best experience."
            ))
            .setPriority(NotificationCompat.PRIORITY_HIGH).setAutoCancel(true).build())
    }
}
