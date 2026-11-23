// Infinix offline test (30 Oct): the fixes and the owner's follow-ups.
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/foundation.dart';
import 'package:get/get.dart';
import 'package:http/http.dart' as http;
import 'package:GPS_Workforce_Monitor/Screens/sync_status_card_screen.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_error_reporter.dart';
import 'package:GPS_Workforce_Monitor/Screens/HomeScreenComponents/timer_card.dart' show gpsWaitSec;
import 'package:GPS_Workforce_Monitor/Database/db_helper.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_breaks.dart' show fixAgeOf;
import 'package:GPS_Workforce_Monitor/Services/wf_evidence.dart';
import 'package:geolocator/geolocator.dart' show Position;
import 'package:GPS_Workforce_Monitor/Services/wf_my_views.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_health.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_net_state.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_read_cache.dart';
import 'package:GPS_Workforce_Monitor/ui/no_gps_dialog.dart';

void main() {
  group('No GPS signal popup (owner, 30 Oct)', () {
    test('clock-in: move outside or near a window; offline names the sky', () {
      final on = NoGpsDialog.message(clockOut: false, offline: false);
      expect(on, contains('Move outside or near a window'));
      expect(on, contains('clock-in needs your location'));
      expect(NoGpsDialog.message(clockOut: false, offline: true), contains('Without internet it needs a clear view of the sky'));
    });
    test('clock-out: says it is saved without the location if they go on', () {
      expect(NoGpsDialog.message(clockOut: true, offline: true), contains('saved without your location'));
    });
  });

  group('My month: a saved copy keeps yesterday "in_progress"', () {
    final now = DateTime(2026, 10, 30, 16, 30);
    test('an earlier day reads missing_punch, today stays in_progress', () {
      expect(WfMyViews.dayStatus({'date': '2026-10-29', 'status': 'in_progress'}, now), 'missing_punch');
      expect(WfMyViews.dayStatus({'date': '2026-10-30', 'status': 'in_progress'}, now), 'in_progress');
      expect(WfMyViews.dayStatus({'date': '2026-10-29', 'status': 'late'}, now), 'late');
    });
  });

  group('"Last updated" per screen', () {
    tearDown(() => WfReadCache.routeNow = () => '');
    test('a fresh read clears its own age; the oldest copy of the screen is shown', () async {
      WfReadCache.resetRoute('/A');
      WfReadCache.resetRoute('/B');
      WfReadCache.routeNow = () => '/A';
      expect(WfReadCache.staleFor('/A'), isNull);
      // keep() clears the path's age at once (before any disk work)
      await WfReadCache.keep('/x', http.Response('not json', 500), route: '/A');
      expect(WfReadCache.staleFor('/A'), isNull);
      expect(WfReadCache.staleFor('/B'), isNull);
    });
    test('Task notifications: a background read on another screen does not change this note', () {
      final old = DateTime(2026, 10, 29, 17, 8), newer = DateTime(2026, 10, 30, 14, 48);
      WfReadCache.resetRoute('/Tasks');
      WfReadCache.resetRoute('/');
      WfReadCache.markForTest('/Tasks', '/tasks/notification-settings', old);
      WfReadCache.markForTest('/', '/me/day', newer);
      expect(WfReadCache.staleFor('/Tasks'), old);
      // two copies on one screen: the oldest is shown; once refreshed, it goes
      WfReadCache.markForTest('/Tasks', '/tasks/summary', newer);
      expect(WfReadCache.staleFor('/Tasks'), old);
      WfReadCache.markForTest('/Tasks', '/tasks/notification-settings', null);
      expect(WfReadCache.staleFor('/Tasks'), newer);
      WfReadCache.markForTest('/Tasks', '/tasks/summary', null);
      expect(WfReadCache.staleFor('/Tasks'), isNull);
    });
  });

  group('prod APP-001 (8.6.0 build 80)', () {
    test('SyncController is put back after a sign-out removed every controller', () async {
      SyncController.init();
      await Get.deleteAll(force: true);
      expect(Get.isRegistered<SyncController>(), isFalse);
      expect(SyncController.to, isA<SyncController>());
      await Get.deleteAll(force: true);
    });
    test('the screen of a build error is the route and the text, never "Instance of"', () {
      expect(WfErrorReporter.errorScreen('/home', ErrorDescription('building SyncStatusCard')), '/home · building SyncStatusCard');
      expect(WfErrorReporter.errorScreen('/home', null), '/home');
    });
  });
  test('clock-in GPS wait: 90 s offline, 30 s online (owner, 30 Oct)', () {
    expect(gpsWaitSec(offline: true), 90);
    expect(gpsWaitSec(offline: false), 30);
  });
  test('prod (30 Oct): one fix = time + place; a weak point has no key', () {
    expect(DBHelper.pointFixKey({'at_utc': '2026-10-30T12:01:21.754Z', 'lat_in': 32.5, 'lng_in': 74.4}), '2026-10-30T12:01:21.754Z|32.5|74.4');
    expect(DBHelper.pointFixKey({'at_utc': '2026-10-30T12:01:21.754Z', 'lat_in': null, 'lng_in': null}), isNull);
  });
  test('DS-BD3 (30 Oct): Airplane mode — Work-Force server is "not checked", never OK', () {
    const net = NetState(NetKind.internetOff, reason: NetReason.airplane);
    final checks = buildHealthChecks(HealthInputs(net: net, facts: NetFacts.fromMap(const {'transport': 'none', 'airplane': true})));
    final api = checks.firstWhere((c) => c.key == 'api_reachable');
    expect(api.ok, isNull);
    expect(api.explain, contains('no internet'));
    expect(checks.firstWhere((c) => c.key == 'network').ok, isFalse);
  });
  test('iPhone (30 Oct): offline with no phone facts reads "No connection", not "No signal"', () {
    final f = NetFacts.fromMap(const {'transport': 'none'});
    expect(labelFor(classify(f), f), 'No connection');
    final cell = NetFacts.fromMap(const {'transport': 'none', 'cellOutOfService': true});
    expect(labelFor(classify(cell), cell), 'No signal');
  });
  test('location.ageS (Work-Force Dev, 30 Oct): age of the record\'s own fix, else nothing', () {
    final now = DateTime.utc(2026, 10, 30, 15, 0, 43);
    final fix = (lat: 32.5014009874627, lng: 74.4979850603198, at: DateTime.utc(2026, 10, 30, 14, 59, 13));
    expect(WfEvidence.fixAgeFor(32.5014009874627, 74.4979850603198, fix, now), 90);
    expect(WfEvidence.fixAgeFor(32.6, 74.4979850603198, fix, now), isNull);   // another place: not this fix
    expect(WfEvidence.fixAgeFor(32.5014009874627, 74.4979850603198, null, now), isNull);
  });
  test('breaks: locationAgeS from the fix time to the break event (Work-Force Dev, 30 Oct)', () {
    final at = DateTime.utc(2026, 10, 30, 15, 0, 43);
    Position p(DateTime t) => Position(latitude: 32.5, longitude: 74.4, timestamp: t, accuracy: 10, altitude: 0,
        altitudeAccuracy: 0, heading: 0, headingAccuracy: 0, speed: 0, speedAccuracy: 0);
    expect(fixAgeOf(p(at.subtract(const Duration(seconds: 90))), at), {'locationAgeS': 90});
    // Build 97 (Work-Force Dev, 23 Nov): a fresh fix sends 0 (server 1.37 stores 0; absent = unknown)
    expect(fixAgeOf(p(at), at), {'locationAgeS': 0});
    expect(fixAgeOf(p(at.add(const Duration(seconds: 3))), at), {'locationAgeS': 0});
    expect(fixAgeOf(null, at), isEmpty);
  });
}
