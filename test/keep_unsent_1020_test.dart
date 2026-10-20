// Owner (20 Oct): an old-store-app phone keeps its unsent punches at the switch to the new server;
// they go out only when the SAME employee signs in again.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_server_switch.dart';

void main() {
  test('kept only for an old-app install (no saved host) with data', () {
    expect(WfServerSwitch.keepOldRecords(saved: null, hasData: true), isTrue);
    expect(WfServerSwitch.keepOldRecords(saved: '', hasData: true), isTrue);
    expect(WfServerSwitch.keepOldRecords(saved: 'workforce.metaxperts.net', hasData: true), isFalse);   // dev ↔ prod: wiped
    expect(WfServerSwitch.keepOldRecords(saved: null, hasData: false), isFalse);
  });

  test('sent only for the same employee', () {
    expect(WfServerSwitch.sameEmployee('EMP-0001', 'emp-0001'), isTrue);
    expect(WfServerSwitch.sameEmployee('EMP-0001', 'EMP-0002'), isFalse);
    expect(WfServerSwitch.sameEmployee('', 'EMP-0001'), isFalse);
    expect(WfServerSwitch.sameEmployee(null, 'EMP-0001'), isFalse);
    // old store app id "1" vs the server's legacyEmpId "1" (EMP-code differs)
    expect(WfServerSwitch.sameEmployee('1', '1'), isTrue);
    expect(WfServerSwitch.sameEmployee('1', null), isFalse);
    expect(WfServerSwitch.sameEmployee('1', 'EMP-0001'), isFalse);
  });

  test('the switch wipe keeps the databases and their key when kept', () {
    final src = File('lib/Services/wf_wipe.dart').readAsStringSync();
    final body = src.substring(src.indexOf('static Future<void> forNewServer()'), src.indexOf('static Future<void> afterSignInOnNewServer'));
    expect(body.indexOf('return;   // databases'), lessThan(body.indexOf('deleteDatabase')));
    expect(body.contains('wipeExcept({DBHelper.dbKeyName, WfVault.keyName})'), isTrue);
  });
}
