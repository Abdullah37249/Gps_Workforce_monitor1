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
    expect(out.line(), '200 m outside');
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
    expect(weak.line(), 'GPS too weak (±120 m)');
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
}
