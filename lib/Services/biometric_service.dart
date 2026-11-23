import 'package:flutter/foundation.dart';
import 'dart:io';

import 'package:device_info_plus/device_info_plus.dart';
import 'package:flutter/services.dart';
import 'package:local_auth/local_auth.dart';

// ── Shared-preference keys (add these to your constants.dart as well) ────────
const String prefBiometricEnabled  = 'biometric_enabled';
const String prefBiometricUserId   = 'biometric_user_id';
const String prefBiometricPassword = 'biometric_password';

/// Describes which biometric modality the device primarily uses.
enum BiometricModality { face, fingerprint, none }

/// Thin wrapper around [LocalAuthentication].
/// All methods are static so no instance management is needed.
class BiometricService {
  BiometricService._();

  static final LocalAuthentication _auth = LocalAuthentication();

  /// Pure (build 99, iPhone test 23 Nov): the one sign-in option the "Choose sign-in method" sheet offers.
  /// It always offered "Fingerprint", on an iPhone with Face ID too, and choosing it turned the menu into
  /// "Fingerprint login". iPhone: the phone's own (Face ID, else Touch ID); Android: fingerprint, as before.
  static ({BiometricModality modality, String title, String subtitle, bool face}) signInOption(
      {required bool ios, required BiometricModality device}) {
    if (ios && device == BiometricModality.face) {
      return (modality: BiometricModality.face, title: 'Face ID', subtitle: 'Use Face ID to sign in', face: true);
    }
    if (ios) {
      return (modality: BiometricModality.fingerprint, title: 'Touch ID', subtitle: 'Use Touch ID to sign in', face: false);
    }
    return (modality: BiometricModality.fingerprint, title: 'Fingerprint', subtitle: 'Use your fingerprint to sign in', face: false);
  }

  // ── Device capability check ───────────────────────────────────────────────

  /// Returns `true` when the device both supports and has enrolled biometrics.
  static Future<bool> isAvailable() async {
    try {
      final canCheck    = await _auth.canCheckBiometrics;
      final isSupported = await _auth.isDeviceSupported();
      return canCheck && isSupported;
    } on PlatformException catch (e) {
      _log('isAvailable error: $e');
      return false;
    }
  }

  /// Returns the list of enrolled biometric types (fingerprint, face, etc.).
  static Future<List<BiometricType>> getAvailableBiometrics() async {
    try {
      return await _auth.getAvailableBiometrics();
    } on PlatformException catch (e) {
      _log('getAvailableBiometrics error: $e');
      return [];
    }
  }

  // ── NEW: Modality detection ───────────────────────────────────────────────

  /// Resolves the *primary* biometric modality enrolled on this device.
  ///
  /// Priority order: face → fingerprint → none.
  /// Used by the UI to pick the correct icon and label automatically.
  static Future<BiometricModality> getPrimaryModality() async {
    try {
      final types = await _auth.getAvailableBiometrics();
      if (types.contains(BiometricType.face) ||
          types.contains(BiometricType.iris)) {
        return BiometricModality.face;
      }
      if (types.contains(BiometricType.fingerprint)) return BiometricModality.fingerprint;
      if (types.contains(BiometricType.strong) || types.contains(BiometricType.weak)) {
        // Android reports only "strong"/"weak", never face vs fingerprint:
        // use the phone's hardware to tell them apart.
        final hw = await hardware();
        return hw.face && !hw.fingerprint ? BiometricModality.face : BiometricModality.fingerprint;
      }
      return BiometricModality.none;
    } on PlatformException catch (e) {
      _log('getPrimaryModality error: $e');
      return BiometricModality.none;
    }
  }

  static const _kindChannel = MethodChannel('com.metaxperts.GPS_Workforce_Monitor/biometric_kind');

  /// Android: which biometrics the phone lets APPS use. Android reports only
  /// "strong"/"weak" to apps, and a face unlock rated "convenience" works on the lock
  /// screen only, so the phone's sensors alone are not enough: Android 12+ names the
  /// usable ones ("Use face" / "Use fingerprint" / "Use biometrics"). Older Android:
  /// fingerprint. Other platforms: both false.
  static Future<({bool face, bool fingerprint})> hardware() async {
    if (!Platform.isAndroid) return (face: false, fingerprint: false);
    try {
      final f = (await DeviceInfoPlugin().androidInfo).systemFeatures;
      final hasFace = f.contains('android.hardware.biometrics.face') || f.contains('android.hardware.biometrics.iris');
      final hasFinger = f.contains('android.hardware.fingerprint');
      final label = ((await _kindChannel.invokeMethod<String>('appBiometricLabel')) ?? '').toLowerCase();
      _log('app biometric label: "$label" (face hw: $hasFace, fingerprint hw: $hasFinger)');
      if (label.contains('face')) return (face: true, fingerprint: label.contains('fingerprint'));
      if (label.contains('fingerprint')) return (face: false, fingerprint: true);
      // "Use biometrics": more than one kind is usable by apps
      if (label.isNotEmpty && hasFace && hasFinger) return (face: true, fingerprint: true);
      return (face: false, fingerprint: hasFinger);
    } catch (_) {
      return (face: false, fingerprint: false);
    }
  }

  // owner (19 Oct, MASVS auth): authenticate() (phone PIN accepted, unlocked nothing) was unused
  // and removed — sign-in uses WfBioVault (strong biometric + Keystore key) only.

  // ── Private helpers ───────────────────────────────────────────────────────
  static void _log(String msg) {
    // ignore: avoid_print
    debugPrint('[BiometricService] $msg');
  }
}