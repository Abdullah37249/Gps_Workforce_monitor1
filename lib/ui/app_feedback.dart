// ═══════════════════════════════════════════════════════════════════════════
// app_feedback.dart — v10.10 (audit weeks 3–4, "feel"): ONE place for vibration and soft sounds.
//
//   AppFeedback.play(FeedbackKind.success)
//
//   • Vibration (HapticFeedback) — Settings → "Vibration" (on by default). The system's own
//     "touch feedback" setting still applies.
//   • Sounds (short soft tones, assets/sounds/*.wav) — Settings → "Sounds" (on by default), and
//     only when the phone's ringer is on normal (never on silent or vibrate).
//   • At most one feedback every 300 ms (a burst of toasts or taps stays quiet).
//
// Called centrally by AppToast (success / warning / error), AppButton (tap) and the bottom bar /
// tabs (selection), so most screens need nothing. To add next (files owned elsewhere today):
//   timer_card.dart  — clock-in confirmed → play(success); clock-out confirmed → play(success);
//                      clock action blocked (geofence / time / policy) → play(error)
//   break_viewmodel.dart / short_break_viewmodel.dart — break start / end → play(selection)
// ═══════════════════════════════════════════════════════════════════════════
import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

enum FeedbackKind { tap, selection, success, warning, error }

class AppFeedback {
  AppFeedback._();

  static const String kVibration = 'feedback_vibration';
  static const String kSounds = 'feedback_sounds';
  static const MethodChannel _device = MethodChannel('com.metaxperts.GPS_Workforce_Monitor/auto_time_check');

  static bool _vibration = true;
  static bool _sounds = true;
  static bool _loaded = false;
  static DateTime? _last;
  static AudioPlayer? _player;

  /// Pure: is a feedback at [now] too soon after [last]? (300 ms window)
  static bool tooSoon(DateTime? last, DateTime now) =>
      last != null && now.difference(last) < const Duration(milliseconds: 300);

  /// Pure: the sound asset for [kind] (null = no sound; taps and selections stay silent).
  static String? soundFor(FeedbackKind kind) {
    switch (kind) {
      case FeedbackKind.success:
        return 'sounds/success.wav';
      case FeedbackKind.warning:
        return 'sounds/warning.wav';
      case FeedbackKind.error:
        return 'sounds/error.wav';
      case FeedbackKind.tap:
      case FeedbackKind.selection:
        return null;
    }
  }

  static bool get vibration => _vibration;
  static bool get sounds => _sounds;

  static Future<void> load() async {
    try {
      final p = await SharedPreferences.getInstance();
      _vibration = p.getBool(kVibration) ?? true;
      _sounds = p.getBool(kSounds) ?? true;
    } catch (_) {}
    _loaded = true;
  }

  static Future<void> setVibration(bool on) async {
    _vibration = on;
    try { (await SharedPreferences.getInstance()).setBool(kVibration, on); } catch (_) {}
    if (on) play(FeedbackKind.selection, force: true);
  }

  static Future<void> setSounds(bool on) async {
    _sounds = on;
    try { (await SharedPreferences.getInstance()).setBool(kSounds, on); } catch (_) {}
    if (on) play(FeedbackKind.success, force: true);
  }

  /// Fire-and-forget; never throws.
  static void play(FeedbackKind kind, {bool force = false}) {
    final now = DateTime.now();
    if (!force && tooSoon(_last, now)) return;
    _last = now;
    _run(kind);
  }

  static Future<void> _run(FeedbackKind kind) async {
    try {
      if (!_loaded) await load();
      if (_vibration) {
        switch (kind) {
          case FeedbackKind.tap:
            await HapticFeedback.lightImpact();
            break;
          case FeedbackKind.selection:
            await HapticFeedback.selectionClick();
            break;
          case FeedbackKind.success:
            await HapticFeedback.mediumImpact();
            break;
          case FeedbackKind.warning:
            await HapticFeedback.mediumImpact();
            break;
          case FeedbackKind.error:
            await HapticFeedback.heavyImpact();
            await Future<void>.delayed(const Duration(milliseconds: 90));
            await HapticFeedback.heavyImpact();
            break;
        }
      }
      final asset = soundFor(kind);
      if (asset != null && _sounds && await _ringerNormal()) {
        final p = _player ??= AudioPlayer()..setReleaseMode(ReleaseMode.stop);
        await p.stop();
        await p.play(AssetSource(asset), volume: 0.6);
      }
    } catch (e) {
      debugPrint('AppFeedback: $e');
    }
  }

  static Future<bool> _ringerNormal() async {
    if (defaultTargetPlatform != TargetPlatform.android) return true;
    try {
      final m = await _device.invokeMethod<int>('ringerMode');
      return m == null || m == 2;   // unknown → allowed; 2 = RINGER_MODE_NORMAL
    } catch (_) {
      return false;
    }
  }
}
