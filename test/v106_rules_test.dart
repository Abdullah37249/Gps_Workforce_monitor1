// v10.6: the rules behind the audit follow-up (run: flutter test test/v106_rules_test.dart)
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_api.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_vault.dart';

void main() {
  group('at_utc (exact instant of queued records)', () {
    test('a stored at_utc wins over the local date / time text', () {
      final row = {'at_utc': '2026-10-03T04:15:30.250Z', 'attendance_in_date': '03-Oct-2026', 'attendance_in_time': '09:15:30'};
      expect(WfApi.atUtcOf(row)!.toUtc(), DateTime.utc(2026, 10, 3, 4, 15, 30, 250));
    });
    test('a row saved before 10.6 (no at_utc) falls back to the local text', () {
      final row = {'attendance_in_date': '03-Oct-2026', 'attendance_in_time': '09:15:30'};
      expect(WfApi.atUtcOf(row), isNull);
      final local = WfApi.parseLocal(row['attendance_in_date'], row['attendance_in_time'])!;
      expect([local.hour, local.minute, local.second], [9, 15, 30]);
    });
    test('empty / bad values are ignored', () {
      expect(WfApi.atUtcOf({'at_utc': ''}), isNull);
      expect(WfApi.atUtcOf({'at_utc': 'x'}), isNull);
      expect(WfApi.atUtcOf(null), isNull);
    });
    test('atUtcNow is UTC ISO', () {
      expect(WfApi.atUtcNow().endsWith('Z'), isTrue);
    });
  });

  group('WfVault (AES-256-GCM)', () {
    setUp(() => WfVault.debugKey = List<int>.generate(32, (i) => i));

    test('round trip; the stored bytes are not the photo', () async {
      final photo = Uint8List.fromList(List<int>.generate(5000, (i) => (i * 7) % 256));
      final sealed = await WfVault.seal(photo);
      expect(WfVault.isSealed(sealed), isTrue);
      expect(sealed.length, photo.length + 4 + 12 + 16);
      expect(String.fromCharCodes(sealed).contains(String.fromCharCodes(photo.sublist(100, 140))), isFalse);
      expect(await WfVault.open(sealed), photo);
    });
    test('plain data from before 10.6 is returned unchanged', () async {
      final jpeg = Uint8List.fromList([0xFF, 0xD8, 0xFF, 1, 2, 3]);
      expect(await WfVault.open(jpeg), jpeg);
    });
    test('base64 kept in SQLite: sealed text and back', () async {
      final b64 = base64Encode(List<int>.generate(300, (i) => i % 256));
      final t = await WfVault.sealText(b64);
      expect(t!.startsWith('wfv1:'), isTrue);
      expect(await WfVault.openText(t), b64);
      expect(await WfVault.openText(b64), b64);   // old rows
      expect(await WfVault.sealText(t), t);        // never sealed twice
    });
    test('a changed byte is detected', () async {
      final sealed = await WfVault.seal([1, 2, 3, 4, 5]);
      sealed[20] ^= 1;
      expect(() => WfVault.open(sealed), throwsA(anything));
    });
    test('another key cannot open it', () async {
      final sealed = await WfVault.seal([9, 9, 9]);
      WfVault.debugKey = List<int>.filled(32, 1);
      expect(() => WfVault.open(sealed), throwsA(anything));
    });
  });

  test('template use: one ref per form, a new one when the values change after a failure', () {
    final d = WfDraft();
    final due = DateTime(2026, 10, 4, 17);
    final a = d.refFor(['tpl-1', due, null, ['e1', 'e2'], false, null]);
    expect(d.refFor(['tpl-1', due, null, ['e1', 'e2'], false, null]), a);   // retry after a lost answer
    expect(d.refFor(['tpl-1', due, null, ['e1', 'e3'], false, null]) == a, isFalse);
  });
}
