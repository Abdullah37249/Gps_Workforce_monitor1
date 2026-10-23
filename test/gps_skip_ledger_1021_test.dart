import 'package:flutter_test/flutter_test.dart';
import 'package:GPS_Workforce_Monitor/Services/gps_skip_ledger.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_device_events.dart' show kDeviceEventTypes;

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
}
