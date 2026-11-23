package com.metaxperts.GPS_Workforce_Monitor

import android.app.ActivityManager
import android.app.AlarmManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.os.Build
import androidx.core.content.ContextCompat
import com.pravera.flutter_foreground_task.models.ForegroundServiceAction
import com.pravera.flutter_foreground_task.models.ForegroundServiceStatus
import com.pravera.flutter_foreground_task.service.ForegroundService

/**
 * Build 98 (prod 23 Nov): the whole fleet records its points with the OLD engine — the Dart
 * tracker inside the flutter_foreground_task shift service. Build 94's guard brought back only
 * LocationMonitorService after a maker kill, so the points stayed off for the rest of the shift.
 *
 * While clocked in, the build 94 guard (WorkManager, about every 15 min) and an exact alarm every
 * 15 min now start BOTH services when they are not running:
 *   • LocationMonitorService (starting it while it runs is harmless);
 *   • the shift service — only when the app did not stop it itself (its status is not "stopped",
 *     which the app sets at every clock-out) and Android does not list it as running.
 * Android 12+ lets an exact alarm start a foreground service from the background; WorkManager may
 * only when the app is exempt from battery optimisation. A refused start is caught and the next
 * alarm tries again. It never clocks anyone in or out. A force stop cancels all alarms and jobs
 * until the app is opened again (Android's rule) — build 98's guide after a stop covers that.
 */
object WfShiftGuard {
    private const val TAG = "WfShiftGuard"
    private const val ALARM_REQ = 9811
    const val EVERY_MS = 15 * 60_000L

    /** Pure: start the shift service? Only when the app has not stopped it itself and it is not running. */
    internal fun shiftServiceDue(stoppedByApp: Boolean, running: Boolean): Boolean = !stoppedByApp && !running

    /** Clocked in: both services running, the next alarm armed. Not clocked in: the alarm and the job go. */
    fun ensure(context: Context, why: String) {
        val app = context.applicationContext
        val prefs = app.getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE)
        val clockedIn = try { prefs.getBoolean("flutter.isClockedIn", false) } catch (_: Exception) { false }
        if (!clockedIn) {
            cancel(app)
            WfTrackingGuardWorker.cancel(app)
            return
        }
        try { LocationMonitorService.start(app) } catch (_: Exception) {}
        startShiftService(app, why)
        arm(app)
    }

    /** The flutter_foreground_task shift service, started again when due. True = a start was sent. */
    fun startShiftService(context: Context, why: String): Boolean = try {
        val stopped = ForegroundServiceStatus.getData(context).isCorrectlyStopped()
        if (!shiftServiceDue(stopped, running = isRunning(context, ForegroundService::class.java.name))) {
            false
        } else {
            // the plugin's own restart path (as its RestartReceiver / RebootReceiver): stored options
            // and the Dart entry point are read again by the service
            ForegroundServiceStatus.setData(context, ForegroundServiceAction.RESTART)
            ContextCompat.startForegroundService(context, Intent(context, ForegroundService::class.java))
            android.util.Log.d(TAG, "shift service started again ($why)")
            true
        }
    } catch (e: Exception) {
        android.util.Log.w(TAG, "shift service not started ($why): ${e.message}")
        false
    }

    /** Android's list of this app's running services; unreadable = treated as running (no second start). */
    @Suppress("DEPRECATION")
    private fun isRunning(context: Context, className: String): Boolean = try {
        (context.getSystemService(Context.ACTIVITY_SERVICE) as ActivityManager)
            .getRunningServices(Int.MAX_VALUE).any { it.service.className == className }
    } catch (_: Exception) { true }

    /** The next check in [inMs] (default 15 min): exact when the phone allows exact alarms. */
    fun arm(context: Context, inMs: Long = EVERY_MS) {
        try {
            val am = context.getSystemService(Context.ALARM_SERVICE) as AlarmManager
            val at = System.currentTimeMillis() + inMs
            val pi = pending(context)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S && !am.canScheduleExactAlarms()) {
                am.setAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, at, pi)
            } else {
                am.setExactAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, at, pi)
            }
        } catch (e: Exception) {
            android.util.Log.w(TAG, "alarm not set: ${e.message}")
        }
    }

    fun cancel(context: Context) {
        try {
            (context.getSystemService(Context.ALARM_SERVICE) as AlarmManager).cancel(pending(context))
        } catch (_: Exception) {}
    }

    private fun pending(context: Context): PendingIntent = PendingIntent.getBroadcast(
        context, ALARM_REQ, Intent(context, WfShiftGuardReceiver::class.java),
        PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
}

/** Build 98: the guard's exact alarm. */
class WfShiftGuardReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent?) {
        WfShiftGuard.ensure(context, "alarm")
    }
}
