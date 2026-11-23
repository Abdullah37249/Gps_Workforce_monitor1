// Build 97 (A16 23 Nov, step 2 with the Production Server): SHP-00016, 1.5 km from the office,
// radius 100 m, company tolerance 30 m, GPS 12.5 m. The server allows radius + min(tolerance,
// accuracy) = 112.5 m (fo-visits.service.js:71); the shop list said "allowed 130 m". In refuse mode
// the 409 OUTSIDE_SHOP_RADIUS showed the generic "it may have changed" line, and the photo had
// already been uploaded (left on the server with no visit).
import 'package:GPS_Workforce_Monitor/Screens/FieldOps/fo_widgets.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('allowed = radius + min(tolerance, accuracy); no fix = radius + tolerance', () {
    expect(foAllowedMetres(100, 30, 12.5), 112.5);
    expect(foAllowedMetres(100, 30, 40), 130);
    expect(foAllowedMetres(100, 30, null), 130);
  });

  test('the shop list uses the same rule as the visit form and the server', () {
    final shop = {'radius_m': 100, 'allowed_m': 130, 'distance_m': 1493};
    expect(foListAllowed(shop, 12.5), 112.5);
    expect(foListAllowed(shop, null), 130);
    expect(foListAllowed({'allowed_m': 130}, 12.5), 130);   // no radius: as sent
    expect(foListAllowed({'radius_m': 100}, 12.5), 100);
    expect(foListAllowed(const {}, 12.5), isNull);
  });

  test('the refusal words carry the distance and the allowed distance', () {
    expect(foOutsideText(1493, 112.5), 'You are 1.5 km from the shop; visits are allowed within 113 m.');
    expect(foOutsideText(140, 112.5), 'You are 140 m from the shop; visits are allowed within 113 m.');
  });
}
