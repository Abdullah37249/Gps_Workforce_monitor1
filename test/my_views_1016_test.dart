// §18.12 / §18.15 (16 Oct): month view helpers.
import 'package:flutter_test/flutter_test.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_my_views.dart';

void main() {
  test('hm', () {
    expect(WfMyViews.hm(0), '0 m');
    expect(WfMyViews.hm(null), '0 m');
    expect(WfMyViews.hm(45), '45 m');
    expect(WfMyViews.hm(120), '2 h');
    expect(WfMyViews.hm(441), '7 h 21 m');
  });
  test('month key and tones', () {
    expect(WfMyViews.monthKey(DateTime(2026, 3, 9)), '2026-03');
    expect(WfMyViews.tone('late'), 'warning');
    expect(WfMyViews.tone('absent'), 'danger');
    expect(WfMyViews.tone('weekly_off'), 'neutral');
  });
}
