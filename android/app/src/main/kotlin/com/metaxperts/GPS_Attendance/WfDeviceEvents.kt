package com.metaxperts.GPS_Workforce_Monitor

// ═════════════════════════════════════════════════════════════════════════════
// v10.12 (P1 device events): WfDeviceEvents — raw device FACTS for the honest event record.
//
// Native only observes and writes facts; Dart (lib/Services/wf_device_events.dart) decides what
// they mean (type, source, confidence, wording). Nothing here touches location capture: the
// GnssStatus listener is a separate, read-only callback, and every hook is in try/catch.
//
// Each fact line: {kind, at, elapsedMs, bootId, interactive, source, ...facts}
//   wifi_state      {enabled, before{transport,validated,wifiRssi,ageMs}}      (WIFI_STATE_CHANGED)
//   mobile_data     {setting, dataEnabled, before{...}}                       (Settings.Global "mobile_data" observer)
//   airplane        {on}                                                      (AIRPLANE_MODE_CHANGED)
//   location_mode   {enabled, gps, network}                                   (PROVIDERS_CHANGED / MODE_CHANGED)
//   power_save      {on}  · device_idle {on}                                  (PowerManager broadcasts)
//   battery_opt     {exempt}                                                  (poll: no broadcast exists)
//   permission      {fine, coarse, background}                                (poll)
//   time_set        {autoTime, shiftMs}  · timezone {tz, autoZone}            (TIME_SET / TIMEZONE_CHANGED)
//   auto_time       {which: time|zone, enabled}                                (Settings.Global observer)
//   gnss            {inView, used}                                            (GnssStatus, ≤ 1 line / 2 min unless "used" crosses 4)
//   process_start   {versionCode, prevVersionCode, lastUpdateAt, prevBootId, bootAt}
//   app_exit        {reason, reasonText, exitAt, description}                 (ApplicationExitInfo, Android 11+)
// Readings that need a permission the app does not hold (READ_PHONE_STATE for isDataEnabled on
// Android 8–11 / per-SIM data, SSID) are null — never guessed.
// Appended to files/wf_dev/facts.jsonl (bounded); Dart drains it ("devDrain").
// ═════════════════════════════════════════════════════════════════════════════

import android.app.ActivityManager
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.database.ContentObserver
import android.location.GnssStatus
import android.location.LocationManager
import android.net.wifi.WifiManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import android.provider.Settings
import android.telephony.TelephonyManager
import org.json.JSONObject
import java.io.File

object WfDeviceEvents {
    private const val MAX_BYTES = 400_000L
    private const val PREFS = "wf_dev_events"
    private val lock = Any()
    private val main = Handler(Looper.getMainLooper())
    @Volatile private var started = false
    private lateinit var app: Context

    // last connectivity snapshot (from WfNetMonitor) — the "just before" of a toggle
    @Volatile private var lastNet: Map<String, Any?>? = null
    @Volatile private var lastNetElapsed = 0L
    @Volatile private var lastWifiNet: Map<String, Any?>? = null   // last snapshot with Wi-Fi as transport
    @Volatile private var lastWifiElapsed = 0L
    private var lastWifiEnabled: Boolean? = null
    private var lastMobileData: Int? = null
    private var lastGnssElapsed = 0L
    private var lastGnssUsedOk: Boolean? = null

    // v10.12 (P1 notices): live employee notices (WfNotices) re-checked after each fact and every minute
    @Volatile private var wifiOffAtElapsed = 0L
    private val noticeCheck = Runnable { try { WfNotices.evaluate(app, wifiOffAtElapsed) } catch (_: Exception) {} }
    private val noticeTick = object : Runnable {
        override fun run() {
            try { WfNotices.evaluate(app, wifiOffAtElapsed) } catch (_: Exception) {}
            main.postDelayed(this, 60_000L)
        }
    }
    /** Re-checks the notices shortly (debounced: a burst of facts → one check). */
    private fun checkNotices() {
        if (!::app.isInitialized) return
        main.removeCallbacks(noticeCheck); main.postDelayed(noticeCheck, 1_500L)
    }

    /** Called by WfNetMonitor on every committed fact (main thread). */
    fun onNetSnapshot(m: Map<String, Any?>) {
        try {
            val now = android.os.SystemClock.elapsedRealtime()
            lastNet = m; lastNetElapsed = now
            if (m["transport"] == "wifi" || m["underlying"] == "wifi") { lastWifiNet = m; lastWifiElapsed = now }
            checkNotices()
        } catch (_: Exception) {}
    }

    fun start(ctx: Context) {
        synchronized(lock) { if (started) return; started = true }
        app = ctx.applicationContext
        try { processStart() } catch (_: Exception) {}
        try { registerBroadcasts() } catch (_: Exception) {}
        try { registerObservers() } catch (_: Exception) {}
        try { registerGnss() } catch (_: Exception) {}
        try { poll() } catch (_: Exception) {}
        try { main.postDelayed(noticeTick, 5_000L) } catch (_: Exception) {}   // v10.12 (P1 notices)
    }

    private fun prefs() = app.getSharedPreferences(PREFS, Context.MODE_PRIVATE)

    private fun interactive(): Boolean? = try {
        (app.getSystemService(Context.POWER_SERVICE) as PowerManager).isInteractive
    } catch (_: Exception) { null }

    private fun beforeOf(snap: Map<String, Any?>?, atElapsed: Long): JSONObject? {
        if (snap == null) return null
        return JSONObject().apply {
            for (k in listOf("transport", "underlying", "validated", "wifiRssi", "wifiLevel", "cellLevel",
                    "hasSim", "cellOutOfService", "airplane", "mobileDataEnabled")) put(k, snap[k] ?: JSONObject.NULL)
            put("ageMs", android.os.SystemClock.elapsedRealtime() - atElapsed)
        }
    }

    private fun record(kind: String, source: String = "os_callback", fill: JSONObject.() -> Unit) {
        try {
            if (!WfNative.consentAllowed(app)) return
            val clock = WfNative.clockEvidence(app)
            val o = JSONObject().apply {
                put("kind", kind)
                put("at", WfNative.utcNow())
                put("elapsedMs", clock["elapsedMs"])
                put("bootId", clock["bootId"])
                put("interactive", interactive() ?: JSONObject.NULL)
                put("source", source)
                fill()
            }
            append(o.toString())
        } catch (_: Exception) {}
    }

    // ── broadcasts ────────────────────────────────────────────────────────────
    private fun registerBroadcasts() {
        val f = IntentFilter().apply {
            addAction(WifiManager.WIFI_STATE_CHANGED_ACTION)
            addAction(Intent.ACTION_AIRPLANE_MODE_CHANGED)
            addAction(LocationManager.PROVIDERS_CHANGED_ACTION)
            addAction(LocationManager.MODE_CHANGED_ACTION)
            addAction(PowerManager.ACTION_POWER_SAVE_MODE_CHANGED)
            addAction(PowerManager.ACTION_DEVICE_IDLE_MODE_CHANGED)
            addAction(Intent.ACTION_TIME_CHANGED)
            addAction(Intent.ACTION_TIMEZONE_CHANGED)
            addAction(Intent.ACTION_SCREEN_ON)
        }
        val r = object : BroadcastReceiver() {
            override fun onReceive(c: Context?, i: Intent?) { try { onBroadcast(i ?: return) } catch (_: Exception) {}; checkNotices() }
        }
        if (Build.VERSION.SDK_INT >= 33) app.registerReceiver(r, f, Context.RECEIVER_EXPORTED) else app.registerReceiver(r, f)
    }

    private fun onBroadcast(i: Intent) {
        when (i.action) {
            WifiManager.WIFI_STATE_CHANGED_ACTION -> {
                val s = i.getIntExtra(WifiManager.EXTRA_WIFI_STATE, WifiManager.WIFI_STATE_UNKNOWN)
                val on = when (s) { WifiManager.WIFI_STATE_ENABLED -> true; WifiManager.WIFI_STATE_DISABLED -> false; else -> return }
                if (lastWifiEnabled == null) { lastWifiEnabled = on; return }   // sticky first delivery = current state
                if (lastWifiEnabled == on) return
                lastWifiEnabled = on
                wifiOffAtElapsed = if (on) 0L else android.os.SystemClock.elapsedRealtime()
                record("wifi_state") {
                    put("enabled", on)
                    put("before", beforeOf(lastWifiNet, lastWifiElapsed) ?: JSONObject.NULL)
                    // how long ago a non-Wi-Fi snapshot replaced the Wi-Fi one (null = Wi-Fi was still current)
                    put("wifiReplacedAgoMs", if (lastWifiNet != null && lastNetElapsed > lastWifiElapsed)
                        android.os.SystemClock.elapsedRealtime() - lastNetElapsed else JSONObject.NULL)
                }
            }
            Intent.ACTION_AIRPLANE_MODE_CHANGED -> record("airplane") { put("on", i.getBooleanExtra("state", false)) }
            LocationManager.PROVIDERS_CHANGED_ACTION, LocationManager.MODE_CHANGED_ACTION -> {
                val lm = app.getSystemService(Context.LOCATION_SERVICE) as LocationManager
                val enabled = try { if (Build.VERSION.SDK_INT >= 28) lm.isLocationEnabled else null } catch (_: Exception) { null }
                val gps = try { lm.isProviderEnabled(LocationManager.GPS_PROVIDER) } catch (_: Exception) { null }
                val net = try { lm.isProviderEnabled(LocationManager.NETWORK_PROVIDER) } catch (_: Exception) { null }
                val key = "$enabled|$gps|$net"
                val p = prefs()
                if (p.getString("loc_mode", null) == key) return
                p.edit().putString("loc_mode", key).apply()
                record("location_mode") {
                    put("enabled", enabled ?: JSONObject.NULL); put("gps", gps ?: JSONObject.NULL); put("network", net ?: JSONObject.NULL)
                }
            }
            PowerManager.ACTION_POWER_SAVE_MODE_CHANGED -> {
                val on = try { (app.getSystemService(Context.POWER_SERVICE) as PowerManager).isPowerSaveMode } catch (_: Exception) { return }
                // run 2 (F43): Android repeats this broadcast (12× "on" in 80 s on a Pixel) — record changes only
                val p = prefs()
                if (p.contains("last_power_save") && p.getBoolean("last_power_save", !on) == on) return
                p.edit().putBoolean("last_power_save", on).apply()
                record("power_save") { put("on", on) }
            }
            PowerManager.ACTION_DEVICE_IDLE_MODE_CHANGED -> {
                val on = try { (app.getSystemService(Context.POWER_SERVICE) as PowerManager).isDeviceIdleMode } catch (_: Exception) { return }
                // run 2 (F43): Android repeats this broadcast (12× "on" in 80 s on a Pixel) — record changes only
                val p = prefs()
                if (p.contains("last_device_idle") && p.getBoolean("last_device_idle", !on) == on) return
                p.edit().putBoolean("last_device_idle", on).apply()
                record("device_idle") { put("on", on) }
            }
            Intent.ACTION_TIME_CHANGED -> {
                // how far the wall clock jumped against the monotonic clock (bootAt drift)
                val bootAt = System.currentTimeMillis() - android.os.SystemClock.elapsedRealtime()
                val p = prefs()
                val prev = p.getLong("boot_at_ms", 0L)
                p.edit().putLong("boot_at_ms", bootAt).apply()
                record("time_set") {
                    put("autoTime", WfTimeCheckNative.readGlobalFlag(app.contentResolver, Settings.Global.AUTO_TIME) ?: JSONObject.NULL)
                    put("shiftMs", if (prev != 0L) bootAt - prev else JSONObject.NULL)
                }
            }
            Intent.ACTION_TIMEZONE_CHANGED -> record("timezone") {
                put("tz", i.getStringExtra("time-zone") ?: java.util.TimeZone.getDefault().id)
                put("autoZone", WfTimeCheckNative.readGlobalFlag(app.contentResolver, Settings.Global.AUTO_TIME_ZONE) ?: JSONObject.NULL)
            }
            Intent.ACTION_SCREEN_ON -> poll()
        }
    }

    // ── settings observers (no permission) ───────────────────────────────────
    private fun registerObservers() {
        val cr = app.contentResolver
        lastMobileData = readMobileData()
        cr.registerContentObserver(Settings.Global.getUriFor("mobile_data"), true, object : ContentObserver(main) {
            override fun onChange(selfChange: Boolean) { try { onMobileData() } catch (_: Exception) {}; checkNotices() }
        })
        for ((name, kind) in listOf(Settings.Global.AUTO_TIME to "time", Settings.Global.AUTO_TIME_ZONE to "zone")) {
            cr.registerContentObserver(Settings.Global.getUriFor(name), false, object : ContentObserver(main) {
                override fun onChange(selfChange: Boolean) {
                    try {
                        val v = WfTimeCheckNative.readGlobalFlag(cr, name) ?: return
                        record("auto_time") { put("which", kind); put("enabled", v) }
                    } catch (_: Exception) {}
                }
            })
        }
    }

    private fun readMobileData(): Int? = try {
        Settings.Global.getInt(app.contentResolver, "mobile_data")
    } catch (_: Exception) { null }

    private fun onMobileData() {
        val v = readMobileData()
        if (v == lastMobileData) return
        val prev = lastMobileData
        lastMobileData = v
        // isDataEnabled needs READ_PHONE_STATE before Android 12 on most phones → null when refused
        val tmOn: Boolean? = try {
            (app.getSystemService(Context.TELEPHONY_SERVICE) as TelephonyManager).isDataEnabled
        } catch (_: SecurityException) { null } catch (_: Exception) { null }
        record("mobile_data") {
            put("setting", v ?: JSONObject.NULL)
            put("prevSetting", prev ?: JSONObject.NULL)
            put("dataEnabled", tmOn ?: JSONObject.NULL)
            put("before", beforeOf(lastNet, lastNetElapsed) ?: JSONObject.NULL)
        }
    }

    // ── GNSS status (read-only; separate from the capture path) ──────────────
    private fun registerGnss() {
        val lm = app.getSystemService(Context.LOCATION_SERVICE) as LocationManager
        try {
            lm.registerGnssStatusCallback(object : GnssStatus.Callback() {
                override fun onSatelliteStatusChanged(status: GnssStatus) {
                    try {
                        var used = 0
                        for (k in 0 until status.satelliteCount) if (status.usedInFix(k)) used++
                        val ok = used >= 4
                        val now = android.os.SystemClock.elapsedRealtime()
                        if (ok == lastGnssUsedOk && now - lastGnssElapsed < 120_000L) return
                        lastGnssUsedOk = ok; lastGnssElapsed = now
                        record("gnss") { put("inView", status.satelliteCount); put("used", used) }
                    } catch (_: Exception) {}
                }
                override fun onStopped() {
                    try { record("gnss") { put("stopped", true) }; lastGnssUsedOk = null } catch (_: Exception) {}
                }
            }, main)
        } catch (_: SecurityException) {} // no location permission: nothing recorded
    }

    // ── polled states (no broadcast exists) ──────────────────────────────────
    fun poll() {
        if (!::app.isInitialized) return
        val p = prefs()
        try {
            val pm = app.getSystemService(Context.POWER_SERVICE) as PowerManager
            val ex = pm.isIgnoringBatteryOptimizations(app.packageName)
            if (!p.contains("batt_opt") || p.getBoolean("batt_opt", ex) != ex) {
                val first = !p.contains("batt_opt")
                p.edit().putBoolean("batt_opt", ex).apply()
                if (!first) record("battery_opt", "poll") { put("exempt", ex) }
            }
        } catch (_: Exception) {}
        try {
            val s = WfNative.permissionStates(app)
            fun has(perm: String) = androidx.core.content.ContextCompat.checkSelfPermission(app, perm) ==
                android.content.pm.PackageManager.PERMISSION_GRANTED
            val fine = has(android.Manifest.permission.ACCESS_FINE_LOCATION)
            val coarse = has(android.Manifest.permission.ACCESS_COARSE_LOCATION)
            val bg = s["background_location"]
            val key = "$fine|$coarse|$bg"
            val prev = p.getString("perm", null)
            if (prev != key) {
                p.edit().putString("perm", key).apply()
                if (prev != null) record("permission", "poll") {
                    put("fine", fine); put("coarse", coarse); put("background", bg ?: JSONObject.NULL); put("prev", prev)
                }
            }
        } catch (_: Exception) {}
        checkNotices()
    }

    // ── process start: reboot, update, exit reasons ──────────────────────────
    private fun processStart() {
        val p = prefs()
        val clock = WfNative.clockEvidence(app)
        val bootId = clock["bootId"] as String
        val pi = app.packageManager.getPackageInfo(app.packageName, 0)
        val vc = if (Build.VERSION.SDK_INT >= 28) pi.longVersionCode else @Suppress("DEPRECATION") pi.versionCode.toLong()
        val prevVc = if (p.contains("vc")) p.getLong("vc", 0L) else null
        val prevBoot = p.getString("boot", null)
        p.edit().putLong("vc", vc).putString("boot", bootId)
            .putLong("boot_at_ms", System.currentTimeMillis() - android.os.SystemClock.elapsedRealtime()).apply()
        record("process_start") {
            put("versionCode", vc); put("versionName", pi.versionName ?: JSONObject.NULL)
            put("prevVersionCode", prevVc ?: JSONObject.NULL)
            put("lastUpdateAt", WfNative.utc(java.util.Date(pi.lastUpdateTime)))
            put("prevBootId", prevBoot ?: JSONObject.NULL)
            put("bootAt", WfNative.utc(java.util.Date(System.currentTimeMillis() - android.os.SystemClock.elapsedRealtime())))
            put("powerSave", try { (app.getSystemService(Context.POWER_SERVICE) as PowerManager).isPowerSaveMode } catch (_: Exception) { JSONObject.NULL })
        }
        if (Build.VERSION.SDK_INT >= 30) {
            try {
                val am = app.getSystemService(Context.ACTIVITY_SERVICE) as ActivityManager
                val seen = p.getLong("exit_seen", 0L)
                val list = am.getHistoricalProcessExitReasons(app.packageName, 0, 10).filter { it.timestamp > seen }
                if (list.isNotEmpty()) p.edit().putLong("exit_seen", list.maxOf { it.timestamp }).apply()
                if (seen != 0L) for (e in list.sortedBy { it.timestamp }) record("app_exit") {
                    put("reason", e.reason)
                    put("reasonText", ExitReasonPlugin.reasonToText(e.reason))
                    put("exitAt", WfNative.utc(java.util.Date(e.timestamp)))
                    put("description", e.description ?: JSONObject.NULL)
                    put("importance", e.importance)
                }
            } catch (_: Exception) {}
        }
    }

    // ── storage ──────────────────────────────────────────────────────────────
    private fun file(): File = File(app.filesDir, "wf_dev").apply { mkdirs() }.let { File(it, "facts.jsonl") }

    private fun append(line: String) = synchronized(lock) {
        try {
            val f = file()
            if (f.length() > MAX_BYTES) {
                val lines = f.readLines(); f.writeText(lines.takeLast(lines.size / 2).joinToString("\n", postfix = "\n"))
            }
            f.appendText(line + "\n")
        } catch (_: Exception) {}
    }

    /** Dart takes every stored fact line (oldest first); the file is cleared. Polls first. */
    fun drain(ctx: Context): List<String> {
        if (!::app.isInitialized) app = ctx.applicationContext
        try { poll() } catch (_: Exception) {}
        return synchronized(lock) {
            try {
                val f = file()
                if (!f.exists()) return@synchronized emptyList<String>()
                val l = f.readLines().filter { it.isNotBlank() }
                f.delete()
                l
            } catch (_: Exception) { emptyList() }
        }
    }
}
