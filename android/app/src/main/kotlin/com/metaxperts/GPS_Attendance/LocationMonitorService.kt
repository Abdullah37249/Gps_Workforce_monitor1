package com.metaxperts.GPS_Workforce_Monitor

import android.app.AppOpsManager
import android.app.AlarmManager
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.content.pm.ServiceInfo
import android.location.GnssStatus
import android.location.Location
import android.location.LocationListener
import android.location.LocationManager
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.net.NetworkRequest
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.provider.Settings
import androidx.core.app.NotificationCompat
import androidx.core.content.ContextCompat
import android.Manifest


import org.json.JSONArray
import org.json.JSONObject

import java.io.File

import android.os.BatteryManager
import android.location.Geocoder
import java.util.Locale as JavaLocale

import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import io.flutter.plugin.common.MethodChannel

class LocationMonitorService : Service() {

    // v10.10 (audit P3): start in the foreground even when Android 14+ refuses the location type
    // (no "Allow all the time", app in the background). A short service (API 34+, ≤3 min, no
    // permission) is enough to write the automatic clock-out — before, the start failed and the
    // shift-end / overtime clock-out was silently lost.
    private var runningAsShortService = false

    private fun startForegroundSafely(id: Int, notif: android.app.Notification): Boolean {
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
                startForeground(id, notif, ServiceInfo.FOREGROUND_SERVICE_TYPE_LOCATION)
            } else {
                startForeground(id, notif)
            }
            runningAsShortService = false
            return true
        } catch (e: Exception) {
            android.util.Log.w("LocationMonitor", "startForeground(location) refused: ${e.message}")
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            try {
                startForeground(id, notif, ServiceInfo.FOREGROUND_SERVICE_TYPE_SHORT_SERVICE)
                runningAsShortService = true
                return true
            } catch (e: Exception) {
                android.util.Log.w("LocationMonitor", "startForeground(shortService) refused: ${e.message}")
            }
        }
        return false
    }

    // A short service must stop before its time limit, or Android stops the app.
    override fun onTimeout(startId: Int) { stopSelf() }
    override fun onTimeout(startId: Int, fgsType: Int) { stopSelf() }
    private val CHANNEL_ID           = "location_monitor_channel"
    private val URGENT_CHANNEL_ID    = "urgent_auto_clockout_channel"
    private val SHIFT_END_CHANNEL_ID = "shift_end_alarm_channel_v2" // ✅ v2 = fresh channel with USAGE_ALARM attrs (bypasses Flutter channel that lacks alarm AudioAttributes)
    private val BREAK_END_CHANNEL_ID = "break_end_notification_channel" // ✅ Break end notification channel
    private val NOTIFICATION_ID      = 1001
    private val BREAK_END_NOTIF_ID   = 2001 // ✅ Break end notification ID
    // v10.10 (audit P5): 10 s, was 2 s — location / permission changes are also caught at once by
    // the MODE_CHANGED receiver, so a faster loop only cost battery
    private val CHECK_INTERVAL    = 10_000L

    // v10.10 (audit): native code sends nothing itself — events go into the native outbox
    // (WfNative) and the app's Dart client delivers them; location points are recorded and
    // uploaded only by the app's tracker. The old-server upload paths are removed.

    // ✅ FIX #1: Increased capture interval from 1s → 10s to reduce polyline noise
    // ✅ NEW: BULK_CAPTURE_MS ab constant nahi — DYNAMIC, server-driven interval
    // istemal hota hai (see getDynamicCaptureIntervalMs()). Yeh fallback default
    // hai jab prefs mein koi value hi maujood na ho.
    private val DEFAULT_BULK_CAPTURE_MS = 60_000L
    private val MIN_BULK_CAPTURE_MS     = 5_000L  // matches server CHK_GPS_CFG_INTERVAL (>=5s)
    private val PREF_GPS_INTERVAL_SECONDS_KEY = "gps_post_interval_seconds"

    // ✅ FIX #3: Accuracy filter — skip poor GPS readings
    private val MIN_ACCURACY_METERS  = 50f    // skip if GPS accuracy worse than 50m
    // ✅ FIX #11: Distance filter REMOVED — stationary users ka data bhi capture ho
    // Flutter side pe bhi yeh fix apply hai. 0f = har point record hoga
    private val MIN_DISTANCE_METERS  = 0f

    // Phase 0 (audit C1, 17 Oct): an old build's bulk_location_offline.json is no longer read
    // here (it was deleted first and then written into the encrypted DB with plain SQLite, which
    // made Android delete the database). Dart imports it: DBHelper.importLegacyNativePoints.

    // v10.3 (D-101): the old native MQTT client (Paho, tcp://…:1883) is removed. The live feed is
    // Dart's WfLive (HTTPS or our own broker, chosen by the server in /config.network).

    private val PREFS_NAME             = "FlutterSharedPreferences"

    // ✅ FIX #4: Flutter shared_preferences plugin double values ko is Base64
    // prefix ("ThisIsThePrefixForADouble.!") ke saath String mein store karta
    // hai. Native side se double likhte waqt yehi format use karna zaroori hai
    // warna Flutter prefs.getDouble() cast-error throw karta hai.
    private val FLUTTER_DOUBLE_PREFIX  = "VGhpc0lzVGhlUHJlZml4Rm9yQURvdWJsZS4h"
    private val KEY_IS_CLOCKED_IN      = "flutter.isClockedIn"
    private val KEY_HAS_CRITICAL_EVENT = "flutter.has_critical_event_pending"
    private val KEY_EVENT_TIMESTAMP    = "flutter.critical_event_timestamp"
    private val KEY_EVENT_REASON       = "flutter.critical_event_reason"
    private val KEY_IS_TIMER_FROZEN    = "flutter.is_timer_frozen"
    private val KEY_ELAPSED_TIME       = "flutter.elapsed_time"
    private val KEY_SHUTDOWN_TIME = "flutter.pending_shutdown_time"

    private lateinit var handler: Handler
    private var checkRunnable: Runnable     = Runnable {}
    private var watchdogRunnable: Runnable? = null
    private var heartbeatRunnable: Runnable? = null
    private var isDestroyed = false

    // ✅ FIX: Class-level reference so onDestroy() can unregisterReceiver()
    private var locationModeReceiver: android.content.BroadcastReceiver? = null
    private var shutdownReceiver: BroadcastReceiver? = null

    private var wasLocationEnabled   = true
    private var wasPermissionGranted = true
    private var wasAutoTimeEnabled   = true   // ✅ NEW: Auto Time Off detection
    private var isClockedIn          = false
    private var lastEventTime: Long  = 0
    private var lastEventReason: String = ""
    private var serviceStartTime: Date  = Date()

    private var lastLat      = 0.0
    private var lastLon      = 0.0
    private var lastAccuracy = 0f
    private var lastIsMock   = false
    private var lastSpeed    = 0f
    private var lastHeartbeatTime: Long = 0
    private var locationManager: LocationManager? = null
    private var fusedEngine: WfFusedEngine? = null   // Engine Stage 1

    /// Engine Stage 1: the engine the app fixed for this shift at clock-in ("old" when unset).
    private fun engineIsNew(): Boolean = try {
        getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE).getString("flutter.wf_engine_active", "old") == WfFusedEngine.NAME
    } catch (_: Exception) { false }
    private var locationListener: LocationListener? = null

    // Owner (22 Oct, trip test): GPS stays on (1 s) while moving so it keeps its lock — at 15 s it
    // never locked on a drive and the trail came from Wi-Fi / cell fixes 50–100 m off. After
    // 2 min without movement it drops back to 15 s (battery); also 90 s at start for a first lock.
    private var gpsFastUntil: Long = 0
    private var gpsIntervalMs: Long = 0
    private var moveAnchorLat = 0.0
    private var moveAnchorLng = 0.0

    // ✅ FIX #3: Track last bulk-posted position for minimum distance check
    private var prevBulkLat = 0.0
    private var prevBulkLng = 0.0

    // ✅ Break end notification — track which break end time we already notified for
    private var lastBreakEndNotifiedTime = ""

    private var connectivityManager: ConnectivityManager? = null
    private var networkCallback: ConnectivityManager.NetworkCallback? = null

    private var appOpsManager: AppOpsManager? = null
    private var appOpsCallback: AppOpsManager.OnOpChangedListener? = null

    private var deviceId    = ""
    private var companyCode = ""
    private var empName     = ""
    private var depId       = ""
    private var empImage    = ""


    private var lastFakeGpsReportTime: Long = 0
    private val FAKE_GPS_COOLDOWN_MS = 30_000L

    // ── Dead Zone Detection ─────────────────────────────────────────────────
    // v10.10 (Work-Force): a dead zone is a stretch with NO usable fix from any source — this
    // service's own LocationManager fixes OR the Dart tracker's last good fix (flutter.wf_last_fix,
    // fused, the tracking accuracy limit). One "start" event when it begins, one "end" event with the
    // total seconds when a fix returns; no repeats every 5 min (one phone sent 44 in a day while its
    // tracker kept recording good points).
    private val DEAD_ZONE_THRESHOLD_MS       = 120_000L       // no usable fix for 2 min → dead zone
    private val DZ_EPISODE_KEY               = "wf_dead_zone_episode"   // {id, startMs} while one is open
    private val DEAD_ZONE_OFFLINE_FILE       = "dead_zone_offline.json"
    private var lastGoodFixTime: Long        = System.currentTimeMillis()
    private var isDeadZone: Boolean          = false

    // ── GPS Fraud Detection — Satellite Count (CHECK 1) ───────────────────
    // Updated by GnssStatus.Callback on every GNSS fix.
    // Read by the Flutter MethodChannel 'getSatelliteCount' handler.
    // -1 = not yet received
    private var gnssStatusCallback: GnssStatus.Callback? = null

    companion object {
        private const val GPS_FAST_MS = 1_000L
        private const val GPS_SLOW_MS = 15_000L
        private const val GPS_STILL_MS = 120_000L
        private const val GPS_START_FAST_MS = 90_000L
        const val EXTRA_DEVICE_ID          = "deviceId"
        const val EXTRA_COMPANY_CODE       = "companyCode"
        const val EXTRA_EMP_NAME           = "empName"
        // ✅ BACKGROUND ALARM FIX: intent extra for AlarmManager-triggered shift-end clockout
        const val EXTRA_SHIFT_END_TRIGGER  = "shift_end_trigger"
        private const val SHIFT_END_ALARM_REQ = 77
        @Volatile var lastSatelliteCount: Int = -1// AlarmManager request code

        fun start(context: Context) {
            try {
                val i = Intent(context, LocationMonitorService::class.java)
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                    context.startForegroundService(i)
                } else {
                    context.startService(i)
                }
            } catch (e: Exception) {
                android.util.Log.e("LocationMonitor", "start: ${e.message}")
            }
        }

        fun start(context: Context, deviceId: String, companyCode: String, empName: String) {
            try {
                val i = Intent(context, LocationMonitorService::class.java).apply {
                    putExtra(EXTRA_DEVICE_ID,    deviceId)
                    putExtra(EXTRA_COMPANY_CODE, companyCode)
                    putExtra(EXTRA_EMP_NAME,     empName)
                }
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                    context.startForegroundService(i)
                } else {
                    context.startService(i)
                }
            } catch (e: Exception) {
                android.util.Log.e("LocationMonitor", "start(identity): ${e.message}")
            }
        }

        fun stop(context: Context) {
            try {
                cleanupAfterClockOut(context)
                context.stopService(Intent(context, LocationMonitorService::class.java))
            } catch (e: Exception) {
                android.util.Log.e("LocationMonitor", "stop: ${e.message}")
            }
        }

        fun cleanupAfterClockOut(context: Context) {
            try {
                cancelShiftEndAlarm(context)
                cancelRestartAlarm(context)
                WfTrackingGuardWorker.cancel(context)
                WfShiftGuard.cancel(context)   // Build 98
                IntervalSelfieAlarmReceiver.cancelAll(context)

                val nm = context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
                nm.cancel(1001)
                nm.cancel(2001)
                // A15 test 5 Nov: the automatic clock-out notice (id 9999, "You were clocked out
                // because location was turned off…") is never removed here — this cleanup runs right
                // after the clock-out and the employee never saw it. It goes when tapped, or when the
                // app is opened (TimerCard cancels 9999 on resume).
                nm.cancel(3001)   // the old overtime monitor's notifications (service removed 16 Oct)
                nm.cancel(3002)
                nm.cancel(8100)
                nm.cancel(9997)   // an old build's location-off warning
                // prod 5 Nov: a location-off time never carries into the next clock-in
                context.getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE).edit().remove("flutter.wf_loc_off_since").apply()
                android.util.Log.d("LocationMonitor", "🛑 [CLOCKOUT CLEANUP] Background alarms/services/notifications cancelled")
            } catch (e: Exception) {
                android.util.Log.e("LocationMonitor", "cleanupAfterClockOut: ${e.message}")
            }
        }

        private fun cancelShiftEndAlarm(context: Context) {
            try {
                val shiftIntent = Intent(context, LocationMonitorService::class.java).apply {
                    putExtra(EXTRA_SHIFT_END_TRIGGER, true)
                }
                val pi = PendingIntent.getForegroundService(
                    context,
                    SHIFT_END_ALARM_REQ,
                    shiftIntent,
                    PendingIntent.FLAG_NO_CREATE or PendingIntent.FLAG_IMMUTABLE
                )
                if (pi != null) {
                    (context.getSystemService(Context.ALARM_SERVICE) as AlarmManager).cancel(pi)
                    pi.cancel()
                }
            } catch (e: Exception) {
                android.util.Log.e("LocationMonitor", "cancelShiftEndAlarm(static): ${e.message}")
            }
        }

        private fun cancelRestartAlarm(context: Context) {
            try {
                val restartIntent = Intent(context, LocationMonitorService::class.java)
                val pi = PendingIntent.getForegroundService(
                    context,
                    1,
                    restartIntent,
                    PendingIntent.FLAG_NO_CREATE or PendingIntent.FLAG_IMMUTABLE
                )
                if (pi != null) {
                    (context.getSystemService(Context.ALARM_SERVICE) as AlarmManager).cancel(pi)
                    pi.cancel()
                }
            } catch (e: Exception) {
                android.util.Log.e("LocationMonitor", "cancelRestartAlarm: ${e.message}")
            }
        }
    }


    // ══════════════════════════════════════════════════════════════════════════
    // HELPERS
    // ══════════════════════════════════════════════════════════════════════════

    private fun parseTimeTo24h(raw: String): Pair<Int, Int>? {
        return try {
            val upper   = raw.trim().uppercase()
            val isPM    = upper.contains("PM")
            val isAM    = upper.contains("AM")
            val cleaned = upper.replace("PM", "").replace("AM", "").trim()
            val parts   = cleaned.split(":")
            if (parts.size < 2) return null
            var hour   = parts[0].trim().toIntOrNull() ?: return null
            val minute = parts[1].trim().split(Regex("\\s+"))[0].toIntOrNull() ?: return null
            if (isPM && hour != 12) hour += 12
            if (isAM && hour == 12) hour  = 0
            Pair(hour, minute)
        } catch (e: Exception) {
            null
        }
    }

    /// ✅ Reads the current GPS post interval fresh from SharedPreferences
    /// every time it's called — this is what makes capture dynamic instead
    /// of a fixed constant. Flutter's shared_preferences plugin stores ints
    /// under the "flutter." prefix, so we check both key variants.
    /// NOTE: Flutter's shared_preferences plugin persists Dart `int` values
    /// as a native Android `Long` (not `Integer`), so we MUST read with
    /// getLong() — calling getInt() on a Long-backed key throws
    /// ClassCastException: java.lang.Long cannot be cast to java.lang.Integer.
    private fun getDynamicCaptureIntervalMs(): Long {
        val p = getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
        val key = if (p.contains("flutter.$PREF_GPS_INTERVAL_SECONDS_KEY")) {
            "flutter.$PREF_GPS_INTERVAL_SECONDS_KEY"
        } else {
            PREF_GPS_INTERVAL_SECONDS_KEY
        }

        val seconds: Long = try {
            p.getLong(key, -1L)
        } catch (e: ClassCastException) {
            // Fallback in case it was ever written as a plain Int on some device/version
            try {
                p.getInt(key, -1).toLong()
            } catch (e2: ClassCastException) {
                -1L
            }
        }

        val ms = seconds * 1000L
        return if (seconds <= 0 || ms < MIN_BULK_CAPTURE_MS) DEFAULT_BULK_CAPTURE_MS else ms
    }

    private fun prefString(prefs: android.content.SharedPreferences, key: String): String {
        return try {
            val raw = prefs.all[key] ?: return ""
            val str = raw.toString().trim()
            if (str == "null") "" else str
        } catch (e: Exception) {
            ""
        }
    }

    private fun firstNonEmptyPref(prefs: android.content.SharedPreferences, keys: List<String>): String {
        for (key in keys) {
            val value = prefString(prefs, key).trim()
            if (value.isNotEmpty()) return value
        }
        return ""
    }

    // ══════════════════════════════════════════════════════════════════════════
    // LIFECYCLE
    // ══════════════════════════════════════════════════════════════════════════

    override fun onCreate() {
        super.onCreate()
        handler = Handler(Looper.getMainLooper())
        // v10.12 (P1 notices): device facts + tracking notices also when started without the UI
        try { WfDeviceEvents.start(this) } catch (_: Exception) {}

        // v10.5 (audit 12): no permanent PARTIAL_WAKE_LOCK — the foreground service keeps the
        // process alive and the exact alarm wakes it for the automatic clock-out

        registerShutdownReceiver()
        registerReceivers()
        registerNetworkCallback()
        try { WfNetMonitor.start(this) } catch (_: Exception) {}   // v10.12 (P1 network): facts only, no GPS
        try { WfDeviceEvents.start(this) } catch (_: Exception) {}   // v10.12 (P1 device events): facts only, no capture change
        registerAppOpsListener()

        // ── GPS Fraud Detection MethodChannel ─────────────────────────────
        // Flutter calls 'getSatelliteCount' to read the latest GNSS fix count.
        // The channel name must match GpsFraudDetectionService._channel in Dart.

    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        createNotificationChannel()
        serviceStartTime = Date()

        val prefs = getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)

        deviceId    = intent?.getStringExtra(EXTRA_DEVICE_ID)?.takeIf { it.isNotEmpty() }
            ?: prefString(prefs, "user_name")
        companyCode = intent?.getStringExtra(EXTRA_COMPANY_CODE)?.takeIf { it.isNotEmpty() }
            ?: prefString(prefs, "company_code")
        empName     = intent?.getStringExtra(EXTRA_EMP_NAME)?.takeIf { it.isNotEmpty() }
            ?: prefString(prefs, "emp_name")

        depId    = prefString(prefs, "flutter.cached_dep_id")
        empImage = prefString(prefs, "flutter.cached_image_url")

        prefs.edit().apply {
            if (deviceId.isNotEmpty())    putString("user_name",    deviceId)
            if (companyCode.isNotEmpty()) putString("company_code", companyCode)
            if (empName.isNotEmpty())     putString("emp_name",     empName)
            apply()
        }

        android.util.Log.d("LocationMonitor",
            "identity → deviceId=$deviceId  company=$companyCode  emp=$empName")
        android.util.Log.d("LocationMonitor",
            "⚙️ [CONFIG] BULK_CAPTURE=${getDynamicCaptureIntervalMs()}ms(dynamic)  " +
                    "MIN_ACCURACY=${MIN_ACCURACY_METERS}m  DISTANCE_FILTER=DISABLED(stationary safe)")

        val isShiftEndTrigger = intent?.getBooleanExtra(EXTRA_SHIFT_END_TRIGGER, false) ?: false
        if (!startForegroundSafely(NOTIFICATION_ID, buildNotification("Initialising..."))) {
            android.util.Log.d("LocationMonitor", "startForeground failed")
            // v10.10 (audit P3): the deadline clock-out is only prefs writes — do it anyway
            if (isShiftEndTrigger && prefs.getBoolean(KEY_IS_CLOCKED_IN, false)) {
                try {
                    val dl = autoClockOutAt(prefs)
                    handleCriticalEvent(autoClockOutReason(prefs), if (dl > 0L && dl <= System.currentTimeMillis()) dl else System.currentTimeMillis())
                } catch (_: Exception) {}
            }
            stopSelf()
            return START_NOT_STICKY
        }
        if (runningAsShortService && !isShiftEndTrigger) {
            // no location permission for background tracking: nothing to do but close cleanly
            stopSelf()
            return START_NOT_STICKY
        }

        // ✅ BACKGROUND ALARM FIX: Service was started by AlarmManager at exact shift-end time
        if (isShiftEndTrigger) {
            android.util.Log.d("LocationMonitor", "⏰ [SHIFT END ALARM] Triggered by AlarmManager — firing clockout")
            val clk = prefs.getBoolean(KEY_IS_CLOCKED_IN, false)
            val frz = prefs.getBoolean(KEY_IS_TIMER_FROZEN, false)

            // v10.5 (audit 11): an alarm left from an earlier session / deadline is ignored
            val deadlineNow = autoClockOutAt(prefs)
            if (deadlineNow <= 0L || System.currentTimeMillis() < deadlineNow - 60_000L) {
                android.util.Log.d("LocationMonitor", "⏰ [SHIFT END ALARM] no deadline due — ignored")
                stopSelf()
                return START_NOT_STICKY
            }

            if (clk && !frz) {
                // 16 Oct (EMP-0009): the clock-out time is the deadline itself, never the moment a
                // late alarm / check ran (a frozen phone stamped 20:16 for a 20:00 shift end)
                handler.postDelayed({ handleCriticalEvent(autoClockOutReason(prefs), deadlineNow) }, 300)
            } else {
                android.util.Log.d("LocationMonitor", "⏰ [SHIFT END ALARM] Already clocked out — ignoring")
                stopSelf()
            }
            return START_NOT_STICKY
        }

        wasLocationEnabled   = isLocationEnabled()
        wasPermissionGranted = checkLocationPermission()
        wasAutoTimeEnabled   = isAutoTimeEnabled()   // ✅ NEW

        val clockedIn = prefs.getBoolean(KEY_IS_CLOCKED_IN, false)
        val isFrozen  = prefs.getBoolean(KEY_IS_TIMER_FROZEN, false)

        // Phase 0 (17 Oct audit): the server ended recording (sign-out / wipe / closed session that
        // the shift service heard while the app was closed) — never restart tracking for it
        if (serverStopped(prefs)) {
            android.util.Log.d("LocationMonitor", "🛑 Recording stopped by the server — service not started")
            cleanupAfterClockOut(applicationContext)
            try { stopForeground(STOP_FOREGROUND_REMOVE) } catch (_: Exception) {}
            stopSelf()
            return START_NOT_STICKY
        }

        // ✅ FIX: clocked-out (and not on a break) → nothing to monitor.
        // Previously the service stayed alive as a sticky foreground service
        // showing "Not clocked in" forever after clock-out / after a restart.
        val onBreak = prefs.getBoolean("flutter.break_is_on_break", false)
        if (!clockedIn && !onBreak) {
            android.util.Log.d("LocationMonitor", "🛑 Not clocked in and not on break — service not needed, stopping")
            cleanupAfterClockOut(applicationContext)
            try { stopForeground(STOP_FOREGROUND_REMOVE) } catch (_: Exception) {}
            stopSelf()
            return START_NOT_STICKY
        }

        if (clockedIn && !isFrozen) {
            if (!wasPermissionGranted) {
                handler.postDelayed({ handleCriticalEvent("System Clockout - Permission Revoked") }, 500)
                return START_STICKY
            }
            if (!wasLocationEnabled) {
                // Run 2 (F38): the grace period starts (or continues) — checked every 10 s below
                handler.postDelayed({ locationOffClockOut(prefs, false) }, 500)
            }
            // ✅ NEW: Auto Time Off — service restart pe bhi check karo
            if (!wasAutoTimeEnabled) {
                handler.postDelayed({ handleCriticalEvent("System Clockout - Auto Time Off") }, 500)
                return START_STICKY
            }
            startLocationUpdates()
            // ✅ BACKGROUND ALARM FIX: Schedule exact AlarmManager alarm at shift end time
            scheduleShiftEndAlarm()
            WfTrackingGuardWorker.schedule(applicationContext)   // Build 94: restart after a maker kill
            WfShiftGuard.arm(applicationContext)   // Build 98: and an exact alarm that restarts both services
//            IntervalSelfieAlarmReceiver.scheduleAll(applicationContext)
        }

        startMonitoring()
        return START_STICKY
    }

    private fun startMonitoring() {
        checkRunnable.let { handler.removeCallbacks(it) }

        checkRunnable = object : Runnable {
            override fun run() {
                if (isDestroyed) return
                checkLocationAndPermission()
                // v10.10: last-alive mark — the shutdown time when ACTION_SHUTDOWN never arrives
                try {
                    getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE).edit()
                        .putLong("flutter.wf_last_alive_ms", System.currentTimeMillis())
                        // Run 2 (F62): screen on/off for each location point (screenOn, §8.2)
                        .putBoolean("flutter.wf_screen_on", (getSystemService(Context.POWER_SERVICE) as android.os.PowerManager).isInteractive)
                        .apply()
                } catch (_: Exception) {}
                handler.postDelayed(this, CHECK_INTERVAL)
            }
        }
        handler.post(checkRunnable)
    }


    // ══════════════════════════════════════════════════════════════════════════
    // ✅ NEW: NATIVE DRAIN OF THE FLUTTER SQLite BULK QUEUE
    //
    // The always-on foreground service (the reason 3-min sync never fails) now
    // also drains the SAME SQLite queue that the Flutter side writes to
    // (employee_portal.db → location_tracking, posted=0). This is what makes
    // bulk sync survive app-kill / force-stop / process-death / reboot, exactly
    // like the 3-min log.
    //
    // OWNERSHIP RULE (no double-drain): this only runs when the Flutter app is
    // NOT in the foreground. While the app is foreground, Flutter owns the drain.
    // sqflite opens the DB in WAL mode, so this native read/write is safe
    // alongside Flutter. Server MUST upsert on locationtracking_id (idempotency)
    // to absorb the rare transition-moment overlap.
    // ══════════════════════════════════════════════════════════════════════════

    /** Marks the given SQLite row ids posted=1, with a small lock-retry. */

    // ══════════════════════════════════════════════════════════════════════════
    // (v10.3: the MQTT + heartbeat watchdogs were removed with the native MQTT client)
    // ══════════════════════════════════════════════════════════════════════════

    // ══════════════════════════════════════════════════════════════════════════
    // CRITICAL EVENT / CLOCKOUT DETECTION (unchanged)
    // ══════════════════════════════════════════════════════════════════════════

    /** Phase 0 (17 Oct audit): set by Dart (flutter.wf_server_stop) when the server ended recording. */
    private fun serverStopped(prefs: android.content.SharedPreferences): Boolean =
        try { !prefs.getString("flutter.wf_server_stop", null).isNullOrEmpty() } catch (_: Exception) { false }

    private fun checkLocationAndPermission() {
        val prefs = getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
        isClockedIn = prefs.getBoolean(KEY_IS_CLOCKED_IN, false)

        // Phase 0 (17 Oct audit): the server ended recording while the app was closed — stop like
        // after a clock-out (no clock-out is made here; the app finishes when it is opened)
        if (serverStopped(prefs)) {
            android.util.Log.d("LocationMonitor", "🛑 Recording stopped by the server — stopping LocationMonitorService")
            cleanupAfterClockOut(applicationContext)
            handler.removeCallbacks(checkRunnable)
            try { stopForeground(STOP_FOREGROUND_REMOVE) } catch (_: Exception) {}
            stopSelf()
            return
        }

        // ✅ Break end check — isClockedIn se PEHLE karo
        // Wajah: break start hone pe user clock-out ho jata hai (isClockedIn=false)
        // Isliye agar check baad mein hota to kabhi fire nahi hota
        checkBreakEndNotification(prefs)

        if (!isClockedIn) {
            val onBreak = prefs.getBoolean("flutter.break_is_on_break", false)
            if (onBreak) {
                // Break: stay alive only for the break-end reminder.
                updateNotification("On break", false)
                return
            }
            // ✅ FIX: clock-out completed → shut down and remove the notification
            android.util.Log.d("LocationMonitor", "🛑 Clocked out — stopping LocationMonitorService")
            cleanupAfterClockOut(applicationContext)
            handler.removeCallbacks(checkRunnable)
            try { stopForeground(STOP_FOREGROUND_REMOVE) } catch (_: Exception) {}
            stopSelf()
            return
        }

        val isFrozen = prefs.getBoolean(KEY_IS_TIMER_FROZEN, false)
        if (isFrozen) {
            handler.removeCallbacks(checkRunnable)
            return
        }

        val calendar = java.util.Calendar.getInstance()
        val hour   = calendar.get(java.util.Calendar.HOUR_OF_DAY)
        val minute = calendar.get(java.util.Calendar.MINUTE)

        // v10.5 (audit 11): the ONE automatic clock-out — the deadline the app computed from
        // /config (autoClockOut + shifts[], WfShiftClock). No 23:58 rule, no cached_end_time wall
        // clock: night shifts end at their real end, overtime sessions have no shift-end deadline.
        val deadline = autoClockOutAt(prefs)
        if (deadline > 0L && System.currentTimeMillis() >= deadline) {
            val currentTime = System.currentTimeMillis()
            if (currentTime - lastEventTime > 60000 && lastEventReason != "auto_deadline") {
                lastEventTime   = currentTime
                lastEventReason = "auto_deadline"
                handleCriticalEvent(autoClockOutReason(prefs), deadline)
                return
            }
        }

        val currentLocationEnabled   = isLocationEnabled()
        val currentPermissionGranted = checkLocationPermission()

        if (wasPermissionGranted && !currentPermissionGranted) {
            val currentTime = System.currentTimeMillis()
            if (currentTime - lastEventTime > 5000 && lastEventReason != "System Clockout - Permission Revoked") {
                lastEventTime   = currentTime
                lastEventReason = "System Clockout - Permission Revoked"
                handleCriticalEvent("System Clockout - Permission Revoked")
                return
            }
        }

        // Owner 5 Nov: location services OFF = immediate automatic clock-out (no grace, no warning
        // period), at the moment Android reported it. No GPS fix with location ON is never a
        // clock-out (dead zone below); airplane mode alone is never one either.
        if (isClockedIn && locationOffClockOut(prefs, currentLocationEnabled)) return
        // Owner 5 Nov: fake GPS seen → clocked out at once, from the moment it was first seen
        if (isClockedIn && fakeGpsClockOut(prefs)) return

        // ✅ NEW: Auto Time Off → Auto Clockout (same pattern as Location Off)
        val currentAutoTimeEnabled = isAutoTimeEnabled()
        if (wasAutoTimeEnabled && !currentAutoTimeEnabled) {
            val currentTime = System.currentTimeMillis()
            if (currentTime - lastEventTime > 5000 && lastEventReason != "System Clockout - Auto Time Off") {
                lastEventTime   = currentTime
                lastEventReason = "System Clockout - Auto Time Off"
                handleCriticalEvent("System Clockout - Auto Time Off")
                return
            }
        }

        wasLocationEnabled    = currentLocationEnabled
        wasPermissionGranted  = currentPermissionGranted
        wasAutoTimeEnabled    = currentAutoTimeEnabled   // ✅ NEW

        // ── Dead Zone Detection: no usable GPS fix for a sustained duration ──
        if (isClockedIn && currentLocationEnabled && currentPermissionGranted) {
            val lastUsable = maxOf(lastGoodFixTime, trackerLastFixMs(prefs))
            val sinceGoodFix = System.currentTimeMillis() - lastUsable
            isDeadZone = sinceGoodFix > DEAD_ZONE_THRESHOLD_MS
            updateDeadZoneEpisode(isDeadZone, lastUsable)
        } else {
            isDeadZone = false
            updateDeadZoneEpisode(false, System.currentTimeMillis())
        }

        // v10.3 (§22.4): the ONE notification text comes from Dart (WfStatus):
        // "On duty" / "Travelling · <reason>" + "Tracking every 30 s · N waiting"
        val status = if (currentLocationEnabled && currentPermissionGranted) {
            val base = prefs.getString("flutter.wf_status_text", null) ?: "Tracking on"
            if (isDeadZone) "$base · ⚠️ No GPS signal" else base
        } else {
            "Issue detected - Processing..."
        }
        updateNotification(status, false)
    }

    // ── Phase 0 (17 Oct audit, owner's ruling): fake GPS during a shift ──────────────────────────
    // Owner 5 Nov: a fake location fix during a shift → IMMEDIATE automatic clock-out at the moment
    // it was first seen (like location off; the 2-minute grace is removed), plus FAKE_GPS_CLOCK_OUT. Such an app may mock only
    // the GPS provider while the network provider still gives real fixes, so the episode ends only
    // after 60 s with no fake fix at all. Sent with reason mock_location (D-125, live 17 Oct).
    private val MOCK_END_MS = 60_000L
    private val KEY_MOCK_SINCE = "flutter.wf_mock_since"      // ms; first fake fix of the episode
    private val KEY_MOCK_LAST = "flutter.wf_mock_last"        // ms; latest fake fix (Dart reads it)
    private val KEY_MOCK_FIRST = "flutter.wf_mock_first_fix"  // JSON of the first fake fix
    private val MOCK_WARN_ID = 9996

    private fun noteMockFix(loc: Location) {
        try {
            val p = getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
            if (!p.getBoolean(KEY_IS_CLOCKED_IN, false)) return
            val now = System.currentTimeMillis()
            val since = (p.all[KEY_MOCK_SINCE] as? Number)?.toLong() ?: 0L
            val e = p.edit().putLong(KEY_MOCK_LAST, now)
            if (since <= 0L) {
                e.putLong(KEY_MOCK_SINCE, now)
                e.putString(KEY_MOCK_FIRST, JSONObject().apply {
                    put("lat", loc.latitude); put("lng", loc.longitude)
                    if (loc.hasAccuracy()) put("accuracyM", loc.accuracy.toDouble())
                    put("provider", loc.provider ?: "")
                    put("at", WfNative.utc(Date(now)))
                }.toString())
            }
            e.commit()
            if (since <= 0L) handler.post { checkLocationAndPermission() }   // owner 5 Nov: at once
        } catch (e: Exception) {
            android.util.Log.w("LocationMonitor", "fake-gps note: ${e.message}")
        }
    }

    /** Returns true when the clock-out ran (caller stops this check). */
    private fun fakeGpsClockOut(prefs: android.content.SharedPreferences): Boolean {
        val since = try { (prefs.all[KEY_MOCK_SINCE] as? Number)?.toLong() ?: 0L } catch (_: Exception) { 0L }
        if (since <= 0L) return false
        val last = try { (prefs.all[KEY_MOCK_LAST] as? Number)?.toLong() ?: 0L } catch (_: Exception) { 0L }
        val now = System.currentTimeMillis()
        val nm = getSystemService(NotificationManager::class.java)
        fun endEpisode() {
            prefs.edit().remove(KEY_MOCK_SINCE).remove(KEY_MOCK_LAST).remove(KEY_MOCK_FIRST).apply()
            try { nm.cancel(MOCK_WARN_ID) } catch (_: Exception) {}
        }
        if (now - last > MOCK_END_MS) {   // turned off in time: nothing happens
            endEpisode()
            return false
        }
        val first = prefs.getString(KEY_MOCK_FIRST, null)
        endEpisode()
        try {
            WfNative.enqueueEvent(applicationContext, "FAKE_GPS_CLOCK_OUT", JSONObject().apply {
                put("firstSeenAt", WfNative.utc(Date(since)))
                put("secondsOn", (now - since) / 1000)
                if (first != null) put("fix", JSONObject(first))
                put("reasonSent", "mock_location")   // D-125 (17 Oct, live)
            })
        } catch (_: Exception) {}
        handleCriticalEvent("System Clockout - Fake GPS", since)
        return true
    }


    private val KEY_LOC_OFF_SINCE = "flutter.wf_loc_off_since"   // ms: when Android reported location off
    private val LOC_OFF_REASON = "System Clockout - Location Off"

    /**
     * Pure (build 97, prod 23 Nov: 42% of offline shift-end clock-outs reached the server without a
     * location): [fastJson] with the Dart tracker's last good fix at the clock-out (flutter.wf_last_fix,
     * {lat, lng, acc, mock, atMs}) as "fast_lastFix". The app looked it up only when sending — by then
     * often newer than the clock-out, so its 30-min rule dropped it. The app applies the same rule to
     * this copy. Unchanged when there is no usable fix or anything fails.
     */
    internal fun withLastFix(fastJson: String, lastFixRaw: String?): String = try {
        val fix = if (lastFixRaw.isNullOrBlank()) null else JSONObject(lastFixRaw)
        if (fix == null || !fix.has("lat") || !fix.has("lng") || fix.optLong("atMs", 0L) <= 0L) fastJson
        else JSONObject(fastJson).put("fast_lastFix", fix).toString()
    } catch (_: Exception) { fastJson }

    /** Pure: the clock-out time — when location went off, never before the clock-in. */
    internal fun locOffAt(sinceMs: Long, clockInMs: Long, nowMs: Long): Long =
        maxOf(if (sinceMs > 0L) sinceMs else nowMs, clockInMs)

    /** Dart's clockInTime (toIso8601String: local time without a zone, or UTC with Z) → ms; 0 if unknown. */
    internal fun clockInMs(s: String?): Long = try {
        val t = s?.trim().orEmpty()
        when {
            t.isEmpty() -> 0L
            t.endsWith("Z") || t.contains('+') -> java.time.OffsetDateTime.parse(t).toInstant().toEpochMilli()
            else -> java.time.LocalDateTime.parse(t).atZone(java.time.ZoneId.systemDefault()).toInstant().toEpochMilli()
        }
    } catch (_: Exception) { 0L }

    /** Owner 5 Nov: location off while clocked in → clocked out at once. true = the clock-out ran. */
    private fun locationOffClockOut(prefs: android.content.SharedPreferences, locationOn: Boolean): Boolean {
        val since = try { (prefs.all[KEY_LOC_OFF_SINCE] as? Number)?.toLong() ?: 0L } catch (_: Exception) { 0L }
        if (locationOn) {
            if (since > 0L) prefs.edit().remove(KEY_LOC_OFF_SINCE).apply()
            return false
        }
        val at = locOffAt(since, clockInMs(prefs.getString("flutter.clockInTime", null)), System.currentTimeMillis())
        prefs.edit().remove(KEY_LOC_OFF_SINCE).apply()
        handleCriticalEvent(LOC_OFF_REASON, at)
        return true
    }

    private fun handleCriticalEvent(reason: String, atMs: Long = System.currentTimeMillis()) {
        // v10.10 (server test): a location-off clock-out always reports LOCATION_OFF. When the service
        // (re)starts with location already off, the MODE_CHANGED broadcast was missed and no alert
        // reached the server — only the clock-out.
        if (reason.contains("Location Off", ignoreCase = true) && lastReportedLocationOn != false) {
            try {
                lastReportedLocationOn = false
                WfNative.enqueueEvent(applicationContext, "LOCATION_OFF", org.json.JSONObject())
                getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE).edit().putBoolean("flutter.wf_loc_off_open", true).apply()
            } catch (_: Exception) {}
        }
        val prefs         = getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
        val alreadyFrozen = prefs.getBoolean(KEY_IS_TIMER_FROZEN, false)
        if (alreadyFrozen) return

        // ✅ BACKGROUND ALARM FIX: Cancel any pending shift-end AlarmManager alarm
        cancelShiftEndAlarm()
        IntervalSelfieAlarmReceiver.cancelAll(applicationContext)

        val editor    = prefs.edit()
        val timestamp = SimpleDateFormat("yyyy-MM-dd'T'HH:mm:ss", Locale.US).format(Date(atMs))

        editor.putBoolean(KEY_HAS_CRITICAL_EVENT, true)
        editor.putBoolean(KEY_IS_TIMER_FROZEN, true)
        editor.putString(KEY_EVENT_TIMESTAMP, timestamp)
        editor.putString("flutter.event_at_utc", WfNative.utc(Date(atMs)))   // v10.6 (audit 2): the exact instant, UTC ISO
        editor.putString(KEY_EVENT_REASON, reason)
        editor.putBoolean(KEY_IS_CLOCKED_IN, false)
        editor.putBoolean("flutter.pending_gpx_close", true)
        editor.putString("flutter.fastClockOutTime", timestamp)
        // ✅ FIX #4: Pehle yahan raw String "0.0" likhi jati thi. Flutter ka
        // shared_preferences plugin double ko is Base64 prefix ke saath store
        // karta hai — raw String par Flutter side prefs.getDouble() cast-error
        // throw karta tha aur restoreFastDataOnStartup() poora abort ho jata
        // tha (native auto-clockout kabhi post nahi hota tha). Ab Flutter ke
        // apne double format mein likhte hain; Flutter side par _safeReadDouble
        // dono shapes handle karta hai (purane poisoned devices bhi recover).
        editor.putString(
            "flutter.fastClockOutDistance",
            FLUTTER_DOUBLE_PREFIX + "0.0"
        )
        editor.putString("flutter.fastClockOutReason", reason)
        editor.putBoolean("flutter.hasFastClockOutData", true)
        editor.putBoolean("flutter.clockOutPending", true)

        val clockInTime = prefs.getString("flutter.clockInTime", "") ?: ""

        // ✅ FIX #4: Pehle JSON mein fast_attendanceId="" aur key ka naam
        // fast_userId tha jabke Flutter fast_empId parhta hai — restore par
        // empId hamesha '' aata tha aur attendance ID resolve nahi hoti thi
        // (UNKWN_ fallback → server par orphan clock-out).
        //
        // emp_id Flutter setInt() se save hota hai → Android prefs mein Long
        // type. getString() us par ClassCastException dega, is liye prefs.all
        // map se type-safe read:
        val empIdNative: String = try {
            prefs.all["flutter.emp_id"]?.toString() ?: ""
        } catch (e: Exception) { "" }

        // Attendance ID — Flutter waali hi fallback chain (attendanceId →
        // currentAttendanceId → clockInAttendanceId), har read try-guarded:
        fun safePrefString(key: String): String = try {
            prefs.all[key]?.toString() ?: ""
        } catch (e: Exception) { "" }

        // v10.10: the same order as Flutter (AttendanceOutViewModel): the live clock-in id first —
        // "attendanceId" can still hold an older session's id
        var attendanceIdNative = safePrefString("flutter.currentAttendanceId")
        if (attendanceIdNative.isEmpty()) {
            attendanceIdNative = safePrefString("flutter.clockInAttendanceId")
        }
        if (attendanceIdNative.isEmpty()) {
            attendanceIdNative = safePrefString("flutter.attendanceId")
        }

        android.util.Log.d("LocationMonitor",
            "🆔 [CRITICAL EVENT] fastJson → empId=$empIdNative attendanceId=$attendanceIdNative")

        // fast_userId bhi rakha hai (back-compat) — Flutter dono parhta hai.
        val fastJson = """{"fast_attendanceId":"$attendanceIdNative","fast_empId":"$empIdNative","fast_userId":"$empIdNative","fast_clockOutTime":"$timestamp","fast_totalTime":"00:00:00","fast_totalDistance":0.0,"fast_reason":"$reason","fast_clockInTime":"$clockInTime"}"""
        // Build 97: the tracker's last good fix at this moment goes with it (fast_lastFix)
        editor.putString("flutter.fastClockOutData", withLastFix(fastJson, try {
            prefs.getString("flutter.wf_last_fix", null)
        } catch (_: Exception) { null }))
        // v10.10 (audit P1): a native clock-out ends the break flags too — left set, this service's
        // "not clocked in and not on break → stop" never passed and GPS kept running after the shift.
        // The break itself (BREAK_END at this instant) is sent by the app on its next start.
        editor.putBoolean("flutter.break_is_on_break", false)

        val isTravelMode = prefs.getBoolean("flutter.is_travel_mode", false)
        if (isTravelMode) {
            val travelId       = prefs.getString("flutter.travel_id", "") ?: ""
            val travelStartStr = prefs.getString("flutter.travel_start_time", "") ?: ""
            val travelDist     = try {
                prefs.getString("flutter.travel_distance", "0.0")?.toDoubleOrNull() ?: 0.0
            } catch (_: Exception) { 0.0 }

            var travelElapsed = "00:00:00"
            try {
                if (travelStartStr.isNotEmpty()) {
                    val sdf   = SimpleDateFormat("yyyy-MM-dd'T'HH:mm:ss", Locale.US)
                    val start = sdf.parse(travelStartStr)
                    if (start != null) {
                        val elapsedSec = ((Date().time - start.time) / 1000).toInt()
                        val h = elapsedSec / 3600
                        val m = (elapsedSec % 3600) / 60
                        val s = elapsedSec % 60
                        travelElapsed = String.format("%02d:%02d:%02d", h, m, s)
                    }
                }
            } catch (_: Exception) {}

            val travelFastJson = """{"travel_attendanceId":"$travelId","travel_clockOutTime":"$timestamp","travel_totalTime":"$travelElapsed","travel_totalDistance":$travelDist,"travel_reason":"$reason","travel_clockInTime":"$travelStartStr"}"""
            editor.putBoolean("flutter.hasTravelFastClockOut", true)
            editor.putString("flutter.travelFastClockOutData", travelFastJson)
            editor.putString("flutter.travelFastClockOutTime", timestamp)
            editor.putString("flutter.travelFastClockOutReason", reason)
            editor.putString("flutter.travelFastClockOutId", travelId)
            editor.putBoolean("flutter.is_travel_mode", false)

            android.util.Log.d("LocationMonitor",
                "🚗 [TRAVEL] Auto clockout during travel → id=$travelId reason=$reason dist=$travelDist")
        }

        try { editor.commit() } catch (e: Exception) { editor.apply() }

        showCriticalNotification(reason, timestamp)
        updateNotification("You were clocked out automatically. Open the app for details.", true)   // E2E 21 Nov: was "AUTO CLOCKOUT: <reason>"

        // ✅ NEW: Shift end pe selfie notification — foreground, background, aur app-killed teeno cases
        // E2E 21 Nov: only when the company asks for a clock-out selfie (it asked even when not)
        if (isShiftEndReason(reason) && prefs.getBoolean("flutter.wf_selfie_out_required", true)) {   // v10.12 (Pixel shift-end): both reason texts
            android.util.Log.d("LocationMonitor", "📸 [SELFIE NOTIF] Shift ended — sending selfie reminder notification")
            showSelfieReminderNotification()
            // Grace time ke baad bhi remind karo — SharedPrefs se policy padhte hain
            scheduleSelfieGraceNotifications(prefs)
        }

        handler.removeCallbacks(checkRunnable)
        watchdogRunnable?.let { handler.removeCallbacks(it) }
        heartbeatRunnable?.let { handler.removeCallbacks(it) }

        // v10.10: send it now (headless Flutter if nothing else runs); the service stays in the
        // foreground 30 s more so Android keeps the process alive while it is sent
        WfNative.sendPendingClockOut(applicationContext)
        // Build 92 (prod 12 Nov, INDUG1 EMP-0004): if that headless send cannot run now (process
        // killed, offline), a WorkManager job with a network condition makes and sends the
        // clock-out record by itself once the phone is online — the app need not be opened
        try { WfEventSendWorker.schedule(applicationContext) } catch (_: Exception) {}
        android.os.Handler(android.os.Looper.getMainLooper()).postDelayed({
            try { stopForeground(STOP_FOREGROUND_REMOVE) } catch (_: Exception) {}
            stopSelf()
        }, 30_000)
    }

    // ══════════════════════════════════════════════════════════════════════════
    // ✅ BREAK END NOTIFICATION
    // Foreground, background, aur app killed — teeno cases mein kaam karta hai.
    // Flutter har 10 sec mein latest break schedule SharedPreferences mein save
    // karta hai (flutter.break_scheduled_end). Yeh function har 2 sec mein us
    // latest value ko read karke check karta hai — koi other logic change nahi.
    // ══════════════════════════════════════════════════════════════════════════

    private fun checkBreakEndNotification(prefs: android.content.SharedPreferences) {
        try {
            // ✅ FIX: Sirf tab fire karo jab user ACTUALLY break par ho
            // Covers: not clocked in, weekly off, aur clocked in but not on break
            val isOnBreak = prefs.getBoolean("flutter.break_is_on_break", false)
            if (!isOnBreak) {
                android.util.Log.d("LocationMonitor", "⏭ [BREAK END] Skipped — user is not on break")
                return
            }

            val breakEndStr = prefString(prefs, "flutter.break_scheduled_end")
            if (breakEndStr.isEmpty()) return
            if (breakEndStr == lastBreakEndNotifiedTime) return

            val parsed = parseTimeTo24h(breakEndStr) ?: return
            val cal    = java.util.Calendar.getInstance()
            val nowMins = cal.get(java.util.Calendar.HOUR_OF_DAY) * 60 + cal.get(java.util.Calendar.MINUTE)
            val endMins = parsed.first * 60 + parsed.second
            val diff    = nowMins - endMins  // positive = past break end

            // Fire within 0-5 minute window after break end
            if (diff in 0..5) {
                lastBreakEndNotifiedTime = breakEndStr
                showBreakEndNotification(breakEndStr)
                android.util.Log.d("LocationMonitor",
                    "⏰ [BREAK END] Notification sent — breakEnd=$breakEndStr diff=${diff}min")
            }
        } catch (e: Exception) {
            android.util.Log.e("LocationMonitor",
                "❌ [BREAK END] checkBreakEndNotification error: ${e.message}")
        }
    }

    private fun showBreakEndNotification(breakEndTime: String) {
        try {
            val launchIntent = packageManager.getLaunchIntentForPackage(packageName)?.apply {
                flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP
            }
            val pendingIntent = PendingIntent.getActivity(
                this, 0, launchIntent,
                PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
            )
            val notification = NotificationCompat.Builder(this, BREAK_END_CHANNEL_ID)
                .setContentTitle("⏰ Break Time Over")
                .setContentText("Your break has ended — please return to work!")
                .setSmallIcon(android.R.drawable.ic_dialog_info)
                .setPriority(NotificationCompat.PRIORITY_HIGH)
                .setCategory(NotificationCompat.CATEGORY_REMINDER)
                .setAutoCancel(true)
                .setContentIntent(pendingIntent)
                .setVibrate(longArrayOf(0, 500, 200, 500))
                .setLights(android.graphics.Color.YELLOW, 1000, 500)
                .build()
            (getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager)
                .notify(BREAK_END_NOTIF_ID, notification)
            android.util.Log.d("LocationMonitor",
                "🔔 [BREAK END] Notification shown for end time: $breakEndTime")
            // ── POST notification log to API (offline-safe) ───────────────
            NotificationApiLogger.log(this, "⏰ Break Time Over")
        } catch (e: Exception) {
            android.util.Log.e("LocationMonitor",
                "❌ [BREAK END] showBreakEndNotification error: ${e.message}")
        }
    }

    // ══════════════════════════════════════════════════════════════════════════
    // ✅ NEW: SELFIE REMINDER NOTIFICATION
    // Shift end ke baad "Your shift has ended. Please take your selfie." notification
    // Foreground, background, aur app-killed — teeno cases mein kaam karta hai.
    // Immediate notification yahan se show hoti hai (Kotlin — app-killed bhi cover hota hai).
    // Grace window ke baad notifications Flutter ka zonedSchedule handle karta hai.
    // ══════════════════════════════════════════════════════════════════════════

    private val SELFIE_CHANNEL_ID  = "selfie_grace_notif_channel"   // Flutter wala hi channel
    private val SELFIE_NOTIF_BASE  = 8100   // base notification ID — avoids collision

    private fun showSelfieReminderNotification() {
        try {
            // Ensure channel exists (Flutter wala channel reuse karte hain — same ID)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                val channel = NotificationChannel(
                    SELFIE_CHANNEL_ID,
                    "Selfie Grace Notifications",
                    NotificationManager.IMPORTANCE_HIGH
                ).apply {
                    description      = "Reminders to take attendance selfie after shift end"
                    enableVibration(true)
                    enableLights(true)
                    lightColor       = android.graphics.Color.CYAN
                }
                (getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager)
                    .createNotificationChannel(channel)
            }

            val launchIntent = packageManager.getLaunchIntentForPackage(packageName)?.apply {
                flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP
            }
            val pendingIntent = PendingIntent.getActivity(
                this, SELFIE_NOTIF_BASE, launchIntent,
                PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
            )

            val notification = NotificationCompat.Builder(this, SELFIE_CHANNEL_ID)
                .setContentTitle("Attendance Selfie")
                .setContentText("Your shift has ended. Please take your selfie.")
                .setStyle(NotificationCompat.BigTextStyle()
                    .bigText("Your shift has ended. Please take your selfie."))
                .setSmallIcon(android.R.drawable.ic_menu_camera)
                .setPriority(NotificationCompat.PRIORITY_HIGH)
                .setCategory(NotificationCompat.CATEGORY_REMINDER)
                .setAutoCancel(true)
                .setContentIntent(pendingIntent)
                .setVibrate(longArrayOf(0, 500, 200, 500))
                .build()

            (getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager)
                .notify(SELFIE_NOTIF_BASE, notification)

            android.util.Log.d("LocationMonitor",
                "📸 [SELFIE NOTIF] Immediate selfie reminder shown at ${SimpleDateFormat("HH:mm:ss", Locale.US).format(Date())}")
            // ── POST notification log to API (offline-safe) ───────────────
            NotificationApiLogger.log(this, "Attendance Selfie")
        } catch (e: Exception) {
            android.util.Log.e("LocationMonitor", "❌ [SELFIE NOTIF] showSelfieReminderNotification error: ${e.message}")
        }
    }

    /// Logs policy ke baad further notifications — Flutter ka zonedSchedule cover karta hai grace window
    private fun scheduleSelfieGraceNotifications(prefs: android.content.SharedPreferences) {
        val notifCount   = prefs.getInt("flutter.selfie_policy_notif_count", 0)
        val graceMinutes = prefs.getInt("flutter.selfie_policy_grace_min",  0)
        android.util.Log.d("LocationMonitor",
            "📸 [SELFIE NOTIF] Policy → notifCount=$notifCount  graceMin=$graceMinutes — " +
                    "grace-window notifications will be handled by Flutter zonedSchedule on next app open")
    }

    // ══════════════════════════════════════════════════════════════════════════
    // LOCATION UPDATES (unchanged)
    // ══════════════════════════════════════════════════════════════════════════

    private fun startLocationUpdates() {
        if (ContextCompat.checkSelfPermission(this, Manifest.permission.ACCESS_FINE_LOCATION)
            != PackageManager.PERMISSION_GRANTED &&
            ContextCompat.checkSelfPermission(this, Manifest.permission.ACCESS_COARSE_LOCATION)
            != PackageManager.PERMISSION_GRANTED
        ) return

        try {
            if (locationListener != null) return
            locationManager = getSystemService(Context.LOCATION_SERVICE) as LocationManager

            locationListener = object : LocationListener {
                override fun onLocationChanged(loc: Location) {
                    // ✅ FIX: Invalid coordinate se lastLat/lastLon update mat karo
                    // Double.MIN_VALUE (5e-324) — ColorOS GPS suspend pe aata hai
                    val locLat = loc.latitude
                    val locLng = loc.longitude
                    if (locLat !in -90.0..90.0 || locLng !in -180.0..180.0 ||
                        (locLat > -0.001 && locLat < 0.001 && locLng > -0.001 && locLng < 0.001)) {
                        android.util.Log.w("LocationMonitor",
                            "⚠️ [GPS] Invalid coordinate ignored: lat=$locLat lng=$locLng")
                        lastAccuracy = loc.accuracy // accuracy update karo dead zone detect ke liye
                        return
                    }
                    lastLat      = locLat
                    lastLon      = locLng
                    lastAccuracy = loc.accuracy
                    lastSpeed    = loc.speed
                    @Suppress("DEPRECATION")
                    lastIsMock   = loc.isFromMockProvider
                    lastHeartbeatTime = System.currentTimeMillis()
                    adaptGps(loc)
                    // ✅ Dead zone tracking — only usable (within accuracy threshold) fixes reset the clock
                    // v10.10: "usable" = within the tracking accuracy limit from /config (default 100 m)
                    // (Flutter stores a double as text with a fixed prefix)
                    val limit = try {
                        (getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
                            .getString("flutter.wf_max_accuracy_m", null) ?: "")
                            .removePrefix("VGhpcyBpcyB0aGUgcHJlZml4IGZvciBEb3VibGUu").toFloatOrNull() ?: 100f
                    } catch (_: Exception) { 100f }
                    if (loc.accuracy > 0f && loc.accuracy <= maxOf(MIN_ACCURACY_METERS, limit)) lastGoodFixTime = lastHeartbeatTime
                    if (loc.isFromMockProvider) {
                        checkAndReportFakeGps(loc)
                        noteMockFix(loc)   // Phase 0: the 2-minute fake-GPS rule
                    }
                }
                @Deprecated("Deprecated")
                override fun onStatusChanged(p: String?, s: Int, e: Bundle?) {}
                override fun onProviderEnabled(p: String) {}
                override fun onProviderDisabled(p: String) {}
            }

            gpsFastUntil = System.currentTimeMillis() + GPS_START_FAST_MS
            // Engine Stage 1: the company's engine is "new" (fixed at clock-in by the app) → ONE
            // Fused loop feeds this listener and the Dart tracker; no LocationManager loop
            if (engineIsNew()) {
                val l = locationListener
                fusedEngine = WfFusedEngine(this) { loc -> try { l?.onLocationChanged(loc) } catch (_: Exception) {} }
                fusedEngine?.start()
            } else {
                requestProviders(GPS_FAST_MS)
            }

            // ── GPS Fraud Detection: register GnssStatus.Callback (API 24+) ──
            // Counts satellites used in the latest fix and stores in lastSatelliteCount.
            // Flutter reads this via the 'getSatelliteCount' MethodChannel call.
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
                try {
                    gnssStatusCallback = object : GnssStatus.Callback() {
                        override fun onSatelliteStatusChanged(status: GnssStatus) {
                            var usedCount = 0
                            for (i in 0 until status.satelliteCount) {
                                if (status.usedInFix(i)) usedCount++
                            }
                            // ✅ FIX: Only overwrite when at least one satellite contributed
                            // to the fix. GnssStatus fires continuously — between fix cycles
                            // every satellite temporarily shows usedInFix=false even when 44
                            // are visible, which would reset lastSatelliteCount to 0 and
                            // incorrectly trigger the SUSPICIOUS fraud rule on next clock-in.
                            if (usedCount > 0) {
                                lastSatelliteCount = usedCount
                                android.util.Log.d("LocationMonitor",
                                    "🛰️ [GPS FRAUD] GnssStatus update: " +
                                            "total=${status.satelliteCount} usedInFix=$usedCount")
                            }
                        }
                    }
                    locationManager?.registerGnssStatusCallback(
                        gnssStatusCallback!!, Handler(Looper.getMainLooper())
                    )
                    android.util.Log.d("LocationMonitor",
                        "✅ [GPS FRAUD] GnssStatus.Callback registered")
                } catch (e: Exception) {
                    android.util.Log.e("LocationMonitor",
                        "❌ [GPS FRAUD] GnssStatus.Callback registration error: ${e.message}")
                }
            } else {
                android.util.Log.d("LocationMonitor",
                    "ℹ️ [GPS FRAUD] GnssStatus requires API 24+ — skipped on this device (API ${Build.VERSION.SDK_INT})")
            }
        } catch (_: Exception) {}
    }

    /// v10.10 (audit P5): network every 15 s; GPS every [gpsMs] (1 s while moving, else 15 s).
    /// No distance filter: a still phone must keep reporting, or it looks like a dead zone.
    private fun requestProviders(gpsMs: Long) {
        val l = locationListener ?: return
        try { locationManager?.removeUpdates(l) } catch (_: Exception) {}
        gpsIntervalMs = gpsMs
        listOf(LocationManager.GPS_PROVIDER, LocationManager.NETWORK_PROVIDER).forEach { p ->
            try {
                if (locationManager?.isProviderEnabled(p) == true) {
                    val ms = if (p == LocationManager.GPS_PROVIDER) gpsMs else GPS_SLOW_MS
                    locationManager?.requestLocationUpdates(p, ms, 0f, l, Looper.getMainLooper())
                }
            } catch (_: Exception) {}
        }
    }

    /// Moving = a GPS speed of 1 m/s or more, or a fix well away from the last still spot.
    private fun adaptGps(loc: Location) {
        if (fusedEngine != null) return   // Engine Stage 1: the Fused engine paces itself
        val now = System.currentTimeMillis()
        val acc = if (loc.accuracy > 0f) loc.accuracy else 100f
        val moved = if (moveAnchorLat == 0.0 && moveAnchorLng == 0.0) 0f else FloatArray(1).also {
            Location.distanceBetween(moveAnchorLat, moveAnchorLng, loc.latitude, loc.longitude, it)
        }[0]
        val moving = (loc.hasSpeed() && loc.speed >= 1.0f && acc <= 50f) || moved > maxOf(50f, acc * 2f)
        if (acc <= 30f || moveAnchorLat == 0.0) { moveAnchorLat = loc.latitude; moveAnchorLng = loc.longitude }
        if (moving) gpsFastUntil = now + GPS_STILL_MS
        val want = if (now < gpsFastUntil) GPS_FAST_MS else GPS_SLOW_MS
        if (want != gpsIntervalMs) {
            android.util.Log.d("LocationMonitor", "🛰️ [GPS] ${if (want == GPS_FAST_MS) "moving: GPS continuous" else "still: GPS every 15 s"}")
            requestProviders(want)
        }
    }

    private fun stopLocationUpdates() {
        try { fusedEngine?.stop() } catch (_: Exception) {}
        fusedEngine = null
        try { locationListener?.let { locationManager?.removeUpdates(it) } } catch (_: Exception) {}
        locationListener = null
        gpsIntervalMs = 0

        // ── GPS Fraud Detection: unregister GnssStatus.Callback ──────────
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
            try {
                gnssStatusCallback?.let {
                    locationManager?.unregisterGnssStatusCallback(it)
                    android.util.Log.d("LocationMonitor",
                        "🛰️ [GPS FRAUD] GnssStatus.Callback unregistered")
                }
            } catch (e: Exception) {
                android.util.Log.e("LocationMonitor",
                    "❌ [GPS FRAUD] GnssStatus.Callback unregister error: ${e.message}")
            }
        }
        gnssStatusCallback = null
    }



    private fun checkAndReportFakeGps(loc: Location) {
        val now = System.currentTimeMillis()
        if (now - lastFakeGpsReportTime < FAKE_GPS_COOLDOWN_MS) return
        lastFakeGpsReportTime = now
        WfNative.enqueueEvent(applicationContext, "FAKE_GPS", JSONObject().apply {
            put("fakeLat", loc.latitude); put("fakeLng", loc.longitude); put("source", "native")
        }, loc.latitude, loc.longitude)
    }

    /** The Dart tracker's last good fix time (flutter.wf_last_fix {atMs}), 0 when unknown. */
    private fun trackerLastFixMs(prefs: android.content.SharedPreferences): Long = try {
        JSONObject(prefs.getString("flutter.wf_last_fix", null) ?: "{}").optLong("atMs", 0L)
    } catch (_: Exception) { 0L }

    /**
     * One DEAD_ZONE episode = one "start" event (when no usable fix has arrived for the threshold)
     * and one "end" event with the total seconds (when a usable fix returns, or tracking stops).
     * The open episode is kept in prefs so a service restart doesn't start a second one.
     */
    private fun updateDeadZoneEpisode(dead: Boolean, lastUsableMs: Long) {
        // prod (30 Oct, DS-BD3): after a reboot there is no fix yet — lastLat/lastLng were sent as 0,0
        val hasFix = !(Math.abs(lastLat) < 0.001 && Math.abs(lastLon) < 0.001)
        val fLat: Double? = if (hasFix) lastLat else null
        val fLng: Double? = if (hasFix) lastLon else null
        val p = getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
        val open = try { p.getString(DZ_EPISODE_KEY, null)?.let { JSONObject(it) } } catch (_: Exception) { null }
        if (dead && open == null) {
            val id = java.util.UUID.randomUUID().toString()
            p.edit().putString(DZ_EPISODE_KEY, JSONObject().apply { put("id", id); put("startMs", lastUsableMs) }.toString()).apply()
            android.util.Log.w("LocationMonitor", "⚠️ [DEAD ZONE] start — no usable fix since $lastUsableMs")
            WfNative.enqueueEvent(applicationContext, "DEAD_ZONE", JSONObject().apply {
                put("phase", "start"); put("episodeId", id)
                put("lastLat", fLat ?: JSONObject.NULL); put("lastLng", fLng ?: JSONObject.NULL)
            }, fLat, fLng)
        } else if (!dead && open != null) {
            p.edit().remove(DZ_EPISODE_KEY).apply()
            val startMs = open.optLong("startMs", lastUsableMs)
            val endMs = if (lastUsableMs > startMs) lastUsableMs else System.currentTimeMillis()
            val seconds = ((endMs - startMs) / 1000).coerceAtLeast(0)
            android.util.Log.i("LocationMonitor", "✅ [DEAD ZONE] end — ${seconds}s")
            WfNative.enqueueEvent(applicationContext, "DEAD_ZONE", JSONObject().apply {
                put("phase", "end"); put("episodeId", open.optString("id")); put("seconds", seconds)
            }, fLat, fLng)
        }
    }

    /** Dead-zone events saved on disk by an older version move into the outbox, once. */
    private fun flushDeadZoneOffline() {
        run {
            try {
                val file = File(filesDir, DEAD_ZONE_OFFLINE_FILE)
                if (file.exists()) {
                    val content = file.readText().trim()
                    if (content.isNotEmpty()) {
                        val array = JSONArray(content)
                        for (i in 0 until array.length()) {
                            val r = array.getJSONObject(i)
                            WfNative.enqueueEvent(applicationContext, "DEAD_ZONE", JSONObject().apply {
                                put("seconds", r.optLong("duration_seconds")); put("lastLat", r.optDouble("last_lat")); put("lastLng", r.optDouble("last_lon"))
                            }, r.optDouble("last_lat"), r.optDouble("last_lon"))
                        }
                    }
                    file.delete()
                }
            } catch (e: Exception) {
                android.util.Log.e("LocationMonitor", "❌ [DEAD ZONE] move to outbox failed: ${e.message}")
            }
        }
    }

    private fun registerNetworkCallback() {
        try {
            connectivityManager = getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager
            val request = NetworkRequest.Builder()
                .addCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)
                .build()
            networkCallback = object : ConnectivityManager.NetworkCallback() {
                override fun onAvailable(network: Network) {
                    android.util.Log.d("LocationMonitor", "✅ Network available — flushing offline buffer")
                    handler.post {
                        // ✅ FIX: Trigger bulk post when internet comes back
                        if (!isDestroyed) {
                            flushDeadZoneOffline()
                        }
                    }
                }
                override fun onLost(network: Network) {
                    android.util.Log.d("LocationMonitor", "📴 Network lost — future bulk points will be saved to disk")
                }
            }
            connectivityManager?.registerNetworkCallback(request, networkCallback!!)
        } catch (_: Exception) {}
    }

    private fun unregisterNetworkCallback() {
        try { networkCallback?.let { connectivityManager?.unregisterNetworkCallback(it) } } catch (_: Exception) {}
        networkCallback = null
    }

    private fun registerAppOpsListener() {
        try {
            appOpsManager = getSystemService(Context.APP_OPS_SERVICE) as AppOpsManager
            val listener = AppOpsManager.OnOpChangedListener { _, pkg ->
                if (pkg == packageName) handler.post { checkLocationAndPermission() }
            }
            appOpsManager?.startWatchingMode(AppOpsManager.OPSTR_FINE_LOCATION, packageName, listener)
            appOpsCallback = listener
        } catch (_: Exception) {}
    }

    private fun unregisterAppOpsListener() {
        try { appOpsCallback?.let { appOpsManager?.stopWatchingMode(it) }; appOpsCallback = null } catch (_: Exception) {}
    }

    // v10.10 (audit S5/V5): location switched off/on and airplane mode during a shift are reported
    // as events (§9.2 LOCATION_OFF / LOCATION_ON / AIRPLANE). Before, nothing reached the server.
    private var lastReportedLocationOn: Boolean? = null

    private fun reportLocationSwitch() {
        try {
            val prefs = getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE)
            if (!prefs.getBoolean(KEY_IS_CLOCKED_IN, false)) return
            val lm = getSystemService(Context.LOCATION_SERVICE) as LocationManager
            val on = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) lm.isLocationEnabled
                     else lm.isProviderEnabled(LocationManager.GPS_PROVIDER)
            // owner 5 Nov: the exact moment location went off (the clock-out check runs right after)
            if (!on && !prefs.contains(KEY_LOC_OFF_SINCE)) prefs.edit().putLong(KEY_LOC_OFF_SINCE, System.currentTimeMillis()).commit()
            if (on == lastReportedLocationOn) return
            lastReportedLocationOn = on
            WfNative.enqueueEvent(applicationContext, if (on) "LOCATION_ON" else "LOCATION_OFF", org.json.JSONObject())
            // v10.10 (server closes LOCATION_OFF on LOCATION_ON): remember an open "off" — after the
            // automatic clock-out this service stops, so the app sends LOCATION_ON when it is back
            prefs.edit().putBoolean("flutter.wf_loc_off_open", !on).apply()
        } catch (e: Exception) {
            android.util.Log.w("LocationMonitor", "reportLocationSwitch: ${e.message}")
        }
    }

    private fun reportAirplane(on: Boolean) {
        try {
            val prefs = getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE)
            if (!prefs.getBoolean(KEY_IS_CLOCKED_IN, false)) return
            // one episode id for the on/off pair, so the server can join them into one row
            val episode = if (on) java.util.UUID.randomUUID().toString().also {
                prefs.edit().putString("flutter.wf_airplane_episode", it).apply()
            } else prefs.getString("flutter.wf_airplane_episode", "") ?: ""
            WfNative.enqueueEvent(applicationContext, "AIRPLANE", org.json.JSONObject().apply {
                put("on", on)   // the server's original key; phase/episodeId from its next deploy
                put("phase", if (on) "on" else "off")
                put("episodeId", episode)
            })
        } catch (e: Exception) {
            android.util.Log.w("LocationMonitor", "reportAirplane: ${e.message}")
        }
    }

    private fun registerReceivers() {
        // ✅ FIX: Wrapped in try-catch — Android 14+ (API 34) requires RECEIVER_EXPORTED for
        // system broadcasts. Without this, the service crashes in onCreate() and ALL background
        // work stops (no alarms, no auto-clockout detection, no critical event on reopen).
        try {
            locationModeReceiver = object : BroadcastReceiver() {
                override fun onReceive(context: Context?, intent: Intent?) {
                    when (intent?.action) {
                        LocationManager.MODE_CHANGED_ACTION -> {
                            reportLocationSwitch()
                            handler.post { checkLocationAndPermission() }
                        }
                        Intent.ACTION_AIRPLANE_MODE_CHANGED -> reportAirplane(intent.getBooleanExtra("state", false))
                    }
                }
            }
            val filter = IntentFilter(LocationManager.MODE_CHANGED_ACTION).apply {
                addAction(Intent.ACTION_AIRPLANE_MODE_CHANGED)
            }
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
                // owner (19 Oct, MASVS): NOT_EXPORTED — other apps cannot send fake location/airplane
                // events; system broadcasts (MODE_CHANGED, AIRPLANE_MODE) are still delivered
                registerReceiver(locationModeReceiver, filter, Context.RECEIVER_NOT_EXPORTED)
            } else {
                registerReceiver(locationModeReceiver, filter)
            }
        } catch (e: Exception) {
            android.util.Log.e("LocationMonitor", "registerReceivers error: ${e.message}")
        }
    }

    private fun registerShutdownReceiver() {
        if (shutdownReceiver != null) return

        shutdownReceiver = object : BroadcastReceiver() {
            override fun onReceive(context: Context, intent: Intent) {
                if (intent.action == Intent.ACTION_SHUTDOWN) {
                    android.util.Log.d("LocationMonitor", "🔻 ACTION_SHUTDOWN received — saving exact time")
                    saveShutdownTimestamp(context)
                }
            }
        }

        val filter = IntentFilter(Intent.ACTION_SHUTDOWN)
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                registerReceiver(shutdownReceiver, filter, Context.RECEIVER_NOT_EXPORTED)
            } else {
                registerReceiver(shutdownReceiver, filter)
            }
            android.util.Log.d("LocationMonitor", "✅ Shutdown receiver registered dynamically")
        } catch (e: Exception) {
            android.util.Log.e("LocationMonitor", "❌ Shutdown receiver register failed: ${e.message}")
        }
    }

    // ✅ THIS FUNCTION USES commit() — SYNCHRONOUS WRITE
    private fun saveShutdownTimestamp(context: Context) {
        try {
            val prefs = context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
            val exactTime = System.currentTimeMillis()
            val saved = prefs.edit()
                .putLong(KEY_SHUTDOWN_TIME, exactTime)
                .commit()  // ✅ SYNCHRONOUS — GUARANTEED WRITE!

            android.util.Log.d("LocationMonitor",
                "💾 Shutdown time saved = $exactTime | commit success = $saved")
        } catch (e: Exception) {
            android.util.Log.e("LocationMonitor", "❌ Failed to save shutdown time: ${e.message}")
        }
    }

    private fun unregisterShutdownReceiver() {
        shutdownReceiver?.let {
            try {
                unregisterReceiver(it)
                android.util.Log.d("LocationMonitor", "🛑 Shutdown receiver unregistered")
            } catch (e: Exception) {
                android.util.Log.e("LocationMonitor", "⚠️ Shutdown receiver unregister failed: ${e.message}")
            }
        }
        shutdownReceiver = null
    }




    // ══════════════════════════════════════════════════════════════════════════
    // NOTIFICATIONS (unchanged)
    // ══════════════════════════════════════════════════════════════════════════

    private fun createNotificationChannel() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val serviceChannel = NotificationChannel(CHANNEL_ID, "Location Monitor Service", NotificationManager.IMPORTANCE_LOW)
                .apply { description = "Shown while you are on duty: tracking and points waiting to be sent" }
            val urgentChannel = NotificationChannel(URGENT_CHANNEL_ID, "URGENT Auto Clockout", NotificationManager.IMPORTANCE_HIGH)
                .apply { description = "Critical auto clockout notifications"; enableVibration(true); enableLights(true); lightColor = android.graphics.Color.RED }

            // ✅ NEW: Dedicated Shift End channel — device alarm sound + max vibration
            // ✅ FIX: getDefaultUri can return null on devices with no alarm sound set;
            // null URI causes setSound(null,...) → silent channel → no alarm in background
            val alarmSoundUri = android.media.RingtoneManager.getDefaultUri(android.media.RingtoneManager.TYPE_ALARM)
                ?: android.media.RingtoneManager.getDefaultUri(android.media.RingtoneManager.TYPE_RINGTONE)
                ?: android.net.Uri.parse("content://settings/system/alarm_alert")
            val alarmAudioAttr = android.media.AudioAttributes.Builder()
                .setContentType(android.media.AudioAttributes.CONTENT_TYPE_SONIFICATION)
                .setUsage(android.media.AudioAttributes.USAGE_ALARM)
                .build()
            val shiftEndChannel = NotificationChannel(SHIFT_END_CHANNEL_ID, "Shift End Alarm", NotificationManager.IMPORTANCE_HIGH)
                .apply {
                    description = "Full device alarm for shift end auto clockout"
                    enableVibration(true)
                    vibrationPattern = longArrayOf(0, 1000, 200, 1000, 200, 1000)
                    setSound(alarmSoundUri, alarmAudioAttr)
                    enableLights(true)
                    lightColor = android.graphics.Color.RED
                }

            val manager = getSystemService(NotificationManager::class.java)
            manager.createNotificationChannel(serviceChannel)
            manager.createNotificationChannel(urgentChannel)
            manager.createNotificationChannel(shiftEndChannel)    // ✅ NEW channel registered

            // ✅ Break end notification channel
            val breakEndChannel = NotificationChannel(BREAK_END_CHANNEL_ID, "Break Notifications", NotificationManager.IMPORTANCE_HIGH)
                .apply {
                    description = "Notifies when your scheduled break time is over"
                    enableVibration(true)
                    vibrationPattern = longArrayOf(0, 500, 200, 500)
                    enableLights(true)
                }
            manager.createNotificationChannel(breakEndChannel)
        }
    }

    private fun buildNotification(text: String): Notification {
        val launchIntent = packageManager.getLaunchIntentForPackage(packageName)
        val pendingIntent = PendingIntent.getActivity(this, 0, launchIntent, PendingIntent.FLAG_IMMUTABLE)
        return NotificationCompat.Builder(this, CHANNEL_ID)
            .setContentTitle(statusTitle()).setContentText(text)
            .setSmallIcon(android.R.drawable.ic_dialog_info)
            .setContentIntent(pendingIntent).setOngoing(true).setSilent(true).build()
    }

    /** v10.3 (§22.4): "On duty" / "Travelling · <reason>" written by Dart (WfStatus). */
    private fun statusTitle(): String =
        getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE).getString("flutter.wf_status_title", null) ?: "On duty"

    private fun updateNotification(text: String, isAlert: Boolean) {
        // ✅ FIX: never re-post the ongoing notification after the service has
        // been stopped. MQTT connect/reconnect callbacks ("Online | GPS → …")
        // can arrive AFTER onDestroy(); notify() then created an orphaned,
        // non-dismissable "Attendance Active" notification with no service
        // behind it — the one still visible after clock-out.
        if (isDestroyed) return
        val launchIntent = packageManager.getLaunchIntentForPackage(packageName)
        val pendingIntent = PendingIntent.getActivity(this, 0, launchIntent, PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
        val notification = NotificationCompat.Builder(this, CHANNEL_ID)
            .setContentTitle(if (isAlert) "⚠️ ATTENTION REQUIRED" else statusTitle())
            .setContentText(text).setSmallIcon(android.R.drawable.ic_dialog_info)
            .setContentIntent(pendingIntent).setOngoing(true).setSilent(!isAlert)
            .apply { if (isAlert) { setColor(android.graphics.Color.RED); setLights(android.graphics.Color.RED, 1000, 500) } }
            .build()
        getSystemService(NotificationManager::class.java).notify(NOTIFICATION_ID, notification)
    }

    /** E2E 21 Nov: "2026-11-21T16:10:00" → "04:10 PM" (the app's time style); the text itself when unreadable. */
    private fun friendlyClockTime(ts: String): String {
        for (p in arrayOf("yyyy-MM-dd'T'HH:mm:ss.SSS", "yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd HH:mm:ss")) {
            try {
                val d = SimpleDateFormat(p, Locale.US).parse(ts.take(p.replace("'", "").length))
                if (d != null) return SimpleDateFormat("hh:mm a", Locale.US).format(d)
            } catch (_: Exception) {}
        }
        return ts
    }

    private fun showCriticalNotification(reason: String, time: String) {
        // ✅ NEW: Shift End uses dedicated alarm channel; all others use urgent channel
        // v10.12 (Pixel shift-end): the app writes "System Clock out - On Shift end"
        // (WfShiftClock.shiftEndReason), never the exact old text — the shift end went to the
        // urgent channel (default short beep) and the 60 s vibration never ran.
        val isShiftEnd = isShiftEndReason(reason)
        val channelId  = if (isShiftEnd) SHIFT_END_CHANNEL_ID else URGENT_CHANNEL_ID

        // E2E 21 Nov: plain words and a readable time — it showed "⏰ SHIFT END AUTO CLOCKOUT /
        // Time: 2026-11-21T16:10:00"
        val at = friendlyClockTime(time)
        val title = when {
            reason == "System Clockout - Location Off"       -> "Clocked out: location turned off"
            reason == "System Clockout - Permission Revoked" -> "Clocked out: location permission removed"
            reason == "System Clockout - Midnight Time"      -> "Clocked out at the end of the day"
            isShiftEnd                                       -> "Clocked out: your shift ended"
            reason.startsWith("Overtime End")                -> "Clocked out: overtime limit reached"
            reason.startsWith("Overtime Rules Changed")      -> "Clocked out: overtime rules changed"
            reason == "System Clockout - Auto Time Off"      -> "Clocked out: automatic time turned off"
            else                                             -> "Clocked out automatically"
        }
        // owner 5 Nov: say what happened and what to do
        val message = when {
            reason == LOC_OFF_REASON ->
                "You were clocked out at $at because location was turned off. Turn it on and clock in again."
            reason == "System Clockout - Permission Revoked" ->
                "You were clocked out at $at because the app lost location permission. Allow it and clock in again."
            reason == "System Clockout - Auto Time Off" ->
                "You were clocked out at $at because automatic date & time was turned off. Turn it on and clock in again."
            isShiftEnd -> "Your shift ended at $at, so you were clocked out automatically."
            reason.startsWith("Overtime End") ->
                "Your overtime allowed for today was used up at $at, so you were clocked out automatically."
            reason.startsWith("Overtime Rules Changed") ->
                "Your company changed its overtime rules, so you were clocked out at $at."
            else -> "You were clocked out automatically at $at."
        }
        val launchIntent = packageManager.getLaunchIntentForPackage(packageName)?.apply {
            flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP
        }
        val pendingIntent = PendingIntent.getActivity(this, 0, launchIntent, PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
        val notification = NotificationCompat.Builder(this, channelId)
            .setContentTitle(title).setContentText(message).setStyle(NotificationCompat.BigTextStyle().bigText(message))
            .setSmallIcon(android.R.drawable.ic_dialog_alert)
            .setPriority(NotificationCompat.PRIORITY_MAX).setCategory(NotificationCompat.CATEGORY_ALARM)
            .setAutoCancel(true).setContentIntent(pendingIntent)
            .setVibrate(longArrayOf(0, 1000, 500, 1000)).setLights(android.graphics.Color.RED, 1000, 500)
            .build()
        // v10.12 (Pixel shift-end): the shift-end alarm keeps ringing until it is opened
        // (tap = auto-cancel; opening the app cancels id 9999 in TimerCard).
        if (isShiftEnd) notification.flags = notification.flags or Notification.FLAG_INSISTENT
        (getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager).notify(9999, notification)

        // ── POST notification log to API (offline-safe) ───────────────────
        NotificationApiLogger.log(this, title)

        // ✅ NEW: Shift End — vibrate at MAX amplitude for exactly 60 seconds
        if (isShiftEnd) {
            triggerShiftEndVibration()
        }
    }

    // ✅ NEW: Vibrates the device at maximum intensity for 60 full seconds on shift-end clockout
    private fun triggerShiftEndVibration() {
        try {
            val vibrator: android.os.Vibrator = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                val vm = getSystemService(Context.VIBRATOR_MANAGER_SERVICE) as android.os.VibratorManager
                vm.defaultVibrator
            } else {
                @Suppress("DEPRECATION")
                getSystemService(Context.VIBRATOR_SERVICE) as android.os.Vibrator
            }

            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                // Max amplitude (255) for a single 60-second burst — no repeat
                val effect = android.os.VibrationEffect.createOneShot(60_000L, 255)
                vibrator.vibrate(effect)
            } else {
                // Pre-API 26 fallback — vibrate for 60 seconds
                @Suppress("DEPRECATION")
                vibrator.vibrate(60_000L)
            }
            android.util.Log.d("LocationMonitor", "📳 [SHIFT END] Max vibration started for 60 seconds")
        } catch (e: Exception) {
            android.util.Log.e("LocationMonitor", "❌ [SHIFT END] Vibration error: ${e.message}")
        }
    }

    private fun isLocationEnabled(): Boolean {
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            (getSystemService(Context.LOCATION_SERVICE) as LocationManager).isLocationEnabled
        } else {
            try {
                Settings.Secure.getInt(contentResolver, Settings.Secure.LOCATION_MODE, Settings.Secure.LOCATION_MODE_OFF) != Settings.Secure.LOCATION_MODE_OFF
            } catch (_: Exception) { false }
        }
    }

    // ✅ NEW: Check if Android "Automatic Date & Time" is enabled
    // Settings.Global.AUTO_TIME = 1 (on), 0 (off)
    // Read-only — no special permission required
    private fun isAutoTimeEnabled(): Boolean {
        return try {
            Settings.Global.getInt(contentResolver, Settings.Global.AUTO_TIME, 1) == 1
        } catch (_: Exception) { true } // fail-safe: agar check na ho sake to clockout mat karo
    }

    private fun checkLocationPermission(): Boolean {
        return try {
            ContextCompat.checkSelfPermission(this, Manifest.permission.ACCESS_FINE_LOCATION) == PackageManager.PERMISSION_GRANTED ||
                    ContextCompat.checkSelfPermission(this, Manifest.permission.ACCESS_COARSE_LOCATION) == PackageManager.PERMISSION_GRANTED
        } catch (_: Exception) { false }
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onTaskRemoved(rootIntent: Intent?) {
        super.onTaskRemoved(rootIntent)
        val prefs   = getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
        val clocked = prefs.getBoolean(KEY_IS_CLOCKED_IN, false)
        // Phase 1 (17 Oct audit): the swipe-away is recorded when it happens (APP_SWIPED_AWAY)
        try { WfDeviceEvents.onTaskRemoved(applicationContext, clocked) } catch (_: Exception) {}
        // Build 98: makers that end the whole process on a swipe also end the shift service (the old
        // engine's tracker) — both are checked again in 10 s
        if (clocked) try { WfShiftGuard.arm(applicationContext, 10_000L) } catch (_: Exception) {}
        // Phase 1 (A32 test): the screen side is gone NOW — the shift service takes over sending at
        // its next look (≤ 30 s) instead of after the 150 s "still here" timeout (APP_SWIPED_AWAY
        // reached the server 2 min 55 s late)
        try { prefs.edit().putLong("flutter.wf_ui_alive_ms", 0L).apply() } catch (_: Exception) {}
        val frozen  = prefs.getBoolean(KEY_IS_TIMER_FROZEN, false)

        if (clocked && !frozen) {
            // v10.5 (audit 11): the app's deadline (flutter.wf_auto_clockout_at)
            val deadline = autoClockOutAt(prefs)
            if (deadline > 0L) {
                if (System.currentTimeMillis() >= deadline) {
                    handleCriticalEvent(autoClockOutReason(prefs), deadline)
                    return   // handleCriticalEvent calls stopSelf()
                }
                scheduleShiftEndAlarm()
            }

            val restartIntent = Intent(applicationContext, LocationMonitorService::class.java).apply {
                putExtra(EXTRA_DEVICE_ID,    deviceId)
                putExtra(EXTRA_COMPANY_CODE, companyCode)
                putExtra(EXTRA_EMP_NAME,     empName)
            }
            val pi = PendingIntent.getForegroundService(applicationContext, 1, restartIntent, PendingIntent.FLAG_ONE_SHOT or PendingIntent.FLAG_IMMUTABLE)
            val alarmManager = getSystemService(Context.ALARM_SERVICE) as AlarmManager
            val triggerTime  = android.os.SystemClock.elapsedRealtime() + 1000L

            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S && alarmManager.canScheduleExactAlarms()) {
                alarmManager.setExactAndAllowWhileIdle(AlarmManager.ELAPSED_REALTIME_WAKEUP, triggerTime, pi)
            } else if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                alarmManager.setAndAllowWhileIdle(AlarmManager.ELAPSED_REALTIME_WAKEUP, triggerTime, pi)
            } else {
                alarmManager.set(AlarmManager.ELAPSED_REALTIME, triggerTime, pi)
            }
            android.util.Log.d("LocationMonitor", "🔄 [RESTART] Service restart scheduled in 1s")
        }
    }

    // ══════════════════════════════════════════════════════════════════════════
    // ✅ BACKGROUND ALARM FIX — SHIFT END EXACT ALARM
    // scheduleShiftEndAlarm(): v10.5 — the app's deadline (flutter.wf_auto_clockout_at) →
    //   AlarmManager.RTC_WAKEUP at that instant.  This wakeup fires even if the
    //   process is fully dead (bypasses all OEM process killers).
    // cancelShiftEndAlarm(): cancels the PendingIntent when clockout happens normally.
    // ══════════════════════════════════════════════════════════════════════════

    private fun scheduleShiftEndAlarm() {
        try {
            val prefs = getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
            // v10.5 (audit 11): the alarm is set for the app's deadline (shift end / most open hours)
            val triggerMs = autoClockOutAt(prefs)
            val nowMs     = System.currentTimeMillis()
            if (triggerMs <= 0L) {
                cancelShiftEndAlarm()
                return
            }
            if (triggerMs <= nowMs) return   // already due: the periodic check / onTaskRemoved fire it

            val shiftIntent = Intent(applicationContext, LocationMonitorService::class.java).apply {
                putExtra(EXTRA_SHIFT_END_TRIGGER, true)
                putExtra(EXTRA_DEVICE_ID,         deviceId)
                putExtra(EXTRA_COMPANY_CODE,      companyCode)
                putExtra(EXTRA_EMP_NAME,          empName)
            }
            val pi = PendingIntent.getForegroundService(
                applicationContext,
                SHIFT_END_ALARM_REQ,
                shiftIntent,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
            )

            val alarmManager = getSystemService(Context.ALARM_SERVICE) as AlarmManager
            when {
                Build.VERSION.SDK_INT >= Build.VERSION_CODES.S && alarmManager.canScheduleExactAlarms() ->
                    alarmManager.setExactAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, triggerMs, pi)
                Build.VERSION.SDK_INT >= Build.VERSION_CODES.M ->
                    alarmManager.setAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, triggerMs, pi)
                else ->
                    alarmManager.set(AlarmManager.RTC_WAKEUP, triggerMs, pi)
            }
            android.util.Log.d("LocationMonitor", "⏰ [SHIFT ALARM] alarm set (in ${(triggerMs - nowMs) / 60_000} min)")
        } catch (e: Exception) {
            android.util.Log.e("LocationMonitor", "❌ [SHIFT ALARM] scheduleShiftEndAlarm error: ${e.message}")
        }
    }

    /** v10.5 (audit 11): the app's automatic clock-out deadline, epoch ms (0 = none). */
    private fun autoClockOutAt(prefs: android.content.SharedPreferences): Long {
        return try {
            (prefs.all["flutter.wf_auto_clockout_at"] as? Number)?.toLong() ?: 0L
        } catch (e: Exception) {
            0L
        }
    }

    /** v10.12 (Pixel shift-end): the same test as WfApi.mapReason ("shift end" in any spelling). */
    private fun isShiftEndReason(reason: String): Boolean {
        val r = reason.lowercase(Locale.US)
        return r.contains("shift end") || r.contains("shift_end")
    }

    /** The reason text the app maps to shift_end / stale_session (WfApi.mapReason). */
    private fun autoClockOutReason(prefs: android.content.SharedPreferences): String {
        val r = prefString(prefs, "flutter.wf_auto_clockout_reason")
        return if (r.isEmpty()) "System Clockout - Shift End" else r
    }

    private fun cancelShiftEndAlarm() {
        try {
            val shiftIntent = Intent(applicationContext, LocationMonitorService::class.java).apply {
                putExtra(EXTRA_SHIFT_END_TRIGGER, true)
            }
            val pi = PendingIntent.getForegroundService(
                applicationContext,
                SHIFT_END_ALARM_REQ,
                shiftIntent,
                PendingIntent.FLAG_NO_CREATE or PendingIntent.FLAG_IMMUTABLE
            )
            if (pi != null) {
                (getSystemService(Context.ALARM_SERVICE) as AlarmManager).cancel(pi)
                pi.cancel()
                android.util.Log.d("LocationMonitor", "⏰ [SHIFT ALARM] Cancelled pending shift-end alarm")
            }
        } catch (e: Exception) {
            android.util.Log.e("LocationMonitor", "❌ [SHIFT ALARM] cancelShiftEndAlarm error: ${e.message}")
        }
    }

    override fun onDestroy() {
        isDestroyed = true
        unregisterShutdownReceiver()
        handler.removeCallbacks(checkRunnable)
        watchdogRunnable?.let { handler.removeCallbacks(it) }
        heartbeatRunnable?.let { handler.removeCallbacks(it) }

        // Permission-revoked auto clockout check
        try {
            val prefs   = getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
            val clocked = prefs.getBoolean(KEY_IS_CLOCKED_IN, false)
            val frozen  = prefs.getBoolean(KEY_IS_TIMER_FROZEN, false)
            val permNow = checkLocationPermission()

            // Always (re)set the deadline alarm on destroy so OEM force-kills (which skip
            // onTaskRemoved) still leave a wakeup (v10.5: the app's deadline, no overtime guess)
            if (clocked && !frozen) scheduleShiftEndAlarm()

            if (clocked && !frozen && !permNow) {
                handleCriticalEvent("System Clockout - Permission Revoked")
                android.util.Log.d("LocationMonitor",
                    "onDestroy: permission revoked while clocked-in → auto clockout saved")
            }
        } catch (e: Exception) {
            android.util.Log.e("LocationMonitor", "onDestroy permission-check error: ${e.message}")
        }

        stopLocationUpdates()
        unregisterNetworkCallback()
        unregisterAppOpsListener()

        // ✅ FIX: Unregister locationModeReceiver to prevent IntentReceiverLeaked
        try {
            locationModeReceiver?.let { unregisterReceiver(it) }
            locationModeReceiver = null
            android.util.Log.d("LocationMonitor", "✅ locationModeReceiver unregistered")
        } catch (e: Exception) {
            android.util.Log.w("LocationMonitor", "unregisterReceiver warning: ${e.message}")
        }

        // ✅ FIX: make sure the persistent "Attendance Active" notification never
        // outlives the service (Flutter stopService() → onDestroy path).
        try { stopForeground(STOP_FOREGROUND_REMOVE) } catch (_: Exception) {}
        try { getSystemService(NotificationManager::class.java).cancel(NOTIFICATION_ID) } catch (_: Exception) {}

        super.onDestroy()
    }
}