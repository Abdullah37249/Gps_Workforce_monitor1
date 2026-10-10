// v10.10 (test run 1, G3): Back on Help Desk "Add customer" with typed data asks before closing.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:GPS_Workforce_Monitor/Screens/HelpDesk/hd_customers_screen.dart';

void main() {
  Future<void> open(WidgetTester tester) async {
    await tester.pumpWidget(MaterialApp(
      home: Builder(builder: (c) => Scaffold(body: Center(child: ElevatedButton(
        onPressed: () => Navigator.of(c).push(MaterialPageRoute(builder: (_) => const HdCustomerFormScreen())),
        child: const Text('open'),
      )))),
    ));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
  }

  testWidgets('G3: empty Add customer closes on Back without asking', (tester) async {
    await open(tester);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('Discard what you typed?'), findsNothing);
    expect(find.text('open'), findsOneWidget);
  });

  testWidgets('G3: typed Add customer asks on Back; Keep editing stays, Discard leaves', (tester) async {
    await open(tester);
    await tester.enterText(find.byType(TextField).first, 'Ali Khan');
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('Discard what you typed?'), findsOneWidget);
    await tester.tap(find.text('Keep editing'));
    await tester.pumpAndSettle();
    expect(find.text('Ali Khan'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await tester.tap(find.text('Discard'));
    await tester.pumpAndSettle();
    expect(find.text('open'), findsOneWidget);
  });
}
