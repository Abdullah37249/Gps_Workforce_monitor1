// The one shared "inside the work area" check (lib/Services/wf_geo_fence.dart).
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_geo_fence.dart';

void main() {
  // A ~1.1 km square near Lahore, and a concave "L" shape.
  final square = [
    {'lat': 31.50, 'lng': 74.30},
    {'lat': 31.50, 'lng': 74.31},
    {'lat': 31.51, 'lng': 74.31},
    {'lat': 31.51, 'lng': 74.30},
  ];
  final ell = [
    {'lat': 0.0, 'lng': 0.0},
    {'lat': 0.0, 'lng': 2.0},
    {'lat': 1.0, 'lng': 2.0},
    {'lat': 1.0, 'lng': 1.0},
    {'lat': 2.0, 'lng': 1.0},
    {'lat': 2.0, 'lng': 0.0},
  ];

  group('metres (haversine)', () {
    test('zero for the same point', () => expect(WfGeoFence.metres(31.5, 74.3, 31.5, 74.3), 0));
    test('one degree of latitude is ~111.2 km', () {
      expect(WfGeoFence.metres(0, 0, 1, 0), closeTo(111195, 5));
    });
    test('symmetric', () {
      expect(WfGeoFence.metres(31.5, 74.3, 31.52, 74.33), closeTo(WfGeoFence.metres(31.52, 74.33, 31.5, 74.3), 1e-6));
    });
    test('a known short distance (~2.2 km north)', () {
      expect(WfGeoFence.metres(31.5, 74.3, 31.52, 74.3), closeTo(2224, 2));
    });
  });

  group('number / point / points / decodeCoords', () {
    test('numbers and numeric strings', () {
      expect(WfGeoFence.number(3), 3.0);
      expect(WfGeoFence.number('31.5'), 31.5);
      expect(WfGeoFence.number(' 2 '), 2.0);
      expect(WfGeoFence.number('x'), isNull);
      expect(WfGeoFence.number(null), isNull);
      expect(WfGeoFence.number(double.nan), isNull);
    });
    test('point needs both lat and lng', () {
      expect(WfGeoFence.point({'lat': 1, 'lng': '2'}), (lat: 1.0, lng: 2.0));
      expect(WfGeoFence.point({'lat': 1}), isNull);
      expect(WfGeoFence.point('1,2'), isNull);
    });
    test('points: null when not a list or any point is broken', () {
      expect(WfGeoFence.points(square)!.length, 4);
      expect(WfGeoFence.points([]), isEmpty);
      expect(WfGeoFence.points([{'lat': 1, 'lng': 1}, {'lat': 'x', 'lng': 1}]), isNull);
      expect(WfGeoFence.points({'lat': 1}), isNull);
    });
    test('decodeCoords reads a JSON string or a map', () {
      expect(WfGeoFence.decodeCoords(jsonEncode({'coordinates': square}))!['coordinates'], hasLength(4));
      expect(WfGeoFence.decodeCoords({'ne': {}}), {'ne': {}});
      expect(WfGeoFence.decodeCoords(''), isNull);
      expect(WfGeoFence.decodeCoords('not json'), isNull);
      expect(WfGeoFence.decodeCoords('[1,2]'), isNull);
      expect(WfGeoFence.decodeCoords(null), isNull);
    });
  });

  group('circle', () {
    test('inside, on the edge, outside', () {
      expect(WfGeoFence.inCircle(31.5, 74.3, 31.5, 74.3, 0), isTrue);
      final d = WfGeoFence.metres(31.5, 74.3, 31.501, 74.3);
      expect(WfGeoFence.inCircle(31.501, 74.3, 31.5, 74.3, d), isTrue);
      expect(WfGeoFence.inCircle(31.501, 74.3, 31.5, 74.3, d - 0.5), isFalse);
    });
  });

  group('rectangle', () {
    final rect = {'ne': {'lat': 31.51, 'lng': 74.31}, 'sw': {'lat': 31.50, 'lng': 74.30}};
    test('inside / outside / on the edge', () {
      expect(WfGeoFence.inRectangle(31.505, 74.305, rect), isTrue);
      expect(WfGeoFence.inRectangle(31.51, 74.31, rect), isTrue);
      expect(WfGeoFence.inRectangle(31.52, 74.305, rect), isFalse);
      expect(WfGeoFence.inRectangle(31.505, 74.29, rect), isFalse);
    });
    test('swapped corners: ordered by default, strict when asked', () {
      final swapped = {'ne': rect['sw'], 'sw': rect['ne']};
      expect(WfGeoFence.inRectangle(31.505, 74.305, swapped), isTrue);
      expect(WfGeoFence.inRectangle(31.505, 74.305, swapped, orderCorners: false), isFalse);
    });
    test('edge buffer widens every side by metres', () {
      // ~5.6 m north of the ne edge
      expect(WfGeoFence.inRectangle(31.51005, 74.305, rect), isFalse);
      expect(WfGeoFence.inRectangle(31.51005, 74.305, rect, edgeBufferM: 10), isTrue);
      expect(WfGeoFence.inRectangle(31.5103, 74.305, rect, edgeBufferM: 10), isFalse);   // ~33 m
    });
    test('broken corners → null', () {
      expect(WfGeoFence.inRectangle(1, 1, {'ne': {'lat': 1}}), isNull);
      expect(WfGeoFence.inRectangle(1, 1, {}), isNull);
    });
  });

  group('polygon', () {
    test('ray casting: inside / outside a square', () {
      expect(WfGeoFence.inPolygon(31.505, 74.305, square), isTrue);
      expect(WfGeoFence.inPolygon(31.52, 74.305, square), isFalse);
    });
    test('concave L: the notch is outside', () {
      expect(WfGeoFence.inPolygon(0.5, 0.5, ell), isTrue);
      expect(WfGeoFence.inPolygon(0.5, 1.5, ell), isTrue);
      expect(WfGeoFence.inPolygon(1.5, 0.5, ell), isTrue);
      expect(WfGeoFence.inPolygon(1.5, 1.5, ell), isFalse);
    });
    test('fewer than 3 points or a broken point → null', () {
      expect(WfGeoFence.inPolygon(0, 0, [{'lat': 1, 'lng': 1}]), isNull);
      expect(WfGeoFence.inPolygon(0, 0, [...square, {'lat': null, 'lng': 1}]), isNull);
      expect(WfGeoFence.inPolygon(0, 0, 'x'), isNull);
    });
    test('rayCast alone is false below 3 points', () {
      expect(WfGeoFence.rayCast(0, 0, [(lat: 0.0, lng: 0.0), (lat: 1.0, lng: 1.0)]), isFalse);
    });
    test('edge buffer: just outside counts within the buffer', () {
      // ~5.6 m north of the top edge
      expect(WfGeoFence.inPolygon(31.51005, 74.305, square), isFalse);
      expect(WfGeoFence.inPolygon(31.51005, 74.305, square, edgeBufferM: 10), isTrue);
      expect(WfGeoFence.inPolygon(31.5103, 74.305, square, edgeBufferM: 10), isFalse);
    });
    test('edgeMetres', () {
      final pts = WfGeoFence.points(square)!;
      expect(WfGeoFence.edgeMetres(31.51005, 74.305, pts), closeTo(5.6, 0.2));
      expect(WfGeoFence.edgeMetres(0, 0, []), double.infinity);
    });
  });

  group('inside(): every shape format', () {
    test('/config circle', () {
      final c = {'type': 'circle', 'center': {'lat': 31.5, 'lng': 74.3}, 'radiusM': 100};
      expect(WfGeoFence.inside(c, 31.5005, 74.3), isTrue);
      expect(WfGeoFence.inside(c, 31.52, 74.3), isFalse);
      expect(WfGeoFence.inside({'type': 'circle', 'center': {'lat': 31.5, 'lng': 74.3}}, 31.5, 74.3), isNull);
    });
    test('/config polygon and rectangle', () {
      expect(WfGeoFence.inside({'type': 'polygon', 'coordinates': square}, 31.505, 74.305), isTrue);
      expect(WfGeoFence.inside({'type': 'polygon', 'coordinates': square}, 31.6, 74.305), isFalse);
      final r = {'type': 'rectangle', 'ne': {'lat': 31.51, 'lng': 74.31}, 'sw': {'lat': 31.50, 'lng': 74.30}};
      expect(WfGeoFence.inside(r, 31.505, 74.305), isTrue);
      expect(WfGeoFence.inside(r, 31.505, 74.32), isFalse);
    });
    test('legacy row: polygon from a JSON string shape_coords', () {
      final row = {'SHAPE_TYPE': 'Polygon', 'SHAPE_COORDS': jsonEncode({'coordinates': square}), 'LAT_IN': 0, 'LNG_IN': 0, 'RADIUS': 1};
      expect(WfGeoFence.inside(row, 31.505, 74.305), isTrue);
      expect(WfGeoFence.inside(row, 31.6, 74.305), isFalse);
    });
    test('legacy row: rectangle from a map shape_coords', () {
      final row = {'shape_type': 'rectangle', 'shape_coords': {'ne': {'lat': '31.51', 'lng': '74.31'}, 'sw': {'lat': '31.50', 'lng': '74.30'}}};
      expect(WfGeoFence.inside(row, 31.505, 74.305), isTrue);
      expect(WfGeoFence.inside(row, 31.6, 74.305), isFalse);
    });
    test('legacy row: circle from lat_in / lng_in / radius (strings too)', () {
      final row = {'shape_type': 'circle', 'lat_in': '31.5', 'lng_in': '74.3', 'radius': '100'};
      expect(WfGeoFence.inside(row, 31.5005, 74.3), isTrue);
      expect(WfGeoFence.inside(row, 31.502, 74.3), isFalse);
      expect(WfGeoFence.inside({'LAT_IN': 31.5, 'LNG_IN': 74.3, 'RADIUS': 100}, 31.5005, 74.3), isTrue);
    });
    test('legacy polygon row without coords falls back to its circle', () {
      final row = {'shape_type': 'polygon', 'shape_coords': '', 'lat_in': 31.5, 'lng_in': 74.3, 'radius': 100};
      expect(WfGeoFence.inside(row, 31.5005, 74.3), isTrue);
    });
    test('flat {lat, lng, radiusM | radius_m | radius}', () {
      for (final k in ['radiusM', 'radius_m', 'radius']) {
        expect(WfGeoFence.inside({'lat': 31.5, 'lng': 74.3, k: 100}, 31.5005, 74.3), isTrue, reason: k);
        expect(WfGeoFence.inside({'lat': 31.5, 'lng': 74.3, k: 100}, 31.52, 74.3), isFalse, reason: k);
      }
    });
    test('unknown or broken → null', () {
      expect(WfGeoFence.inside({'type': 'hexagon'}, 1, 1), isNull);
      expect(WfGeoFence.inside({}, 1, 1), isNull);
      expect(WfGeoFence.inside({'lat': 1, 'lng': 1}, 1, 1), isNull);
      expect(WfGeoFence.inside({'type': 'polygon', 'coordinates': [{'lat': 1, 'lng': 1}]}, 1, 1), isNull);
    });
    test('edgeBufferM reaches rectangles and polygons, never circles', () {
      expect(WfGeoFence.inside({'type': 'polygon', 'coordinates': square}, 31.51005, 74.305, edgeBufferM: 10), isTrue);
      final c = {'lat': 31.5, 'lng': 74.3, 'radius': 100};
      expect(WfGeoFence.inside(c, 31.501, 74.3, edgeBufferM: 1000), isFalse);
    });
  });

  group('outsideSiteFence (timekeeper crew rows)', () {
    Map row(Map shape) => {'site_check': true, 'site_fence': {'locationId': 1, 'shape': shape}};
    test('flat fence and /config shapes', () {
      final flat = {'site_check': true, 'site_fence': {'lat': 31.5, 'lng': 74.3, 'radius_m': 100}};
      expect(WfGeoFence.outsideSiteFence(flat, 31.5, 74.3), isFalse);
      expect(WfGeoFence.outsideSiteFence(flat, 31.52, 74.3), isTrue);
      expect(WfGeoFence.outsideSiteFence(row({'type': 'polygon', 'coordinates': square}), 31.505, 74.305), isFalse);
    });
    test('null without site_check, a position, or a readable fence', () {
      expect(WfGeoFence.outsideSiteFence({'site_check': false, 'site_fence': {'lat': 1, 'lng': 1, 'radius': 1}}, 1, 1), isNull);
      expect(WfGeoFence.outsideSiteFence(row({'type': 'circle', 'center': {'lat': 1, 'lng': 1}, 'radiusM': 5}), null, 1), isNull);
      expect(WfGeoFence.outsideSiteFence({'site_check': true}, 1, 1), isNull);
      expect(WfGeoFence.outsideSiteFence(row({'type': 'hexagon'}), 1, 1), isNull);
    });
  });
}
