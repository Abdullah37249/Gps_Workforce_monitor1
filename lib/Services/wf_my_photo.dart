// Owner 16 Oct: the employee's own photo (GET /me/photo, sign-in token) on the Home header
// instead of initials, when the server has one. Kept on the phone (also offline), refreshed at
// most every 6 hours; a 404 (no photo on file) removes the kept copy so the initials show.
// owner (19 Oct, MASVS): the kept copy is encrypted (WfVault.sealText, "wfv1:…"); a plaintext copy
// from before is re-saved encrypted on the next load.
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'wf_api.dart';
import 'wf_vault.dart';

class WfMyPhoto {
  WfMyPhoto._();

  static const String kBytes = 'wf_my_photo_b64';
  static const String kAt = 'wf_my_photo_at';

  /// Home listens; null = no photo (show initials).
  static final ValueNotifier<Uint8List?> photo = ValueNotifier(null);

  /// [force] (owner 17 Oct): HR changed the profile — download now, not after 6 h.
  static Future<void> load({bool force = false}) async {
    final prefs = await SharedPreferences.getInstance();
    final kept = prefs.getString(kBytes);
    if (kept != null) {
      try {
        final bytes = base64Decode((await WfVault.openText(kept))!);
        if (photo.value == null) photo.value = bytes;
        // owner (19 Oct, MASVS): plaintext from before → re-saved encrypted
        if (!WfVault.isSealedText(kept)) await _save(prefs, bytes);
      } catch (_) {
        // does not open (key gone) or damaged: dropped and downloaded again below
        await prefs.remove(kBytes);
        await prefs.remove(kAt);
      }
    }
    final at = DateTime.tryParse(prefs.getString(kAt) ?? '');
    if (!force && at != null && DateTime.now().difference(at) < const Duration(hours: 6)) return;
    try {
      final (bytes, type) = await WfSelf.download('/me/photo');
      if (bytes.isNotEmpty && type.startsWith('image/')) {
        photo.value = bytes;
        await _save(prefs, bytes);
        await prefs.setString(kAt, DateTime.now().toIso8601String());
      }
    } on WfApiError catch (e) {
      if (e.status == 404) {   // no photo on file → initials
        photo.value = null;
        await prefs.remove(kBytes);
        await prefs.setString(kAt, DateTime.now().toIso8601String());
      }
    } catch (_) {}
  }

  /// 26 Oct (stale-data audit): /me says there is no photo on file any more (photoUrl null) —
  /// the kept copy goes too, so neither Home nor the profile shows the old face.
  static Future<void> clear() async {
    photo.value = null;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(kBytes);
      await prefs.setString(kAt, DateTime.now().toIso8601String());
    } catch (_) {}
  }

  /// owner (19 Oct, MASVS): only an encrypted copy is kept; if the vault cannot seal, none is kept.
  static Future<void> _save(SharedPreferences prefs, Uint8List bytes) async {
    final sealed = await WfVault.sealText(base64Encode(bytes));
    if (WfVault.isSealedText(sealed)) {
      await prefs.setString(kBytes, sealed!);
    } else {
      await prefs.remove(kBytes);
    }
  }
}
