package com.metaxperts.GPS_Workforce_Monitor

// ═════════════════════════════════════════════════════════════════════════════
// v10.12 (P1 network): WfNetMonitor — honest connectivity facts from the OS.
//
// Raw facts only (Dart decides the state, lib/Services/wf_net_state.dart):
//   transport (wifi|cellular|ethernet|vpn|none), validated, captive, wifiRssi/wifiLevel,
//   cellLevel (0–4), airplane, mobileDataEnabled, wifiEnabled, cellOutOfService.
// A fact the app cannot read without a NEW permission is null (never guessed):
//   • cellOutOfService  — TelephonyManager.getServiceState() needs READ_PHONE_STATE (+ location);
//                         null when refused (only inferred by Dart from cellLevel).
//   • mobileDataEnabled — isDataEnabled() needs READ_PHONE_STATE on Android 8; null when refused.
//   • cellLevel         — getSignalStrength() is Android 9+; on 8 only from the listener.
// Registered from MainActivity and LocationMonitorService (idempotent, application context,
// never touches location). Every change is appended to files/wf_net/facts.jsonl (bounded) so
// background changes survive until Dart drains them, and is pushed to Dart when an engine listens.
// ═════════════════════════════════════════════════════════════════════════════

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.net.wifi.WifiInfo
import android.net.wifi.WifiManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import android.telephony.PhoneStateListener
import android.telephony.ServiceState
import android.telephony.SignalStrength
import android.telephony.TelephonyCallback
import android.telephony.TelephonyManager
import org.json.JSONObject
import java.io.File

object WfNetMonitor {
    private const val MAX_BYTES = 300_000L
    private val lock = Any()
    private val main = Handler(Looper.getMainLooper())
    @Volatile private var started = false
    private lateinit var app: Context
    private var caps: NetworkCapabilities? = null
    private var hasNetwork = false
    // Build 97 (A16 23 Nov): the default network the callback last named, and whether the callback
    // has reported yet (before its first report the activeNetwork fallback still decides). Wi-Fi and mobile data switched off → onLost → the snapshot fell back to
    // activeNetwork, which still named the lost Wi-Fi: "validated Wi-Fi" was recorded beside
    // wifiEnabled=false, and the app said "Work-Force not reachable" instead of "Mobile data off".
    private var current: Network? = null
    @Volatile private var heard = false
    private var cellLevel: Int? = null
    private var lastJson: String? = null

    /** Dart listener (EventChannel sink); called on the main thread. */
    @Volatile var sink: ((Map<String, Any?>) -> Unit)? = null

    fun start(ctx: Context) {
        synchronized(lock) { if (started) return; started = true }
        app = ctx.applicationContext
        try {
            val cm = app.getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager
            cm.registerDefaultNetworkCallback(object : ConnectivityManager.NetworkCallback() {
                override fun onAvailable(network: Network) {
                    heard = true; hasNetwork = true
                    current = network
                    // this network's own capabilities (activeNetwork can still name the old one)
                    caps = try { cm.getNetworkCapabilities(network) } catch (_: Exception) { null }
                    changed()
                }
                override fun onCapabilitiesChanged(network: Network, nc: NetworkCapabilities) {
                    heard = true; hasNetwork = true; current = network; caps = nc; changed()
                }
                override fun onLost(network: Network) {
                    // a late loss of a network that is no longer the default changes nothing
                    if (current != null && network != current) return
                    heard = true; hasNetwork = false; current = null; caps = null; changed()
                    // look again once Android has finished switching (the same facts are not re-sent)
                    main.postDelayed({ changed() }, 2_000)
                }
                override fun onUnavailable() { heard = true; hasNetwork = false; current = null; caps = null; changed() }
                // Phase 1 (17 Oct audit): Android blocks this app's network (Data Saver, background
                // data off, "restricted" battery, app standby) — reported to the honest record
                override fun onBlockedStatusChanged(network: Network, blocked: Boolean) {
                    try { WfDeviceEvents.onBlockedStatus(blocked) } catch (_: Exception) {}
                }
            }, main)
        } catch (_: Exception) {}
        try {
            val f = IntentFilter().apply {
                addAction(Intent.ACTION_AIRPLANE_MODE_CHANGED)
                addAction(WifiManager.WIFI_STATE_CHANGED_ACTION)
            }
            val r = object : BroadcastReceiver() { override fun onReceive(c: Context?, i: Intent?) = changed() }
            if (Build.VERSION.SDK_INT >= 33) app.registerReceiver(r, f, Context.RECEIVER_NOT_EXPORTED) else app.registerReceiver(r, f)
        } catch (_: Exception) {}
        listenSignal()
        changed()
    }

    @Suppress("DEPRECATION")
    private fun listenSignal() {
        try {
            val tm = app.getSystemService(Context.TELEPHONY_SERVICE) as TelephonyManager
            if (Build.VERSION.SDK_INT >= 31) {
                val cb = object : TelephonyCallback(), TelephonyCallback.SignalStrengthsListener {
                    override fun onSignalStrengthsChanged(s: SignalStrength) { onLevel(s.level) }
                }
                tm.registerTelephonyCallback(app.mainExecutor, cb)
            } else {
                main.post {
                    try {
                        tm.listen(object : PhoneStateListener() {
                            override fun onSignalStrengthsChanged(s: SignalStrength?) { if (s != null && Build.VERSION.SDK_INT >= 23) onLevel(s.level) }
                        }, PhoneStateListener.LISTEN_SIGNAL_STRENGTHS)
                    } catch (_: Exception) {}
                }
            }
        } catch (_: Exception) {}
    }

    private fun onLevel(level: Int) {
        // Only bucket changes matter (signal flickers constantly).
        if (level != cellLevel) { cellLevel = level; changed() }
    }

    private fun changed() {
        main.post {
            try {
                val m = snapshot()
                val core = JSONObject(m.filterKeys { it != "elapsedMs" && it != "at" }).toString()
                if (core == lastJson) return@post
                lastJson = core
                append(JSONObject(m).toString())
                try { WfDeviceEvents.onNetSnapshot(m) } catch (_: Exception) {}   // v10.12 (P1 device events)
                sink?.invoke(m)
            } catch (_: Exception) {}
        }
    }

    /** The current raw facts (works without a callback too: falls back to activeNetwork). */
    fun snapshot(ctx: Context? = null): Map<String, Any?> {
        if (!::app.isInitialized) { if (ctx == null) return emptyMap(); app = ctx.applicationContext }
        val cm = app.getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager
        // Build 97 (A16 23 Nov): once the callback has reported, "no default network" means none —
        // never the activeNetwork fallback, which right after a loss can still name the lost network
        val nc = caps ?: if (heard && !hasNetwork) null
            else try { cm.getNetworkCapabilities(cm.activeNetwork) } catch (_: Exception) { null }
        val transport = when {
            nc == null -> "none"
            nc.hasTransport(NetworkCapabilities.TRANSPORT_VPN) -> "vpn"
            nc.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) -> "wifi"
            nc.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR) -> "cellular"
            nc.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET) -> "ethernet"
            else -> "none"
        }
        val underlying = if (transport == "vpn" && nc != null) when {
            nc.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) -> "wifi"
            nc.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR) -> "cellular"
            else -> null
        } else null
        val wm = try { app.getSystemService(Context.WIFI_SERVICE) as WifiManager } catch (_: Exception) { null }
        var rssi: Int? = null
        if (transport == "wifi" || underlying == "wifi") {
            rssi = try {
                if (Build.VERSION.SDK_INT >= 31) (nc?.transportInfo as? WifiInfo)?.rssi
                else @Suppress("DEPRECATION") wm?.connectionInfo?.rssi
            } catch (_: Exception) { null }
            if (rssi != null && (rssi <= -127 || rssi >= 0)) rssi = null
        }
        val wifiLevel = rssi?.let {
            try {
                if (Build.VERSION.SDK_INT >= 30) wm!!.calculateSignalLevel(it).let { l -> scale(l, wm.maxSignalLevel) }
                else @Suppress("DEPRECATION") WifiManager.calculateSignalLevel(it, 5)
            } catch (_: Exception) { null }
        }
        val tm = try { app.getSystemService(Context.TELEPHONY_SERVICE) as TelephonyManager } catch (_: Exception) { null }
        val level = cellLevel ?: if (Build.VERSION.SDK_INT >= 28) try { tm?.signalStrength?.level } catch (_: Exception) { null } else null
        val dataOn: Boolean? = try { tm?.isDataEnabled } catch (_: SecurityException) { null } catch (_: Exception) { null }
        val outOfService: Boolean? = try {
            tm?.serviceState?.let { it.state == ServiceState.STATE_OUT_OF_SERVICE || it.state == ServiceState.STATE_EMERGENCY_ONLY }
        } catch (_: SecurityException) { null } catch (_: Exception) { null }
        val clock = WfNative.clockEvidence(app)
        return mapOf(
            "transport" to transport,
            "underlying" to underlying,
            "validated" to nc?.hasCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED),
            "captive" to nc?.hasCapability(NetworkCapabilities.NET_CAPABILITY_CAPTIVE_PORTAL),
            "wifiRssi" to rssi,
            "wifiLevel" to wifiLevel,
            "cellLevel" to level,
            "airplane" to try { Settings.Global.getInt(app.contentResolver, Settings.Global.AIRPLANE_MODE_ON, 0) == 1 } catch (_: Exception) { null },
            "mobileDataEnabled" to dataOn,
            "wifiEnabled" to try { wm?.isWifiEnabled } catch (_: Exception) { null },
            "cellOutOfService" to outOfService,
            "hasSim" to try { tm?.simState == TelephonyManager.SIM_STATE_READY } catch (_: Exception) { null },
            // build 96 (LABLI1): carrier name (no permission needed) and whether this network gave
            // the phone a global IPv6 address — for the failed-call detail
            "carrier" to try { tm?.networkOperatorName?.takeIf { it.isNotBlank() } } catch (_: Exception) { null },
            "ipv6" to try {
                cm.getLinkProperties(cm.activeNetwork)?.linkAddresses?.any {
                    val a = it.address
                    a is java.net.Inet6Address && !a.isLinkLocalAddress && !a.isLoopbackAddress && !a.isSiteLocalAddress
                }
            } catch (_: Exception) { null },
            "elapsedMs" to clock["elapsedMs"],
            "bootId" to clock["bootId"],
            "at" to WfNative.utcNow(),
        )
    }

    /** Any level scale → 0..4. */
    private fun scale(level: Int, max: Int): Int = if (max <= 0) level else Math.round(level * 4f / max)

    private fun file(): File = File(app.filesDir, "wf_net").apply { mkdirs() }.let { File(it, "facts.jsonl") }

    private fun append(line: String) = synchronized(lock) {
        try {
            val f = file()
            if (f.length() > MAX_BYTES) {   // keep the newest half
                val lines = f.readLines(); f.writeText(lines.takeLast(lines.size / 2).joinToString("\n", postfix = "\n"))
            }
            f.appendText(line + "\n")
        } catch (_: Exception) {}
    }

    /** Dart takes every stored fact line (oldest first) and the file is cleared. */
    fun drain(ctx: Context): List<String> = synchronized(lock) {
        if (!::app.isInitialized) app = ctx.applicationContext
        try {
            val f = file()
            if (!f.exists()) return emptyList()
            val l = f.readLines().filter { it.isNotBlank() }
            f.delete()
            l
        } catch (_: Exception) { emptyList() }
    }
}
