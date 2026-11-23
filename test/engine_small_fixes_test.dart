// Engine work small fixes (owner 14 Nov): boot clock on events; stale "You left your work location".
import 'package:flutter_test/flutter_test.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_device_events.dart';
import 'package:GPS_Workforce_Monitor/Screens/HomeScreenComponents/wf_travel_card.dart';

void main() {
  group('boot clock on events (dev check 13 Nov: elapsedMs missing)', () {
    final now = DateTime.utc(2026, 11, 14, 10, 0, 10);
    final clock = {'bootId': 'b60', 'elapsedMs': 1000000};
    DevEvent ev(String at, {String? boot, int? el}) =>
        DevEvent('APP_SESSION', at, source: 'poll', confidence: 'estimated', bootId: boot, elapsedMs: el);

    test('event of this boot, 10 s ago → elapsedMs at the event', () {
      final e = DevEvent.stamped(ev('2026-11-14T10:00:00.000Z', boot: 'b60'), clock, now);
      expect(e.elapsedMs, 990000);
      expect(e.bootId, 'b60');
    });
    test('no bootId yet → this boot\'s id is added with the clock', () {
      final e = DevEvent.stamped(ev('2026-11-14T10:00:05.000Z'), clock, now);
      expect(e.bootId, 'b60');
      expect(e.elapsedMs, 995000);
    });
    test('older than 2 min, another boot, or already stamped → left as it is', () {
      expect(DevEvent.stamped(ev('2026-11-14T09:50:00.000Z', boot: 'b60'), clock, now).elapsedMs, isNull);
      expect(DevEvent.stamped(ev('2026-11-14T10:00:00.000Z', boot: 'b59'), clock, now).elapsedMs, isNull);
      expect(DevEvent.stamped(ev('2026-11-14T10:00:00.000Z', boot: 'b60', el: 5), clock, now).elapsedMs, 5);
    });
    test('clock unknown (headless engine) → unchanged', () {
      expect(DevEvent.stamped(ev('2026-11-14T10:00:00.000Z', boot: 'b60'), null, now).elapsedMs, isNull);
    });
  });

  group('"You left your work location" pop-up', () {
    final now = DateTime(2026, 11, 13, 12, 37);
    test('Pixel 13 Nov: yesterday 06:41 PM exit while clocked out → not shown', () {
      expect(WfTravelCard.exitIsCurrent(DateTime(2026, 11, 12, 18, 41), now, clockedIn: false), isFalse);
    });
    test('old exit while clocked in → not shown (stays in the inbox)', () {
      expect(WfTravelCard.exitIsCurrent(DateTime(2026, 11, 12, 18, 41), now, clockedIn: true), isFalse);
    });
    test('fresh exit while clocked in → shown', () {
      expect(WfTravelCard.exitIsCurrent(DateTime(2026, 11, 13, 12, 30), now, clockedIn: true), isTrue);
      expect(WfTravelCard.exitIsCurrent(null, now, clockedIn: true), isTrue);
    });
  });
}
