// Build 97 (23 Nov phone test): a screen opened from a hub (NavGuard.to with a Widget variable) had
// the route "/Widget" — UI_STUCK reports said "on /Widget" and every such screen shared its
// "Last updated" ages. The route is now named after the screen.
import 'dart:async';

import 'package:GPS_Workforce_Monitor/ui/nav_guard.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';

void main() {
  testWidgets('NavGuard.to with a Widget variable: "/FoAddShopScreen", not "/Widget"', (tester) async {
    await tester.pumpWidget(GetMaterialApp(home: const Scaffold(body: SizedBox())));
    const Widget screen = Scaffold(body: Text('add shop'));
    expect(NavGuard.to(() => screen, key: 'FoAddShopScreen'), isNotNull);
    await tester.pumpAndSettle();
    expect(Get.currentRoute, '/FoAddShopScreen');
    expect(find.text('add shop'), findsOneWidget);
    // a second tap while it is on top opens nothing (the guard compares the same name)
    expect(NavGuard.to(() => screen, key: 'FoAddShopScreen'), isNull);
    Get.back<void>();
    await tester.pumpAndSettle();
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 700)));   // the guard uses the real clock
    expect(NavGuard.to(() => screen, key: 'FoAddShopScreen'), isNotNull);
    await tester.pumpAndSettle();
    expect(Get.currentRoute, '/FoAddShopScreen');
  });

  testWidgets('without a key: the screen class names the route', (tester) async {
    await tester.pumpWidget(GetMaterialApp(home: const Scaffold(body: SizedBox())));
    unawaited(NavGuard.to(() => const _MyVisits()));
    await tester.pumpAndSettle();
    expect(Get.currentRoute, '/_MyVisits');
  });
}

class _MyVisits extends StatelessWidget {
  const _MyVisits();
  @override
  Widget build(BuildContext context) => const Scaffold(body: Text('visits'));
}
