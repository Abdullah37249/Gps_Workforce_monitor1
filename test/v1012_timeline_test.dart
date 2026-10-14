// v10.12 (MOBILE_API §18.16): My timeline — parsing, gaps, notes.
import 'package:flutter_test/flutter_test.dart';
import 'package:GPS_Workforce_Monitor/Screens/my_timeline_screen.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_timeline.dart';

void main() {
  final day = TimelineDay.parse({
    'day': '2026-10-14',
    'rows': [
      {'id': 'p1', 'kind': 'period', 'at': '2026-10-14T09:00:00.000Z', 'endedAt': '2026-10-14T09:40:00.000Z',
       'category': 'network', 'label': 'Offline', 'confidence': 'verified', 'why': 'No signal', 'severity': 'medium',
       'minutes': 40, 'note': null},
      {'id': 'e1', 'kind': 'event', 'at': '2026-10-14T08:00:00.000Z', 'endedAt': null, 'category': 'app',
       'label': 'App started', 'confidence': 'verified', 'why': '', 'severity': 'info', 'minutes': null, 'note': null},
      {'id': 'g1', 'kind': 'event', 'at': '2026-10-14T10:00:00.000Z', 'endedAt': '2026-10-14T10:20:00.000Z',
       'category': 'location', 'label': 'GPS gap', 'confidence': 'unverified', 'why': '', 'severity': 'low', 'minutes': 20,
       'note': {'id': 'n1', 'status': 'pending', 'text': 'basement', 'decisionNote': null, 'decidedBy': null}},
      {'id': 'g2', 'kind': 'event', 'at': '2026-10-14T11:00:00.000Z', 'endedAt': '2026-10-14T11:15:00.000Z',
       'category': 'location', 'label': 'GPS gap', 'confidence': 'estimated', 'why': '', 'severity': 'low', 'minutes': 15,
       'note': {'id': 'n2', 'status': 'rejected', 'text': 'x y z', 'decisionNote': 'Please say where', 'decidedBy': 'm'}},
    ],
    'summary': {'dutyMinutes': 480, 'onlineMinutes': 440, 'gpsCoveragePct': 91.6},
  });

  test('rows sorted by time; summary read', () {
    expect(day.rows.map((r) => r.id).toList(), ['e1', 'p1', 'g1', 'g2']);
    expect(day.dutyMinutes, 480);
    expect(day.gpsCoveragePct, 91.6);
  });

  test('gaps can be explained; a waiting note cannot be repeated; a rejected one can', () {
    final byId = {for (final r in day.rows) r.id: r};
    expect(byId['e1']!.canExplain, isFalse);
    expect(byId['p1']!.canExplain, isTrue);
    expect(byId['g1']!.canExplain, isFalse);
    expect(byId['g2']!.canExplain, isTrue);
    expect(timelineNoteStatus(byId['g2']!.note!), 'Explanation not accepted');
  });

  test('no duty time → summary null', () {
    expect(TimelineDay.parse({'day': '2026-10-13', 'rows': [], 'summary': null}).summary, isNull);
  });

  test('refusal messages', () {
    expect(WfTimeline.refusedText(409, 'NOTE_PENDING'), contains('already waiting'));
    expect(WfTimeline.refusedText(409, 'TOO_OLD'), contains('31 days'));
    expect(WfTimeline.refusedText(400, ''), contains('3 characters'));
  });

  test('minutes and dates', () {
    expect(timelineMinutes(12), '12 min');
    expect(timelineMinutes(65), '1 h 05 min');
    expect(WfTimeline.dayOf(DateTime(2026, 3, 7)), '2026-03-07');
  });
}
