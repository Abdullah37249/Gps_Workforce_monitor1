// prod (20 Oct): METAX1 had exactly 5 tabs → no "More" → Field Operations (More-only) never showed.
import 'package:flutter_test/flutter_test.dart';
import 'package:GPS_Workforce_Monitor/Screens/HomeScreenComponents/app_bottom_navbar.dart';

void main() {
  test('More appears for more than 5 tabs, or when a More-only module is on', () {
    expect(AppBottomNavBarLabels.needsMore(5, extraModules: false), isFalse);
    expect(AppBottomNavBarLabels.needsMore(5, extraModules: true), isTrue);    // Field Ops on, 5 tabs
    expect(AppBottomNavBarLabels.needsMore(4, extraModules: true), isTrue);
    expect(AppBottomNavBarLabels.needsMore(6, extraModules: false), isTrue);
  });
}
