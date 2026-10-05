package com.metaxperts.GPS_Workforce_Monitor

import android.app.AlarmManager
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.os.IBinder

// v10.5 (audit 12 / DEAD CODE): the on-phone geofence-violation service is gone — the server
// judges exits from the points. What is left is a ONE-RELEASE cleanup for phones updated while
// the old service ran: its restart alarm (request 88) and its notifications (3001, 3002).
// The manifest entries for this service and its receiver can be removed in the next release
// together with this file.
class GeofenceViolationNotificationService : Service() {
    override fun onBind(intent: Intent?): IBinder? = null
    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        stopService(this)
        stopSelf()
        return START_NOT_STICKY
    }

    companion object {
        private const val ACTION_RESTART = "com.metaxperts.GPS_Workforce_Monitor.GEOFENCE_RESTART"
        private const val ALARM_REQUEST_CODE = 88

        fun stopService(context: Context) {
            try {
                val intent = Intent(context, BootAndAlarmReceiver::class.java).apply { action = ACTION_RESTART }
                val pi = PendingIntent.getBroadcast(context, ALARM_REQUEST_CODE, intent,
                    PendingIntent.FLAG_NO_CREATE or PendingIntent.FLAG_IMMUTABLE)
                if (pi != null) {
                    (context.getSystemService(Context.ALARM_SERVICE) as AlarmManager).cancel(pi)
                    pi.cancel()
                }
                val nm = context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
                nm.cancel(3001)
                nm.cancel(3002)
            } catch (_: Exception) {}
        }
    }

    /** The old alarm's receiver: only cleans up. */
    class BootAndAlarmReceiver : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) = stopService(context)
    }
}
