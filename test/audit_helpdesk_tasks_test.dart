import 'package:flutter_test/flutter_test.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_helpdesk.dart';

void main() {
  test('GPS failure never shows raw exception text', () {
    final a = WfHelpDesk.noFixReason(Exception('LocationServiceDisabledException: PlatformException(x)'));
    expect(a, 'Location not available — turn on GPS and try again.');
    expect(a.contains('Exception'), isFalse);
    expect(WfHelpDesk.noFixReason(null), 'Location not available — turn on GPS and try again.');
    expect(WfHelpDesk.noFixReason('PermissionDeniedException'), contains('permission'));
  });
}
