package com.metaxperts.GPS_Workforce_Monitor

// ═════════════════════════════════════════════════════════════════════════════
// owner (19 Oct, MASVS auth): the fingerprint / face sign-in vault.
// The remembered password for fingerprint sign-in is encrypted with an AES-256-GCM key in
// AndroidKeyStore that can be used ONLY right after a strong fingerprint / face check
// (BiometricPrompt with a CryptoObject). The phone PIN never unlocks it, and adding a new
// fingerprint / face destroys the key (KEY_INVALIDATED → Dart turns fingerprint sign-in off
// and asks for the password once).
//
// Channel com.metaxperts.GPS_Workforce_Monitor/bio_vault:
//   available()                         → "ok" | "none_enrolled" | "no_hardware" | "unavailable"
//   encrypt({text, title, subtitle, cancel}) → base64(iv + ciphertext)   (prompts; new key each time)
//   decrypt({blob, title, subtitle, cancel}) → plaintext                   (prompts)
//   delete()                            → removes the key
// Errors (PlatformException code): CANCELLED, LOCKOUT, LOCKOUT_PERMANENT, KEY_INVALIDATED,
// NOT_AVAILABLE, NO_ACTIVITY, BUSY, BAD_BLOB, FAILED. Never throws to the app.
//
// Registered with one line in MainActivity.configureFlutterEngine:
//   flutterEngine.plugins.add(WfBioVault())
// ═════════════════════════════════════════════════════════════════════════════

import android.content.Context
import android.os.Build
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyPermanentlyInvalidatedException
import android.security.keystore.KeyProperties
import android.util.Base64
import androidx.biometric.BiometricManager
import androidx.biometric.BiometricManager.Authenticators.BIOMETRIC_STRONG
import androidx.biometric.BiometricPrompt
import androidx.core.content.ContextCompat
import androidx.fragment.app.FragmentActivity
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.embedding.engine.plugins.activity.ActivityAware
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

class WfBioVault : FlutterPlugin, ActivityAware, MethodChannel.MethodCallHandler {

    companion object {
        const val CHANNEL = "com.metaxperts.GPS_Workforce_Monitor/bio_vault"
        private const val ALIAS = "wf_bio_vault_v1"
        private const val STORE = "AndroidKeyStore"
        private const val TRANSFORM = "AES/GCM/NoPadding"
        private const val IV_LEN = 12
        private const val TAG_BITS = 128
    }

    private var channel: MethodChannel? = null
    private var context: Context? = null
    private var activity: FragmentActivity? = null
    private var pending: MethodChannel.Result? = null   // one prompt at a time
    private var prompt: BiometricPrompt? = null

    // ── FlutterPlugin / ActivityAware ─────────────────────────────────────────
    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        context = binding.applicationContext
        channel = MethodChannel(binding.binaryMessenger, CHANNEL).also { it.setMethodCallHandler(this) }
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        channel?.setMethodCallHandler(null)
        channel = null
        context = null
    }

    override fun onAttachedToActivity(binding: ActivityPluginBinding) { activity = binding.activity as? FragmentActivity }
    override fun onReattachedToActivityForConfigChanges(binding: ActivityPluginBinding) { activity = binding.activity as? FragmentActivity }
    override fun onDetachedFromActivityForConfigChanges() { detach() }
    override fun onDetachedFromActivity() { detach() }

    private fun detach() {
        try { prompt?.cancelAuthentication() } catch (_: Exception) {}
        finish(null, "CANCELLED")
        activity = null
    }

    // ── Channel ───────────────────────────────────────────────────────────────
    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        try {
            when (call.method) {
                "available" -> result.success(available())
                "delete" -> { deleteKey(); result.success(true) }
                "encrypt" -> encrypt(call, result)
                "decrypt" -> decrypt(call, result)
                else -> result.notImplemented()
            }
        } catch (e: Exception) {
            result.error("FAILED", e.javaClass.simpleName, null)
        }
    }

    private fun available(): String {
        val ctx = context ?: return "unavailable"
        return when (BiometricManager.from(ctx).canAuthenticate(BIOMETRIC_STRONG)) {
            BiometricManager.BIOMETRIC_SUCCESS -> "ok"
            BiometricManager.BIOMETRIC_ERROR_NONE_ENROLLED -> "none_enrolled"
            BiometricManager.BIOMETRIC_ERROR_NO_HARDWARE -> "no_hardware"
            else -> "unavailable"
        }
    }

    private fun encrypt(call: MethodCall, result: MethodChannel.Result) {
        val text = call.argument<String>("text")
        if (text.isNullOrEmpty()) { result.error("FAILED", "empty", null); return }
        if (available() != "ok") { result.error("NOT_AVAILABLE", null, null); return }
        val cipher = try {
            deleteKey()   // a fresh key for every enrolment (the old blob can never be read again)
            Cipher.getInstance(TRANSFORM).apply { init(Cipher.ENCRYPT_MODE, createKey()) }
        } catch (e: Exception) {
            // e.g. "At least one biometric must be enrolled" on some phones
            result.error("NOT_AVAILABLE", e.javaClass.simpleName, null); return
        }
        authenticate(call, result, cipher) { c ->
            val ct = c.doFinal(text.toByteArray(Charsets.UTF_8))
            Base64.encodeToString(c.iv + ct, Base64.NO_WRAP)
        }
    }

    private fun decrypt(call: MethodCall, result: MethodChannel.Result) {
        val raw = try { Base64.decode(call.argument<String>("blob") ?: "", Base64.NO_WRAP) } catch (_: Exception) { null }
        if (raw == null || raw.size <= IV_LEN) { result.error("BAD_BLOB", null, null); return }
        val key = try { loadKey() } catch (_: Exception) { null }
        if (key == null) { result.error("KEY_INVALIDATED", "no key", null); return }
        val cipher = try {
            Cipher.getInstance(TRANSFORM).apply { init(Cipher.DECRYPT_MODE, key, GCMParameterSpec(TAG_BITS, raw, 0, IV_LEN)) }
        } catch (_: KeyPermanentlyInvalidatedException) {
            deleteKey()   // a new fingerprint / face was added: the key is gone for good
            result.error("KEY_INVALIDATED", null, null); return
        } catch (e: Exception) {
            result.error("FAILED", e.javaClass.simpleName, null); return
        }
        if (available() != "ok") { result.error("NOT_AVAILABLE", null, null); return }
        authenticate(call, result, cipher) { c ->
            String(c.doFinal(raw, IV_LEN, raw.size - IV_LEN), Charsets.UTF_8)
        }
    }

    // ── BiometricPrompt (main thread: channel calls already arrive on it) ─────
    private fun authenticate(call: MethodCall, result: MethodChannel.Result, cipher: Cipher, done: (Cipher) -> String) {
        val act = activity
        if (act == null || act.isFinishing) { result.error("NO_ACTIVITY", null, null); return }
        if (pending != null) { result.error("BUSY", null, null); return }
        pending = result
        val info = BiometricPrompt.PromptInfo.Builder()
            .setTitle(call.argument<String>("title") ?: "Confirm it's you")
            .apply { call.argument<String>("subtitle")?.let { if (it.isNotEmpty()) setSubtitle(it) } }
            .setNegativeButtonText(call.argument<String>("cancel") ?: "Use password")
            .setAllowedAuthenticators(BIOMETRIC_STRONG)
            .setConfirmationRequired(false)
            .build()
        try {
            prompt = BiometricPrompt(act, ContextCompat.getMainExecutor(act), object : BiometricPrompt.AuthenticationCallback() {
                override fun onAuthenticationSucceeded(r: BiometricPrompt.AuthenticationResult) {
                    val c = r.cryptoObject?.cipher
                    if (c == null) { finish(null, "FAILED"); return }
                    try {
                        finish(done(c), null)
                    } catch (_: javax.crypto.AEADBadTagException) {
                        finish(null, "BAD_BLOB")
                    } catch (_: Exception) {
                        finish(null, "FAILED")
                    }
                }

                override fun onAuthenticationError(code: Int, msg: CharSequence) {
                    finish(null, when (code) {
                        BiometricPrompt.ERROR_USER_CANCELED, BiometricPrompt.ERROR_NEGATIVE_BUTTON,
                        BiometricPrompt.ERROR_CANCELED, BiometricPrompt.ERROR_TIMEOUT -> "CANCELLED"
                        BiometricPrompt.ERROR_LOCKOUT -> "LOCKOUT"
                        BiometricPrompt.ERROR_LOCKOUT_PERMANENT -> "LOCKOUT_PERMANENT"
                        BiometricPrompt.ERROR_NO_BIOMETRICS, BiometricPrompt.ERROR_HW_NOT_PRESENT,
                        BiometricPrompt.ERROR_HW_UNAVAILABLE, BiometricPrompt.ERROR_NO_DEVICE_CREDENTIAL -> "NOT_AVAILABLE"
                        else -> "FAILED"
                    })
                }

                // one finger not recognised: the sheet stays open for another try
                override fun onAuthenticationFailed() {}
            })
            prompt?.authenticate(info, BiometricPrompt.CryptoObject(cipher))
        } catch (e: Exception) {
            finish(null, "FAILED")
        }
    }

    /** Replies exactly once per prompt. */
    private fun finish(value: String?, error: String?) {
        val r = pending ?: return
        pending = null
        prompt = null
        try {
            if (error == null) r.success(value) else r.error(error, null, null)
        } catch (_: Exception) {}
    }

    // ── Keystore ──────────────────────────────────────────────────────────────
    private fun loadKey(): SecretKey? {
        val ks = KeyStore.getInstance(STORE).apply { load(null) }
        return ks.getKey(ALIAS, null) as? SecretKey
    }

    private fun createKey(): SecretKey {
        val b = KeyGenParameterSpec.Builder(ALIAS, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
            .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
            .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
            .setKeySize(256)
            .setUserAuthenticationRequired(true)
            .setInvalidatedByBiometricEnrollment(true)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            b.setUserAuthenticationParameters(0, KeyProperties.AUTH_BIOMETRIC_STRONG)   // every use, strong biometric only
        } else {
            @Suppress("DEPRECATION")
            b.setUserAuthenticationValidityDurationSeconds(-1)   // API 26-29: every use, biometric only
        }
        return KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, STORE).run { init(b.build()); generateKey() }
    }

    private fun deleteKey() {
        try { KeyStore.getInstance(STORE).apply { load(null) }.deleteEntry(ALIAS) } catch (_: Exception) {}
    }
}
