package com.metaxperts.GPS_Workforce_Monitor

import android.content.ContentResolver
import android.os.Build
import android.os.SystemClock
import android.provider.Settings
import java.time.DateTimeException

// v10.12 (P1 time check): raw facts for the automatic-time check. Every read that fails gives
// null ("unknown") — never false — so a failed read is never reported as "manual time".
object WfTimeCheckNative {

    /** Settings.Global flag: true (1), false (0), or null when it cannot be read. */
    fun readGlobalFlag(cr: ContentResolver, name: String): Boolean? = try {
        Settings.Global.getInt(cr, name) == 1   // no default: a missing value throws → null
    } catch (_: Throwable) {
        null
    }

    /**
     * {autoTime, autoZone, wallMs, elapsedMs, sdk, netDeltaMs?, gnssDeltaMs?}
     * netDeltaMs / gnssDeltaMs = phone clock − that time clock (API 33+). Missing when there is
     * no such clock yet (DateTimeException = "no sync yet") or the API is older.
     */
    fun snapshot(cr: ContentResolver): Map<String, Any?> {
        val out = HashMap<String, Any?>()
        out["autoTime"] = readGlobalFlag(cr, Settings.Global.AUTO_TIME)
        out["autoZone"] = readGlobalFlag(cr, Settings.Global.AUTO_TIME_ZONE)
        out["sdk"] = Build.VERSION.SDK_INT
        val wall = System.currentTimeMillis()
        out["wallMs"] = wall
        out["elapsedMs"] = SystemClock.elapsedRealtime()
        if (Build.VERSION.SDK_INT >= 33) {
            out["netDeltaMs"] = try {
                wall - SystemClock.currentNetworkTimeClock().millis()
            } catch (_: DateTimeException) { null } catch (_: Throwable) { null }
            out["gnssDeltaMs"] = try {
                wall - SystemClock.currentGnssTimeClock().millis()
            } catch (_: DateTimeException) { null } catch (_: Throwable) { null }
        }
        return out
    }
}
