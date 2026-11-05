// Owner 5 Nov (PLAYB1 Shan Ali): nobody is "Absent" while the shift still runs. Server contract
// (Work-Force Dev, 5 Nov, release after 1.30.0); the old values keep working.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:GPS_Workforce_Monitor/ui/app_ui.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_day_status.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_my_views.dart';
import 'package:GPS_Workforce_Monitor/Screens/side_drawer_screens/attendance_report_rules.dart';

void main() {
  final cameLeft = {'date': '2026-11-05', 'status': 'in_progress', 'flags': ['clocked_out_early', 'offline'], 'workedMinutes': 0};
  final notIn = {'date': '2026-11-05', 'status': 'absent', 'flags': ['not_in_yet']};

  test('came and clocked out early → "Came · clocked out (N worked)"', () {
    expect(runningDayWords(cameLeft), 'Came · clocked out (0 min worked)');
    expect(runningDayWords({...cameLeft, 'workedMinutes': 85}), 'Came · clocked out (1 h 25 min worked)');
    expect(runningDayHelp(cameLeft), startsWith('Came today but is clocked out'));
  });
  test('no clock-in yet → "Not in yet", never Absent', () {
    expect(runningDayWords(notIn), 'Not in yet');
    expect(runningDayHelp(notIn), startsWith('The shift has not ended'));
  });
  test('team items: state came_left / not_in', () {
    expect(isCameLeft({'state': 'came_left', 'workedMinutes': 12}), isTrue);
    expect(isNotInYet({'state': 'not_in'}), isTrue);
    expect(workedWords(12), '12 min worked');
  });
  test('old server values (before the release) are unchanged', () {
    expect(runningDayWords({'status': 'absent'}), isNull);                         // a real Absent
    expect(runningDayWords({'status': 'in_progress'}), isNull);                    // still clocked in
    expect(runningDayWords({'status': 'in_progress', 'flags': ['early_exit']}), isNull);   // a different flag
    expect(runningDayWords({'status': 'absent', 'flags': 'x'}), isNull);           // bad flags
  });
  test('My Month: a saved earlier day that is "came · clocked out" is not "Missing clock-out"', () {
    final now = DateTime(2026, 11, 6, 9);
    expect(WfMyViews.dayStatus(cameLeft, now), 'in_progress');
    expect(WfMyViews.dayStatus({'date': '2026-11-05', 'status': 'in_progress'}, now), 'missing_punch');
  });
  test('history: today with no punch reads "Not in yet"', () {
    expect(AttendanceReportRules.dayStatus('Absent', isToday: true, hasIn: false, hasOut: false), 'Not in yet');
  });

  testWidgets('320 px, 1.3x text: "Came · clocked out" chip in a day row and the 3-item strip fit', (tester) async {
    tester.view.physicalSize = const Size(320, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      home: MediaQuery(
        data: const MediaQueryData(size: Size(320, 900), textScaler: TextScaler.linear(1.3)),
        child: Scaffold(
          body: ListView(padding: const EdgeInsets.all(16), children: [
            AppCard(child: Row(children: [
              const Expanded(child: Text('Wed, 5 Nov', style: TextStyle(fontWeight: FontWeight.w800))),
              const Flexible(child: FittedBox(fit: BoxFit.scaleDown, alignment: Alignment.centerRight,
                  child: StatusChip(label: 'Came · clocked out', tone: ChipTone.info))),
            ])),
            AppCard(child: Row(children: [
              const CircleAvatar(child: Text('SA')),
              const SizedBox(width: 12),
              Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                const Text('Shan Ali Khan Muhammad'),
                Text('In 11:02 AM · Out 11:02 AM · ${workedWords(0)}'),
              ])),
              const SizedBox(width: 8),
              const Flexible(child: FittedBox(fit: BoxFit.scaleDown, alignment: Alignment.centerRight,
                  child: StatusChip(label: 'Came · clocked out', tone: ChipTone.info))),
            ])),
            const StatStrip(items: [StatItem('2', 'On leave'), StatItem('5', 'Not in yet'), StatItem('0', 'Off'), StatItem('1', 'Came · clocked out')]),
          ]),
        ),
      ),
    ));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });
}
