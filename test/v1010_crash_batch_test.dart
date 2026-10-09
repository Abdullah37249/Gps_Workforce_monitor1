import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:GPS_Workforce_Monitor/Services/crash_log_service.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_api.dart';

// v10.10 (Work-Force): crash events carry the Flutter error text and a stack with framework frames
// collapsed, each ≤ ~12 KB; events go to the server in batches of ≤ 200 and ≤ ~80 KB.
void main() {
  String frame(int i, {bool app = false}) =>
      '#$i      Foo.bar (package:${app ? 'GPS_Workforce_Monitor/Screens/x.dart' : 'flutter/src/rendering/box.dart'}:$i:1)';

  group('collapseStack', () {
    test('keeps the first 10 frames and every app frame, hides runs of framework frames', () {
      final lines = [for (var i = 0; i < 60; i++) frame(i, app: i == 30 || i == 31)];
      final out = CrashLogService.collapseStack(lines.join('\n')).split('\n');
      expect(out.take(10), lines.take(10));
      expect(out[10], '(20 framework frames hidden)');
      expect(out[11], lines[30]);
      expect(out[12], lines[31]);
      expect(out[13], '(28 framework frames hidden)');
      expect(out.length, 14);
    });

    test('a short stack is unchanged; one hidden frame is singular', () {
      final lines = [for (var i = 0; i < 11; i++) frame(i)];
      expect(CrashLogService.collapseStack(lines.take(5).join('\n')), lines.take(5).join('\n'));
      expect(CrashLogService.collapseStack(lines.join('\n')).split('\n').last, '(1 framework frame hidden)');
    });
  });

  group('clip', () {
    test('keeps start and end within the limit', () {
      final s = 'A' * 5000 + 'The relevant error-causing widget was: Row x.dart:12';
      final c = CrashLogService.clip(s, 1000);
      expect(c.length, lessThanOrEqualTo(1000));
      expect(c.startsWith('AAAA'), isTrue);
      expect(c.endsWith('x.dart:12'), isTrue);
      expect(c, contains('[cut]'));
    });

    test('short text is unchanged', () => expect(CrashLogService.clip('abc', 10), 'abc'));

    test('a full crash event stays under ~12 KB', () {
      final total = CrashLogService.maxMessage + CrashLogService.maxDetails + CrashLogService.maxStack;
      expect(total, lessThan(12 * 1024 - 800));   // room for the other fields
    });
  });

  group('splitBySize', () {
    Map<String, dynamic> ev(int bytes) => {'type': 'CRASH', 'data': {'s': 'x' * bytes}};

    test('at most 200 per batch', () {
      final b = WfApi.splitBySize([for (var i = 0; i < 450; i++) ev(10)]);
      expect(b.map((x) => x.length).toList(), [200, 200, 50]);
    });

    test('at most ~80 KB per batch, order kept, an oversized item goes alone', () {
      final items = [ev(30000), ev(30000), ev(30000), ev(120000), ev(10)];
      final b = WfApi.splitBySize(items);
      expect(b.map((x) => x.length).toList(), [2, 1, 1, 1]);
      expect(b.expand((x) => x).toList(), items);
      for (final x in b.where((x) => x.length > 1)) {
        expect(utf8.encode(jsonEncode(x)).length, lessThanOrEqualTo(80000 + x.length));
      }
    });

    test('empty in, empty out', () => expect(WfApi.splitBySize([]), isEmpty));
  });
}
