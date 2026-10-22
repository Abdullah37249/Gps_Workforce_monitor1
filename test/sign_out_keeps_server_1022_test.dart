import 'package:flutter_test/flutter_test.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_server_switch.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_wipe.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_server.dart';

// 22 Oct (iPhone test): sign-out → sign-in → restart wiped the new sign-in as "another server's".
void main() {
  test('a sign-out keeps the saved server', () {
    expect(WfWipe.keepKeys.contains(WfServerSwitch.kHost), isTrue);
  });

  test('signed in again after a sign-out: the next start is not a server change', () {
    // what a sign-out leaves: company code (hasData) + the kept host
    expect(WfServerSwitch.changed(saved: WfServer.host, hasData: true, current: WfServer.host), isFalse);
    // the old bug: host removed, data kept → read as the dev server's data
    expect(WfServerSwitch.changed(saved: null, hasData: true, current: WfServer.host),
        WfServer.host != WfServerSwitch.legacyHost);
  });
}
