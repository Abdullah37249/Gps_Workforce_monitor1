import 'package:flutter_test/flutter_test.dart';
import 'package:GPS_Workforce_Monitor/Screens/HelpDesk/hd_ticket_screen.dart';

void main() {
  test('message origin labels', () {
    expect(hdMessageVia({'via': 'email'}), 'by e-mail');
    expect(hdMessageVia({'via': 'automation'}), 'by an automation rule');
    expect(hdMessageVia({'via': 'app', 'email_status': 'sent'}), 'e-mailed to the customer');
    expect(hdMessageVia({'via': 'app', 'email_status': 'failed'}), 'e-mail to the customer failed');
    expect(hdMessageVia({'via': 'app'}), isNull);
  });
}
