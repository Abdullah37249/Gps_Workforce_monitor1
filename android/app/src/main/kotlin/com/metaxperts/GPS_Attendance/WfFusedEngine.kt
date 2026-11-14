package com.metaxperts.GPS_Workforce_Monitor

// WfFusedEngine — engine plan Stage 1 (owner "go ahead", 14 Nov 2026).
//
// ONE location loop for the whole app when the company's engine is "new": Google's Fused provider,
// replacing both the service's own GPS/network LocationManager loop and the Dart tracker's
// getCurrentPosition() request per tick ("two GPS engines running at once").
//
//   • moving  → PRIORITY_HIGH_ACCURACY, a fix every 5 s
//   • still   → PRIORITY_HIGH_ACCURACY, a fix every 60 s (14 Nov Pixel: BALANCED gave ±100 m indoor
//               fixes the server cannot use — accuracy band red); was BALANCED every 30 s (a still phone keeps reporting,
//               or it would look like a dead zone)
//   • "still" = Activity Recognition says STILL, or (no permission / no answer) the phone stayed
//     inside its stationary anchor (max(25 m, 2 × accuracy)) for 2 minutes with speed < 0.5 m/s.
//     Moving again = an activity other than STILL, speed ≥ 1 m/s, or a fix outside the anchor.
//   • the anchor never changes a stored point (owner: raw points are stored exactly as recorded);
//     it only decides how often to ask and marks each fix `still` for the distance code.
//
// Every fix is handed to the service's listener (dead zone, fake GPS, last fix — unchanged) and
// appended to a hand-over file the Dart tracker reads (filesDir/wf_engine/fixes-<10-min bucket>.jsonl).
// The Dart side deletes a bucket once its fixes are in the encrypted database, so only the last
// minutes ever sit in a file. The Dart tracker may be stopped by the OS; the fixes wait here.
//
// Permission for Activity Recognition is optional: refused = the anchor rule alone. Never blocks.

import android.Manifest
import android.annotation.SuppressLint
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.location.Location
import android.os.Build
import android.os.Looper
import android.os.SystemClock
import androidx.core.content.ContextCompat
import com.google.android.gms.location.ActivityRecognition
import com.google.android.gms.location.ActivityTransition
import com.google.android.gms.location.ActivityTransitionRequest
import com.google.android.gms.location.ActivityTransitionResult
import com.google.android.gms.location.DetectedActivity
import com.google.android.gms.location.LocationCallback
import com.google.android.gms.location.LocationRequest
import com.google.android.gms.location.LocationResult
import com.google.android.gms.location.LocationServices
import com.google.android.gms.location.Priority
import org.json.JSONObject
import java.io.File

class WfFusedEngine(private val ctx: Context, private val onFix: (Location) -> Unit) {

    companion object {
        const val NAME = "new"
        const val VERSION = "1"
        const val MOVING_MS = 5_000L
        const val STILL_MS = 60_000L
        const val STILL_AFTER_MS = 120_000L
        const val BUCKET_MS = 600_000L          // one hand-over file per 10 minutes
        const val DIR = "wf_engine"
        private const val ACTION_AR = "com.metaxperts.GPS_Workforce_Monitor.WF_ENGINE_ACTIVITY"
        private const val PREFS = "FlutterSharedPreferences"
        const val KEY_ACTIVITY = "flutter.wf_engine_activity"   // last activity, for the record

        /// Pure: is the phone inside its stationary anchor?
        fun insideAnchor(distM: Float, accM: Float): Boolean = distM <= maxOf(25f, 2f * accM)

        /// Pure: the bucket file a fix at [wallMs] goes to.
        fun bucketOf(wallMs: Long): Long = wallMs / BUCKET_MS

        /// Pure: one hand-over line (no secrets; the Dart side maps it to a point record).
        fun line(loc: Location, still: Boolean, activity: String?, bootId: String?): String {
            val o = JSONObject()
            o.put("lat", loc.latitude); o.put("lng", loc.longitude)
            o.put("acc", loc.accuracy.toDouble())
            if (loc.hasSpeed()) o.put("speed", loc.speed.toDouble())
            if (loc.hasBearing()) o.put("bearing", loc.bearing.toDouble())
            if (loc.hasAltitude()) o.put("alt", loc.altitude)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O && loc.hasSpeedAccuracy()) o.put("speedAcc", loc.speedAccuracyMetersPerSecond.toDouble())
            o.put("fixMs", loc.time)
            o.put("elapsedMs", loc.elapsedRealtimeNanos / 1_000_000L)   // the boot clock AT the fix
            if (bootId != null) o.put("bootId", bootId)
            @Suppress("DEPRECATION")
            o.put("mock", loc.isFromMockProvider)
            o.put("still", still)
            if (activity != null) o.put("activity", activity)
            o.put("engine", NAME); o.put("engineVersion", VERSION)
            return o.toString()
        }
    }

    private val client = LocationServices.getFusedLocationProviderClient(ctx)
    private var moving = true
    private var intervalMs = 0L
    private var anchorLat = 0.0
    private var anchorLng = 0.0
    private var insideSince = 0L
    private var activity: String? = null
    private var arReceiver: BroadcastReceiver? = null
    private var arIntent: PendingIntent? = null
    private var running = false

    private val callback = object : LocationCallback() {
        override fun onLocationResult(result: LocationResult) {
            for (loc in result.locations) handle(loc)
        }
    }

    fun start() {
        if (running) return
        if (!hasLocation()) return
        running = true
        request(MOVING_MS)
        startActivityRecognition()
        android.util.Log.d("WfFusedEngine", "▶️ engine $NAME/$VERSION started")
    }

    fun stop() {
        if (!running) return
        running = false
        try { client.removeLocationUpdates(callback) } catch (_: Exception) {}
        stopActivityRecognition()
        intervalMs = 0
        android.util.Log.d("WfFusedEngine", "⏹️ engine stopped")
    }

    private fun hasLocation() =
        ContextCompat.checkSelfPermission(ctx, Manifest.permission.ACCESS_FINE_LOCATION) == PackageManager.PERMISSION_GRANTED ||
            ContextCompat.checkSelfPermission(ctx, Manifest.permission.ACCESS_COARSE_LOCATION) == PackageManager.PERMISSION_GRANTED

    @SuppressLint("MissingPermission")
    private fun request(ms: Long) {
        if (ms == intervalMs) return
        try { client.removeLocationUpdates(callback) } catch (_: Exception) {}
        intervalMs = ms
        val prio = Priority.PRIORITY_HIGH_ACCURACY   // both modes; still saves battery by the 60 s interval
        val req = LocationRequest.Builder(prio, ms)
            .setMinUpdateIntervalMillis(ms / 2)
            .setMinUpdateDistanceMeters(0f)           // a still phone must keep reporting
            .setWaitForAccurateLocation(false)
            .build()
        try {
            client.requestLocationUpdates(req, callback, Looper.getMainLooper())
        } catch (e: Exception) {
            android.util.Log.e("WfFusedEngine", "request failed: ${e.message}")
            intervalMs = 0
        }
    }

    private fun handle(loc: Location) {
        val lat = loc.latitude; val lng = loc.longitude
        if (lat !in -90.0..90.0 || lng !in -180.0..180.0 || (kotlin.math.abs(lat) < 0.001 && kotlin.math.abs(lng) < 0.001)) return
        val now = SystemClock.elapsedRealtime()
        val acc = if (loc.accuracy > 0f) loc.accuracy else 100f
        val dist = if (anchorLat == 0.0 && anchorLng == 0.0) Float.MAX_VALUE else FloatArray(1).also {
            Location.distanceBetween(anchorLat, anchorLng, lat, lng, it)
        }[0]
        val fast = loc.hasSpeed() && loc.speed >= 1.0f && acc <= 50f
        val inside = insideAnchor(dist, acc)
        if (!inside || fast) {
            // a new spot (or moving): the anchor follows good fixes only
            if (acc <= 50f) { anchorLat = lat; anchorLng = lng }
            insideSince = now
            setMoving(true)
        } else {
            if (insideSince == 0L) insideSince = now
            val slow = !loc.hasSpeed() || loc.speed < 0.5f
            val arStill = activity == "STILL"
            if (arStill || (slow && now - insideSince >= STILL_AFTER_MS)) setMoving(false)
        }
        val still = !moving
        try { onFix(loc) } catch (_: Exception) {}
        append(loc, still)
    }

    private fun setMoving(m: Boolean) {
        if (m == moving && intervalMs != 0L) return
        moving = m
        request(if (m) MOVING_MS else STILL_MS)
    }

    // ── hand-over file ───────────────────────────────────────────────────────

    private fun append(loc: Location, still: Boolean) {
        try {
            val dir = File(ctx.filesDir, DIR).apply { mkdirs() }
            val f = File(dir, "fixes-${bucketOf(System.currentTimeMillis())}.jsonl")
            val bootId = try { WfNative.clockEvidence(ctx)["bootId"]?.toString() } catch (_: Exception) { null }
            f.appendText(line(loc, still, activity, bootId) + "\n")
        } catch (e: Exception) {
            android.util.Log.e("WfFusedEngine", "hand-over write failed: ${e.message}")
        }
    }

    // ── Activity Recognition (optional) ──────────────────────────────────────

    private fun hasActivityPermission(): Boolean =
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q)
            ContextCompat.checkSelfPermission(ctx, Manifest.permission.ACTIVITY_RECOGNITION) == PackageManager.PERMISSION_GRANTED
        else true

    @SuppressLint("MissingPermission")
    private fun startActivityRecognition() {
        if (!hasActivityPermission()) {
            android.util.Log.d("WfFusedEngine", "ℹ️ no activity permission — anchor rule only")
            return
        }
        try {
            val r = object : BroadcastReceiver() {
                override fun onReceive(c: Context, i: Intent) {
                    if (!ActivityTransitionResult.hasResult(i)) return
                    val res = ActivityTransitionResult.extractResult(i) ?: return
                    val last = res.transitionEvents.lastOrNull() ?: return
                    if (last.transitionType != ActivityTransition.ACTIVITY_TRANSITION_ENTER) return
                    activity = nameOf(last.activityType)
                    try {
                        ctx.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit().putString(KEY_ACTIVITY, activity).apply()
                    } catch (_: Exception) {}
                    if (activity == "STILL") setMoving(false) else setMoving(true)
                }
            }
            val filter = IntentFilter(ACTION_AR)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                ctx.registerReceiver(r, filter, Context.RECEIVER_NOT_EXPORTED)
            } else {
                @Suppress("UnspecifiedRegisterReceiverFlag")
                ctx.registerReceiver(r, filter)
            }
            arReceiver = r
            val flags = PendingIntent.FLAG_UPDATE_CURRENT or
                (if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) PendingIntent.FLAG_MUTABLE else 0)
            val pi = PendingIntent.getBroadcast(ctx, 7301, Intent(ACTION_AR).setPackage(ctx.packageName), flags)
            arIntent = pi
            val types = listOf(DetectedActivity.STILL, DetectedActivity.WALKING, DetectedActivity.RUNNING,
                DetectedActivity.ON_BICYCLE, DetectedActivity.IN_VEHICLE)
            val transitions = types.map {
                ActivityTransition.Builder().setActivityType(it)
                    .setActivityTransition(ActivityTransition.ACTIVITY_TRANSITION_ENTER).build()
            }
            ActivityRecognition.getClient(ctx).requestActivityTransitionUpdates(ActivityTransitionRequest(transitions), pi)
        } catch (e: Exception) {
            android.util.Log.e("WfFusedEngine", "activity recognition not started: ${e.message}")
        }
    }

    @SuppressLint("MissingPermission")
    private fun stopActivityRecognition() {
        try { arIntent?.let { ActivityRecognition.getClient(ctx).removeActivityTransitionUpdates(it) } } catch (_: Exception) {}
        try { arReceiver?.let { ctx.unregisterReceiver(it) } } catch (_: Exception) {}
        arReceiver = null; arIntent = null
    }

    private fun nameOf(t: Int) = when (t) {
        DetectedActivity.STILL -> "STILL"
        DetectedActivity.WALKING -> "WALKING"
        DetectedActivity.RUNNING -> "RUNNING"
        DetectedActivity.ON_BICYCLE -> "ON_BICYCLE"
        DetectedActivity.IN_VEHICLE -> "IN_VEHICLE"
        else -> "UNKNOWN"
    }
}
