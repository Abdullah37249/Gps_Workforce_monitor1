package com.metaxperts.GPS_Workforce_Monitor

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent

class BootCompletedReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        // v10.10 (spec §8): tracking also comes back after an app update while clocked in
        if (intent.action == Intent.ACTION_MY_PACKAGE_REPLACED) {
            val prefs = context.getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE)
            if (prefs.getBoolean("flutter.isClockedIn", false) && !prefs.getBoolean("flutter.is_timer_frozen", false)) {
                startSafely(context, LocationMonitorService::class.java)
            }
            return
        }
        if (intent.action == Intent.ACTION_BOOT_COMPLETED) {
            val prefs = context.getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE)
            val isClockedIn = prefs.getBoolean("flutter.isClockedIn", false)
            val isFrozen = prefs.getBoolean("flutter.is_timer_frozen", false)

            if (isClockedIn && !isFrozen) {
                // v10.10 (audit P23): a refused start (Android 14+ without background location) must
                // not throw out of the receiver before the power-off record below is saved
                startSafely(context, LocationMonitorService::class.java)

                // Build 99 (A16 test 23 Nov): Android 15+ sends BOOT_COMPLETED again when a
                // force-stopped app is opened — that is not a restart. Only a real boot (the phone up
                // less than 15 min) makes the power-off record and POWER_ON; before, every reopen
                // after a force stop reported a false power-off (stamped with an old last_active_time)
                // and a false power-on.
                if (!isRealBoot(android.os.SystemClock.elapsedRealtime())) return

                // an overtime session's end is the same deadline (flutter.wf_auto_clockout_at) that
                // LocationMonitorService re-arms on start

                try {
                    // v10.10 (audit P23): emp_id is stored as a number (Long) — getString threw here
                    fun any(k: String): String? = try { prefs.all[k]?.toString()?.takeIf { it.isNotEmpty() } } catch (_: Exception) { null }
                    val empId = any("flutter.userId") ?: any("flutter.user_id") ?: any("flutter.emp_id") ?: any("flutter.empId") ?: ""

                    val empName = prefs.getString("flutter.userName", null)
                        ?: prefs.getString("flutter.user_name", null)
                        ?: prefs.getString("flutter.name", null)
                        ?: prefs.getString("flutter.full_name", null)
                        ?: ""

                    val companyCode = prefs.getString("flutter.companyCode", null)
                        ?: prefs.getString("flutter.company_code", null)
                        ?: prefs.getString("flutter.COMPANY_CODE", null)
                        ?: ""

                    // ✅ FIX: Boot time ki jagah last_active_time use karo
                    // ACTION_SHUTDOWN ne already exact time save kiya hoga
                    // Agar nahi kiya (ROM ne block kiya) to last_active_time use karo
                    val alreadySaved = prefs.getString("flutter.pending_power_off", null)
                    if (alreadySaved.isNullOrEmpty()) {
                        // v10.10 (server test): the REAL shutdown instant — ACTION_SHUTDOWN's saved
                        // time, else the service's last-alive mark (every 10 s), else the app's
                        // 60 s checkpoint. Before, the first two were ignored and the event was
                        // stamped at boot (06:15 for a 06:11 shutdown).
                        fun anyLong(k: String): Long? = try { (prefs.all[k] as? Number)?.toLong() } catch (_: Exception) { null }
                        val nowMs = System.currentTimeMillis()
                        val bootMs = nowMs - android.os.SystemClock.elapsedRealtime()
                        val candidates = listOfNotNull(anyLong("flutter.pending_shutdown_time"), anyLong("flutter.wf_last_alive_ms"))
                            .filter { it in (bootMs - 3L * 24 * 3600 * 1000)..bootMs }
                        val fmt = java.text.SimpleDateFormat("yyyy-MM-dd'T'HH:mm:ss", java.util.Locale.US)
                        val lastActiveTime = prefs.getString("flutter.last_active_time", null)
                        val time = when {
                            candidates.isNotEmpty() -> fmt.format(java.util.Date(candidates.max()))
                            !lastActiveTime.isNullOrEmpty() -> lastActiveTime!!
                            else -> fmt.format(java.util.Date(bootMs))   // at worst the boot instant, never "now"
                        }
                        prefs.edit().remove("flutter.pending_shutdown_time").apply()

                        val json = """{"emp_id":"$empId","emp_name":"$empName","company_code":"$companyCode","power_off":"yes","event_time":"$time"}"""

                        prefs.edit()
                            .putString("flutter.pending_power_off", json)
                            .putString("flutter.pending_power_off_time", time)
                            .commit()

                        android.util.Log.d("BootReceiver", "✅ [POWER OFF BACKUP] Saved via BOOT_COMPLETED: $json")
                        // v10.10: POWER_ON closes the server's POWER_OFF alert (§9.2)
                        try {
                            WfNative.enqueueEvent(context, "POWER_ON", org.json.JSONObject().apply {
                                // Build 99: the real boot instant, not the moment this receiver ran
                                put("bootAt", WfNative.utc(java.util.Date(bootMs)))
                            })
                        } catch (_: Exception) {}
                    } else {
                        android.util.Log.d("BootReceiver", "ℹ️ [POWER OFF BACKUP] Already saved by ACTION_SHUTDOWN — skipping")
                    }
                } catch (e: Exception) {
                    android.util.Log.e("BootReceiver", "❌ [POWER OFF BACKUP] Error: ${e.message}")
                }
            }
        }
    }

    companion object {
        /** A BOOT_COMPLETED is a real restart only when the phone has been up less than 15 min. */
        fun isRealBoot(elapsedSinceBootMs: Long): Boolean = elapsedSinceBootMs in 0 until 15L * 60 * 1000
    }

    private fun startSafely(context: Context, cls: Class<*>) {
        try {
            context.startForegroundService(Intent(context, cls))
        } catch (e: Exception) {
            android.util.Log.w("BootReceiver", "could not start ${cls.simpleName}: ${e.message}")
        }
    }
}
