// Owner (17 Oct) + Work-Force: a sign-out from the company (SIGN_OUT / SIGNED_IN_ELSEWHERE) sends
// all unsent data first and NEVER sends a clock-out from this phone.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('the forced sign-out sends no clock-out', () {
    final src = File('lib/Repositories/LoginRepositories/login_repository.dart').readAsStringSync();
    expect(src.contains('fastSaveAttendanceOut'), isFalse);
    expect(src.contains('auto clockout admin logout'), isFalse);
    expect(src.contains('tellServer: true, askUnsent: false'), isTrue);
  });

  test('the wipe sends everything (with retries) before signing out', () {
    final src = File('lib/Services/wf_wipe.dart').readAsStringSync();
    final send = src.indexOf('WfOutbox.syncAll()');
    final retry = src.indexOf('tellServer && !askUnsent && i < 2');
    final clear = src.indexOf('WfAuth.clearAll()');
    expect(send, greaterThan(0));
    expect(retry, greaterThan(send));
    expect(clear, greaterThan(retry));
  });
}
