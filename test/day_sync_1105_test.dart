// Work-Force Dev 5 Nov (MOBILE_API §18.12.1): a day changed by records sent after the shift end.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_day_status.dart';
import 'package:GPS_Workforce_Monitor/ui/app_ui.dart';
import 'package:GPS_Workforce_Monitor/ui/day_sync_note.dart';

void main() {
  final delayed = {'status': 'present', 'sync': {'state': 'delayed', 'label': 'Sync delayed', 'originalStatus': 'absent', 'receivedAt': '2026-11-05 18:40'}};

  test('delayed: label as sent, the old status, when it arrived', () {
    final s = daySync(delayed)!;
    expect(s.label, 'Sync delayed');
    expect(s.showsOriginal, isTrue);
    expect(s.receivedLine, 'Received on 05 Nov 2026, 18:40');
    expect(daySyncText(delayed), 'Sync delayed (was Absent) · Received on 05 Nov 2026, 18:40');
  });
  test('review / after_limit / accepted / kept: the server label; no struck status', () {
    for (final st in ['review', 'after_limit', 'accepted', 'kept']) {
      final d = {'status': 'absent', 'sync': {'state': st, 'label': 'L-$st', 'originalStatus': 'absent', 'receivedAt': null}};
      expect(daySync(d)!.label, 'L-$st');
      expect(daySync(d)!.showsOriginal, isFalse);
      expect(daySyncText(d), 'L-$st');
    }
  });
  test('no label sent → the contract words; unknown state without label → nothing', () {
    expect(daySync({'sync': {'state': 'after_limit'}})!.label, 'Synced after the permitted threshold');
    expect(daySync({'sync': {'state': 'x'}}), isNull);
  });
  test('old server (no sync), null or a bad shape → nothing', () {
    expect(daySync({'status': 'present'}), isNull);
    expect(daySync({'sync': null}), isNull);
    expect(daySync({'sync': 'delayed'}), isNull);
    expect(daySyncText({'status': 'absent'}), isNull);
  });
  test('unparsable receivedAt is shown as sent', () {
    expect(daySync({'sync': {'state': 'delayed', 'receivedAt': 'today'}})!.receivedLine, 'Received on today');
  });

  testWidgets('320 px, 1.3x text: the note in a day card fits', (tester) async {
    tester.view.physicalSize = const Size(320, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      home: MediaQuery(
        data: const MediaQueryData(size: Size(320, 900), textScaler: TextScaler.linear(1.3)),
        child: Scaffold(body: ListView(padding: const EdgeInsets.all(16), children: [
          AppCard(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            const Text('Wed, 5 Nov'),
            DaySyncNote(day: delayed, currentStatus: 'Present'),
            DaySyncNote(day: const {'sync': {'state': 'review', 'label': 'Sync delayed · needs HR review', 'receivedAt': '2026-11-06 09:05'}}, currentStatus: 'Absent'),
          ])),
        ])),
      ),
    ));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('Sync delayed · needs HR review'), findsOneWidget);
  });
}
