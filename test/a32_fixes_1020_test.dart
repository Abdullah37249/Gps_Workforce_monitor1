// prod test (20 Oct, A32): records from before a server switch are never sent; while the
// admin-set password must be changed requests are held on the phone.
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_api.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_server_switch.dart';

void main() {
  test('only records made after the switch are sendable', () {
    final since = DateTime.utc(2026, 10, 20, 9);
    expect(WfServerSwitch.sendable(DateTime.utc(2026, 10, 17), since), isFalse);
    expect(WfServerSwitch.sendable(DateTime.utc(2026, 10, 20, 9, 1), since), isTrue);
    expect(WfServerSwitch.sendable(DateTime.utc(2026, 10, 17), null), isTrue);   // no switch happened
  });

  test('password change pending → local hold (a hold code, never a refusal)', () async {
    SharedPreferences.setMockInitialValues({'wf_must_change_password': true});
    expect(await WfApi.passwordChangePending(), isTrue);
    final r = WfApi.passwordHoldResponse();
    expect(r.statusCode, 409);
    expect(WfApi.holdCodes, contains((jsonDecode(r.body) as Map)['code']));
    SharedPreferences.setMockInitialValues({});
    expect(await WfApi.passwordChangePending(), isFalse);
  });
}
