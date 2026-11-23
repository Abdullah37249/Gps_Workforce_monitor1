// Build 97 (A16 23 Nov): the 13:37 overtime-end clock-out was sent with its frozen last known place
// (the server stored 32.501397, 74.497856, 32.6 m) but the phone's sync list said "No location" — the
// row's own lat_out/lng_out are 0,0 and the frozen fix was dropped after the 200. The place sent is now
// kept (capped) and shown as "Last known: …".
import 'package:GPS_Workforce_Monitor/Services/attendance_sync_service.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_api.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('the place sent is kept per clock-out, newest last, at most max', () {
    var m = <String, String>{};
    m = WfApi.withSentFix(m, 'ATD-003', 32.501397, 74.497856);
    expect(m['ATD-003'], '32.501397,74.497856');
    for (var i = 0; i < 5; i++) {
      m = WfApi.withSentFix(m, 'ATD-$i', 32.5, 74.4, max: 3);
    }
    expect(m.length, 3);
    expect(m.containsKey('ATD-003'), isFalse);
    expect(m.keys.last, 'ATD-4');
  });

  test('a row with no place of its own shows the last known place, marked', () {
    final p = outPlace('0.0', '0.0', '32.501397,74.497856');
    expect((p.lat, p.lng, p.lastKnown), ('32.501397', '74.497856', true));
  });

  test('a row with its own place, or nothing sent: as it is', () {
    expect(outPlace('32.5014', '74.4978', '32.501397,74.497856').lastKnown, isFalse);
    expect(outPlace('32.5014', '74.4978', null).lat, '32.5014');
    final none = outPlace('0.0', '0.0', null);
    expect((none.lat, none.lastKnown), ('0.0', false));
    expect(outPlace('0.0', '0.0', 'garbage').lastKnown, isFalse);
  });
}
