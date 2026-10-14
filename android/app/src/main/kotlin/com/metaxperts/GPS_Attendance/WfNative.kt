package com.metaxperts.GPS_Workforce_Monitor

// ═════════════════════════════════════════════════════════════════════════════
// WfNative — how native (Kotlin) code hands data to the new server
// (Mobile API v1, https://workforce.metaxperts.net/api/v1/mobile).
//
// Native code never calls the server itself and never holds the sign-in
// token (it stays in flutter_secure_storage, Mobile API §4.2 / §14):
//   • location points  → the Flutter SQLite queue `location_tracking` (posted = 0);
//                        LocationBulkTracker uploads them with POST /locations.
//   • device events    → the outbox `flutter.wf_native_outbox` (JSON array in
//                        FlutterSharedPreferences); WfApi.drainNativeOutbox()
//                        sends them with POST /events.
// Nothing goes to the old servers (oracle.metaxperts.net, 103.120.70.171) any more.
// ═════════════════════════════════════════════════════════════════════════════

import android.content.ContentValues
import android.content.Context
import android.database.sqlite.SQLiteDatabase
import android.util.Log
import org.json.JSONArray
import org.json.JSONObject
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.TimeZone
import java.util.UUID

object WfNative {
    /** This build talks only to the new server: native uploads to the old servers are off. */
    const val NEW_SERVER_ONLY = true
    private const val TAG = "WfNative"
    private const val PREFS = "FlutterSharedPreferences"
    private const val QUEUE_DIR = "wf_native_outbox"      // v10.6: Kotlin's own event queue (Dart drains it)
    private const val QUEUE_FILE = "pending.jsonl"
    private const val MAX_QUEUE_BYTES = 2_000_000L
    private const val DB_NAME = "employee_portal.db"
    private const val TABLE = "location_tracking"
    /** shared_preferences (Android) stores doubles as strings with this prefix. */
    private const val DOUBLE_PREFIX = "VGhpcyBpcyB0aGUgcHJlZml4IGZvciBEb3VibGUu"
    private val lock = Any()

    /** UTC ISO 8601 with milliseconds and Z (Mobile API §3.3). */
    fun utcNow(): String = utc(Date())

    fun utc(d: Date): String = SimpleDateFormat("yyyy-MM-dd'T'HH:mm:ss.SSS'Z'", Locale.US)
        .apply { timeZone = TimeZone.getTimeZone("UTC") }.format(d)

    /** A double written by Flutter's SharedPreferences.setDouble, or null. */
    fun prefDouble(ctx: Context, key: String): Double? = try {
        when (val v = ctx.getSharedPreferences(PREFS, Context.MODE_PRIVATE).all[key]) {
            is String -> v.removePrefix(DOUBLE_PREFIX).toDoubleOrNull()
            is Number -> v.toDouble()
            else -> null
        }
    } catch (_: Exception) { null }

    /**
     * Queues one device event for POST /events (§9.2 types, e.g. FAKE_GPS, DEAD_ZONE,
     * TIME_CHANGED, NOTIFICATION_SHOWN). `id` is the event's clientRef: never changes.
     */
    fun enqueueEvent(ctx: Context, type: String, data: JSONObject = JSONObject(), lat: Double? = null, lng: Double? = null, at: String = utcNow()) {
        // v10.10 (D-86, privacy): nothing is recorded while the consent notice is not accepted
        // (Dart's WfConsent sets flutter.wf_consent_required)
        if (!consentAllowed(ctx)) { Log.d(TAG, "⏸ $type not recorded — consent outstanding"); return }
        // v10.6 (audit 6): Kotlin's OWN queue — one JSON line appended to
        // <filesDir>/wf_native_outbox/pending.jsonl. Only Kotlin appends; Dart renames the file
        // (atomic) before reading it, so nobody reads-modifies-writes a value the other side writes.
        synchronized(lock) {
            try {
                val e = JSONObject().apply {
                    put("id", UUID.randomUUID().toString())
                    put("type", type)
                    put("at", at)   // UTC ISO, Locale.US (utcNow)
                    put("tz", TimeZone.getDefault().id)
                    if (lat != null && lng != null && !(Math.abs(lat) < 0.001 && Math.abs(lng) < 0.001)) { put("lat", lat); put("lng", lng) }
                    put("data", data)
                }
                val dir = java.io.File(ctx.filesDir, QUEUE_DIR).apply { mkdirs() }
                val f = java.io.File(dir, QUEUE_FILE)
                // v10.10 (audit week 1): a full queue makes room instead of dropping the NEWEST event
                // (the newest tamper events are the ones that matter)
                if (f.length() > MAX_QUEUE_BYTES) trimQueue(f)
                java.io.FileOutputStream(f, true).use { out ->
                    out.write((e.toString() + "\n").toByteArray(Charsets.UTF_8))
                    out.fd.sync()
                }
                Log.d(TAG, "📥 queued $type")
            } catch (e: Exception) {
                Log.e(TAG, "enqueueEvent $type failed: ${e.message}")
            }
        }
        // v10.10 (audit week 1): sent without waiting for the app to be opened
        try { WfEventSendWorker.schedule(ctx) } catch (e: Exception) { Log.w(TAG, "send job not scheduled: ${e.message}") }
    }

    /** Low-value events dropped first when the queue is full. */
    private val LOW_VALUE = setOf("DEAD_ZONE", "NOTIFICATION_SHOWN")

    /**
     * v10.10 (audit week 1): brings a full queue file down to ~75 % of the cap — the oldest
     * low-value events first, then the oldest of any type — and appends one QUEUE_OVERFLOW event
     * with how many of each type were dropped. Called under [lock].
     */
    private fun trimQueue(f: java.io.File) {
        try {
            val lines = f.readLines(Charsets.UTF_8).filter { it.isNotBlank() }.toMutableList()
            val target = MAX_QUEUE_BYTES * 3 / 4
            var size = lines.sumOf { it.length.toLong() + 1 }
            val dropped = mutableMapOf<String, Int>()
            fun typeOf(l: String) = try { JSONObject(l).optString("type", "?") } catch (_: Exception) { "?" }
            val it1 = lines.iterator()
            while (size > target && it1.hasNext()) {
                val l = it1.next(); val t = typeOf(l)
                if (t in LOW_VALUE) { it1.remove(); size -= l.length + 1; dropped[t] = (dropped[t] ?: 0) + 1 }
            }
            val it2 = lines.iterator()
            while (size > target && it2.hasNext()) {
                val l = it2.next(); val t = typeOf(l)
                it2.remove(); size -= l.length + 1; dropped[t] = (dropped[t] ?: 0) + 1
            }
            val total = dropped.values.sum()
            if (total > 0) {
                lines.add(JSONObject().apply {
                    put("id", UUID.randomUUID().toString())
                    put("type", "QUEUE_OVERFLOW")
                    put("at", utcNow())
                    put("tz", TimeZone.getDefault().id)
                    put("data", JSONObject().apply { put("dropped", total); put("byType", JSONObject(dropped as Map<*, *>)) })
                }.toString())
            }
            val tmp = java.io.File(f.parentFile, "$QUEUE_FILE.tmp")
            tmp.writeText(lines.joinToString("\n", postfix = "\n"), Charsets.UTF_8)
            if (!tmp.renameTo(f)) { f.writeText(tmp.readText()); tmp.delete() }
            Log.w(TAG, "native queue full — $total old event(s) dropped: $dropped")
        } catch (e: Exception) {
            Log.e(TAG, "trimQueue failed: ${e.message}")
        }
    }

    /** D-86: false while the employee has not accepted the consent notice (unknown = allowed). */
    fun consentAllowed(ctx: Context): Boolean = try {
        ctx.getSharedPreferences(PREFS, Context.MODE_PRIVATE).let { !it.getBoolean("flutter.wf_consent_required", false) || it.getBoolean("flutter.wf_consent_reconsent", false) }   // run 2 (F7)
    } catch (_: Exception) { true }

    /** True when the native queue file holds events (the send job has work). */
    fun hasQueuedEvents(ctx: Context): Boolean = try {
        val dir = java.io.File(ctx.filesDir, QUEUE_DIR)
        dir.listFiles()?.any { it.isFile && it.length() > 0 && it.name.endsWith(".jsonl") } ?: false
    } catch (_: Exception) { false }

    /**
     * Writes one location point into the Flutter SQLite queue (posted = 0), with the fix's
     * quality. The Dart tracker uploads it; the row id is the point's never-resetting seq.
     */
    fun insertPoint(
        ctx: Context, trackingId: String, date: String, time: String, userId: String, bookerName: String, designation: String, companyCode: String,
        lat: Double, lng: Double, accuracy: Float?, speed: Float? = null, bearing: Float? = null, altitude: Double? = null, mock: Boolean = false, battery: Int? = null,
        atUtc: String? = null,
    ): Boolean {
        val base = ContentValues().apply {
            put("locationtracking_id", trackingId); put("locationtracking_date", date); put("locationtracking_time", time)
            put("user_id", userId); put("lat_in", lat); put("lng_in", lng); put("booker_name", bookerName)
            put("designation", designation); put("company_code", companyCode); put("posted", 0)
        }
        val full = ContentValues(base).apply {
            if (accuracy != null) put("accuracy", accuracy.toDouble())
            if (speed != null) put("speed", speed.toDouble())
            if (bearing != null) put("bearing", bearing.toDouble())
            if (altitude != null) put("altitude", altitude)
            put("is_mock", if (mock) 1 else 0)
            if (battery != null) put("battery", battery)
            // v10.6 (audit 2): the exact instant in UTC ISO when it is known
            if (atUtc != null) put("at_utc", atUtc)
        }
        synchronized(lock) {
            var db: SQLiteDatabase? = null
            return try {
                val file = ctx.getDatabasePath(DB_NAME)
                if (!file.exists()) { Log.w(TAG, "SQLite not created yet — point skipped"); return false }
                db = SQLiteDatabase.openDatabase(file.absolutePath, null, SQLiteDatabase.OPEN_READWRITE)
                val id = try {
                    db.insertWithOnConflict(TABLE, null, full, SQLiteDatabase.CONFLICT_IGNORE)
                } catch (_: Exception) {
                    // the app has not opened since the update (no quality columns yet)
                    db.insertWithOnConflict(TABLE, null, base, SQLiteDatabase.CONFLICT_IGNORE)
                }
                id > 0
            } catch (e: Exception) {
                Log.e(TAG, "insertPoint failed: ${e.message}")
                false
            } finally {
                try { db?.close() } catch (_: Exception) {}
            }
        }
    }

    /** Old-format records (lat_in / lng_in / locationtracking_*) still on disk → the SQLite queue. */
    fun insertLegacyRecords(ctx: Context, records: List<JSONObject>): Int {
        var n = 0
        for (r in records) {
            val lat = r.optDouble("lat_in", 0.0)
            val lng = r.optDouble("lng_in", 0.0)
            if (Math.abs(lat) < 0.001 && Math.abs(lng) < 0.001) continue
            val ok = insertPoint(
                ctx, r.optString("locationtracking_id", "KT-${System.currentTimeMillis()}-$n"), r.optString("locationtracking_date"),
                r.optString("locationtracking_time"), r.optString("user_id"), r.optString("booker_name"), r.optString("designation", "GPS"),
                r.optString("company_code"), lat, lng, if (r.has("accuracy")) r.optDouble("accuracy").toFloat() else null,
                atUtc = if (r.has("timestamp_ms")) utc(Date(r.optLong("timestamp_ms"))) else r.optString("at_utc").ifEmpty { null },
            )
            if (ok) n++
        }
        if (n > 0) Log.d(TAG, "moved $n saved record(s) into the SQLite queue")
        return n
    }

    /**
     * A phone time / zone change from DateTimeChangeReceiver → TIME_CHANGED (§9.2).
     * DATE_CHANGED is the natural midnight tick and is not reported (a manual date
     * change also fires TIME_SET). Always true: the event is queued locally.
     */
    fun queueTimeChange(ctx: Context, payloadJson: String): Boolean {
        return try {
            val p = JSONObject(payloadJson)
            val type = p.optString("change_type")
            if (type == "DATE_CHANGED") return true
            // v10.10 (Work-Force): times as UTC with Z, and the zone before the change (oldTz)
            val utc = java.text.SimpleDateFormat("yyyy-MM-dd'T'HH:mm:ss.SSS'Z'", java.util.Locale.US)
                .apply { timeZone = TimeZone.getTimeZone("UTC") }
            val nowUtc = utc.format(java.util.Date(System.currentTimeMillis()))
            val prefs = ctx.getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE)
            val newTz = p.optString("tz_id").ifEmpty { TimeZone.getDefault().id }
            val oldTz = prefs.getString("flutter.wf_last_tz", null)
            enqueueEvent(ctx, if (type == "TIMEZONE_CHANGED") "TIMEZONE" else "TIME_CHANGED", JSONObject().apply {
                put("kind", if (type == "TIMEZONE_CHANGED") "timezone" else "time")
                put("changeType", type)
                // v10.10 (Work-Force): the clock in the OLD zone at the same instant, with the date
                // (old_time was the new zone's clock and had no date)
                if (oldTz != null && type == "TIMEZONE_CHANGED") {
                    oldTimeLocal(p.optString("detected_at_utc"), oldTz)?.let { put("oldTimeLocal", it) }
                }
                put("newTime", nowUtc)
                put("newTimeLocal", "${p.optString("new_date")} ${p.optString("new_time")}")
                put("detectedAt", p.optString("detected_at_utc").ifEmpty { nowUtc })
                if (p.has("battery_percent")) put("battery", p.optInt("battery_percent"))
                if (type == "TIMEZONE_CHANGED") {
                    put("tz", newTz)
                    if (oldTz != null && oldTz != newTz) put("oldTz", oldTz)
                    // v10.10 (Work-Force, §9.2): the alert is raised only when allowed == false
                    put("offsetMin", TimeZone.getTimeZone(newTz).getOffset(System.currentTimeMillis()) / 60000)
                    tzAllowed(prefs, newTz)?.let { put("allowed", it) }
                }
            })
            if (type == "TIMEZONE_CHANGED") prefs.edit().putString("flutter.wf_last_tz", newTz).apply()
            true
        } catch (e: Exception) {
            Log.e(TAG, "queueTimeChange failed: ${e.message}")
            true
        }
    }

    /** Is [tz] one of the company's zones (/config company.timezone + allowedTimezones, cached by
     *  the app)? Null when no /config is cached yet. */
    fun tzAllowed(prefs: android.content.SharedPreferences, tz: String): Boolean? = try {
        val raw = prefs.getString("flutter.wf_config", null)
        if (raw.isNullOrEmpty()) null else {
            val company = JSONObject(raw).optJSONObject("company")
            if (company == null) null else {
                val zones = mutableSetOf<String>()
                company.optString("timezone").takeIf { it.isNotEmpty() }?.let { zones.add(it) }
                company.optJSONArray("allowedTimezones")?.let { a -> for (i in 0 until a.length()) zones.add(a.optString(i)) }
                if (zones.isEmpty()) null else tz in zones
            }
        }
    } catch (_: Exception) { null }

    /** Pure: the wall clock ("yyyy-MM-dd HH:mm:ss") in [zoneId] at the UTC instant [isoUtc] (now if blank). */
    fun oldTimeLocal(isoUtc: String?, zoneId: String): String? = try {
        val instant = if (isoUtc.isNullOrBlank()) java.time.Instant.now() else java.time.Instant.parse(isoUtc)
        java.time.format.DateTimeFormatter.ofPattern("yyyy-MM-dd HH:mm:ss", Locale.US)
            .format(instant.atZone(java.time.ZoneId.of(zoneId)))
    } catch (_: Exception) { null }

    /**
     * v10.10 (Work-Force): AUTO_TIME {enabled, kind} when "automatic time" or "automatic time zone"
     * changes, checked natively (time-change broadcasts, the background sender) so it is recorded
     * even when the app is not opened. Recorded only when the value differs from the last one
     * recorded; the zone key (flutter.wf_auto_zone_recorded) is shared with Dart's
     * AutoTimeLogService.checkAutoZone, so the two never record the same change twice.
     */
    fun checkAutoTimeSettings(ctx: Context) {
        try {
            if (!consentAllowed(ctx)) return
            val cr = ctx.contentResolver
            val prefs = ctx.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
            fun check(setting: String, key: String, kind: String) {
                // v10.12 (P1 time check): an unreadable value is skipped, never recorded as on/off
                val on = WfTimeCheckNative.readGlobalFlag(cr, setting) ?: return
                if (prefs.contains(key) && prefs.getBoolean(key, !on) == on) return
                prefs.edit().putBoolean(key, on).apply()
                enqueueEvent(ctx, "AUTO_TIME", JSONObject().apply {
                    put("enabled", on)
                    put("kind", kind)
                })
            }
            check(android.provider.Settings.Global.AUTO_TIME_ZONE, "flutter.wf_auto_zone_recorded", "zone")
            check(android.provider.Settings.Global.AUTO_TIME, "flutter.wf_auto_time_recorded", "time")
        } catch (e: Exception) {
            Log.e(TAG, "auto time check failed: ${e.message}")
        }
    }

    /**
     * v10.10 (audit week 2, MOBILE_API §9.2): permission and setting states, recorded only when a
     * value differs from the last one recorded (keys flutter.wf_state_<name>, shared by the app,
     * the time-change receiver and the background sender, so a change is never recorded twice):
     *   PERMISSION { name: location | background_location | camera | notifications | exact_alarm, granted }
     *   NOTIFICATIONS_OFF { off }  ·  PRECISE_LOCATION_OFF { off }  ·  EXACT_ALARM_OFF { off }
     * The first check only stores the current state (nothing to report yet).
     */
    fun checkPermissionStates(ctx: Context) {
        try {
            if (!consentAllowed(ctx)) return
            val prefs = ctx.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
            val s = permissionStates(ctx)
            fun record(key: String, value: Boolean, send: () -> Unit) {
                val k = "flutter.wf_state_$key"
                val first = !prefs.contains(k)
                if (!first && prefs.getBoolean(k, value) == value) return
                prefs.edit().putBoolean(k, value).apply()
                if (!first) send()
            }
            for (name in listOf("location", "background_location", "camera", "notifications", "exact_alarm")) {
                val granted = s[name] ?: continue
                record("perm_$name", granted) {
                    enqueueEvent(ctx, "PERMISSION", JSONObject().apply { put("name", name); put("granted", granted) })
                }
            }
            s["notifications"]?.let { on -> record("notifications_off", !on) { enqueueEvent(ctx, "NOTIFICATIONS_OFF", JSONObject().put("off", !on)) } }
            s["precise_location"]?.let { on -> record("precise_off", !on) { enqueueEvent(ctx, "PRECISE_LOCATION_OFF", JSONObject().put("off", !on)) } }
            s["exact_alarm"]?.let { on -> record("exact_alarm_off", !on) { enqueueEvent(ctx, "EXACT_ALARM_OFF", JSONObject().put("off", !on)) } }
        } catch (e: Exception) {
            Log.e(TAG, "permission state check failed: ${e.message}")
        }
    }

    /** Current permission / setting states (true = granted / on). Missing key = not applicable. */
    fun permissionStates(ctx: Context): Map<String, Boolean> {
        val m = mutableMapOf<String, Boolean>()
        fun has(p: String) = androidx.core.content.ContextCompat.checkSelfPermission(ctx, p) ==
            android.content.pm.PackageManager.PERMISSION_GRANTED
        val fine = has(android.Manifest.permission.ACCESS_FINE_LOCATION)
        val coarse = has(android.Manifest.permission.ACCESS_COARSE_LOCATION)
        m["location"] = fine || coarse
        if (fine || coarse) m["precise_location"] = fine
        if (android.os.Build.VERSION.SDK_INT >= 29) m["background_location"] = has(android.Manifest.permission.ACCESS_BACKGROUND_LOCATION)
        m["camera"] = has(android.Manifest.permission.CAMERA)
        m["notifications"] = try {
            androidx.core.app.NotificationManagerCompat.from(ctx).areNotificationsEnabled()
        } catch (_: Exception) { true }
        if (android.os.Build.VERSION.SDK_INT >= 31) {
            m["exact_alarm"] = try {
                (ctx.getSystemService(Context.ALARM_SERVICE) as android.app.AlarmManager).canScheduleExactAlarms()
            } catch (_: Exception) { true }
        }
        return m
    }

    /**
     * v10.10 (audit week 2, trusted time): the phone's monotonic clock — elapsedMs
     * (SystemClock.elapsedRealtime, never changed by the user) and a boot id
     * (Settings.Global.BOOT_COUNT, + the boot instant to the second as a fallback).
     */
    fun clockEvidence(ctx: Context): Map<String, Any> {
        val elapsed = android.os.SystemClock.elapsedRealtime()
        val bootCount = try {
            android.provider.Settings.Global.getInt(ctx.contentResolver, android.provider.Settings.Global.BOOT_COUNT, -1)
        } catch (_: Exception) { -1 }
        val bootAt = (System.currentTimeMillis() - elapsed) / 60000   // minute of boot (coarse; changes with clock edits)
        return mapOf("elapsedMs" to elapsed, "bootId" to if (bootCount >= 0) "b$bootCount" else "t$bootAt")
    }

    // ── v10.10: send an automatic clock-out NOW, even with no Flutter running ────────────────────
    // The native services make the clock-out (shift end, location off, overtime end …) but only Dart
    // can send it (token, clientRef, queue). If neither the app nor the shift service is running, a
    // short-lived headless Flutter engine runs `nativeClockOutEntry` (main.dart), which sends it and
    // the native event queue, then the engine is destroyed.
    private var headless: io.flutter.embedding.engine.FlutterEngine? = null

    fun sendPendingClockOut(ctx: Context) = runHeadless(ctx, "nativeClockOutEntry")

    /**
     * v10.10 (audit week 1): runs a Dart entry point in a short-lived headless engine (destroyed
     * after 60 s). Does nothing while another headless engine runs.
     */
    fun runHeadless(ctx: Context, entry: String) {
        android.os.Handler(android.os.Looper.getMainLooper()).post {
            try {
                if (headless != null) return@post
                val app = ctx.applicationContext
                val loader = io.flutter.FlutterInjector.instance().flutterLoader()
                if (!loader.initialized()) loader.startInitialization(app)
                loader.ensureInitializationComplete(app, null)
                val engine = io.flutter.embedding.engine.FlutterEngine(app)
                headless = engine
                engine.dartExecutor.executeDartEntrypoint(
                    io.flutter.embedding.engine.dart.DartExecutor.DartEntrypoint(loader.findAppBundlePath(), entry))
                Log.d(TAG, "🚀 headless engine started ($entry)")
                android.os.Handler(android.os.Looper.getMainLooper()).postDelayed({
                    try { engine.destroy() } catch (_: Exception) {}
                    headless = null
                }, 60_000)
            } catch (e: Exception) {
                Log.w(TAG, "headless send not started: ${e.message} — sent at the next app open")
            }
        }
    }
}
