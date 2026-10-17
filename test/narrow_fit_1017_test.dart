// Owner (17 Oct): "UX/UI should be dynamic, it should auto fit in all types of phones" — the shared
// pieces are laid out at 300 dp wide with text 1.3×; any overflow fails the test.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:GPS_Workforce_Monitor/ui/app_ui.dart';

Future<void> _narrow(WidgetTester tester, Widget child) async {
  tester.view.physicalSize = const Size(300 * 3, 900 * 3);
  tester.view.devicePixelRatio = 3;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(MaterialApp(
    home: MediaQuery(
      data: const MediaQueryData(size: Size(300, 900), textScaler: TextScaler.linear(1.3)),
      child: Scaffold(body: SingleChildScrollView(padding: const EdgeInsets.all(16), child: child)),
    ),
  ));
  await tester.pump();
  expect(tester.takeException(), isNull);
}

void main() {
  testWidgets('AppInfoBanner with a long action fits 300 dp at 1.3× text', (tester) async {
    await _narrow(
      tester,
      AppInfoBanner(
        icon: Icons.forum_rounded,
        message: 'Comments stay on the task record. For quick back-and-forth, use the task chat — comments are not copied there.',
        actionLabel: 'Discuss in task chat',
        onAction: () {},
      ),
    );
    expect(find.text('Discuss in task chat'), findsOneWidget);
  });

  testWidgets('AppGrid rows grow with their text at 300 dp and 1.3× text', (tester) async {
    await _narrow(
      tester,
      AppGrid(columns: 3, spacing: 6, children: [
        for (final t in ['TimeKeeper', 'Help desk', 'Field Ops', 'Breaks', 'A much longer label that wraps'])
          Column(mainAxisSize: MainAxisSize.min, children: [
            const Icon(Icons.apps, size: 40),
            Text(t, textAlign: TextAlign.center),
          ]),
      ]),
    );
  });
}
