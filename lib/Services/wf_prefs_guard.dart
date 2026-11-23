// ═════════════════════════════════════════════════════════════════════════════
// WfPrefsGuard — build 97 (23 Nov phone test, DCODE: the first clock-in after sign-in stopped with
// "set-up not finished" although the server had just answered "ready")
//
// SharedPreferences.reload() replaces this isolate's whole in-memory copy with what the phone's
// storage returned. A value this isolate wrote while that read was on its way (POST /setup →
// wf_setup_required = false) was put back to the old one in memory, while the phone's storage held
// the new one — until the next reload. The app reloads in about 100 places (the queues shared with
// the shift service reload under their lock, every few seconds), so any write could be lost this way.
//
// The guard sits between SharedPreferences and the phone's store. It counts this isolate's writes;
// a read of the whole store during which this isolate wrote is read again (the plugin handles reads
// and writes in order on one queue, so the new read has that write). A reload then never brings
// back an older value of something this isolate has just written.
// ═════════════════════════════════════════════════════════════════════════════
import 'dart:ui' show DartPluginRegistrant;

import 'package:flutter/foundation.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';
import 'package:shared_preferences_platform_interface/types.dart';

class WfPrefsGuard extends SharedPreferencesStorePlatform {
  WfPrefsGuard._(this._inner);

  final SharedPreferencesStorePlatform _inner;

  /// This isolate's writes so far (set / remove / clear).
  static int _writes = 0;

  /// A read is tried again at most this many times while writes keep coming.
  static const int maxRereads = 4;

  /// Puts the guard in front of this isolate's store (once). The plugins are registered first, so
  /// the guard wraps the phone's real store and a later registration does not replace it.
  static void install() {
    try { DartPluginRegistrant.ensureInitialized(); } catch (_) {}
    final cur = SharedPreferencesStorePlatform.instance;
    if (cur is WfPrefsGuard) return;
    SharedPreferencesStorePlatform.instance = WfPrefsGuard._(cur);
  }

  @visibleForTesting
  static WfPrefsGuard wrapForTest(SharedPreferencesStorePlatform inner) => WfPrefsGuard._(inner);

  Future<Map<String, Object>> _stable(Future<Map<String, Object>> Function() read) async {
    for (var i = 0;; i++) {
      final before = _writes;
      final m = await read();
      if (_writes == before || i >= maxRereads) return m;
      // written while the read was on its way: read again, that write is in the next read
    }
  }

  @override
  Future<bool> setValue(String valueType, String key, Object value) {
    _writes++;
    return _inner.setValue(valueType, key, value);
  }

  @override
  Future<bool> remove(String key) {
    _writes++;
    return _inner.remove(key);
  }

  @override
  Future<bool> clear() {
    _writes++;
    return _inner.clear();
  }

  @override
  // ignore: deprecated_member_use
  Future<bool> clearWithPrefix(String prefix) {
    _writes++;
    // ignore: deprecated_member_use
    return _inner.clearWithPrefix(prefix);
  }

  @override
  Future<bool> clearWithParameters(ClearParameters parameters) {
    _writes++;
    return _inner.clearWithParameters(parameters);
  }

  @override
  Future<Map<String, Object>> getAll() => _stable(_inner.getAll);

  @override
  // ignore: deprecated_member_use
  Future<Map<String, Object>> getAllWithPrefix(String prefix) => _stable(() => _inner.getAllWithPrefix(prefix));

  @override
  Future<Map<String, Object>> getAllWithParameters(GetAllParameters parameters) =>
      _stable(() => _inner.getAllWithParameters(parameters));
}
