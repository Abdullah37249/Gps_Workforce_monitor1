import 'package:flutter_test/flutter_test.dart';
import 'package:GPS_Workforce_Monitor/Screens/HomeScreenComponents/quick_action_rules.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_menu_entitlement.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_my_views.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_sites.dart';

void main() {
  test('quick actions: Tasks only with the module', () {
    expect(QuickActionRules.visible(tasks: false), ['leave', 'break', 'schedule']);
    expect(QuickActionRules.visible(tasks: true), contains('tasks'));
  });

  test('menu entitlement: /config decides, else a remembered 403 hides', () {
    expect(WfMenuEntitlement.shownFrom('surveys', {}), isTrue);
    expect(WfMenuEntitlement.shownFrom('surveys', {}, refused: true), isFalse);
    expect(WfMenuEntitlement.shownFrom('surveys', {'surveys': true}, refused: true), isTrue);
    expect(WfMenuEntitlement.shownFrom('reviews', {'performanceReviews': false}), isFalse);
  });

  test('late days follow the rows', () {
    expect(WfMyViews.lateDays({'late': 0}, [{'lateMinutes': 456}, {'lateMinutes': 0}]), 1);
    expect(WfMyViews.lateDays({'late': 3}, [{'lateMinutes': 5}]), 3);
  });

  test('leaving suggested only outside every site with a good fix', () {
    final site = Site.from({'id': 1, 'name': 'Office', 'shape': {'type': 'circle', 'center': {'lat': 31.5, 'lng': 74.3}, 'radiusM': 100}})!;
    expect(WfSites.suggestLeaving([WfSites.check(site, 31.5, 74.3, accuracyM: 10)]), isFalse);
    expect(WfSites.suggestLeaving([WfSites.check(site, 31.51, 74.3, accuracyM: 10)]), isTrue);
    expect(WfSites.suggestLeaving([WfSites.check(site, 31.51, 74.3, accuracyM: 500)]), isFalse);
    expect(WfSites.suggestLeaving(const []), isFalse);
  });
}
