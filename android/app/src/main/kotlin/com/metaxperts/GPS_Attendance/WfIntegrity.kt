package com.metaxperts.GPS_Workforce_Monitor

import android.content.Context
import android.content.pm.PackageManager
import android.os.Build
import android.os.Process
import java.io.File
import java.security.MessageDigest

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

    // D-173 (§7.1 signatureOk): SHA-256 of the certificates our release copies are signed with.
    // A Play install carries Play's app signing key (owner, 30 Oct: Play Console → App integrity →
    // App signing); a copy installed from our own bundle carries the upload key. Any other key = false.
    private const val UPLOAD_CERT = "C50FA05A0C1439287B9CA1CB7DBF6408CD7E724412C4A0CAEA9542888652180C"
    private const val PLAY_SIGNING_CERT = "4C4F6C79272F62CDA4CCA5EFA9ABDD17F8DC323FF6B1AD5CFC1DFAAA1B4E8B54"

    fun check(ctx: Context): Map<String, Any?> {
        val root = rootSignals(ctx)
        val emu = emulatorSignals()
        val clone = cloneSignals(ctx)
        return mapOf(
            "root" to root.isNotEmpty(), "rootSignals" to root,
            "emulator" to emu.isNotEmpty(), "emulatorSignals" to emu,
            "clone" to clone.isNotEmpty(), "cloneSignals" to clone,
            "androidSdk" to Build.VERSION.SDK_INT,
            "signatureOk" to signatureOk(ctx),
            "installer" to installer(ctx)
        )
    }

    /** true = signed with one of our release keys, false = another key, null = not checked. */
    private fun signatureOk(ctx: Context): Boolean? {
        // a debug build is signed with the debug key: not checked (a re-signed release copy still
        // carries the release code, where DEBUG is false)
        if (BuildConfig.DEBUG) return null
        val ours = setOf(UPLOAD_CERT, PLAY_SIGNING_CERT)
        val certs = try { signingCerts(ctx) } catch (_: Throwable) { return null }
        if (certs.isEmpty()) return null
        return certs.any { it in ours }
    }

    private fun signingCerts(ctx: Context): List<String> {
        val pm = ctx.packageManager
        val sigs = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            val info = pm.getPackageInfo(ctx.packageName, PackageManager.GET_SIGNING_CERTIFICATES).signingInfo ?: return emptyList()
            if (info.hasMultipleSigners()) info.apkContentsSigners else info.signingCertificateHistory
        } else {
            @Suppress("DEPRECATION")
            pm.getPackageInfo(ctx.packageName, PackageManager.GET_SIGNATURES).signatures
        } ?: return emptyList()
        val md = MessageDigest.getInstance("SHA-256")
        return sigs.map { sig -> md.digest(sig.toByteArray()).joinToString("") { "%02X".format(it) } }
    }

    /** The package that installed this app ("com.android.vending" = Play Store); null when unknown. */
    private fun installer(ctx: Context): String? = try {
        val pm = ctx.packageManager
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) pm.getInstallSourceInfo(ctx.packageName).installingPackageName
        else @Suppress("DEPRECATION") pm.getInstallerPackageName(ctx.packageName)
    } catch (_: Throwable) { null }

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
