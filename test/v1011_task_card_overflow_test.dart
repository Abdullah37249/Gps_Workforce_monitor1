// v10.11 (run 1 TK2): a task card at "Larger" text on a narrow phone has no overflow.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:GPS_Workforce_Monitor/Screens/Tasks/task_widgets.dart';

void main() {
  testWidgets('In progress · Overdue card at 1.5x text, 320 px wide', (tester) async {
    tester.view.physicalSize = const Size(320, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      home: MediaQuery(
        data: const MediaQueryData(size: Size(320, 900), textScaler: TextScaler.linear(1.5)),
        child: Scaffold(
          body: ListView(padding: const EdgeInsets.all(16), children: [
            TaskCard(task: const {
              'code': 'TSK-00009', 'priority': 'urgent', 'status': 'in_progress', 'overdue': true,
              'title': 'Do it ASAP', 'due_local': '2026-10-01T17:00', 'is_group': true, 'subtask_total': 3, 'subtask_done': 1,
              'my_assignment': {'status': 'done'}, 'assignees': [],
            }, onTap: () {}),
          ]),
        ),
      ),
    ));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.textContaining('Overdue'), findsWidgets);
  });
}
