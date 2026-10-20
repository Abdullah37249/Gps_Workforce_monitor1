// prod test (20 Oct): SQLite datetime('now') is UTC without a zone — shown 5 h early in Pakistan.
import 'package:flutter_test/flutter_test.dart';
import 'package:GPS_Workforce_Monitor/ui/sync_streams.dart';

void main() {
  test('a zone-less SQLite timestamp is read as UTC', () {
    final d = SyncStreams.parseUtcNaive('2026-10-20 04:52:11')!;
    expect(d.isUtc, isTrue);
    expect(d, DateTime.utc(2026, 10, 20, 4, 52, 11));
    expect(SyncStreams.parseUtcNaive('2026-10-20T04:52:11Z'), DateTime.utc(2026, 10, 20, 4, 52, 11));
    expect(SyncStreams.parseUtcNaive(null), isNull);
  });
}
