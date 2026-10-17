//// ══════════════════════════════════════════════════════════════════════════════
//// PendingSyncWorker
////
//// WorkManager Worker — defined in the same file, no separate file needed.
//// Runs automatically when network is restored (even if app is fully killed).
//// Flushes all pending date/time-change payloads from the offline queue.
//// ══════════════════════════════════════════════════════════════════════════════

package com.metaxperts.GPS_Workforce_Monitor

// ══════════════════════════════════════════════════════════════════════════════
// DateTimeChangeReceiver.kt
//
// PURPOSE:
//   Detects when the user manually changes the device date or time (from
//   Android Settings).  Works in THREE states:
//     1. App in foreground
//     2. App in background
//     3. App fully killed / process dead
//
// HOW IT WORKS:
//   ACTION_TIME_CHANGED  → fires when user changes device time
//   ACTION_DATE_CHANGED  → fires when user changes device date
//   Both are exempt from Android 8+ implicit-broadcast restrictions, so they
//   can be declared in AndroidManifest.xml and will fire even when the app is
//   completely killed.
//
// ── OFFLINE QUEUE SUPPORT ─────────────────────────────────────────────────
//   • If device is OFFLINE when date/time changes, the payload is saved to
//     SharedPreferences ("DateTimeChangePending" / key "pending_queue").
//   • A WorkManager job (PendingSyncWorker — defined at bottom of this file)
//     is scheduled with NETWORK_CONNECTED constraint. It fires automatically
//     as soon as network is restored, even if app is fully killed.
//   • If the API post FAILS (server error / timeout), payload is also queued
//     and WorkManager retries with exponential back-off.
//   • On every date/time change, pending queue is pre-flushed as a safety net.
//
// DEPENDENCY (add to app/build.gradle if not already present):
//   implementation "androidx.work:work-runtime-ktx:2.9.0"
//
// MANIFEST REGISTRATION — add TIME_TICK to enable automatic snapshots:
// ─────────────────────────────────────────────────────────────────────────────
//   <receiver
//       android:name=".DateTimeChangeReceiver"
//       android:exported="true">
//       <intent-filter>
//           <action android:name="android.intent.action.TIME_SET" />
//           <action android:name="android.intent.action.DATE_CHANGED" />
//           <!-- TIME_TICK fires every minute automatically — saves old_time snapshot -->
//           <!-- NOTE: TIME_TICK cannot be declared in manifest; register it at runtime -->
//       </intent-filter>
//   </receiver>
// ─────────────────────────────────────────────────────────────────────────────
//
// IMPORTANT — Register TIME_TICK at runtime from your Application or MainActivity:
// ─────────────────────────────────────────────────────────────────────────────
//   // In Application.onCreate() or MainActivity.onCreate():
//   val filter = IntentFilter(Intent.ACTION_TIME_TICK)
//   registerReceiver(DateTimeChangeReceiver(), filter)
//   // Also call once immediately to seed the first snapshot:
//   DateTimeChangeReceiver.snapshotCurrentTime(applicationContext)
// ─────────────────────────────────────────────────────────────────────────────
//
// FIX SUMMARY (why emp_name / company_code / device_id were empty):
//   • emp_name   — Flutter never writes emp_name to SharedPreferences.
//                  Only LocationMonitorService wrote it (as "emp_name", no prefix)
//                  when it started.  If the service had not run yet, the key was
//                  missing.  FIX: parse it from the cached employee JSON that
//                  Flutter DOES write → flutter.cached_employees_{companyCode}.
//
//   • company_code — Flutter writes the company code as
//                  "cached_employees_company" (→ flutter.cached_employees_company).
//                  The old list did not include this key.  FIX: add it as the
//                  first entry in the lookup list.
//
//   • device_id  — Flutter never writes the Android device ID to SharedPreferences.
//                  Only LocationMonitorService wrote it (as "user_name", no prefix).
//                  FIX: read it directly from Settings.Secure.ANDROID_ID — no
//                  dependency on LocationMonitorService at all.
//
// OLD_TIME TRACKING STRATEGY:
//   Android's TIME_SET / TIME_CHANGED broadcast does NOT include the previous
//   time — the OS only tells you that the clock changed, not what it was before.
//   To capture old_time we use a periodic snapshot approach:
//     • A companion object exposes snapshotCurrentTime(context) which saves
//       the current device time to SharedPreferences ("DateTimeChangePending"
//       key "last_known_time") as an ISO-8601 string.
//     • The host Application / Service / JobScheduler must call
//       DateTimeChangeReceiver.snapshotCurrentTime(context) regularly
//       (e.g., every minute via a repeating AlarmManager or WorkManager job)
//       so the snapshot stays fresh.
//     • When onReceive() fires, old_time is read from that snapshot BEFORE
//       Date() is called for new_time, giving the best approximation of what
//       the clock showed prior to the change.
//     • After building the payload the snapshot is updated to new_time so
//       subsequent changes have an accurate baseline.
//
// API PAYLOAD COLUMNS:
//   emp_id          — Employee ID (from SharedPreferences)
//   emp_name        — Employee Name (resolved from cached employee JSON)
//   company_code    — Company Code
//   device_id       — Android Settings.Secure.ANDROID_ID
//   dep_id          — Department ID
//   change_type     — "TIME_SET", "TIME_CHANGED", or "DATE_CHANGED"
//   old_time        — Device time BEFORE the change (from periodic snapshot)
//   new_time        — Device time AFTER the change (HH:mm:ss)
//   new_date        — Newly set date that user changed to (yyyy-MM-dd)
//   detected_at     — Actual current timestamp when change was detected
//   battery_percent — Device battery level at time of detection
//   device_model    — Android device model name
//   android_version — Android OS version
//   app_version     — Hard-coded app version string
// ══════════════════════════════════════════════════════════════════════════════

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.os.BatteryManager
import android.os.Build
import android.provider.Settings
import androidx.work.Worker
import androidx.work.WorkerParameters
import org.json.JSONArray
import org.json.JSONObject
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

class DateTimeChangeReceiver : BroadcastReceiver() {

    // ── Configuration ──────────────────────────────────────────────────────
    private val APP_VERSION    = "2.3"
    private val PREFS_NAME     = "FlutterSharedPreferences"
    private val TAG            = "DateTimeChangeReceiver"

    // ── Offline queue config ───────────────────────────────────────────────
    private val PENDING_PREFS  = "DateTimeChangePending"
    private val PENDING_KEY    = "pending_queue"

    // ── old_time snapshot config ───────────────────────────────────────────
    // Key where the last-known device time is persisted between snapshots.
    private val SNAPSHOT_KEY   = "last_known_time"

    companion object {
        private const val PENDING_PREFS_STATIC = "DateTimeChangePending"
        private const val SNAPSHOT_KEY_STATIC  = "last_known_time"

        /**
         * Call this method periodically (e.g. every 60 s) from your
         * Application, Service, or a repeating WorkManager/AlarmManager job.
         *
         * It writes the current device time to SharedPreferences so that
         * when a TIME_SET broadcast fires we can read back what the clock
         * showed BEFORE the user changed it.
         *
         * Example — schedule from Application.onCreate():
         *
         *   val work = PeriodicWorkRequestBuilder<TimeSnapshotWorker>(1, TimeUnit.MINUTES).build()
         *   WorkManager.getInstance(this).enqueueUniquePeriodicWork(
         *       "time_snapshot", ExistingPeriodicWorkPolicy.KEEP, work)
         *
         * Or call directly from a running Service every minute:
         *   DateTimeChangeReceiver.snapshotCurrentTime(applicationContext)
         */
        fun snapshotCurrentTime(context: Context) {
            // Save BOTH wall-clock ms and boot-elapsed ms together.
            // SystemClock.elapsedRealtime() is never affected by user time changes,
            // so we can use the delta to reconstruct old_time even after the clock
            // has been moved forward or backward by the user.
            val wallMs    = System.currentTimeMillis()
            val elapsedMs = android.os.SystemClock.elapsedRealtime()
            val timeStr   = SimpleDateFormat("HH:mm:ss", Locale.US).format(java.util.Date(wallMs))
            context.getSharedPreferences(PENDING_PREFS_STATIC, Context.MODE_PRIVATE)
                .edit()
                .putString(SNAPSHOT_KEY_STATIC,          timeStr)
                .putLong("last_known_wall_ms",    wallMs)
                .putLong("last_known_elapsed_ms", elapsedMs)
                .apply()
            android.util.Log.d("DateTimeChangeReceiver",
                "🕐 Snapshot saved: last_known_time='$timeStr'  wall=$wallMs  elapsed=$elapsedMs")
        }
    }

    // ── Entry point ────────────────────────────────────────────────────────
    override fun onReceive(context: Context, intent: Intent?) {
        android.util.Log.d(TAG, "📣 onReceive() fired — action=${intent?.action ?: "null"}")

        val action = intent?.action ?: run {
            android.util.Log.w(TAG, "⚠️ Intent or action is null — ignoring")
            return
        }

        // ── ACTION_TIME_TICK: fires every minute automatically ─────────────
        // Use it to keep a fresh snapshot of wall-clock + elapsedRealtime so
        // we always have an accurate old_time baseline when TIME_SET fires.
        // TIME_TICK cannot be declared in AndroidManifest — register at runtime.
        if (action == Intent.ACTION_TIME_TICK) {
            snapshotCurrentTime(context)
            return   // nothing else to do for a tick
        }

        // v10.10 (audit): TIME_SET (Intent.ACTION_TIME_CHANGED has this same value) and
        // TIMEZONE_CHANGED. DATE_CHANGED is not delivered to manifest receivers on Android 8+.
        val changeType = when (action) {
            Intent.ACTION_TIME_CHANGED     -> "TIME_SET"
            Intent.ACTION_TIMEZONE_CHANGED -> "TIMEZONE_CHANGED"
            else -> {
                android.util.Log.d(TAG, "ℹ️ Action '$action' is not a date/time change — ignoring")
                return
            }
        }

        android.util.Log.d(TAG, "🕐 [$changeType] Device date/time was manually changed by user")

        val prefs = context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)

        // v10.5 (audit 10): no preferences dump in the log

        // ── emp_id (unchanged — already working) ──────────────────────────
        val empId = firstNonEmpty(prefs, listOf(
            "flutter.emp_id", "emp_id", "flutter.empId", "empId",
            "flutter.user_id", "user_id"
        ))
        android.util.Log.d(TAG, "👤 [$changeType] emp_id='$empId'")

        // ── company_code ──────────────────────────────────────────────────
        val companyCode = firstNonEmpty(prefs, listOf(
            "flutter.cached_employees_company",
            "flutter.company_code",
            "company_code",
            "flutter.cached_company_code"
        ))
        android.util.Log.d(TAG, "🏢 [$changeType] company_code='$companyCode'")

        // ── emp_name ──────────────────────────────────────────────────────
        var empName = firstNonEmpty(prefs, listOf(
            "flutter.emp_name",
            "emp_name"
        ))
        if (empName.isEmpty() && empId.isNotEmpty() && companyCode.isNotEmpty()) {
            empName = resolveEmpNameFromCache(prefs, empId, companyCode, changeType)
        }
        android.util.Log.d(TAG, "👤 [$changeType] emp_name='$empName'")

        // ── device_id ─────────────────────────────────────────────────────
        var deviceId = firstNonEmpty(prefs, listOf(
            "flutter.user_name",
            "user_name"
        ))
        if (deviceId.isEmpty()) {
            deviceId = try {
                val id = Settings.Secure.getString(context.contentResolver, Settings.Secure.ANDROID_ID) ?: ""
                android.util.Log.d(TAG, "📱 [$changeType] device_id resolved from Settings.Secure.ANDROID_ID='$id'")
                id
            } catch (e: Exception) {
                android.util.Log.w(TAG, "⚠️ [$changeType] Could not read ANDROID_ID: ${e.message}")
                ""
            }
        }
        android.util.Log.d(TAG, "📱 [$changeType] device_id='$deviceId'")

        // ── dep_id (unchanged — already working) ──────────────────────────
        val depId = firstNonEmpty(prefs, listOf(
            "flutter.cached_dep_id", "cached_dep_id", "dep_id"
        ))
        android.util.Log.d(TAG, "🏬 [$changeType] dep_id='$depId'")

        // Skip when nobody is signed in. Phase 0 (17 Oct audit H3): the company code survives a
        // sign-out, so the old "both empty" test went on recording after a sign-out and the event
        // was later sent under whoever signed in next.
        if (!WfNative.signedIn(context)) {
            android.util.Log.w(TAG, "⚠️ [$changeType] nobody signed in — not recorded")
            return
        }

        // ── Reconstruct PRE-CHANGE time using elapsedRealtime delta ──────────
        //
        // Android fires TIME_SET AFTER the system clock is already updated.
        // So Date() / System.currentTimeMillis() already return the NEW time.
        // We CANNOT read the old time from the clock directly.
        //
        // SOLUTION: snapshotCurrentTime() (called every minute via TIME_TICK)
        // stores both wall-clock ms and SystemClock.elapsedRealtime() together.
        // elapsedRealtime() counts ms since boot and is IMMUNE to time changes.
        //
        //   oldWallMs = wallSnap + (elapsedNow − elapsedSnap)
        //             = true pre-change wall clock time
        //
        // Both old_time AND detected_at use this reconstructed value so both
        // columns show the time BEFORE the change, exactly as required.
        val pendingPrefs   = context.getSharedPreferences(PENDING_PREFS, Context.MODE_PRIVATE)
        val elapsedNow     = android.os.SystemClock.elapsedRealtime()
        val elapsedSnap    = pendingPrefs.getLong("last_known_elapsed_ms", -1L)
        val wallSnap       = pendingPrefs.getLong("last_known_wall_ms",    -1L)

        val preChangeWallMs: Long? = if (elapsedSnap > 0 && wallSnap > 0) {
            wallSnap + (elapsedNow - elapsedSnap)
        } else {
            android.util.Log.w(TAG, "⚠️ [$changeType] No snapshot yet — TIME_TICK not registered or app just installed")
            null
        }

        // old_time  = HH:mm:ss of pre-change clock
        val oldTime: String = preChangeWallMs
            ?.let { SimpleDateFormat("HH:mm:ss", Locale.US).format(java.util.Date(it)) }
            ?: "unknown"

        // detected_at = full ISO timestamp of pre-change clock (what you asked for)
        val detectedAt: String = preChangeWallMs
            ?.let { SimpleDateFormat("yyyy-MM-dd'T'HH:mm:ss", Locale.US).format(java.util.Date(it)) }
            ?: SimpleDateFormat("yyyy-MM-dd'T'HH:mm:ss", Locale.US).format(Date())

        android.util.Log.d(TAG, "⏮️ [$changeType] preChangeWallMs=$preChangeWallMs  elapsedNow=$elapsedNow  elapsedSnap=$elapsedSnap  wallSnap=$wallSnap")

        // ── NEW_DATE & NEW_TIME: Capture the newly set date and time ──────────
        val changedNow = Date()
        val newDate    = SimpleDateFormat("yyyy-MM-dd", Locale.US).format(changedNow)
        val newTime    = SimpleDateFormat("HH:mm:ss", Locale.US).format(changedNow)

        android.util.Log.d(TAG, "🗓️ [$changeType] detected_at='$detectedAt'")
        android.util.Log.d(TAG, "🗓️ [$changeType] old_time='$oldTime'")
        android.util.Log.d(TAG, "🗓️ [$changeType] new_date='$newDate'")
        android.util.Log.d(TAG, "🗓️ [$changeType] new_time='$newTime'")

        // Refresh snapshot immediately after capturing new_time so the next
        // change event has an accurate baseline.
        snapshotCurrentTime(context)

        // Battery level
        val battery = try {
            val bm    = context.getSystemService(Context.BATTERY_SERVICE) as BatteryManager
            val level = bm.getIntProperty(BatteryManager.BATTERY_PROPERTY_CAPACITY).coerceIn(0, 100)
            android.util.Log.d(TAG, "🔋 [$changeType] battery_percent=$level%")
            level
        } catch (e: Exception) {
            android.util.Log.w(TAG, "⚠️ [$changeType] Could not read battery level: ${e.message}")
            -1
        }

        val deviceModel    = Build.MODEL            ?: "unknown"
        val androidVersion = Build.VERSION.RELEASE  ?: "unknown"
        android.util.Log.d(TAG, "📲 [$changeType] device_model='$deviceModel'  android_version='$androidVersion'  app_version='$APP_VERSION'")

        val payload = JSONObject().apply {
            put("emp_id",          empId)
            put("emp_name",        empName)
            put("company_code",    companyCode)
            put("device_id",       deviceId)
            put("dep_id",          depId)
            put("change_type",     changeType)
            put("detected_at",     detectedAt)
            // v10.10 (Work-Force): the true instant as UTC with Z (elapsed-based, so a manual clock
            // change can't move it), and the new zone id from the broadcast itself
            put("detected_at_utc", SimpleDateFormat("yyyy-MM-dd'T'HH:mm:ss.SSS'Z'", Locale.US)
                .apply { timeZone = java.util.TimeZone.getTimeZone("UTC") }
                .format(java.util.Date(preChangeWallMs ?: System.currentTimeMillis())))
            intent?.getStringExtra("time-zone")?.let { put("tz_id", it) }
            put("old_time",        oldTime)
            put("new_date",        newDate)
            put("new_time",        newTime)
            put("battery_percent", battery)
            put("device_model",    deviceModel)
            put("android_version", androidVersion)
            put("app_version",     APP_VERSION)
        }.toString()

        android.util.Log.d(TAG, "📦 [$changeType] Payload built → $payload")

        // v10.10 (audit): the event goes into the native outbox (a local file write), which the app
        // and the background sender deliver to POST /events. Records left in the old pending queue by
        // an earlier version are moved over first. No network work happens here.
        movePendingPayloads(context, changeType)
        WfNative.queueTimeChange(context, payload)
        WfNative.checkAutoTimeSettings(context)   // v10.10: AUTO_TIME {enabled, kind} on a change
    }

    /** Moves payloads saved by older versions (offline queue) into the native outbox. */
    private fun movePendingPayloads(context: Context, changeType: String) {
        val pendingPrefs = context.getSharedPreferences(PENDING_PREFS, Context.MODE_PRIVATE)
        val raw          = pendingPrefs.getString(PENDING_KEY, "[]") ?: "[]"
        val arr          = try { JSONArray(raw) } catch (e: Exception) { JSONArray() }
        if (arr.length() == 0) return
        for (i in 0 until arr.length()) {
            val item = arr.optJSONObject(i) ?: continue
            WfNative.queueTimeChange(context, item.toString())
        }
        pendingPrefs.edit().putString(PENDING_KEY, "[]").apply()
        android.util.Log.d(TAG, "✅ [$changeType] moved ${arr.length()} older saved change(s) to the outbox")
    }

    // ══════════════════════════════════════════════════════════════════════════
    // Existing Helpers (unchanged)
    // ══════════════════════════════════════════════════════════════════════════

    private fun resolveEmpNameFromCache(
        prefs: android.content.SharedPreferences,
        empId: String,
        companyCode: String,
        changeType: String
    ): String {
        val cacheKey = "flutter.cached_employees_$companyCode"
        android.util.Log.d(TAG, "🔍 [$changeType] Resolving emp_name from cache key='$cacheKey'")

        val raw = (prefs.all as Map<String, *>)[cacheKey]?.toString()?.trim() ?: run {
            android.util.Log.w(TAG, "⚠️ [$changeType] Cache key '$cacheKey' not found in prefs")
            return ""
        }

        if (raw.isEmpty() || raw == "null") {
            android.util.Log.w(TAG, "⚠️ [$changeType] Cache key '$cacheKey' is empty")
            return ""
        }

        return try {
            val arr = JSONArray(raw)
            for (i in 0 until arr.length()) {
                val obj = arr.optJSONObject(i) ?: continue
                val jsonEmpId = (obj.opt("emp_id") ?: obj.opt("EMP_ID"))?.toString()?.trim() ?: continue
                if (jsonEmpId == empId) {
                    val name = (obj.opt("emp_name") ?: obj.opt("EMP_NAME"))?.toString()?.trim() ?: ""
                    if (name.isNotEmpty() && name != "null") {
                        android.util.Log.d(TAG, "✅ [$changeType] emp_name resolved from cache → '$name'")
                        return name
                    }
                }
            }
            android.util.Log.w(TAG, "⚠️ [$changeType] emp_id '$empId' not found in cached_employees JSON (${arr.length()} entries)")
            ""
        } catch (e: Exception) {
            android.util.Log.e(TAG, "❌ [$changeType] Failed to parse cached_employees JSON: ${e.message}")
            ""
        }
    }

    private fun firstNonEmpty(
        prefs: android.content.SharedPreferences,
        keys: List<String>
    ): String {
        val map: Map<String, *> = prefs.all
        for (key in keys) {
            val raw = map[key]?.toString()?.trim() ?: continue
            if (raw.isNotEmpty() && raw != "null") {
                android.util.Log.d(TAG, "🔑 Key found: '$key' = '$raw'")
                return raw
            }
        }
        android.util.Log.w(TAG, "⚠️ No value found for keys: $keys")
        return ""
    }
}

// ══════════════════════════════════════════════════════════════════════════════
// TimeSnapshotWorker
//
// Periodic WorkManager Worker — saves the current device time to SharedPreferences
// every minute so DateTimeChangeReceiver always has a fresh "old_time" snapshot.
//
// Register once from your Application.onCreate() (or MainActivity):
//
//   val work = PeriodicWorkRequestBuilder<TimeSnapshotWorker>(1, TimeUnit.MINUTES)
//       .build()
//   WorkManager.getInstance(this).enqueueUniquePeriodicWork(
//       "time_snapshot",
//       ExistingPeriodicWorkPolicy.KEEP,
//       work)
//
// WorkManager honours Doze/battery restrictions — on stock Android the minimum
// interval is 15 minutes in practice, so old_time accuracy is ±15 min worst-case.
// For tighter accuracy, call DateTimeChangeReceiver.snapshotCurrentTime(context)
// from your own foreground service or location-update callback instead.
// ══════════════════════════════════════════════════════════════════════════════
class TimeSnapshotWorker(
    context: Context,
    params: WorkerParameters
) : Worker(context, params) {

    override fun doWork(): Result {
        DateTimeChangeReceiver.snapshotCurrentTime(applicationContext)
        return Result.success()
    }
}

// ══════════════════════════════════════════════════════════════════════════════
// PendingSyncWorker
//
// WorkManager Worker — defined in the same file, no separate file needed.
// Runs automatically when network is restored (even if app is fully killed).
// Flushes all pending date/time-change payloads from the offline queue.
// ══════════════════════════════════════════════════════════════════════════════
class PendingSyncWorker(
    context: Context,
    params: WorkerParameters
) : Worker(context, params) {

    private val PENDING_PREFS = "DateTimeChangePending"
    private val PENDING_KEY   = "pending_queue"
    private val TAG           = "PendingSyncWorker"

    override fun doWork(): Result {
        return try {
            android.util.Log.d(TAG, "🔄 WorkManager started — flushing pending queue")

            val prefs = applicationContext.getSharedPreferences(PENDING_PREFS, Context.MODE_PRIVATE)
            val raw   = prefs.getString(PENDING_KEY, "[]") ?: "[]"
            val arr   = try { JSONArray(raw) } catch (e: Exception) {
                android.util.Log.e(TAG, "❌ Cannot parse queue: ${e.message}")
                return Result.failure()
            }

            if (arr.length() == 0) {
                android.util.Log.d(TAG, "✅ Queue empty — nothing to do")
                return Result.success()
            }

            android.util.Log.d(TAG, "📤 Sending ${arr.length()} pending payload(s)")
            val remaining = JSONArray()

            for (i in 0 until arr.length()) {
                val item = arr.optJSONObject(i) ?: continue
                val ct   = item.optString("change_type", "PENDING")
                if (WfNative.queueTimeChange(applicationContext, item.toString())) {
                    android.util.Log.d(TAG, "✅ Item $i sent — change_type='$ct'")
                } else {
                    android.util.Log.w(TAG, "⚠️ Item $i failed — keeping for retry")
                    remaining.put(item)
                }
            }

            prefs.edit().putString(PENDING_KEY, remaining.toString()).apply()
            val sent = arr.length() - remaining.length()
            android.util.Log.d(TAG, "✅ WorkManager done — sent=$sent  still_pending=${remaining.length()}")

            if (remaining.length() == 0) Result.success() else Result.retry()

        } catch (e: Exception) {
            android.util.Log.e(TAG, "❌ WorkManager exception: ${e.message}")
            Result.retry()
        }
    }
}