import 'package:flutter_test/flutter_test.dart';
import 'package:GPS_Workforce_Monitor/Database/db_helper.dart';

void main() {
  final now = DateTime.utc(2026, 11, 10, 12, 0, 10);
  final clock = {'bootId': 'b42', 'elapsedMs': 600000};

  test('elapsedMs is moved back to the fix time', () {
    final b = DBHelper.bootClockAtFix(clock, DateTime.utc(2026, 11, 10, 12, 0, 0), now)!;
    expect(b.bootId, 'b42');
    expect(b.elapsedMs, 590000);
  });

  test('no clock, no fix time → nothing', () {
    expect(DBHelper.bootClockAtFix(null, now, now), isNull);
    expect(DBHelper.bootClockAtFix(clock, null, now), isNull);
  });

  test('a fix before this boot → nothing (never a negative elapsedMs)', () {
    expect(DBHelper.bootClockAtFix(clock, now.subtract(const Duration(minutes: 11)), now), isNull);
  });

  test('a fix a moment "in the future" (clock jitter) counts as now; far future → nothing', () {
    expect(DBHelper.bootClockAtFix(clock, now.add(const Duration(seconds: 2)), now)!.elapsedMs, 600000);
    expect(DBHelper.bootClockAtFix(clock, now.add(const Duration(minutes: 1)), now), isNull);
  });
}
