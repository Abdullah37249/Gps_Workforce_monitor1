// ═════════════════════════════════════════════════════════════════════════════
// v9.6 (D-96, MOBILE_API.md §19.9): sign-in conveniences.
//   • WfSignInPolicy — the company's choices from POST /company `signIn`
//     {employeeCodePrefix, employeeCodeDigits, rememberPassword, biometric}.
//   • the last employee code used on this phone (kept through every sign-out).
//   • WfSavedLogin — the remembered app password: ONLY in Keystore-backed secure storage
//     (never in preferences, files or logs), for one employee code, plus the biometric
//     opt-in. Removed at once on 401 DEVICE_REVOKED / TOKEN_REVOKED (Reset device), a
//     wrong-password answer for the stored password, or the company switching it off.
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
  static final LocalAuthentication _auth = LocalAuthentication();

  static Future<String?> lastCode() async => (await SharedPreferences.getInstance()).getString(kLastCode);
  static Future<void> setLastCode(String code) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(kLastCode, code);
    final company = prefs.getString('company_code') ?? prefs.getString('companyCode');
    if (company != null && company.isNotEmpty) await prefs.setString(kLastCodeCompany, company.toUpperCase());
  }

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
  static Future<String?> passwordFor(String code) async {
    final c = await WfAuth.secureRead(_kCode);
    if (c == null || c.toUpperCase() != code.toUpperCase()) return null;
    return WfAuth.secureRead(_kPassword);
  }

  static Future<bool> hasPasswordFor(String code) async => (await passwordFor(code)) != null;

  static Future<void> save(String code, String password) async {
    await WfAuth.secureWrite(_kCode, code.toUpperCase());
    await WfAuth.secureWrite(_kPassword, password);
  }

  static Future<void> forget() async {
    await WfAuth.secureDelete(_kPassword);
    await WfAuth.secureDelete(_kCode);
    await WfAuth.secureDelete(_kBiometric);
  }

  static Future<bool> biometricOn() async => (await WfAuth.secureRead(_kBiometric)) == '1';
  static Future<void> setBiometric(bool on) async =>
      on ? WfAuth.secureWrite(_kBiometric, '1') : WfAuth.secureDelete(_kBiometric);

  /// Fingerprint / face that can unlock the password: the phone must have a secure lock
  /// (isDeviceSupported) AND an enrolled biometric. 'face' | 'fingerprint' | 'both' | null
  /// ('both' = Android phone with face and fingerprint sensors; the system sheet offers either).
  static Future<String?> biometricKind() async {
    try {
      if (!await _auth.isDeviceSupported()) return null;   // no secure lock screen: no biometric sign-in
      if (!await _auth.canCheckBiometrics) return null;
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
  static Future<bool> unlock(String reason) async {
    try {
      return await _auth.authenticate(localizedReason: reason, biometricOnly: true);
    } on PlatformException {
      return false;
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
  static String normalize(String raw, String prefix, int digits) {
    final t = raw.trim().toUpperCase().replaceAll(' ', '');
    final onlyDigits = RegExp(r'^\d+$').firstMatch(t);
    if (onlyDigits != null) return '$prefix-${t.padLeft(digits, '0')}';
    final m = RegExp('^${RegExp.escape(prefix)}-?(\\d+)\$').firstMatch(t);
    if (m != null) return '$prefix-${m.group(1)!.padLeft(digits, '0')}';
    return t;
  }
}
