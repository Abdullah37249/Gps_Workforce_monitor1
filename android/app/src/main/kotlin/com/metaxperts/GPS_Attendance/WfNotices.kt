package com.metaxperts.GPS_Workforce_Monitor

// ═════════════════════════════════════════════════════════════════════════════
// v10.12 (P1 notices): live "Tracking status" notices for the employee, only while clocked in.
//
// Native (not Dart) so they work while the Flutter UI is not running: WfDeviceEvents calls
// [evaluate] after each device fact and on a 1-minute tick. Each run reads the CURRENT state
// (location mode, permission, airplane, network, battery saver, last fix) and:
//   • shows one notification per kind, updated in place (same id, alert only once);
//   • clears it as soon as the condition ends;
//   • raises a kind again at most once every 10 minutes (THROTTLE_MS);
//   • clears everything when clocked out, frozen, or switched off by the company
//     (flutter.wf_tracking_notices = false, written by Dart from /config flags.trackingNotices).
// Local only — nothing is sent; not behind reliabilityV1. Nothing here touches location capture.
// 17 Oct (owner: "don't clock out, show an alert"): location access lowered during a shift
// (precise → approximate, "All the time" removed) never clocks out; it ALERTS once (sound /
// vibration, its own channel), names exactly what changed, and offers "Open settings". The
// company is told by the LOCATION_ACCURACY / BACKGROUND_LOCATION events (WfDeviceEvents).
// The wording and the throttle are plain functions ([wording], [mayRaise]) with no Android types.
// ═════════════════════════════════════════════════════════════════════════════

import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.location.LocationManager
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.os.Build
import android.os.PowerManager
import android.os.SystemClock
import android.provider.Settings
import androidx.core.app.NotificationCompat
import androidx.core.app.NotificationManagerCompat
import org.json.JSONObject

object WfNotices {
    const val CHANNEL_ID = "wf_tracking_status"
    private const val CHANNEL_NAME = "Tracking status"
    /** 17 Oct: the alerting channel (a channel's importance cannot change once created). */
    const val ALERT_CHANNEL_ID = "wf_tracking_alerts"
    private const val ALERT_CHANNEL_NAME = "Tracking alerts"
    private const val PREFS = "wf_notices"
    const val THROTTLE_MS = 10 * 60_000L
    const val GPS_STALE_MS = 3 * 60_000L
    private const val WIFI_OFF_NOTE_MS = 2 * 60_000L
    private const val BASE_ID = 47100

    /** Kinds, in display order. The id of each notification is BASE_ID + ordinal. */
    enum class Kind { LOCATION_OFF, PERMISSION, AIRPLANE, NETWORK, GPS_WEAK, BATTERY_SAVER, MOCK }

    data class Text(val title: String, val body: String, val openSettings: String? = null)

    // ── pure: wording (plain English, never blaming) ────────────────────────
    /**
     * [variant] picks the network wording: "wifi_off_data", "no_internet", "mobile_data_off";
     * and the permission wording ([permissionVariant]): "approximate", "background",
     * "approximate_background", "none".
     */
    fun wording(kind: Kind, variant: String? = null): Text = when (kind) {
        Kind.LOCATION_OFF -> Text("Location is off",
            "Your route is not being recorded. Turn it on to continue.", Settings.ACTION_LOCATION_SOURCE_SETTINGS)
        Kind.PERMISSION -> when (variant) {
            "approximate" -> Text("Precise location turned off",
                "Your route is recorded less accurately. This is reported to your company. " +
                    "Open settings → Location and turn on \"Use precise location\".", Settings.ACTION_APPLICATION_DETAILS_SETTINGS)
            "background" -> Text("Location \"All the time\" removed",
                "Your route may stop being recorded if the app is closed or restarted. This is reported to your company. " +
                    "Open settings → Location and choose \"Allow all the time\".", Settings.ACTION_APPLICATION_DETAILS_SETTINGS)
            "approximate_background" -> Text("Location access lowered",
                "Precise location is off and \"All the time\" was removed, so your route is recorded less accurately " +
                    "and may stop if the app is closed or restarted. This is reported to your company. Open settings → Location, choose " +
                    "\"Allow all the time\" and turn on \"Use precise location\".", Settings.ACTION_APPLICATION_DETAILS_SETTINGS)
            else -> Text("Location access removed",
                "The app can no longer see your location, so your route is not being recorded. " +
                    "Open settings → Location and choose \"Allow all the time\".", Settings.ACTION_APPLICATION_DETAILS_SETTINGS)
        }
        Kind.AIRPLANE -> Text("Airplane mode is on",
            "Records are saved on the phone and will be sent when you're back online.")
        Kind.NETWORK -> when (variant) {
            "wifi_off_data" -> Text("Wi-Fi turned off", "Tracking continues on mobile data.")
            "mobile_data_off" -> Text("Mobile data is off",
                "Records are saved on the phone and will be sent when you're back online.")
            else -> Text("No internet", "Your records are saved and will be sent later.")
        }
        Kind.GPS_WEAK -> Text("Weak GPS signal", "Move to an open area if you can.")
        // Owner 10 Nov (Pixel 11:18): Battery Saver on a Pixel stops location for apps in the
        // background ("blocks"). Never a clock-out — an alert once, the company sees BATTERY_MODE.
        Kind.BATTERY_SAVER -> if (variant == "blocks") Text("Battery Saver is stopping your tracking",
            "Your route is not being recorded while Battery Saver is on. This is reported to your company. " +
                "Turn Battery Saver off to continue.", Settings.ACTION_BATTERY_SAVER_SETTINGS)
            else Text("Battery saver is on",
                "Tracking may pause. Turn it off during your shift.", Settings.ACTION_BATTERY_SAVER_SETTINGS)
        Kind.MOCK -> Text("Location source looks simulated",
            "The phone reports that location is coming from a mock-location app. " +
                "If one is running, turn it off so your route is recorded normally.")
    }

    /** Pure: which permission notice (null = location access is as the app needs it). Unknown (null) is never "lowered". */
    fun permissionVariant(location: Boolean?, precise: Boolean?, background: Boolean?): String? = when {
        location == false -> "none"
        precise == false && background == false -> "approximate_background"
        precise == false -> "approximate"
        background == false -> "background"
        else -> null
    }

    /** Pure: the kinds that alert (sound / vibration once) instead of a silent status line. */
    fun alerts(kind: Kind, variant: String? = null): Boolean =
        kind == Kind.PERMISSION || (kind == Kind.BATTERY_SAVER && variant == "blocks")

    /** Pure: the Battery Saver variant from PowerManager facts (locationMode null = before Android 9 / unknown). */
    fun saverVariant(saverOn: Boolean, locationMode: Int?): String? = when {
        !saverOn -> null
        locationMode != null && locationMode != 0 -> "blocks"   // 0 = PowerManager.LOCATION_MODE_NO_CHANGE
        else -> ""
    }

    // ── pure: throttle ──────────────────────────────────────────────────────
    /** A kind that is not showing may be raised when it was last raised ≥ 10 min ago (or never). */
    fun mayRaise(lastRaisedMs: Long?, nowMs: Long): Boolean =
        lastRaisedMs == null || nowMs - lastRaisedMs >= THROTTLE_MS || nowMs < lastRaisedMs

    // ── evaluation ──────────────────────────────────────────────────────────
    private fun fp(ctx: Context) = ctx.getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE)

    private fun active(ctx: Context): Boolean = try {
        val p = fp(ctx)
        p.getBoolean("flutter.isClockedIn", false) && !p.getBoolean("flutter.is_timer_frozen", false) &&
            p.getBoolean("flutter.wf_tracking_notices", true)
    } catch (_: Exception) { false }

    /** The current conditions → kind to variant ("" when the kind has one wording). */
    private fun conditions(ctx: Context, wifiOffAtElapsed: Long): Map<Kind, String> {
        val out = linkedMapOf<Kind, String>()
        val lm = ctx.getSystemService(Context.LOCATION_SERVICE) as LocationManager
        val locOn = try {
            if (Build.VERSION.SDK_INT >= 28) lm.isLocationEnabled
            else lm.isProviderEnabled(LocationManager.GPS_PROVIDER) || lm.isProviderEnabled(LocationManager.NETWORK_PROVIDER)
        } catch (_: Exception) { true }   // unreadable is never treated as off
        if (!locOn) out[Kind.LOCATION_OFF] = ""

        val perms = try { WfNative.permissionStates(ctx) } catch (_: Exception) { emptyMap() }
        val permVariant = permissionVariant(perms["location"], perms["precise_location"], perms["background_location"])
        val permOk = permVariant == null
        if (permVariant != null) out[Kind.PERMISSION] = permVariant

        val airplane = try { Settings.Global.getInt(ctx.contentResolver, Settings.Global.AIRPLANE_MODE_ON, 0) == 1 } catch (_: Exception) { false }
        if (airplane) out[Kind.AIRPLANE] = ""
        else {
            val cm = ctx.getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager
            val caps = try { cm.getNetworkCapabilities(cm.activeNetwork) } catch (_: Exception) { null }
            val online = caps?.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET) == true &&
                caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED)
            val onCell = caps?.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR) == true
            val mobileData = try { Settings.Global.getInt(ctx.contentResolver, "mobile_data") } catch (_: Exception) { null }
            val wifiJustOff = wifiOffAtElapsed > 0 && SystemClock.elapsedRealtime() - wifiOffAtElapsed < WIFI_OFF_NOTE_MS
            when {
                !online && mobileData == 0 -> out[Kind.NETWORK] = "mobile_data_off"
                !online -> out[Kind.NETWORK] = "no_internet"
                wifiJustOff && onCell -> out[Kind.NETWORK] = "wifi_off_data"
            }
        }

        val pm = ctx.getSystemService(Context.POWER_SERVICE) as PowerManager
        val saver = try { pm.isPowerSaveMode } catch (_: Exception) { false }
        val locMode = try { if (Build.VERSION.SDK_INT >= 28) pm.locationPowerSaveMode else null } catch (_: Exception) { null }
        saverVariant(saver, locMode)?.let { out[Kind.BATTERY_SAVER] = it }

        val fix = try { JSONObject(fp(ctx).getString("flutter.wf_last_fix", null) ?: "{}") } catch (_: Exception) { JSONObject() }
        val fixAt = fix.optLong("atMs", 0L)
        val now = System.currentTimeMillis()
        // weak GPS only when location is usable (otherwise the location notice already explains it)
        if (locOn && permOk && fixAt > 0 && now - fixAt > GPS_STALE_MS) out[Kind.GPS_WEAK] = ""
        if (fix.optBoolean("mock", false) && fixAt > 0 && now - fixAt < 10 * 60_000L) out[Kind.MOCK] = ""
        return out
    }

    @Synchronized
    fun evaluate(ctx: Context, wifiOffAtElapsed: Long = 0L) {
        try {
            val app = ctx.applicationContext
            val nm = NotificationManagerCompat.from(app)
            val p = app.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
            val now = System.currentTimeMillis()
            val cur = if (active(app)) conditions(app, wifiOffAtElapsed) else emptyMap()
            val e = p.edit()
            for (k in Kind.values()) {
                val id = BASE_ID + k.ordinal
                val showing = p.getString("show_${k.name}", null)   // variant shown, null = none
                val want = cur[k]
                if (want == null) {
                    if (showing != null) { nm.cancel(id); e.remove("show_${k.name}") }
                    continue
                }
                if (showing == want) continue   // already up to date
                if (showing == null) {
                    val last = if (p.contains("at_${k.name}")) p.getLong("at_${k.name}", 0L) else null
                    if (!mayRaise(last, now)) continue
                    e.putLong("at_${k.name}", now)
                }
                if (post(app, id, wording(k, want), alert = alerts(k, want))) e.putString("show_${k.name}", want)
            }
            e.apply()
        } catch (_: Exception) {}
    }

    private fun ensureChannel(ctx: Context) {
        if (Build.VERSION.SDK_INT < 26) return
        val m = ctx.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        if (m.getNotificationChannel(ALERT_CHANNEL_ID) == null) {
            m.createNotificationChannel(NotificationChannel(ALERT_CHANNEL_ID, ALERT_CHANNEL_NAME, NotificationManager.IMPORTANCE_HIGH).apply {
                description = "Location access lowered or blocked during your shift"
                enableVibration(true)
            })
        }
        if (m.getNotificationChannel(CHANNEL_ID) != null) return
        m.createNotificationChannel(NotificationChannel(CHANNEL_ID, CHANNEL_NAME, NotificationManager.IMPORTANCE_DEFAULT).apply {
            description = "What the app sees about location, network and battery during your shift"
            setSound(null, null)
            enableVibration(false)
            setShowBadge(false)
        })
    }

    /** [alert]: the alerting channel — sound / vibration once (an update of the same notice stays quiet). */
    private fun post(ctx: Context, id: Int, t: Text, alert: Boolean = false): Boolean = try {
        ensureChannel(ctx)
        val b = NotificationCompat.Builder(ctx, if (alert) ALERT_CHANNEL_ID else CHANNEL_ID)
            .setSmallIcon(ctx.applicationInfo.icon)
            .setContentTitle(t.title)
            .setContentText(t.body)
            .setStyle(NotificationCompat.BigTextStyle().bigText(t.body))
            .setPriority(if (alert) NotificationCompat.PRIORITY_HIGH else NotificationCompat.PRIORITY_DEFAULT)
            .setCategory(if (alert) NotificationCompat.CATEGORY_ALARM else NotificationCompat.CATEGORY_STATUS)
            .setOnlyAlertOnce(true)
            .setSilent(!alert)
            .setAutoCancel(false)
        ctx.packageManager.getLaunchIntentForPackage(ctx.packageName)?.let {
            b.setContentIntent(PendingIntent.getActivity(ctx, id, it, PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE))
        }
        t.openSettings?.let { action ->
            val i = Intent(action).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            if (action == Settings.ACTION_APPLICATION_DETAILS_SETTINGS) i.data = android.net.Uri.fromParts("package", ctx.packageName, null)
            b.addAction(0, "Open settings",
                PendingIntent.getActivity(ctx, id + 1000, i, PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE))
        }
        NotificationManagerCompat.from(ctx).notify(id, b.build())
        true
    } catch (_: SecurityException) { false } catch (_: Exception) { false }
}
