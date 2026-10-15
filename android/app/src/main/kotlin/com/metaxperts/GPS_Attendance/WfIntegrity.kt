package com.metaxperts.GPS_Workforce_Monitor

import android.content.Context
import android.os.Build
import android.os.Process
import java.io.File

// Contract (15 Oct): best-effort phone tests sent in clock-in / clock-out `checks`.
// Nothing here blocks the employee; the server only judges and reports.
object WfIntegrity {
    private val suPaths = listOf(
        "/system/bin/su", "/system/xbin/su", "/sbin/su", "/system/su", "/system/bin/.ext/su",
        "/system/usr/we-need-root/su", "/data/local/su", "/data/local/bin/su", "/data/local/xbin/su",
        "/su/bin/su", "/system/sbin/su", "/vendor/bin/su", "/cache/su", "/data/adb/magisk", "/sbin/.magisk"
    )
    private val rootPackages = listOf(
        "com.topjohnwu.magisk", "io.github.huskydg.magisk", "io.github.vvb2060.magisk",
        "eu.chainfire.supersu", "com.koushikdutta.superuser", "com.noshufou.android.su",
        "com.thirdparty.superuser", "com.kingroot.kinguser", "com.kingo.root", "me.weishu.kernelsu"
    )
    // OEM clone / dual-app spaces (TECNO / Infinix / itel use user 999, Xiaomi "dual apps" 999, …)
    private val cloneUserIds = setOf(999, 95, 128, 150)

    fun check(ctx: Context): Map<String, Any> {
        val root = rootSignals(ctx)
        val emu = emulatorSignals()
        val clone = cloneSignals(ctx)
        return mapOf(
            "root" to root.isNotEmpty(), "rootSignals" to root,
            "emulator" to emu.isNotEmpty(), "emulatorSignals" to emu,
            "clone" to clone.isNotEmpty(), "cloneSignals" to clone,
            "androidSdk" to Build.VERSION.SDK_INT
        )
    }

    private fun rootSignals(ctx: Context): List<String> {
        val out = mutableListOf<String>()
        if (suPaths.any { safe { File(it).exists() } }) out.add("su_binary")
        if (Build.TAGS?.contains("test-keys") == true) out.add("test_keys")
        val pm = ctx.packageManager
        for (p in rootPackages) {
            if (safe { @Suppress("DEPRECATION") pm.getPackageInfo(p, 0); true }) { out.add("pkg:$p"); break }
        }
        if (safe { File("/system").canWrite() }) out.add("system_writable")
        if (safe {
                File("/proc/mounts").readLines().any { l ->
                    val f = l.split(" ")
                    f.size > 3 && f[1] == "/system" && f[3].split(",").contains("rw")
                }
            }) out.add("system_rw_mount")
        return out
    }

    private fun emulatorSignals(): List<String> {
        val out = mutableListOf<String>()
        val fp = Build.FINGERPRINT.orEmpty().lowercase()
        val model = Build.MODEL.orEmpty().lowercase()
        val hw = Build.HARDWARE.orEmpty().lowercase()
        val product = Build.PRODUCT.orEmpty().lowercase()
        val brand = Build.BRAND.orEmpty().lowercase()
        val device = Build.DEVICE.orEmpty().lowercase()
        val manu = Build.MANUFACTURER.orEmpty().lowercase()
        if (fp.startsWith("generic") || (fp.contains("unknown") && fp.contains("emulator")) || fp.contains("vbox")) out.add("fingerprint")
        if (listOf("google_sdk", "emulator", "android sdk built for", "sdk_gphone").any { model.contains(it) }) out.add("model")
        if (listOf("goldfish", "ranchu", "vbox86").any { hw.contains(it) }) out.add("hardware")
        if (listOf("sdk", "google_sdk", "sdk_x86", "sdk_gphone", "vbox86p", "emulator", "simulator").any { product.contains(it) }) out.add("product")
        if (manu.contains("genymotion")) out.add("genymotion")
        if (brand.startsWith("generic") && device.startsWith("generic")) out.add("generic_device")
        if (safe { File("/dev/qemu_pipe").exists() || File("/dev/socket/qemud").exists() }) out.add("qemu")
        return out
    }

    private fun cloneSignals(ctx: Context): List<String> {
        val out = mutableListOf<String>()
        val dir = ctx.applicationInfo.dataDir.orEmpty()
        val userId = Process.myUid() / 100000
        if (userId in cloneUserIds) out.add("user_$userId")
        // a work profile (/data/user/10/…) is not a clone: only odd places or a clone user id count
        if (dir.isNotEmpty() && !dir.startsWith("/data/data/") && !Regex("^/data/user(_de)?/\\d+/").containsMatchIn(dir)) out.add("data_dir")
        val low = dir.lowercase()
        if (low.contains("/999/") || low.contains("parallel") || low.contains("dual") || low.contains("clone")) out.add("data_path")
        if (safe { File(ctx.filesDir, "").absolutePath.contains("/999/") }) out.add("files_dir_999")
        return out.distinct()
    }

    private inline fun safe(f: () -> Boolean): Boolean = try { f() } catch (_: Throwable) { false }
}
