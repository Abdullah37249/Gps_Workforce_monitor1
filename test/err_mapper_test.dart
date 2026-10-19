// owner (19 Oct, errors): the central mapper never shows raw exception / stack / SQL / server text.
import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:GPS_Workforce_Monitor/Screens/SelfService/self_service_ui.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_api.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_errors.dart';
import 'package:GPS_Workforce_Monitor/ui/app_strings.dart';

final _genericRef = RegExp(r'^Something went wrong\. Please try again or contact support\. Reference ID: ERR-[A-Z2-9]{6}$');

const _nasty = [
  'TypeError: Cannot read properties of undefined (reading \'id\')\n    at Object.<anonymous> (/srv/app/dist/main.js:12:5)',
  'QueryFailedError: duplicate key value violates unique constraint "uq_emp"',
  'SELECT * FROM employees WHERE id = 5',
  'ORA-00942: table or view does not exist',
  'Error: ENOENT /var/www/api/uploads/x.png',
  '#0 main (package:GPS_Workforce_Monitor/main.dart:12:3)',
  '<html><body>502 Bad Gateway</body></html>',
  '{"code":"X","message":"y"}',
  'Bearer eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxIn0.abc',
  'PrismaClientKnownRequestError: Invalid `prisma.user.findUnique()` invocation',
  'see https://internal.example/api/v1/mobile/x',
];

void main() {
  test('nasty server texts are never shown, any status / code', () {
    for (final m in _nasty) {
      for (final st in [400, 404, 409, 422, 500, 503]) {
        for (final code in ['VALIDATION_FAILED', 'LEAVE_BALANCE', 'SOMETHING_NEW', 'HTTP_$st']) {
          final t = errorText(WfApiError(st, code, m, fromServer: true));
          expect(t.contains(m), isFalse, reason: '$st $code $m');
          for (final bad in ['prisma', 'SELECT', 'ORA-', '/srv', '/var', 'main.dart', '<html', 'eyJ', '{', 'TypeError']) {
            expect(t.contains(bad), isFalse, reason: '$st $code $m → $t');
          }
        }
      }
    }
  });

  test('raw exceptions never shown', () {
    for (final e in [StateError('Bad state: x'), const FormatException('<html>'), Exception('DatabaseException(no such table: x)'),
        ArgumentError('Invalid argument(s): /data/user/0/com.x/files'), RangeError('index 3')]) {
      final t = errorText(e);
      expect(t, matches(_genericRef));
      expect(AppErrors.friendly(e), matches(_genericRef));
    }
  });

  test('allow-listed business refusals keep the server words (safe ones only)', () {
    expect(errorText(const WfApiError(400, 'VALIDATION_FAILED', 'End date must be after start date', fromServer: true)),
        'End date must be after start date');
    expect(errorText(const WfApiError(409, 'ALREADY_CLOCKED_IN', 'You are already clocked in since 09:00', fromServer: true)),
        'You are already clocked in since 09:00');
    expect(errorText(const WfApiError(400, 'VALIDATION_FAILED', 'Error: column "x" of relation "y"', fromServer: true)),
        WfErrors.checkDetails);
    expect(errorText(WfApiError(400, 'VALIDATION_FAILED', 'a' * 201, fromServer: true)), WfErrors.checkDetails);
  });

  test('unknown server codes use app texts, never the server message', () {
    expect(errorText(const WfApiError(409, 'TASK_LOCKED', 'Internal state machine refused', fromServer: true)), WfErrors.changed);
    expect(errorText(const WfApiError(422, 'WHATEVER', 'Some server text', fromServer: true)), WfErrors.checkDetails);
    expect(errorText(const WfApiError(401, 'TOKEN_INVALID', 'jwt malformed', fromServer: true)), WfErrors.sessionEnded);
  });

  test('5xx: generic text + the server reference', () {
    const e = WfApiError(500, 'INTERNAL_ERROR', 'Something went wrong…', fromServer: true, referenceId: 'ERR-7KQ2ZD');
    expect(errorText(e), 'Something went wrong. Please try again or contact support. Reference ID: ERR-7KQ2ZD');
    const d = WfApiError(500, 'INTERNAL_ERROR', 'x', data: {'referenceId': 'ERR-ABCDEF'});
    expect(d.referenceId, 'ERR-ABCDEF');
    final n = WfApiError(502, '', '');
    expect(errorText(n), matches(_genericRef));
    expect(errorText(n), errorText(n), reason: 'one reference per error');
  });

  test('client texts kept', () {
    expect(errorText(const SocketException('x')), WfErrors.offline);
    expect(errorText(TimeoutException('t')), WfErrors.offline);
    expect(WfErrors.codeOf(TimeoutException('t')), 'NET-002');
    expect(errorText(const WfApiError(404, 'NOT_FOUND', 'Cannot GET /api/v1/mobile/x', fromServer: true)), WfErrors.notYet);
    expect(errorText(const WfApiError(400, 'V', 'Enter the title.')), 'Enter the title.');   // app's own words
  });

  test('unknown errors are handed to the reporter once, with the shown reference', () {
    final seen = <String>[];
    WfErrors.onUnknown = (e, ref) => seen.add(ref);
    final e = StateError('x');
    final t1 = errorText(e);
    errorText(e);
    expect(seen.length, 1);
    expect(t1.endsWith(seen.single), isTrue);
    WfErrors.onUnknown = null;
  });

  test('reference shape', () {
    for (var i = 0; i < 200; i++) {
      expect(WfErrors.newRef(), matches(WfErrors.refPattern));
    }
  });
}
