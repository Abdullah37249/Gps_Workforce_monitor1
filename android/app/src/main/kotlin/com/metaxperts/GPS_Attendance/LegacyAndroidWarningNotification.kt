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
            .setContentTitle("Your phone is too old for reliable tracking")
            .setContentText("Android 8–9 cannot keep tracking reliably in the background.")
            .setStyle(NotificationCompat.BigTextStyle().bigText(
                "Your phone runs Android ${Build.VERSION.RELEASE}. Background tracking and automatic clock-out are not reliable below Android 10, and support for it will end in a later version. Please use a phone with Android 10 or newer — Android 12+ is recommended."
            ))
            .setPriority(NotificationCompat.PRIORITY_HIGH).setAutoCancel(true).build())
    }
}
