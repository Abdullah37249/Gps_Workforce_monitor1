import 'package:flutter_test/flutter_test.dart';
import 'package:GPS_Workforce_Monitor/Screens/SelfService/self_service_ui.dart';
import 'package:GPS_Workforce_Monitor/ui/app_date_fmt.dart';

// Owner, 30 Oct (server 1.24.1): one display format for the whole software.
void main() {
  test('dates: two-digit day, three-letter month', () {
    expect(AppDateFmt.date(DateTime(2026, 10, 1)), '01 Oct 2026');
    expect(AppDateFmt.date(DateTime(2026, 9, 5)), '05 Sep 2026');
    expect(AppDateFmt.dateTime(DateTime(2026, 10, 30, 12, 18, 59)), '30 Oct 2026, 12:18 PM');
  });

  test('money: Rs. for PKR, commas, decimals only for a fraction', () {
    expect(money(1000000, 'PKR'), 'Rs. 1,000,000');
    expect(money('1234.5', 'PKR'), 'Rs. 1,234.50');
    expect(money(-5000, 'PKR'), '-Rs. 5,000');
    expect(money('1250.50', 'AED'), 'AED 1,250.50');
    expect(money(1250.5, 'KWD'), 'KWD 1,250.500');
    expect(money(1250, 'KWD'), 'KWD 1,250');
    expect(money(12500, null), '12,500');
    expect(money(-0.001, 'PKR'), 'Rs. 0');
    expect(money(null, 'PKR'), '–');
  });
}
