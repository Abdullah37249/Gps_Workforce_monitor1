// ═══════════════════════════════════════════════════════════════════════════
// wf_clockin_blocked.dart — run 2 (F15, owner's ruling; MOBILE_API §9.7 CLOCK_IN_BLOCKED):
// a clock-in the APP stopped (the pre-clock-in checklist) is reported, record only.
//
//   POST /events  type CLOCK_IN_BLOCKED, source "user", at = the attempt, lat/lng
//   data { reason: geofence | mock_location | no_gps | permission | auto_time_off | other,
//          distanceM?, siteId?, message }
//
// Not sent for an online clock-in the server refused (409) — the server stores CLOCKIN_REFUSED.
// Queued like the other phone events (sent later when offline), one per attempt.
// ═══════════════════════════════════════════════════════════════════════════
import 'package:geolocator/geolocator.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'wf_api.dart';

/// Pure: the agreed reason for a failed checklist step.
String clockInBlockedReason(String checkId) => switch (checkId) {
      'geofence' => 'geofence',
      'mock' => 'mock_location',
      'gpsfix' || 'locsvc' => 'no_gps',
      'locperm' || 'precise' => 'permission',
      'autotime' => 'auto_time_off',
      _ => 'other',
    };

/// Pure: the order the reasons are picked in when several steps failed (the one that matters most).
const List<String> _priority = ['mock', 'locsvc', 'locperm', 'precise', 'gpsfix', 'geofence', 'autotime'];   // a geofence fail without GPS is only a symptom

/// Pure: the failed step to report, from the steps that failed ({id: message}).
MapEntry<String, String>? clockInBlockedPick(Map<String, String> failed) {
  if (failed.isEmpty) return null;
  for (final id in _priority) {
    if (failed.containsKey(id)) return MapEntry(id, failed[id]!);
  }
  return failed.entries.first;
}

class WfClockInBlocked {
  WfClockInBlocked._();

  /// [failed] the mandatory steps whose last result was a fail ({id: what the employee saw}).
  static Future<void> report(Map<String, String> failed) async {
    final pick = clockInBlockedPick(failed);
    if (pick == null) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      Position? pos;
      try {
        pos = await Geolocator.getLastKnownPosition();
      } catch (_) {}
      int? distanceM;
      if (pick.key == 'geofence' && pos != null) {
        final lat = prefs.getDouble('selected_lat'), lng = prefs.getDouble('selected_lng');
        if (lat != null && lng != null) {
          distanceM = Geolocator.distanceBetween(pos.latitude, pos.longitude, lat, lng).round();
        }
      }
      final site = prefs.get(WfConfig.kSelectedLocationId);
      await WfApi.eventPostQueued('CLOCK_IN_BLOCKED', {
        'reason': clockInBlockedReason(pick.key),
        if (distanceM != null) 'distanceM': distanceM,
        if (site != null && '$site'.isNotEmpty) 'siteId': '$site',
        'message': pick.value,
        if (pos != null) 'lat': pos.latitude,
        if (pos != null) 'lng': pos.longitude,
        if (pos != null) 'accuracyM': pos.accuracy,
      });
    } catch (_) {}
  }
}
