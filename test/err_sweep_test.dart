// owner (19 Oct, errors): no raw exception / server text reaches the screen.
//   1) a source scan of lib/Screens and lib/ui for exception text put into widgets / toasts / dialogs;
//   2) WfRefused.label never shows technical server text.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:GPS_Workforce_Monitor/Services/wf_refused.dart';

void main() {
  group('source scan', () {
    // exception text into the UI: Text('$e…'), Text(e.toString()), '…$e' / '${e}' / e.toString()
    // inside a toast / dialog / snackbar line.
    final uiCall = RegExp(r'(AppToast|showDialog|SnackBar|snackbar|showSnack|AppDialog|_snack|_fail|_toast|Text\()');
    final rawErr = RegExp(r"""(\$e\b(?!\w)|\$\{e\}|\$\{e\.toString\(\)\}|\be\.toString\(\)|\$err\b|\$error\b|\$\{error\}|\$\{err\})""");
    // log lines are fine
    final allow = RegExp(r'(debugPrint|print\(|log\(|developer\.|WfDeviceLogs|//)');

    test('no exception text in widgets, toasts or dialogs', () {
      final bad = <String>[];
      for (final dir in ['lib/Screens', 'lib/ui']) {
        for (final f in Directory(dir).listSync(recursive: true).whereType<File>().where((f) => f.path.endsWith('.dart'))) {
          final lines = f.readAsLinesSync();
          for (var i = 0; i < lines.length; i++) {
            final l = lines[i];
            if (allow.hasMatch(l)) continue;
            // '$e' used on list items (map((e) => '$e')) is data, not an error
            if (RegExp(r'\(\(?e\)? =>|for \(final e in|\(e\) =>').hasMatch(l)) continue;
            if (uiCall.hasMatch(l) && rawErr.hasMatch(l)) bad.add('${f.path}:${i + 1}: ${l.trim()}');
            if (RegExp(r"Text\('\$e|Text\(e\.toString|Text\('\$\{e\}").hasMatch(l)) bad.add('${f.path}:${i + 1}: ${l.trim()}');
          }
        }
      }
      expect(bad.toSet().toList(), isEmpty, reason: 'raw exception text reaches the screen');
    });
  });

  group('WfRefused.label', () {
    setUp(() => SharedPreferences.setMockInitialValues({}));

    test('plain server words are kept', () {
      expect(WfRefused.label({'message': 'Leave dates overlap an approved leave.', 'status': 400}),
          'Not accepted: Leave dates overlap an approved leave.');
    });

    for (final nasty in [
      'TypeError: Cannot read properties of undefined (reading \'id\')',
      'at Object.<anonymous> (/srv/app/dist/main.js:12:5)',
      'duplicate key value violates unique constraint "att_pkey"',
      'SELECT * FROM attendance WHERE id = 5',
      '<html><body>502 Bad Gateway</body></html>',
      '{"code":"X","message":"y"}',
      'Cannot POST /api/v1/attendance',
      'Bearer eyJhbGciOiJIUzI1NiJ9.abcdefghijk',
      List.filled(500, 'x').join(),
    ]) {
      test('hides: ${nasty.length > 40 ? nasty.substring(0, 40) : nasty}', () {
        final l = WfRefused.label({'message': nasty, 'status': 500, 'code': ''});
        expect(l.startsWith('Not accepted: '), isTrue);
        expect(l.contains(nasty), isFalse);
        expect(l, isNot(contains('/srv/')));
        expect(l, isNot(contains('constraint')));
      });
    }

    test('known code gets the app text', () {
      expect(WfRefused.label({'message': 'Error: at foo.js:1:2', 'code': 'NO_SHIFT', 'status': 400}),
          'Not accepted: You have no shift right now.');
    });

    test('nothing usable → plain sentence', () {
      expect(WfRefused.label({'message': '', 'code': 'WEIRD_INTERNAL', 'status': 0}), 'Not accepted: could not be sent');
      expect(WfRefused.label(const {}), 'Not accepted: could not be sent');
    });
  });
}
