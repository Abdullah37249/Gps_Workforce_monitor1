import 'package:flutter_test/flutter_test.dart';
import 'package:GPS_Workforce_Monitor/Screens/HomeScreenComponents/app_bottom_navbar.dart';

void main() {
  test('Live sits right after Home', () {
    expect(AppBottomNavBarLabels.liveSecond(['Home', 'Requests', 'Schedule', 'Live'], (t) => t == 'Live'),
        ['Home', 'Live', 'Requests', 'Schedule']);
    expect(AppBottomNavBarLabels.liveSecond(['Home', 'Requests'], (t) => t == 'Live'), ['Home', 'Requests']);
  });
}
