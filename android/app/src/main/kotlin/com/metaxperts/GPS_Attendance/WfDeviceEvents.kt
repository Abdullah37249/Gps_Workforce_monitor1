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
// Phase 1 (17 Oct audit, owner-approved tracking; screen / data only while clocked in):
//   screen          {state: on|off|unlock}                                    (SCREEN_ON/OFF, USER_PRESENT)
//   charging        {on, plug}                                                (POWER_(DIS)CONNECTED)
//   net_blocked     {blocked}                                                 (NetworkCallback.onBlockedStatusChanged, 10+)
//   restrict_bg     {status: on|exempt|off}                                   (poll: Data Saver for this app)
//   bg_restricted   {on}                                                      (poll: battery "Restricted", 9+)
//   standby_bucket  {bucket}                                                  (poll: app standby bucket, 9+)
//   notifications   {enabled, blockedChannels[]}                              (poll)
//   dnd             {filter}                                                  (poll: Do Not Disturb)
//   usb_debugging   {on}                                                      (poll: ADB enabled)
//   data_usage      {mobileRx, mobileTx, wifiRx, wifiTx, otherRx, otherTx, sinceMs, method}   (poll, every 30 min on shift)
//   task_removed    {clockedIn}                                               (the app swiped away from recents)
//   facts_dropped   {count}                                                   (the fact file was full: never silent)
//   sim             {state: ready|absent|locked, operator (MCC+MNC), operatorName, country}   (poll + network changes)
// Readings that need a permission the app does not hold (READ_PHONE_STATE for isDataEnabled on
// Android 8–11 / per-SIM data, SSID) are null — never guessed.
// Owner (19 Oct, MASVS privacy): clocked out, only time_set / timezone / auto_time / permission are
// recorded (anti-tamper); everything else waits for the next clock-in (see mayRecord).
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
    private var tickCount = 0
    private val noticeTick = object : Runnable {
        override fun run() {
            // 17 Oct (Work-Force): location access every minute (was 5) — the company is alerted to it
            try { pollPermission() } catch (_: Exception) {}
            try { WfNotices.evaluate(app, wifiOffAtElapsed) } catch (_: Exception) {}
            // Phase 1: the polled states (settings, data used) every 5 min even with no screen
            if (++tickCount % 5 == 0) try { poll() } catch (_: Exception) {}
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
            if (lastNet?.get("transport") != m["transport"]) try { sampleDataUsage() } catch (_: Exception) {}   // Phase 1: bytes so far go to the old network
            // Phase 1 (Work-Force §9.2): a VPN on / off (interval)
            val vpn = m["transport"] == "vpn"
            val p = prefs()
            // owner (19 Oct): off shift the VPN state is not even kept — a VPN still on at clock-in is recorded then
            if (mayRecord("vpn") && (!p.contains("vpn_on") || p.getBoolean("vpn_on", !vpn) != vpn)) {
                val first = !p.contains("vpn_on")
                p.edit().putBoolean("vpn_on", vpn).apply()
                if (!first || vpn) record("vpn") { put("on", vpn) }
            }
            try { pollSim() } catch (_: Exception) {}   // 17 Oct: a SIM taken out / put in shows up here first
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
        // Phase 1 (17 Oct audit): signed in → the 15-min send job always exists (sends after clock-out too)
        try { if (WfNative.signedIn(app)) WfEventSendWorker.schedule(app) } catch (_: Exception) {}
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

    /**
     * Owner (19 Oct, MASVS privacy): while clocked out only the anti-tamper facts are recorded —
     * date / time and time zone changes, automatic time switched, location access changed. Wi-Fi,
     * airplane mode, SIM, VPN, charging, power saving, Do Not Disturb, data used… only on shift.
     */
    private val OFF_SHIFT_KINDS = setOf("time_set", "timezone", "auto_time", "permission", "facts_dropped")

    /** True when [kind] may be recorded now ([shiftRecord]: it closes a shift, e.g. the last data totals). */
    private fun mayRecord(kind: String, shiftRecord: Boolean = false): Boolean =
        shiftRecord || kind in OFF_SHIFT_KINDS || onShift()

    private fun record(kind: String, source: String = "os_callback", shiftRecord: Boolean = false, fill: JSONObject.() -> Unit) {
        try {
            if (!WfNative.consentAllowed(app)) return
            if (!WfNative.signedIn(app)) return   // Phase 0 (H3): nothing is recorded while signed out
            if (!mayRecord(kind, shiftRecord)) return   // owner (19 Oct, MASVS privacy): off shift = anti-tamper only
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
            addAction(Intent.ACTION_SCREEN_OFF)          // Phase 1
            addAction(Intent.ACTION_USER_PRESENT)        // Phase 1: unlocked
            addAction(Intent.ACTION_POWER_CONNECTED)     // Phase 1
            addAction(Intent.ACTION_POWER_DISCONNECTED)  // Phase 1
        }
        val r = object : BroadcastReceiver() {
            override fun onReceive(c: Context?, i: Intent?) { try { onBroadcast(i ?: return) } catch (_: Exception) {}; checkNotices() }
        }
        // owner (19 Oct, MASVS privacy): not exported — system broadcasts still arrive, other apps' cannot
        if (Build.VERSION.SDK_INT >= 33) app.registerReceiver(r, f, Context.RECEIVER_NOT_EXPORTED) else app.registerReceiver(r, f)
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
            Intent.ACTION_SCREEN_ON -> { if (onShift()) record("screen") { put("state", "on") }; poll() }
            Intent.ACTION_SCREEN_OFF -> if (onShift()) record("screen") { put("state", "off") }
            Intent.ACTION_USER_PRESENT -> if (onShift()) record("screen") { put("state", "unlock") }
            Intent.ACTION_POWER_CONNECTED, Intent.ACTION_POWER_DISCONNECTED -> {
                val on = i.action == Intent.ACTION_POWER_CONNECTED
                val p = prefs()
                if (p.contains("charging") && p.getBoolean("charging", !on) == on) return
                p.edit().putBoolean("charging", on).apply()
                record("charging") { put("on", on); put("plug", plugType() ?: JSONObject.NULL) }
            }
        }
    }

    // ── Phase 1 (17 Oct audit) ───────────────────────────────────────────────
    /** The owner-approved shift-only facts (screen, data used) are recorded only while clocked in. */
    private fun onShift(): Boolean = try {
        app.getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE).getBoolean("flutter.isClockedIn", false)
    } catch (_: Exception) { false }

    private fun plugType(): String? = try {
        val b = app.registerReceiver(null, IntentFilter(Intent.ACTION_BATTERY_CHANGED))
        when (b?.getIntExtra(android.os.BatteryManager.EXTRA_PLUGGED, -1)) {
            android.os.BatteryManager.BATTERY_PLUGGED_AC -> "ac"
            android.os.BatteryManager.BATTERY_PLUGGED_USB -> "usb"
            android.os.BatteryManager.BATTERY_PLUGGED_WIRELESS -> "wireless"
            0 -> "none"
            else -> null
        }
    } catch (_: Exception) { null }

    /** From WfNetMonitor's default-network callback (Android 10+ reports it). */
    fun onBlockedStatus(blocked: Boolean) {
        if (!::app.isInitialized) return
        val p = prefs()
        if (p.contains("net_blocked") && p.getBoolean("net_blocked", !blocked) == blocked) return
        p.edit().putBoolean("net_blocked", blocked).apply()
        record("net_blocked") { put("blocked", blocked) }
    }

    /** From LocationMonitorService.onTaskRemoved: the employee swiped the app away. */
    fun onTaskRemoved(ctx: Context, clockedIn: Boolean) {
        if (!::app.isInitialized) app = ctx.applicationContext
        record("task_removed", shiftRecord = clockedIn) { put("clockedIn", clockedIn) }
    }

    /**
     * 17 Oct (owner): SIM taken out, put in, or replaced by one of another network. No new
     * permission: the state and the SIM's network (MCC+MNC) only. The SIM's serial number (ICCID)
     * needs READ_PHONE_STATE, so a swap between two SIMs of the same network is not seen. Only the
     * default SIM is read (the list of SIMs on a dual-SIM phone needs the same permission).
     * Passing states (not ready while the phone starts) are not recorded.
     */
    private fun pollSim() {
        val tm = app.getSystemService(Context.TELEPHONY_SERVICE) as TelephonyManager
        val state = when (tm.simState) {
            TelephonyManager.SIM_STATE_READY -> "ready"
            TelephonyManager.SIM_STATE_ABSENT -> "absent"
            TelephonyManager.SIM_STATE_PIN_REQUIRED, TelephonyManager.SIM_STATE_PUK_REQUIRED,
            TelephonyManager.SIM_STATE_NETWORK_LOCKED -> "locked"
            else -> return
        }
        val op = if (state == "ready") tm.simOperator?.takeIf { it.isNotBlank() } else null
        val name = if (state == "ready") tm.simOperatorName?.takeIf { it.isNotBlank() } else null
        val country = tm.simCountryIso?.takeIf { it.isNotBlank() }
        changed("sim", "sim", "$state|${op ?: ""}") {
            put("state", state); put("operator", op ?: JSONObject.NULL)
            put("operatorName", name ?: JSONObject.NULL); put("country", country ?: JSONObject.NULL)
        }
    }

    /** Records [kind] when its state [key] changed (the first reading too, marked initial). */
    private fun changed(kind: String, key: String, value: String, fill: JSONObject.() -> Unit) {
        // owner (19 Oct, MASVS privacy): off shift the state is not read into the record at all; the
        // first poll on shift compares with the last state recorded, so a change made off shift shows then
        if (!mayRecord(kind)) return
        val p = prefs()
        val prev = p.getString("st_$key", null)
        if (prev == value) return
        p.edit().putString("st_$key", value).apply()
        record(kind, "poll") { fill(); put("initial", prev == null); put("prev", prev ?: JSONObject.NULL) }
    }

    private fun pollSettings() {
        try {
            val cm = app.getSystemService(Context.CONNECTIVITY_SERVICE) as android.net.ConnectivityManager
            val st = when (cm.restrictBackgroundStatus) {
                android.net.ConnectivityManager.RESTRICT_BACKGROUND_STATUS_ENABLED -> "on"
                android.net.ConnectivityManager.RESTRICT_BACKGROUND_STATUS_WHITELISTED -> "exempt"
                else -> "off"
            }
            changed("restrict_bg", "restrict_bg", st) { put("status", st) }
        } catch (_: Exception) {}
        if (Build.VERSION.SDK_INT >= 28) {
            try {
                val am = app.getSystemService(Context.ACTIVITY_SERVICE) as ActivityManager
                val on = am.isBackgroundRestricted
                changed("bg_restricted", "bg_restricted", "$on") { put("on", on) }
            } catch (_: Exception) {}
            try {
                val us = app.getSystemService(Context.USAGE_STATS_SERVICE) as android.app.usage.UsageStatsManager
                val b = us.appStandbyBucket
                changed("standby_bucket", "standby_bucket", "$b") { put("bucket", b) }
            } catch (_: Exception) {}
        }
        try {
            val nm = app.getSystemService(Context.NOTIFICATION_SERVICE) as android.app.NotificationManager
            val enabled = androidx.core.app.NotificationManagerCompat.from(app).areNotificationsEnabled()
            val blocked = if (Build.VERSION.SDK_INT >= 26)
                nm.notificationChannels.filter { it.importance == android.app.NotificationManager.IMPORTANCE_NONE }.map { it.id }.sorted()
            else emptyList()
            changed("notifications", "notifications", "$enabled|${blocked.joinToString(",")}") {
                put("enabled", enabled); put("blockedChannels", org.json.JSONArray(blocked))
            }
            val f = nm.currentInterruptionFilter
            changed("dnd", "dnd", "$f") { put("filter", f) }
        } catch (_: Exception) {}
        try {
            val adb = Settings.Global.getInt(app.contentResolver, Settings.Global.ADB_ENABLED, 0) != 0
            changed("usb_debugging", "usb_debugging", "$adb") { put("on", adb) }
        } catch (_: Exception) {}
    }

    /**
     * Data used by THIS app, split by the network in use: the app's own byte counters
     * (TrafficStats, no permission) are sampled and each step goes to the transport seen at that
     * moment. An estimate by sampling — the method is sent with it. Reset at each clock-in; one
     * fact every 30 min on shift (and the last one at clock-out, see onShiftEnd).
     */
    private fun sampleDataUsage() {
        try {
            val uid = android.os.Process.myUid()
            val rx = android.net.TrafficStats.getUidRxBytes(uid)
            val tx = android.net.TrafficStats.getUidTxBytes(uid)
            if (rx < 0 || tx < 0) return   // UNSUPPORTED on this phone: nothing is guessed
            val p = prefs()
            val fp = app.getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE)
            val shift = onShift()
            val ci = if (shift) (fp.getString("flutter.clockInTime", null) ?: "on") else null
            val known = p.getString("du_ci", null)
            if (known != null && known != ci) {
                // the shift ended (or a new one began): its last totals, then the counters start again
                sampleStep(p, rx, tx)
                emitUsage(p, ended = true)
                val e = p.edit()
                for (k in listOf("mobile", "wifi", "other")) { e.remove("du_${k}_rx"); e.remove("du_${k}_tx") }
                e.remove("du_ci").remove("du_since").remove("du_sent_at").apply()
            }
            if (ci == null) { p.edit().putLong("du_last_rx", rx).putLong("du_last_tx", tx).apply(); return }
            if (p.getString("du_ci", null) == null) {
                p.edit().putString("du_ci", ci).putLong("du_since", System.currentTimeMillis())
                    .putLong("du_sent_at", System.currentTimeMillis()).putLong("du_last_rx", rx).putLong("du_last_tx", tx).apply()
                return
            }
            sampleStep(p, rx, tx)
            if (System.currentTimeMillis() - p.getLong("du_sent_at", 0L) >= 30 * 60_000L) emitUsage(p, ended = false)
        } catch (_: Exception) {}
    }

    /** Adds the bytes since the last sample to the network in use until now. */
    private fun sampleStep(p: android.content.SharedPreferences, rx: Long, tx: Long) {
        val lastRx = p.getLong("du_last_rx", -1L)
        val lastTx = p.getLong("du_last_tx", -1L)
        val e = p.edit()
        if (lastRx >= 0 && rx >= lastRx && tx >= lastTx) {
            val t = (lastNet?.get("transport") as? String) ?: "none"
            val key = when (t) { "wifi" -> "wifi"; "cellular" -> "mobile"; else -> "other" }
            e.putLong("du_${key}_rx", p.getLong("du_${key}_rx", 0L) + (rx - lastRx))
            e.putLong("du_${key}_tx", p.getLong("du_${key}_tx", 0L) + (tx - lastTx))
        }
        e.putLong("du_last_rx", rx).putLong("du_last_tx", tx).apply()
    }

    private fun emitUsage(p: android.content.SharedPreferences, ended: Boolean) {
        p.edit().putLong("du_sent_at", System.currentTimeMillis()).apply()
        record("data_usage", "poll", shiftRecord = ended) {   // the shift's last totals are sent after clock-out
            for (k in listOf("mobile", "wifi", "other")) {
                put("${k}Rx", p.getLong("du_${k}_rx", 0L)); put("${k}Tx", p.getLong("du_${k}_tx", 0L))
            }
            put("sinceMs", p.getLong("du_since", System.currentTimeMillis()))
            put("clockIn", p.getString("du_ci", null) ?: JSONObject.NULL)   // D-128: the shift's key
            put("shiftEnded", ended)
            put("method", "uid_counters_sampled")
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
        try { pollPermission() } catch (_: Exception) {}
        try { pollSettings() } catch (_: Exception) {}   // Phase 1
        try { pollSim() } catch (_: Exception) {}   // 17 Oct (owner): SIM_CHANGED
        try { sampleDataUsage() } catch (_: Exception) {}   // Phase 1
        checkNotices()
    }

    /**
     * Location access (precise / approximate / all the time) → a "permission" fact on a change.
     * 17 Oct (Work-Force): checked every minute and when the app is opened (was every 5 min), and a
     * change asks the shift service to send at once (flutter.wf_send_now) — the company's "location
     * downgraded" alert is only as quick as the event.
     */
    @Synchronized
    fun pollPermission(ctx: Context? = null) {
        if (!::app.isInitialized) { if (ctx == null) return; app = ctx.applicationContext }
        val p = prefs()
        val s = WfNative.permissionStates(app)
        fun has(perm: String) = androidx.core.content.ContextCompat.checkSelfPermission(app, perm) ==
            android.content.pm.PackageManager.PERMISSION_GRANTED
        val fine = has(android.Manifest.permission.ACCESS_FINE_LOCATION)
        val coarse = has(android.Manifest.permission.ACCESS_COARSE_LOCATION)
        val bg = s["background_location"]
        val key = "$fine|$coarse|$bg"
        val prev = p.getString("perm", null)
        if (prev == key) return
        p.edit().putString("perm", key).apply()
        if (prev == null) return
        record("permission", "poll") {
            put("fine", fine); put("coarse", coarse); put("background", bg ?: JSONObject.NULL); put("prev", prev)
        }
        try {
            app.getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE).edit()
                .putLong("flutter.wf_send_now", System.currentTimeMillis()).apply()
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
                val lines = f.readLines()
                // Phase 1 (audit E6): never silent — the drop itself is recorded
                val dropped = lines.size - lines.size / 2
                val note = JSONObject().apply {
                    put("kind", "facts_dropped"); put("at", WfNative.utcNow()); put("count", dropped); put("source", "inferred")
                }.toString()
                f.writeText((lines.takeLast(lines.size / 2) + note).joinToString("\n", postfix = "\n"))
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
