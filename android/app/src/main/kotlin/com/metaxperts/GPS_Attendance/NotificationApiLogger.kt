package com.metaxperts.GPS_Workforce_Monitor

// ════════════════════════════════════════════════════════════════════════════
//  NotificationApiLogger.kt
//
//  Call after a notification is shown. It queues a NOTIFICATION_SHOWN event (Mobile API §9.2)
//  in the native outbox; the app's Dart client sends it to POST /events.
//  v10.10 (audit): the old notification/post upload and its offline file are removed.
// ════════════════════════════════════════════════════════════════════════════

import android.content.Context
import android.util.Log
import org.json.JSONObject
import java.io.File

object NotificationApiLogger {

    private const val TAG          = "NotifApiLogger"
    private const val OFFLINE_FILE = "notification_log_offline.json"   // left by older versions

    fun log(context: Context, notificationTitle: String) {
        val appCtx = context.applicationContext
        WfNative.enqueueEvent(appCtx, "NOTIFICATION_SHOWN", JSONObject().apply { put("title", notificationTitle) })
        try { File(appCtx.filesDir, OFFLINE_FILE).delete() } catch (_: Exception) {}
        Log.d(TAG, "NOTIFICATION_SHOWN queued: \"$notificationTitle\"")
    }
}
