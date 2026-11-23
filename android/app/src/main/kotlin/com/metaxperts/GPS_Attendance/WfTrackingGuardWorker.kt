package com.metaxperts.GPS_Workforce_Monitor

import android.content.Context
import androidx.work.ExistingPeriodicWorkPolicy
import androidx.work.PeriodicWorkRequestBuilder
import androidx.work.WorkManager
import androidx.work.Worker
import androidx.work.WorkerParameters
import java.util.concurrent.TimeUnit

/**
 * Build 94 (prod 31 Oct–14 Nov, vivo: 73 of 133 shifts under 60 points). Some makers kill the
 * whole process; the foreground service is not brought back and tracking stops for the shift.
 * While clocked in, this job runs about every 15 minutes and starts the service again. Starting
 * an already running service is harmless. It never clocks anyone in or out.
 * Build 98: the shift service (flutter_foreground_task, the old engine's tracker) too — WfShiftGuard.
 */
class WfTrackingGuardWorker(ctx: Context, params: WorkerParameters) : Worker(ctx, params) {
    override fun doWork(): Result {
        val prefs = applicationContext.getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE)
        if (!prefs.getBoolean("flutter.isClockedIn", false)) {
            cancel(applicationContext)
            return Result.success()
        }
        // Build 98: both services — the shift service records the points on the old engine
        WfShiftGuard.ensure(applicationContext, "guard")
        return Result.success()
    }

    companion object {
        private const val NAME = "wf_tracking_guard"

        fun schedule(context: Context) {
            try {
                val req = PeriodicWorkRequestBuilder<WfTrackingGuardWorker>(15, TimeUnit.MINUTES).build()
                WorkManager.getInstance(context).enqueueUniquePeriodicWork(NAME, ExistingPeriodicWorkPolicy.KEEP, req)
            } catch (_: Exception) {}
        }

        fun cancel(context: Context) {
            try { WorkManager.getInstance(context).cancelUniqueWork(NAME) } catch (_: Exception) {}
        }
    }
}
