// v10.5 (audit 12): ONE location tracker. This view model no longer runs its own GPS stream
// (the GPX tracker that wrote trail files to Downloads — files that survived the sign-out wipe —
// and under-counted distance above 50 km/h). Positions and the session distance come from
// LocationBulkTracker (the points the server receives); the old location table
// (attendance_app.db, LocationRepository) is gone.
import 'dart:async';

import '../Services/wf_location_settings.dart';
import 'package:flutter/foundation.dart';
import 'package:geolocator/geolocator.dart';
import 'package:get/get.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../Services/wf_api.dart';
import 'location_tracker_bulk_viewmodel.dart';

class LocationViewModel extends GetxController {
  // ── Observables – position ────────────────────────────────────────────────
  var latitude         = 0.0.obs;
  var longitude        = 0.0.obs;
  var address          = ''.obs;
  var globalLatitude1  = 0.0.obs; // backward-compat alias
  var globalLongitude1 = 0.0.obs; // backward-compat alias
  var shopAddress      = ''.obs;  // backward-compat alias

  // ── Observables – state ───────────────────────────────────────────────────
  var isClockedIn   = false.obs;
  var secondsPassed = 0.obs;
  var totalDistance = 0.0.obs;     // km of the open session (from the tracker's points)

  Timer? _follow;

  @override
  void onInit() {
    super.onInit();
    _restoreClockedInState();
  }

  @override
  void onClose() {
    _follow?.cancel();
    super.onClose();
  }

  /// Clock-in: follow the tracker's fixes and distance.
  Future<void> onClockIn() async {
    totalDistance.value = 0.0;
    secondsPassed.value = 0;
    isClockedIn.value   = true;
    _startFollowing();
  }

  /// Clock-out: the final distance of the session.
  Future<void> onClockOut() async {
    _follow?.cancel();
    totalDistance.value = await LocationBulkTracker.sessionDistanceKm();
    isClockedIn.value   = false;
    secondsPassed.value = 0;
  }

  /// A fresh position and its address (clock-in / clock-out screens).
  Future<void> saveCurrentLocation() async {
    try {
      final f = await LocationBulkTracker.lastFix(maxAge: const Duration(seconds: 30));
      double lat, lng;
      if (f != null) {
        lat = f.lat;
        lng = f.lng;
      } else {
        if (!await Geolocator.isLocationServiceEnabled()) return;   // run 2 retest (F68): no prompt
        final pos = await Geolocator.getCurrentPosition(
          locationSettings: await WfLocationSettings.get(accuracy: LocationAccuracy.high, timeLimit: const Duration(seconds: 10)),
        );
        lat = pos.latitude;
        lng = pos.longitude;
      }
      _applyPosition(lat, lng);

      // v7: through our server (POST /geo/reverse); used up / offline → the coordinates
      final place = await WfGeo.reverse(lat, lng);
      address.value     = place.address.trim().isEmpty ? 'Not Verified' : place.address;
      shopAddress.value = address.value;
    } catch (e) {
      debugPrint('❌ [LocVM] saveCurrentLocation: $e');
    }
  }

  /// Kilometres of the open session (after clock-out: of the last one).
  Future<double> getImmediateDistance() async {
    if (isClockedIn.value) totalDistance.value = await LocationBulkTracker.sessionDistanceKm();
    return totalDistance.value;
  }

  /// Kept for AttendanceOutViewModel: the session's distance (the tracker counts from clock-in).
  Future<double> calculateShiftDistance(DateTime shiftStart) => getImmediateDistance();

  void _startFollowing() {
    _follow?.cancel();
    _follow = Timer.periodic(const Duration(seconds: 10), (_) async {
      final f = await LocationBulkTracker.lastFix();
      if (f != null) _applyPosition(f.lat, f.lng);
      totalDistance.value = await LocationBulkTracker.sessionDistanceKm();
    });
  }

  Future<void> _restoreClockedInState() async {
    final prefs = await SharedPreferences.getInstance();
    if (!(prefs.getBool('isClockedIn') ?? false)) return;
    isClockedIn.value = true;
    final f = await LocationBulkTracker.lastFix(maxAge: const Duration(hours: 1));
    if (f != null) _applyPosition(f.lat, f.lng);
    _startFollowing();
  }

  void _applyPosition(double lat, double lng) {
    latitude.value         = lat;
    longitude.value        = lng;
    globalLatitude1.value  = lat;
    globalLongitude1.value = lng;
  }
}
