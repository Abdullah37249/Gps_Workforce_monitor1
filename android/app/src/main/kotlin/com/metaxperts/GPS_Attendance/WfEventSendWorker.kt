package com.metaxperts.GPS_Workforce_Monitor

// ═════════════════════════════════════════════════════════════════════════════
// WfEventSendWorker — v10.10 (audit week 1): sends the native event queue
// (location off/on, airplane, power on, fake GPS, time change …) without waiting
// for the employee to open the app.
//
// Before, the queue was only drained by the heartbeat, Home, a clock-out or the
// sign-out, so a closed app kept tamper events on the phone for days.
//   • after each queued event: one job ~30 s later (events close together go in one run);
//   • every 15 min while anything waits (periodic job, survives reboots).
// Both need a network. The job starts the Dart entry `nativeEventsEntry` (main.dart)
// in a short-lived headless engine; Dart holds the token and does the sending.
// ═════════════════════════════════════════════════════════════════════════════

import android.content.Context
import android.util.Log
import androidx.work.Constraints
import androidx.work.ExistingPeriodicWorkPolicy
import androidx.work.ExistingWorkPolicy
import androidx.work.NetworkType
import androidx.work.OneTimeWorkRequestBuilder
import androidx.work.PeriodicWorkRequestBuilder
import androidx.work.WorkManager
import androidx.work.Worker
import androidx.work.WorkerParameters
import java.util.concurrent.TimeUnit

class WfEventSendWorker(ctx: Context, params: WorkerParameters) : Worker(ctx, params) {

    override fun doWork(): Result {
        val ctx = applicationContext
        // Phase 0 (17 Oct audit H3): signed out → nothing runs in the background (as the notice says)
        if (!WfNative.signedIn(ctx)) { cancel(ctx); return Result.success() }
        WfNative.checkAutoTimeSettings(ctx)   // v10.10: a settings change with no broadcast is still recorded
        WfNative.checkPermissionStates(ctx)   // v10.10 (week 2): permissions / notifications / exact alarms
        // Phase 1 (17 Oct audit): signed in → Dart runs every time (heartbeat: server commands and
        // every queue) when neither the app nor the shift service is sending — after clock-out a
        // closed app sent nothing until it was opened. Dart decides (WfBackgroundSync.headlessRun).
        if (!WfNative.signedIn(ctx)) return Result.success()
        if (!WfNative.hasQueuedEvents(ctx) && !hasDartQueue(ctx) && !autoClockOutWaiting(ctx) && someoneElseSends(ctx)) return Result.success()
        WfNative.runHeadless(ctx, "nativeEventsEntry")
        Log.d(TAG, "send job ran")
        return Result.success()
    }

    /** Phase 1: the app's screen (≤ 150 s) or the shift service (≤ 10 min) is sending already. */
    private fun someoneElseSends(ctx: Context): Boolean = try {
        val p = ctx.getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE)
        fun ms(k: String): Long = (p.all[k] as? Number)?.toLong() ?: 0L
        val now = System.currentTimeMillis()
        now - ms("flutter.wf_ui_alive_ms") <= 150_000L || now - ms("flutter.wf_bg_beat_ms") <= 600_000L
    } catch (_: Exception) { false }

    /** Build 92: an automatic clock-out of the native service not yet made into a record / sent. */
    private fun autoClockOutWaiting(ctx: Context): Boolean = try {
        ctx.getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE)
            .getBoolean("flutter.has_critical_event_pending", false)
    } catch (_: Exception) { false }

    /** Events kept by Dart while offline (flutter.wf_event_queue). */
    private fun hasDartQueue(ctx: Context): Boolean = try {
        val v = ctx.getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE).all["flutter.wf_event_queue"]
        v != null && v.toString().length > 40
    } catch (_: Exception) { false }

    companion object {
        private const val TAG = "WfEventSend"
        private const val ONE_OFF = "wf_native_events_now"
        private const val PERIODIC = "wf_native_events_periodic"

        /** Phase 0 (audit H3): at sign-out — the periodic job stopped being cancelled ever. */
        fun cancel(ctx: Context) {
            try {
                val wm = WorkManager.getInstance(ctx.applicationContext)
                wm.cancelUniqueWork(ONE_OFF)
                wm.cancelUniqueWork(PERIODIC)
            } catch (e: Exception) {
                Log.w(TAG, "cancel: ${e.message}")
            }
        }

        fun schedule(ctx: Context) {
            val net = Constraints.Builder().setRequiredNetworkType(NetworkType.CONNECTED).build()
            val wm = WorkManager.getInstance(ctx.applicationContext)
            wm.enqueueUniqueWork(
                ONE_OFF, ExistingWorkPolicy.KEEP,
                OneTimeWorkRequestBuilder<WfEventSendWorker>()
                    .setConstraints(net)
                    .setInitialDelay(30, TimeUnit.SECONDS)
                    .build())
            wm.enqueueUniquePeriodicWork(
                PERIODIC, ExistingPeriodicWorkPolicy.KEEP,
                PeriodicWorkRequestBuilder<WfEventSendWorker>(15, TimeUnit.MINUTES)
                    .setConstraints(net)
                    .build())
        }
    }
}
