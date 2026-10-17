// Owner (17 Oct): allocated work sites — inside / how far outside / not precise yet.
import 'package:flutter_test/flutter_test.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_sites.dart';

void main() {
  final circle = Site.from({'id': 'a', 'name': 'Office', 'shape': {'type': 'circle', 'center': {'lat': 31.5, 'lng': 74.3}, 'radiusM': 100}})!;
  final square = Site.from({'id': 'b', 'name': 'Yard', 'shape': {'type': 'polygon', 'coordinates': [
    {'lat': 31.6, 'lng': 74.4}, {'lat': 31.6, 'lng': 74.401}, {'lat': 31.601, 'lng': 74.401}, {'lat': 31.601, 'lng': 74.4}]}})!;

  test('inside a circle; outside shows metres to the edge', () {
    expect(WfSites.check(circle, 31.5, 74.3, accuracyM: 10).state, SiteState.inside);
    final out = WfSites.check(circle, 31.5027, 74.3, accuracyM: 10);   // ~300 m north
    expect(out.state, SiteState.outside);
    expect(out.outsideM, closeTo(200, 5));
    expect(out.line(), '200 m away');
  });

  test('polygon: inside, and distance to the nearest edge', () {
    expect(WfSites.check(square, 31.6005, 74.4005, accuracyM: 5).state, SiteState.inside);
    final out = WfSites.check(square, 31.6005, 74.4015, accuracyM: 5);   // ~47 m east of the east edge
    expect(out.state, SiteState.outside);
    expect(out.outsideM, closeTo(47, 3));
  });

  test('the server rule: weak GPS above maxAccuracyM, allowed within min(edgeTolerance, accuracy)', () {
    final weak = WfSites.check(circle, 31.5, 74.3, accuracyM: 120);   // default maxAccuracyM 100
    expect(weak.state, SiteState.notPrecise);
    expect(weak.line(), 'Waiting for better GPS (±120 m)');
    // ~20 m outside the 100 m circle: allowed with accuracy 25 (min(30, 25) = 25), not with 10
    final edge = WfSites.check(circle, 31.50108, 74.3, accuracyM: 25);
    expect(edge.state, SiteState.atEdge);
    expect(WfSites.allowed(edge), isTrue);
    expect(WfSites.check(circle, 31.50108, 74.3, accuracyM: 10).state, SiteState.outside);
    // no accuracy → the edge tolerance alone (30 m)
    expect(WfSites.check(circle, 31.50108, 74.3).state, SiteState.atEdge);
    expect(WfSites.check(circle, null, null).state, SiteState.unknown);
  });

  test('only sites allocated for the event today are judged', () {
    final later = Site.from({'id': 'c', 'name': 'Later', 'eventsToday': ['clock_out'],
      'shape': {'type': 'circle', 'center': {'lat': 1, 'lng': 1}, 'radiusM': 50}})!;
    expect(later.forToday('clock_in'), isFalse);
    expect(later.forToday('clock_out'), isTrue);
    expect(circle.forToday('clock_in'), isTrue);   // not said: every event
  });

  test('the check that matters: inside any, else the nearest', () {
    final a = WfSites.check(circle, 31.6005, 74.4005, accuracyM: 5);
    final b = WfSites.check(square, 31.6005, 74.4005, accuracyM: 5);
    expect(WfSites.best([a, b])!.site.name, 'Yard');
    final far = WfSites.check(circle, 31.6005, 74.4015, accuracyM: 5);
    final near = WfSites.check(square, 31.6005, 74.4015, accuracyM: 5);
    expect(WfSites.best([far, near])!.site.name, 'Yard');
  });

  test('directions open Google Maps with the site as destination; distance wording', () {
    expect(circle.directions.toString(), 'https://www.google.com/maps/dir/?api=1&destination=31.5,74.3');
    expect(distanceText(1250), '1.3 km');
    expect(distanceText(340.4), '340 m');
    expect(Site.from({'name': 'x', 'shape': {'type': 'nonsense'}}), isNull);
  });

  group('timekeeper: a crew person judged with the timekeeper\'s position', () {
    final fence = {'type': 'circle', 'center': {'lat': 31.5, 'lng': 74.3}, 'radiusM': 100};
    test('geofenced: only fences holding clock_in; inside any one is enough', () {
      final row = {'geofencing': true, 'fences': [
        {'locationId': 'x', 'name': 'Yard', 'events': ['clock_out'], 'shape': {'type': 'circle', 'center': {'lat': 1, 'lng': 1}, 'radiusM': 50}},
        {'locationId': 'y', 'name': 'Site B', 'events': ['clock_in', 'clock_out'], 'shape': fence},
      ]};
      expect(WfSites.personSites(row).map((s) => s.name), ['Site B']);
      expect(WfSites.personCheck(row, 31.5, 74.3, accuracyM: 10)!.state, SiteState.inside);
      final away = WfSites.personCheck(row, 31.5045, 74.3, accuracyM: 10)!;   // ~400 m north
      expect(away.state, SiteState.outside);
      expect(away.outsideM, closeTo(400, 10));
    });
    test('site check: within min(accuracy, 100) m, never "GPS too weak"', () {
      final row = {'site_check': 'refuse', 'site_fence': {'locationId': 's', 'name': 'Main gate', 'shape': fence}};
      // ~60 m outside with accuracy 150: min(150, 100) = 100 → allowed
      expect(WfSites.personCheck(row, 31.50144, 74.3, accuracyM: 150)!.state, SiteState.atEdge);
      expect(WfSites.personCheck(row, 31.5045, 74.3, accuracyM: 150)!.state, SiteState.outside);
    });
    test('a person without geofencing or site check has nothing to show', () {
      expect(WfSites.personCheck({'geofencing': false}, 31.5, 74.3), isNull);
    });
  });

  test('the location rule in words, and site_check as the server sends it (a word)', () {
    final fence = {'type': 'circle', 'center': {'lat': 31.5, 'lng': 74.3}, 'radiusM': 100};
    expect(WfSites.personRule({'geofencing': true, 'fences': [
      {'name': 'A', 'events': ['clock_in'], 'shape': fence}, {'name': 'B', 'events': ['clock_in'], 'shape': fence}]}), 'Geofence on · 2 allowed sites');
    expect(WfSites.personRule({'site_check': 'refuse', 'check_site_name': 'MetaXperts', 'site_fence': {'shape': fence}}), 'Site check · MetaXperts');
    expect(WfSites.personRule({'site_check': 'flag', 'check_site_name': 'MetaXperts', 'site_fence': {'shape': fence}}), 'Site check (flag only) · MetaXperts');
    expect(WfSites.personRule({'site_check': 'off', 'site_fence': {'shape': fence}}), 'No geofence');
    expect(WfSites.personKind({'site_check': 'flag'}), 'site');
    expect(WfSites.personKind({'geofencing': false}), 'none');
    expect(WfSites.personSites({'site_check': 'off', 'site_fence': {'shape': fence}}), isEmpty);
    expect(WfSites.personSites({'site_check': 'refuse', 'site_fence': {'shape': fence}}).length, 1);
  });
}
