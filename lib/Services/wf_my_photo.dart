// Owner 16 Oct: the employee's own photo (GET /me/photo, sign-in token) on the Home header
// instead of initials, when the server has one. Kept on the phone (also offline), refreshed at
// most every 6 hours; a 404 (no photo on file) removes the kept copy so the initials show.
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'wf_api.dart';

class WfMyPhoto {
  WfMyPhoto._();

  static const String kBytes = 'wf_my_photo_b64';
  static const String kAt = 'wf_my_photo_at';

  /// Home listens; null = no photo (show initials).
  static final ValueNotifier<Uint8List?> photo = ValueNotifier(null);

  /// [force] (owner 17 Oct): HR changed the profile — download now, not after 6 h.
  static Future<void> load({bool force = false}) async {
    final prefs = await SharedPreferences.getInstance();
    final b64 = prefs.getString(kBytes);
    if (b64 != null && photo.value == null) {
      try { photo.value = base64Decode(b64); } catch (_) {}
    }
    final at = DateTime.tryParse(prefs.getString(kAt) ?? '');
    if (!force && at != null && DateTime.now().difference(at) < const Duration(hours: 6)) return;
    try {
      final (bytes, type) = await WfSelf.download('/me/photo');
      if (bytes.isNotEmpty && type.startsWith('image/')) {
        photo.value = bytes;
        await prefs.setString(kBytes, base64Encode(bytes));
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
}
