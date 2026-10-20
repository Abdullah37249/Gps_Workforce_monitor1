// ═════════════════════════════════════════════════════════════════════════════
// v9.6 (D-96, MOBILE_API.md §19.9): sign-in conveniences.
//   • WfSignInPolicy — the company's choices from POST /company `signIn`
//     {employeeCodePrefix, employeeCodeDigits, rememberPassword, biometric}.
//   • the last employee code used on this phone (kept through every sign-out).
//   • WfSavedLogin — the remembered app password: ONLY in Keystore-backed secure storage
//     (never in preferences, files or logs), for one employee code, plus the biometric
//     opt-in. Removed at once on 401 DEVICE_REVOKED / TOKEN_REVOKED (Reset device), a
//     wrong-password answer for the stored password, or the company switching it off.
//   • owner (19 Oct, MASVS auth): with fingerprint / face sign-in on, ONLY the WfBioVault blob
//     (AES-GCM, Keystore key usable right after a strong biometric check) is kept — no readable copy.
//   • EmployeeCodeFormatter — upper-case + "EMP-" while typing, padded on leaving the field.
// ═════════════════════════════════════════════════════════════════════════════
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:local_auth/local_auth.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'biometric_service.dart';
import 'wf_auth.dart';

class WfSignInPolicy {
  final String prefix;
  final int digits;
  final bool rememberPassword;
  final bool biometric;
  const WfSignInPolicy({this.prefix = 'EMP', this.digits = 4, this.rememberPassword = false, this.biometric = false});

  static const kPolicy = 'wf_signin_policy';

  static WfSignInPolicy fromJson(Map m) => WfSignInPolicy(
        prefix: '${m['employeeCodePrefix'] ?? 'EMP'}'.trim().toUpperCase().replaceAll(RegExp(r'[^A-Z]'), '').isEmpty
            ? 'EMP'
            : '${m['employeeCodePrefix']}'.trim().toUpperCase().replaceAll(RegExp(r'[^A-Z]'), ''),
        digits: (int.tryParse('${m['employeeCodeDigits'] ?? 4}') ?? 4).clamp(1, 10),
        rememberPassword: m['rememberPassword'] == true,
        biometric: m['biometric'] == true,
      );

  static Future<WfSignInPolicy> load() async {
    try {
      final raw = (await SharedPreferences.getInstance()).getString(kPolicy);
      if (raw != null) return fromJson(jsonDecode(raw) as Map);
    } catch (_) {}
    return const WfSignInPolicy();
  }

  /// From POST /company: saved, and stored secrets the company no longer allows are removed.
  static Future<void> apply(Map? signIn) async {
    if (signIn == null) return;
    final p = fromJson(signIn);
    await (await SharedPreferences.getInstance()).setString(kPolicy, jsonEncode(signIn));
    if (!p.rememberPassword) await WfSavedLogin.forget();
    if (!p.biometric) await WfSavedLogin.setBiometric(false);
  }
}

class WfSavedLogin {
  WfSavedLogin._();

  static const kLastCode = 'wf_last_employee_code';   // preferences, kept by the sign-out wipe
  static const _kPassword = 'wf_saved_password';       // secure storage only
  static const _kCode = 'wf_saved_code';
  static const _kBiometric = 'wf_saved_biometric';
  static const _kBlob = 'wf_saved_bio_blob';            // owner (19 Oct, MASVS auth): vault blob, never the password
  static final LocalAuthentication _auth = LocalAuthentication();

  static Future<String?> lastCode() async => (await SharedPreferences.getInstance()).getString(kLastCode);
  static Future<void> setLastCode(String code) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(kLastCode, code);
    final company = prefs.getString('company_code') ?? prefs.getString('companyCode');
    if (company != null && company.isNotEmpty) await prefs.setString(kLastCodeCompany, company.toUpperCase());
  }

  /// D-147: the email last signed in with on this phone (kept by the sign-out wipe). The
  /// remembered password / fingerprint vault is keyed by this email now; a login remembered
  /// for an employee code by an older version simply does not match — the next sign-in is the
  /// email screen with the password typed once.
  static const kLastEmail = 'wf_last_login_email';
  static Future<String?> lastEmail() async => (await SharedPreferences.getInstance()).getString(kLastEmail);
  static Future<void> setLastEmail(String email) async =>
      (await SharedPreferences.getInstance()).setString(kLastEmail, normalizeEmail(email));

  /// Pure: the email as it is sent and stored (trimmed, lower-case; the server compares case-insensitively).
  static String normalizeEmail(String raw) => raw.trim().toLowerCase();

  /// Pure: a plausible email (one @, something before it, a dot after it, no spaces).
  static bool looksLikeEmail(String raw) =>
      RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$').hasMatch(normalizeEmail(raw));

  /// The company the remembered employee code belongs to.
  static const kLastCodeCompany = 'wf_last_employee_company';

  /// v10.10: a different company code was entered: the previous company's employee code,
  /// remembered password and fingerprint sign-in must not carry over (EMP-0001 of NIGHT1 was
  /// offered on the METAX1 sign-in).
  static Future<void> companyChosen(String companyCode) async {
    final prefs = await SharedPreferences.getInstance();
    // older installs: the company the phone was set to before this choice
    final was = prefs.getString(kLastCodeCompany) ?? prefs.getString('companyCode');
    if (shouldForget(was, companyCode)) {
      await prefs.remove(kLastCode);
      await prefs.remove(kLastCodeCompany);
      await forget();
    }
  }

  /// Pure: forget the remembered sign-in when the company changes (unknown → keep, for old installs).
  static bool shouldForget(String? rememberedFor, String chosen) =>
      rememberedFor != null && rememberedFor.isNotEmpty && rememberedFor.toUpperCase() != chosen.trim().toUpperCase();

  /// The remembered password for [code] (null when none, or remembered for another code).
  /// owner (19 Oct, MASVS auth): only the plain "Remember password" copy — a password kept for
  /// fingerprint sign-in is in the vault and comes out only through [unlockPassword].
  static Future<String?> passwordFor(String code) async {
    final c = await WfAuth.secureRead(_kCode);
    if (c == null || c.toUpperCase() != code.toUpperCase()) return null;
    return WfAuth.secureRead(_kPassword);
  }

  /// A password is remembered for [code]: the plain copy or the fingerprint vault blob.
  static Future<bool> hasPasswordFor(String code) async {
    final c = await WfAuth.secureRead(_kCode);
    if (c == null || c.toUpperCase() != code.toUpperCase()) return false;
    return (await WfAuth.secureRead(_kPassword)) != null || (await WfAuth.secureRead(_kBlob)) != null;
  }

  static Future<void> save(String code, String password) async {
    // owner (19 Oct, MASVS auth): fingerprint sign-in on for this code → the vault keeps the
    // password; no readable copy is written next to it
    final c = await WfAuth.secureRead(_kCode);
    final sameCode = c != null && c.toUpperCase() == code.toUpperCase();
    if (sameCode && await biometricOn()) {
      await WfAuth.secureDelete(_kPassword);
      return;
    }
    if (!sameCode) await setBiometric(false);   // the vault belongs to the previous code
    await WfAuth.secureWrite(_kCode, code.toUpperCase());
    await WfAuth.secureWrite(_kPassword, password);
  }

  static Future<void> forget() async {
    await WfAuth.secureDelete(_kPassword);
    await WfAuth.secureDelete(_kCode);
    await setBiometric(false);
  }

  /// owner (19 Oct, MASVS auth): on only with a vault blob. Migration: the '1' of earlier versions
  /// (password readable without the fingerprint) is dropped once — fingerprint sign-in turns off,
  /// the password stays as a plain remembered one, and the next password sign-in offers
  /// fingerprint again (it is then moved into the vault).
  static Future<bool> biometricOn() async {
    if ((await WfAuth.secureRead(_kBiometric)) != '1') return false;
    if ((await WfAuth.secureRead(_kBlob)) != null) return true;
    await WfAuth.secureDelete(_kBiometric);
    await WfAuth.secureDelete(kBioAsked);
    return false;
  }

  /// The login screen's "offer fingerprint once" mark.
  static const kBioAsked = 'wf_saved_bio_asked';

  /// Off: the vault blob and its Keystore key are removed (the password must be typed again).
  /// On (kept for older callers): moves the plain remembered password into the vault — one prompt.
  static Future<bool> setBiometric(bool on, {String reason = 'Confirm your fingerprint'}) async {
    if (on) return (await enrollFromSaved(reason)) == WfBioError.none;
    await WfAuth.secureDelete(_kBiometric);
    await WfAuth.secureDelete(_kBlob);
    await WfBioVault.delete();
    return true;
  }

  /// owner (19 Oct, MASVS auth): encrypts [password] in the fingerprint vault (one prompt); on
  /// success only the encrypted blob is kept — the plain copy is removed.
  static Future<WfBioError> enroll(String code, String password, String reason) async {
    if (password.isEmpty) return WfBioError.failed;
    final r = await WfBioVault.encrypt(password, reason);
    if (r.error != WfBioError.none) return r.error;
    await WfAuth.secureWrite(_kCode, code.toUpperCase());
    await WfAuth.secureWrite(_kBlob, r.value!);
    await WfAuth.secureWrite(_kBiometric, '1');
    await WfAuth.secureDelete(_kPassword);
    return WfBioError.none;
  }

  /// The plain remembered password (ticked "Remember password") moved into the vault.
  static Future<WfBioError> enrollFromSaved(String reason) async {
    final code = await WfAuth.secureRead(_kCode);
    final pw = await WfAuth.secureRead(_kPassword);
    if (code == null || pw == null || pw.isEmpty) return WfBioError.noPassword;
    return enroll(code, pw, reason);
  }

  /// owner (19 Oct, MASVS auth): the password for [code] out of the vault — only after a strong
  /// fingerprint / face check. A new fingerprint / face on the phone (key invalidated) turns
  /// fingerprint sign-in off; cancel / lockout keep it.
  static Future<({String? password, WfBioError error})> unlockPassword(String code, String reason) async {
    final c = await WfAuth.secureRead(_kCode);
    final blob = await WfAuth.secureRead(_kBlob);
    if (c == null || c.toUpperCase() != code.toUpperCase() || blob == null) {
      return (password: null, error: WfBioError.noPassword);
    }
    final r = await WfBioVault.decrypt(blob, reason);
    if (WfBioVault.turnsOff(r.error)) {
      await setBiometric(false);
      await WfAuth.secureDelete(kBioAsked);   // the next password sign-in offers it again
    }
    return (password: r.error == WfBioError.none ? r.value : null, error: r.error);
  }

  /// Fingerprint / face that can unlock the password: the phone must have a secure lock
  /// (isDeviceSupported) AND an enrolled biometric. 'face' | 'fingerprint' | 'both' | null
  /// ('both' = Android phone with face and fingerprint sensors; the system sheet offers either).
  /// owner (19 Oct, MASVS auth): AND a strong (Class 3) biometric the vault key can use — a
  /// "weak" face unlock cannot release a Keystore key, so it does not offer fingerprint sign-in.
  static Future<String?> biometricKind() async {
    try {
      if (!await _auth.isDeviceSupported()) return null;   // no secure lock screen: no biometric sign-in
      if (!await _auth.canCheckBiometrics) return null;
      if (!await WfBioVault.available()) return null;
      final list = await _auth.getAvailableBiometrics();
      if (list.isEmpty) return null;
      if (list.contains(BiometricType.face)) return 'face';
      if (list.contains(BiometricType.fingerprint)) return 'fingerprint';
      // Android: only "strong"/"weak" is reported — tell face and fingerprint apart by hardware
      final hw = await BiometricService.hardware();
      if (hw.face && hw.fingerprint) return 'both';
      if (hw.face) return 'face';
      return 'fingerprint';
    } on PlatformException {
      return null;
    }
  }

  /// The biometric prompt; true only when the user passed it with a fingerprint / face.
  /// v10.5 (audit 9): biometricOnly — the phone PIN / pattern never unlocks the saved password.
  /// owner (19 Oct, MASVS auth): a yes/no gate only — it unlocks nothing. Kept for the login
  /// screen's offer until it calls [enrollFromSaved] (which prompts by itself).
  static Future<bool> unlock(String reason) async {
    try {
      return await _auth.authenticate(localizedReason: reason, biometricOnly: true);
    } on PlatformException {
      return false;
    }
  }
}

/// owner (19 Oct, MASVS auth): what a vault prompt ended with.
enum WfBioError { none, cancelled, lockout, lockoutPermanent, invalidated, unavailable, noPassword, failed }

/// owner (19 Oct, MASVS auth): the Keystore-bound vault (android WfBioVault.kt). The key works only
/// right after a strong fingerprint / face check; the phone PIN never opens it.
class WfBioVault {
  WfBioVault._();

  static const channel = MethodChannel('com.metaxperts.GPS_Workforce_Monitor/bio_vault');

  /// Pure: the native error code → [WfBioError].
  static WfBioError errorFor(String? code) {
    switch (code) {
      case null:
        return WfBioError.none;
      case 'CANCELLED':
        return WfBioError.cancelled;
      case 'LOCKOUT':
        return WfBioError.lockout;
      case 'LOCKOUT_PERMANENT':
        return WfBioError.lockoutPermanent;
      case 'KEY_INVALIDATED':
      case 'BAD_BLOB':
        return WfBioError.invalidated;
      case 'NOT_AVAILABLE':
      case 'NO_ACTIVITY':
        return WfBioError.unavailable;
      default:
        return WfBioError.failed;
    }
  }

  /// Pure: errors after which the stored blob can never be opened again → fingerprint sign-in off.
  static bool turnsOff(WfBioError e) => e == WfBioError.invalidated;

  /// Pure: the sign-in screen's line for [e] ('' for none).
  static String messageFor(WfBioError e, String label) {
    switch (e) {
      case WfBioError.none:
        return '';
      case WfBioError.cancelled:
        return '$label sign-in was cancelled. Try again or type your password.';
      case WfBioError.lockout:
        return 'Too many tries. Wait 30 seconds and try again, or type your password.';
      case WfBioError.lockoutPermanent:
        return 'Too many tries. Unlock your phone with its PIN once, or type your password.';
      case WfBioError.invalidated:
        return 'A new fingerprint or face was added to this phone, so $label sign-in was turned off. '
            'Please type your password — you can turn it on again after signing in.';
      case WfBioError.unavailable:
        return '$label sign-in is not available on this phone right now. Please type your password.';
      case WfBioError.noPassword:
        return 'Please sign in with your password.';
      case WfBioError.failed:
        return '$label sign-in did not work. Please try again or type your password.';
    }
  }

  static Future<bool> available() async {
    try {
      return (await channel.invokeMethod<String>('available')) == 'ok';
    } catch (_) {
      return false;   // no vault (not registered / not Android): no fingerprint sign-in
    }
  }

  static Future<({String? value, WfBioError error})> encrypt(String text, String title) =>
      _call('encrypt', {'text': text, 'title': title, 'cancel': 'Cancel'});

  static Future<({String? value, WfBioError error})> decrypt(String blob, String title) =>
      _call('decrypt', {'blob': blob, 'title': title, 'cancel': 'Use password'});

  static Future<void> delete() async {
    try {
      await channel.invokeMethod('delete');
    } catch (_) {}
  }

  static Future<({String? value, WfBioError error})> _call(String method, Map<String, String> args) async {
    try {
      final v = await channel.invokeMethod<String>(method, args);
      if (v == null || v.isEmpty) return (value: null, error: WfBioError.failed);
      return (value: v, error: WfBioError.none);
    } on PlatformException catch (e) {
      return (value: null, error: errorFor(e.code));
    } catch (_) {
      return (value: null, error: WfBioError.unavailable);   // MissingPluginException
    }
  }
}

/// Upper-case; "emp7" / "EMP7" → "EMP-7" while typing; the dash can be deleted.
class EmployeeCodeFormatter extends TextInputFormatter {
  final String prefix;
  EmployeeCodeFormatter(this.prefix);

  @override
  TextEditingValue formatEditUpdate(TextEditingValue oldValue, TextEditingValue newValue) {
    var t = newValue.text.toUpperCase().replaceAll(' ', '');
    var cursor = newValue.selection.baseOffset < 0 ? t.length : newValue.selection.baseOffset.clamp(0, t.length);
    final deletingDash = oldValue.text.toUpperCase() == '$prefix-' && t == prefix;
    final m = RegExp('^${RegExp.escape(prefix)}(\\d+)\$').firstMatch(t);
    if (m != null && !deletingDash) {
      t = '$prefix-${m.group(1)}';
      if (cursor > prefix.length) cursor += 1;
    }
    return TextEditingValue(text: t, selection: TextSelection.collapsed(offset: cursor.clamp(0, t.length)));
  }

  /// On leaving the field: "7" → "EMP-0007", "EMP-7" → "EMP-0007"; anything else unchanged.
  /// D-147 [oldId] (the old-ID sign-in): an old numeric id ("4711", "1") is sent exactly as typed.
  static String normalize(String raw, String prefix, int digits, {bool oldId = false}) {
    final t = raw.trim().toUpperCase().replaceAll(' ', '');
    final onlyDigits = RegExp(r'^\d+$').firstMatch(t);
    if (onlyDigits != null) return oldId ? t : '$prefix-${t.padLeft(digits, '0')}';
    final m = RegExp('^${RegExp.escape(prefix)}-?(\\d+)\$').firstMatch(t);
    if (m != null) return '$prefix-${m.group(1)!.padLeft(digits, '0')}';
    return t;
  }
}
