import 'package:flutter_test/flutter_test.dart';
import 'package:GPS_Workforce_Monitor/Services/gps_skip_ledger.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_device_events.dart' show kDeviceEventTypes;
import 'package:GPS_Workforce_Monitor/ViewModels/location_tracker_bulk_viewmodel.dart' show serviceYieldsToApp;

void main() {
  group('21 Oct: skipped GPS fixes are counted and sent per window', () {
    test('counts by reason, worst accuracy, seqs; due only after the window', () {
      final l = GpsSkipLedger();
      l.add(GpsSkip.noFix, nowMs: 0);
      l.add(GpsSkip.weakAccuracy, nowMs: 1000, accuracyM: 94);
      l.add(GpsSkip.weakAccuracy, nowMs: 2000, accuracyM: 40);
      l.add(GpsSkip.refusedByServer, nowMs: 3000, seq: 812);
      expect(l.takeDue(nowMs: 60000), isNull);
      final back = GpsSkipLedger.fromJson(l.toJson());
      final e = back.takeDue(nowMs: GpsSkipLedger.windowMs)!;
      expect(e['data']['counts'], {'no_fix': 1, 'weak_accuracy': 2, 'refused_by_server': 1});
      expect(e['data']['worstAccuracyM'], 94.0);
      expect(e['data']['seqs'], [812]);
      expect(e['at'], '1970-01-01T00:00:00.000Z');
      expect(back.isEmpty, isTrue);
    });
    test('stationary waits alone are by design: nothing sent', () {
      final l = GpsSkipLedger()..add(GpsSkip.stationary, nowMs: 0);
      expect(l.takeDue(nowMs: GpsSkipLedger.windowMs), isNull);
      expect(l.isEmpty, isTrue);
    });
    test('force sends a partial window', () {
      final l = GpsSkipLedger()..add(GpsSkip.noFix, nowMs: 0);
      expect(l.takeDue(nowMs: 5, force: true), isNotNull);
    });
    test('event type fits the server pattern', () {
      expect(kDeviceEventTypes, contains('GPS_FIX_SKIPPED'));
      expect(RegExp(r'^[A-Z][A-Z0-9_]{1,40}$').hasMatch('GPS_FIX_SKIPPED'), isTrue);
    });
  });

  group('21 Oct: steady 30 s while moving', () {
    test('next tick counts from the start of the last one', () {
      expect(nextTickDelay(intervalS: 30, tickTookMs: 12000), const Duration(seconds: 18));
      expect(nextTickDelay(intervalS: 30, tickTookMs: 40000), const Duration(seconds: 1));
    });
    test('service takes over after interval + 20 s while moving, heartbeat + 20 s when still', () {
      const now = 1000000;
      const lease = now + 100000;
      expect(serviceYieldsToApp(leaseOwner: 'app', leaseUntil: lease, lastPointMs: now - 55000, nowMs: now,
          intervalS: 30, heartbeatS: 60, lastMoving: true), isFalse);
      expect(serviceYieldsToApp(leaseOwner: 'app', leaseUntil: lease, lastPointMs: now - 55000, nowMs: now,
          intervalS: 30, heartbeatS: 60), isTrue);
    });
    test('a last-known fix stands in only when fresh, new and accurate', () {
      bool ok({int fix = 90000, int? last, double acc = 20}) =>
          lastKnownUsable(fixMs: fix, nowMs: 100000, lastSavedFixMs: last, intervalS: 30, accuracyM: acc, maxAccuracyM: 100);
      expect(ok(), isTrue);
      expect(ok(fix: 60000), isFalse);        // older than the interval
      expect(ok(last: 90000), isFalse);       // already saved
      expect(ok(acc: 150), isFalse);          // over the limit
      expect(ok(acc: 0), isFalse);
    });
  });
}
