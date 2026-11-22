package com.metaxperts.GPS_Workforce_Monitor

import android.Manifest
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Environment
import android.os.PowerManager
import android.os.StatFs
import android.provider.Settings
import android.os.Handler
import android.os.Looper
import android.view.View
import android.view.ViewTreeObserver
import android.view.WindowManager
import androidx.core.content.ContextCompat
import com.google.android.gms.common.GoogleApiAvailability
import com.google.android.gms.security.ProviderInstaller
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.renderer.FlutterUiDisplayListener
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterFragmentActivity(), ProviderInstaller.ProviderInstallListener {

    private val LOCATION_CHANNEL        = "com.metaxperts.GPS_Workforce_Monitor/location_monitor"
    private val SERVICE_CHANNEL            = "com.metaxperts.gps_workforce/service"
    private val AUTO_TIME_CHANNEL       = "com.metaxperts.GPS_Workforce_Monitor/auto_time_check"
    private val GPS_FRAUD_CHANNEL = "com.metaxperts.GPS_Workforce_Monitor/gps_fraud"
    private val STORAGE_INFO_CHANNEL    = "metaxperts/storage_info"
    private val COMPATIBILITY_CHANNEL   = "com.metaxperts.GPS_Workforce_Monitor/compatibility_warning"
    private val BIOMETRIC_KIND_CHANNEL  = "com.metaxperts.GPS_Workforce_Monitor/biometric_kind"
    // owner (19 Oct, MASVS): FLAG_SECURE on/off for sensitive screens (lib/ui/secure_screen.dart)
    private val SECURE_CHANNEL          = "com.metaxperts.GPS_Workforce_Monitor/secure"

    // Splash: keep the launch screen up until Flutter has drawn its first frame
    // (FlutterFragmentActivity does not do this itself). Without it the system
    // splash fades out to a black, still-empty window before the app appears.
    @Volatile private var flutterUiShown = false

    private fun keepSplashUntilFlutterDraws() {
        val content = findViewById<View>(android.R.id.content) ?: return
        content.viewTreeObserver.addOnPreDrawListener(object : ViewTreeObserver.OnPreDrawListener {
            override fun onPreDraw(): Boolean {
                if (!flutterUiShown) return false
                content.viewTreeObserver.removeOnPreDrawListener(this)
                return true
            }
        })
        // Safety: never hold the splash longer than this.
        Handler(Looper.getMainLooper()).postDelayed({ releaseSplash() }, 15_000)
    }

    private fun releaseSplash() {
        if (flutterUiShown) return
        flutterUiShown = true
        findViewById<View>(android.R.id.content)?.invalidate()
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        keepSplashUntilFlutterDraws()
        // Build 97 (owner 23 Nov): company switch "Allow screenshots in app" off → the window is
        // protected from the first frame (also after the activity is recreated); Dart keeps it
        // in step at each /config load. Debug builds (test phones, owner 14 Nov) never block.
        try {
            val debuggable = (applicationInfo.flags and android.content.pm.ApplicationInfo.FLAG_DEBUGGABLE) != 0
            val allow = getSharedPreferences("FlutterSharedPreferences", MODE_PRIVATE)
                .getBoolean("flutter.wf_allow_screenshots", true)
            if (!allow && !debuggable) window.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
        } catch (_: Exception) {}
        // owner (19 Oct, MASVS): tapjacking — drop touches that arrive while another app's window
        // covers ours (FLAG_WINDOW_IS_OBSCURED). Normal touches are untouched.
        try { findViewById<View>(android.R.id.content)?.filterTouchesWhenObscured = true } catch (_: Exception) {}
        // Android 12+: no system fade-out (it fades over a not-yet-composited, black
        // window). Flutter's first frame is identical to the splash, so just remove
        // the splash once that frame is surely on screen underneath.
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            splashScreen.setOnExitAnimationListener { splash ->
                splash.postDelayed({ splash.remove() }, 120)
            }
        }
        installProvider()
        val prefs = getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE)
        val isClockedIn = prefs.getBoolean("flutter.isClockedIn", false)
        val isFrozen = prefs.getBoolean("flutter.is_timer_frozen", false)
        // v10.3 (D-101, §22.4): no separate "Geofence Monitor Active" notification any more —
        // geofence checks are done on the server; the one ongoing notification is the tracking one.
        if (!(isClockedIn && !isFrozen)) {
            LocationMonitorService.cleanupAfterClockOut(this)
        }
    }

    private fun installProvider() {
        ProviderInstaller.installIfNeededAsync(this, this)
    }

    override fun onProviderInstalled() {}

    override fun onProviderInstallFailed(errorCode: Int, intent: Intent?) {
        GoogleApiAvailability.getInstance().showErrorNotification(this, errorCode)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        flutterEngine.plugins.add(WfBioVault())   // owner (19 Oct, MASVS auth): fingerprint sign-in vault

        // owner (19 Oct, MASVS): no screenshots / recents preview while a sensitive screen is open.
        // Dart reference-counts the screens and sends one bool.
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, SECURE_CHANNEL)
            .setMethodCallHandler { call, result ->
                if (call.method != "secure") { result.notImplemented(); return@setMethodCallHandler }
                val on = call.arguments as? Boolean ?: false
                runOnUiThread {
                    try {
                        if (on) window.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
                        else window.clearFlags(WindowManager.LayoutParams.FLAG_SECURE)
                    } catch (_: Exception) {}
                }
                result.success(null)
            }

        // v10.12 (P1 network): honest connectivity facts. Each event is a "poke": Dart then drains
        // the stored fact lines in order (the same lines that pile up while no engine listens).
        WfNetMonitor.start(this)
        try { WfDeviceEvents.start(this) } catch (_: Exception) {}   // v10.12 (P1 device events)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "com.metaxperts.GPS_Workforce_Monitor/net_monitor")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "snapshot" -> result.success(WfNetMonitor.snapshot(this))
                    "drain" -> result.success(WfNetMonitor.drain(this))
                    "devDrain" -> result.success(WfDeviceEvents.drain(this))   // v10.12 (P1 device events)
                    // Contract (15 Oct): phone tests for clock-in / clock-out `checks` (never blocks)
                    "integrity" -> result.success(try { WfIntegrity.check(this) } catch (_: Exception) { null })
                    // v10.12 (P1 health): free space on the app's data partition (StatFs, no permission)
                    "freeStorageMb" -> result.success(try {
                        StatFs(Environment.getDataDirectory().path).availableBytes / (1024L * 1024L)
                    } catch (_: Exception) { null })
                    else -> result.notImplemented()
                }
            }
        io.flutter.plugin.common.EventChannel(flutterEngine.dartExecutor.binaryMessenger, "com.metaxperts.GPS_Workforce_Monitor/net_events")
            .setStreamHandler(object : io.flutter.plugin.common.EventChannel.StreamHandler {
                override fun onListen(args: Any?, events: io.flutter.plugin.common.EventChannel.EventSink?) {
                    WfNetMonitor.sink = { m -> try { events?.success(m) } catch (_: Exception) {} }
                }
                override fun onCancel(args: Any?) { WfNetMonitor.sink = null }
            })

        if (flutterEngine.renderer.isDisplayingFlutterUi) releaseSplash()
        flutterEngine.renderer.addIsDisplayingFlutterUiListener(object : FlutterUiDisplayListener {
            override fun onFlutterUiDisplayed() { releaseSplash() }
            override fun onFlutterUiNoLongerDisplayed() {}
        })

        // Sign-in label: which biometrics Android actually lets APPS use (strong/weak).
        // A face unlock rated "convenience" works only on the lock screen, so it must
        // not be offered. Android 12+ names it for us ("Use face" / "Use fingerprint" /
        // "Use biometrics"); older versions return null.
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, BIOMETRIC_KIND_CHANNEL)
            .setMethodCallHandler { call, result ->
                if (call.method != "appBiometricLabel") { result.notImplemented(); return@setMethodCallHandler }
                if (Build.VERSION.SDK_INT < Build.VERSION_CODES.S) { result.success(null); return@setMethodCallHandler }
                try {
                    val bm = getSystemService(android.hardware.biometrics.BiometricManager::class.java)
                    val auth = android.hardware.biometrics.BiometricManager.Authenticators.BIOMETRIC_WEAK or
                        android.hardware.biometrics.BiometricManager.Authenticators.BIOMETRIC_STRONG
                    result.success(bm?.getStrings(auth)?.buttonLabel?.toString())
                } catch (e: Exception) {
                    result.success(null)
                }
            }

        // "App usage today" card (read-only): this app's own network traffic.
        //  dataSince   → bytes sent + received since startMillis (NetworkStatsManager,
        //                own UID needs no permission; Wi-Fi + mobile summed)
        //  trafficTotal → TrafficStats rx+tx since boot (fallback)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "com.metaxperts.GPS_Workforce_Monitor/app_usage")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "dataSince" -> {
                        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.M) { result.success(null); return@setMethodCallHandler }
                        val start = (call.argument<Number>("startMillis") ?: 0).toLong()
                        val end = System.currentTimeMillis()
                        val nsm = getSystemService(android.app.usage.NetworkStatsManager::class.java)
                        val uid = android.os.Process.myUid()
                        var total = 0L
                        var ok = false
                        for (type in intArrayOf(android.net.ConnectivityManager.TYPE_WIFI, android.net.ConnectivityManager.TYPE_MOBILE)) {
                            try {
                                val stats = nsm.queryDetailsForUid(type, null, start, end, uid)
                                val b = android.app.usage.NetworkStats.Bucket()
                                while (stats.hasNextBucket()) {
                                    stats.getNextBucket(b)
                                    total += b.rxBytes + b.txBytes
                                }
                                stats.close()
                                ok = true
                            } catch (e: Exception) { /* this network type not readable here */ }
                        }
                        result.success(if (ok) total else null)
                    }
                    "trafficTotal" -> {
                        val uid = android.os.Process.myUid()
                        val rx = android.net.TrafficStats.getUidRxBytes(uid)
                        val tx = android.net.TrafficStats.getUidTxBytes(uid)
                        result.success(if (rx < 0 || tx < 0) null else rx + tx)
                    }
                    else -> result.notImplemented()
                }
            }

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, COMPATIBILITY_CHANNEL)
            .setMethodCallHandler { call, result ->
                if (call.method == "showLegacyAndroidWarning") {
                    LegacyAndroidWarningNotification.showIfLegacy(this)
                    result.success(null)
                } else result.notImplemented()
            }

        // ══════════════════════════════════════════════════════════════════
        // ✅ AUTO TIME CHECK CHANNEL
        // ══════════════════════════════════════════════════════════════════
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, AUTO_TIME_CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {

                    // v10.10 (feel): 2 = normal, 1 = vibrate, 0 = silent — AppFeedback plays sounds only on 2
                    "ringerMode" -> {
                        try {
                            val am = getSystemService(android.content.Context.AUDIO_SERVICE) as android.media.AudioManager
                            result.success(am.ringerMode)
                        } catch (e: Exception) {
                            result.success(null)
                        }
                    }

                    // v10.10 (week 2): trusted time — monotonic clock + boot id
                    "clockEvidence" -> result.success(WfNative.clockEvidence(this))

                    // v10.10 (week 2): record permission / setting changes (only on change)
                    "checkPermissionStates" -> {
                        WfNative.checkPermissionStates(this)
                        result.success(WfNative.permissionStates(this))
                    }

                    // v10.12 (P1 time check): an unreadable setting is null ("unknown"), never false
                    "isAutoTimeZoneEnabled" -> result.success(WfTimeCheckNative.readGlobalFlag(contentResolver, Settings.Global.AUTO_TIME_ZONE))
                    // v10.12 (P1 time check): settings + the phone's network / GNSS time clocks (API 33+)
                    "timeCheck" -> result.success(WfTimeCheckNative.snapshot(contentResolver))

                    "openDateTimeSettings" -> {
                        try {
                            val intent = Intent(Settings.ACTION_DATE_SETTINGS)
                            intent.flags = Intent.FLAG_ACTIVITY_NEW_TASK
                            startActivity(intent)
                            result.success(null)
                        } catch (e: Exception) {
                            android.util.Log.e(
                                "MainActivity",
                                "❌ [AUTO_TIME] Cannot open Date settings: ${e.message}"
                            )
                            try {
                                val fallback = Intent(Settings.ACTION_SETTINGS)
                                fallback.flags = Intent.FLAG_ACTIVITY_NEW_TASK
                                startActivity(fallback)
                            } catch (_: Exception) {}
                            result.success(null)
                        }
                    }

                    else -> result.notImplemented()
                }
            }

        // ══════════════════════════════════════════════════════════════════
        // ✅ LOCATION MONITOR CHANNEL
        // ══════════════════════════════════════════════════════════════════
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, LOCATION_CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {

                    "startMonitoring" -> {
                        try {
                            // v10.12 (Pixel shift-end): no start while clocked out (and not on a break).
                            // The card asks for it on every open; after an automatic clock-out the
                            // clock-out then stops it at once (stopService before startForeground) →
                            // "startForegroundService() did not then call startForeground()" crash.
                            val sp = getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE)
                            if (!sp.getBoolean("flutter.isClockedIn", false) &&
                                !sp.getBoolean("flutter.break_is_on_break", false)) {
                                result.success(false)
                                return@setMethodCallHandler
                            }
                            val intent = Intent(this, LocationMonitorService::class.java)
                            startForegroundService(intent)
                            result.success(true)
                        } catch (e: Exception) {
                            result.error("START_ERROR", e.message, null)
                        }
                    }

                    "stopMonitoring" -> {
                        try {
                            LocationMonitorService.cleanupAfterClockOut(this)
                            val intent = Intent(this, LocationMonitorService::class.java)
                            stopService(intent)
                            result.success(true)
                        } catch (e: Exception) {
                            result.error("STOP_ERROR", e.message, null)
                        }
                    }

                    // Security (15 Oct): sign-out wipe — cancel every scheduled alarm (interval selfies,
                    // shift end / overtime deadline, restart) and stop the location service.
                    "cancelAllScheduled" -> {
                        val ctx = applicationContext
                        try { LocationMonitorService.stop(ctx) } catch (_: Exception) {}
                        try { IntervalSelfieAlarmReceiver.cancelAll(ctx) } catch (_: Exception) {}
                        // Phase 0 (17 Oct audit H3): the 15-min native send job is stopped too
                        try { WfEventSendWorker.cancel(ctx) } catch (_: Exception) {}
                        // prod test (20 Oct, A32): keys the native side wrote WITHOUT the "flutter."
                        // prefix (emp_name, company_code, user_name …) — the Dart wipe can't see them
                        try {
                            val p = ctx.getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE)
                            val e = p.edit()
                            for (k in p.all.keys) if (!k.startsWith("flutter.")) e.remove(k)
                            e.apply()
                        } catch (_: Exception) {}
                        result.success(true)
                    }

                    "scheduleIntervalSelfieAlarms" -> {
                        IntervalSelfieAlarmReceiver.scheduleAll(applicationContext)
                        result.success(true)
                    }

                    "isDeveloperOptionsEnabled" -> {
                        try {
                            val devOptions = Settings.Global.getInt(
                                contentResolver,
                                Settings.Global.DEVELOPMENT_SETTINGS_ENABLED,
                                0
                            )
                            val isEnabled = devOptions != 0
                            android.util.Log.d(
                                "MainActivity",
                                "🛠️ [DEV_OPTIONS] DEVELOPMENT_SETTINGS_ENABLED = $devOptions → isEnabled=$isEnabled"
                            )
                            result.success(isEnabled)
                        } catch (e: Exception) {
                            android.util.Log.e("MainActivity", "❌ [DEV_OPTIONS] Error: ${e.message}")
                            result.error("DEV_OPTIONS_ERROR", e.message, null)
                        }
                    }

                    "openDeveloperSettings" -> {
                        try {
                            val intent = Intent(Settings.ACTION_APPLICATION_DEVELOPMENT_SETTINGS)
                            intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                            startActivity(intent)
                            result.success(null)
                        } catch (e: Exception) {
                            android.util.Log.e(
                                "MainActivity",
                                "❌ [DEV_OPTIONS] Cannot open Developer settings: ${e.message}"
                            )
                            try {
                                val fallback = Intent(Settings.ACTION_SETTINGS)
                                fallback.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                                startActivity(fallback)
                            } catch (_: Exception) {}
                            result.success(null)
                        }
                    }

                    // ✅ NEW — Battery Optimization real-time check
                    "isBatteryOptimizationIgnored" -> {
                        try {
                            val pm = getSystemService(Context.POWER_SERVICE) as PowerManager
                            val ignored = pm.isIgnoringBatteryOptimizations(packageName)
                            android.util.Log.d(
                                "MainActivity",
                                "🔋 [BATTERY] isIgnoringBatteryOptimizations=$ignored"
                            )
                            result.success(ignored)
                        } catch (e: Exception) {
                            android.util.Log.e("MainActivity", "❌ [BATTERY] Error: ${e.message}")
                            result.error("BATTERY_ERROR", e.message, null)
                        }
                    }

                    // Battery guide (20 Oct): "Background restricted" in App info (Android 9+)
                    "isBackgroundRestricted" -> {
                        try {
                            val on = if (Build.VERSION.SDK_INT >= 28) {
                                (getSystemService(Context.ACTIVITY_SERVICE) as android.app.ActivityManager).isBackgroundRestricted
                            } else false
                            result.success(on)
                        } catch (e: Exception) {
                            result.success(false)
                        }
                    }

                    else -> result.notImplemented()
                }
            }

        // ══════════════════════════════════════════════════════════════════
        // Service channel (start/stop the location service, battery mode) — v10.10: renamed from the old MQTT name
        // ══════════════════════════════════════════════════════════════════
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, SERVICE_CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "startService" -> {
                        if (hasLocationPermission()) {
                            val deviceId    = call.argument<String>("deviceId")    ?: ""
                            val companyCode = call.argument<String>("companyCode") ?: ""
                            val empName     = call.argument<String>("empName")     ?: ""

                            android.util.Log.d("MainActivity",
                                "startService → deviceId=$deviceId company=$companyCode emp=$empName")

                            if (deviceId.isNotEmpty() && companyCode.isNotEmpty()) {
                                LocationMonitorService.start(this, deviceId, companyCode, empName)
                            } else {
                                LocationMonitorService.start(this)
                            }
                            result.success(null)
                        } else {
                            result.error("NO_PERMISSION", "Location permission not granted", null)
                        }
                    }
                    "stopService" -> {
                        LocationMonitorService.stop(this)
                        result.success(null)
                    }
                    "requestBatteryOptimization" -> {
                        try {
                            val pm = getSystemService(POWER_SERVICE) as PowerManager
                            if (!pm.isIgnoringBatteryOptimizations(packageName)) {
                                val intent = Intent(Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS)
                                intent.data = Uri.parse("package:$packageName")
                                startActivity(intent)
                            }
                            result.success(null)
                        } catch (e: Exception) {
                            result.success(null)
                        }
                    }
                    // ▼▼▼ ADD THIS: BATTERY MODE DETECTION ▼▼▼
                    "getBatteryMode" -> {
                        android.util.Log.d("MainActivity", "🔋 getBatteryMode called from Flutter")
                        try {
                            val mode = BatteryModeHelper.getBatteryMode(this)
                            android.util.Log.d("MainActivity", "🔋 getBatteryMode result → $mode")
                            result.success(mode)
                        } catch (e: Exception) {
                            android.util.Log.e("MainActivity", "❌ getBatteryMode error: ${e.message}")
                            result.success("OPTIMIZED")
                        }
                    }
                    // ▲▲▲ BATTERY MODE HANDLER ENDS ▲▲▲
                    else -> result.notImplemented()
                }
            }

        // ══════════════════════════════════════════════════════════════════
        // ✅ REAL LOCATION CHANNEL (unchanged)
        // ══════════════════════════════════════════════════════════════════
        // v10.5: the unused real_location channel is gone

        // Audit (15 Oct): the unused play_integrity and sim_info channels and the isServiceRunning,
        // cancelIntervalSelfieAlarms and isAutoTimeEnabled methods are gone (Dart never called them)
        // v10.5: the old task_notifications channel is gone (Task Manager uses the server's push)

        // ══════════════════════════════════════════════════════════════════
        // ✅ GPS FRAUD DETECTION CHANNEL (unchanged)
        // ══════════════════════════════════════════════════════════════════
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, GPS_FRAUD_CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "getSatelliteCount" -> {
                        val count = LocationMonitorService.lastSatelliteCount
                        android.util.Log.d("MainActivity",
                            "🛰️ [GPS FRAUD] getSatelliteCount → $count")
                        result.success(count)
                    }
                    else -> result.notImplemented()
                }
            }

        // ══════════════════════════════════════════════════════════════════
        // ✅ NEW: STORAGE INFO CHANNEL
        // ══════════════════════════════════════════════════════════════════
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, STORAGE_INFO_CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "getStorageInfo" -> {
                        try {
                            // ── Storage ───────────────────────────────────────────────
                            var totalStorageBytes: Long
                            var freeStorageBytes: Long
                            if (android.os.Build.VERSION.SDK_INT >= android.os.Build.VERSION_CODES.O) {
                                // Try StorageStatsManager first (most accurate for API 26+)
                                // Inner try-catch: some OEMs throw SecurityException even without special perms
                                try {
                                    val storageStatsManager = getSystemService(
                                        Context.STORAGE_STATS_SERVICE
                                    ) as android.app.usage.StorageStatsManager
                                    val uuid = android.os.storage.StorageManager.UUID_DEFAULT
                                    totalStorageBytes = storageStatsManager.getTotalBytes(uuid)
                                    freeStorageBytes  = storageStatsManager.getFreeBytes(uuid)
                                } catch (ex: Exception) {
                                    // Fallback: StatFs on internal data partition (no permission needed)
                                    android.util.Log.w("MainActivity",
                                        "⚠️ [STORAGE] StorageStatsManager failed, using StatFs fallback: ${ex.message}")
                                    val stat = StatFs(Environment.getDataDirectory().path)
                                    totalStorageBytes = stat.totalBytes
                                    freeStorageBytes  = stat.freeBytes
                                }
                            } else {
                                // API < 26: StatFs on internal data partition
                                val stat = StatFs(Environment.getDataDirectory().path)
                                totalStorageBytes = stat.totalBytes
                                freeStorageBytes  = stat.freeBytes
                            }
                            val totalStorageGB = totalStorageBytes.toDouble() / (1024.0 * 1024.0 * 1024.0)
                            val freeStorageGB  = freeStorageBytes.toDouble()  / (1024.0 * 1024.0 * 1024.0)
                            // ── RAM (ActivityManager — actual device RAM, not JVM heap) ──
                            val activityManager =
                                getSystemService(Context.ACTIVITY_SERVICE) as android.app.ActivityManager
                            val memInfo = android.app.ActivityManager.MemoryInfo()
                            activityManager.getMemoryInfo(memInfo)
                            // totalMem = physical device RAM (e.g. 6144 MB for 6 GB phone)
                            // availMem = memory available/reclaimable by apps right now
                            val totalRamGB = memInfo.totalMem.toDouble() / (1024.0 * 1024.0 * 1024.0)
                            val availRamGB = memInfo.availMem.toDouble() / (1024.0 * 1024.0 * 1024.0)
                            result.success(
                                mapOf(
                                    "total_gb"     to totalStorageGB,
                                    "free_gb"      to freeStorageGB,
                                    "used_gb"      to (totalStorageGB - freeStorageGB),
                                    "total_ram_gb" to totalRamGB,
                                    "free_ram_gb"  to availRamGB
                                )
                            )
                        } catch (e: Exception) {
                            result.error("STORAGE_ERROR", e.message, null)
                        }
                    }
                    // v7 (owner 2026-09-30): the Android ID — the phone's identity for
                    // device authorization on our server (sent as device.deviceId).
                    "getAndroidId" -> {
                        try {
                            result.success(Settings.Secure.getString(contentResolver, Settings.Secure.ANDROID_ID))
                        } catch (e: Exception) {
                            result.success(null)
                        }
                    }
                    else -> result.notImplemented()
                }
            }

        // ✅ EXIT-REASON (FORCE-STOP) DETECTION
        ExitReasonPlugin.register(this, flutterEngine)
    }

    private fun hasLocationPermission(): Boolean {
        return ContextCompat.checkSelfPermission(
            this, Manifest.permission.ACCESS_FINE_LOCATION
        ) == PackageManager.PERMISSION_GRANTED ||
                ContextCompat.checkSelfPermission(
                    this, Manifest.permission.ACCESS_COARSE_LOCATION
                ) == PackageManager.PERMISSION_GRANTED
    }
}
