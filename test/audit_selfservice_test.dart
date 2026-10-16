import 'package:flutter_test/flutter_test.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_my_views.dart';

void main() {
  group('WfMyViews.plainHttpReason', () {
    test('known statuses map to plain words', () {
      expect(WfMyViews.plainHttpReason(401), contains('sign in'));
      expect(WfMyViews.plainHttpReason(403), contains('access'));
      expect(WfMyViews.plainHttpReason(404), contains('Not available'));
      expect(WfMyViews.plainHttpReason(503), contains('server had a problem'));
      expect(WfMyViews.plainHttpReason(418), 'Something went wrong. Please try again.');
    });
    test('never contains a status code or raw text', () {
      for (final s in [400, 401, 403, 404, 409, 423, 426, 500, 502]) {
        expect(WfMyViews.plainHttpReason(s), isNot(contains('$s')));
      }
    });
  });
  test('MonthView problem defaults to null (offline)', () {
    expect(const MonthView(null, null, true).problem, isNull);
    expect(const MonthView(null, null, true, 'x').problem, 'x');
  });
}
