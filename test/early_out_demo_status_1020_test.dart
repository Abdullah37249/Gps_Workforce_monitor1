// §7 earlyOut (D-107 C), §33 demo badge, §16 server reachable from the last 2xx.
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:GPS_Workforce_Monitor/Models/attendanceOut_model.dart';
import 'package:GPS_Workforce_Monitor/Repositories/attendance_out_repository.dart';
import 'package:GPS_Workforce_Monitor/Screens/HomeScreenComponents/early_out_sheet.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_auth.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_company_demo.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_early_out.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_net_monitor.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_net_state.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_refresh.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_shift_clock.dart';
import 'package:GPS_Workforce_Monitor/ui/demo_pill.dart';
import 'package:GPS_Workforce_Monitor/ui/notification_tap.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const cfg = {
    'earlyOutReasons': [
      {'code': 'SICK', 'name': 'Feeling unwell', 'nameAr': 'مريض', 'needsText': false},
      {'code': 'OTHER', 'name': 'Other', 'nameAr': 'أخرى', 'needsText': true},
      {'code': '', 'name': 'bad'},
      'junk',
    ],
    'company': {'earlyOutApprovalMinutes': 30},
  };

  group('§7 earlyOut — pure', () {
    test('reasons from /config; empty or missing → none (no sheet)', () {
      final r = WfEarlyOut.reasons(cfg);
      expect(r.map((e) => e.code), ['SICK', 'OTHER']);
      expect(r[1].needsText, isTrue);
      expect(r[0].label(arabic: true), 'مريض');
      expect(r[0].label(arabic: false), 'Feeling unwell');
      expect(WfEarlyOut.reasons(const {}), isEmpty);
      expect(WfEarlyOut.reasons(const {'earlyOutReasons': []}), isEmpty);
      expect(WfEarlyOut.reasons(null), isEmpty);
      expect(WfEarlyOut.approvalMinutes(cfg), 30);
    });

    test('prod v1.9.0 shape: label / labelAr (device test 21 Oct)', () {
      final r = WfEarlyOut.reasons(const {'earlyOutReasons': [
        {'code': 'personal', 'label': 'Personal / family matter', 'labelAr': null, 'needsText': false},
        {'code': 'other', 'label': 'Other', 'labelAr': 'أخرى', 'needsText': true},
      ]});
      expect(r.map((e) => e.code), ['personal', 'other']);
      expect(r[0].label(arabic: false), 'Personal / family matter');
      expect(r[1].label(arabic: true), 'أخرى');
      expect(r[1].needsText, isTrue);
      expect(WfEarlyOut.approvalMinutes(const {'earlyOutApprovalMinutes': 30}), 30);
    });

    test('minutes early, rounded up; at or after the end = 0', () {
      final end = DateTime(2026, 10, 20, 17);
      expect(WfEarlyOut.minutesEarly(end, DateTime(2026, 10, 20, 16, 15)), 45);
      expect(WfEarlyOut.minutesEarly(end, DateTime(2026, 10, 20, 16, 59, 30)), 1);
      expect(WfEarlyOut.minutesEarly(end, end), 0);
      expect(WfEarlyOut.minutesEarly(end, DateTime(2026, 10, 20, 18)), 0);
      expect(WfEarlyOut.minutesEarly(null, DateTime(2026)), 0);
    });

    test('text rules: required when needsText, ≤ 200', () {
      final r = WfEarlyOut.reasons(cfg);
      expect(WfEarlyOut.textOk(r[0], ''), isTrue);
      expect(WfEarlyOut.textOk(r[1], '  '), isFalse);
      expect(WfEarlyOut.textOk(r[1], 'doctor'), isTrue);
      expect(WfEarlyOut.textOk(r[0], 'x' * 201), isFalse);
    });

    test('body, stored on the row, read back for a later send', () {
      final b = WfEarlyOut.body(minutesEarly: 45, reasonCode: 'SICK', reasonText: ' ');
      expect(b, {'minutesEarly': 45, 'reasonCode': 'SICK', 'reasonText': null});
      final m = AttendanceOutModel(attendance_out_id: 'o1', early_out: jsonEncode(
          WfEarlyOut.body(minutesEarly: 12, reasonCode: 'OTHER', reasonText: 'doctor')));
      final map = m.toMap();
      expect(map['early_out'], isNotNull);
      final back = AttendanceOutModel.fromMap(map);
      final payload = AttendanceOutRepository().buildPayload(back);
      expect(WfEarlyOut.fromStored(payload['early_out']),
          {'minutesEarly': 12, 'reasonCode': 'OTHER', 'reasonText': 'doctor'});
      // a row without one sends none
      expect(AttendanceOutModel(attendance_out_id: 'o2').toMap().containsKey('early_out'), isFalse);
      expect(AttendanceOutRepository().buildPayload(AttendanceOutModel(attendance_out_id: 'o2')).containsKey('early_out'), isFalse);
      expect(WfEarlyOut.fromStored('not json'), isNull);
      expect(WfEarlyOut.fromStored(null), isNull);
    });

    test('reply earlyExit', () {
      final e = WfEarlyOut.exitOf(jsonEncode({'earlyExit': {'id': 'x', 'code': 'SICK', 'minutesEarly': 45, 'status': 'pending', 'needsApproval': true}}));
      expect(e!.pending, isTrue);
      expect(e.minutesEarly, 45);
      expect(WfEarlyOut.exitOf(jsonEncode({'earlyExit': {'status': 'noted'}}))!.pending, isFalse);
      expect(WfEarlyOut.exitOf('{}'), isNull);
      expect(WfEarlyOut.pendingText(), 'Your early leave is waiting for your manager');
    });

    test('shift end of the session from /config shifts', () {
      final shifts = [
        {'start': '2026-10-20T04:00:00Z', 'end': '2026-10-20T13:00:00Z'},
      ];
      expect(WfShiftClock.shiftEndFor(DateTime.utc(2026, 10, 20, 4, 5), shifts), DateTime.utc(2026, 10, 20, 13));
      expect(WfShiftClock.shiftEndFor(DateTime.utc(2026, 10, 20, 14), shifts), isNull);   // overtime: none
    });

    test('inbox early_exit_* → attendance (refresh + My month)', () {
      for (final ev in ['early_exit_approved', 'early_exit_rejected']) {
        expect(inboxRoute(ev, null), 'attendance');
        expect(WfRefresh.topicOfNotice(ev, null), 'attendance');
      }
    });
  });

  group('§7 earlyOut — sheet at 320 dp, text 1.3', () {
    Future<Map<String, dynamic>?> Function() open(WidgetTester tester) {
      Map<String, dynamic>? result;
      return () async {
        tester.view.physicalSize = const Size(320, 640);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        var done = false;
        await tester.pumpWidget(MaterialApp(
          builder: (c, child) => MediaQuery(
              data: MediaQuery.of(c).copyWith(textScaler: const TextScaler.linear(1.3)), child: child!),
          home: Builder(builder: (c) => Scaffold(body: Center(child: ElevatedButton(
            onPressed: () async {
              result = await EarlyOutSheet.show(c, minutesEarly: 45, reasons: WfEarlyOut.reasons(cfg), approvalMinutes: 30);
              done = true;
            },
            child: const Text('go'),
          )))),
        ));
        await tester.tap(find.text('go'));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(find.text('You are leaving 45 min early'), findsOneWidget);
        return done ? result : null;
      };
    }

    testWidgets('cancel → null (no clock-out)', (tester) async {
      await open(tester)();
      await tester.ensureVisible(find.byKey(const ValueKey('early_out_cancel')));
      await tester.tap(find.byKey(const ValueKey('early_out_cancel')));
      await tester.pumpAndSettle();
      expect(find.text('You are leaving 45 min early'), findsNothing);
    });

    testWidgets('needsText reason needs a note; then returns the block', (tester) async {
      Map<String, dynamic>? got;
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(MaterialApp(
        builder: (c, child) => MediaQuery(
            data: MediaQuery.of(c).copyWith(textScaler: const TextScaler.linear(1.3)), child: child!),
        home: Builder(builder: (c) => Scaffold(body: Center(child: ElevatedButton(
          onPressed: () async => got = await EarlyOutSheet.show(c, minutesEarly: 45, reasons: WfEarlyOut.reasons(cfg)),
          child: const Text('go'),
        )))),
      ));
      await tester.tap(find.text('go'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await tester.tap(find.byKey(const ValueKey('early_out_OTHER')));
      await tester.pump();
      await tester.ensureVisible(find.byKey(const ValueKey('early_out_go')));
      await tester.tap(find.byKey(const ValueKey('early_out_go')));
      await tester.pumpAndSettle();
      expect(got, isNull);   // disabled without the note
      await tester.enterText(find.byKey(const ValueKey('early_out_text')), 'doctor');
      await tester.pump();
      await tester.ensureVisible(find.byKey(const ValueKey('early_out_go')));
      await tester.tap(find.byKey(const ValueKey('early_out_go')));
      await tester.pumpAndSettle();
      expect(got, {'minutesEarly': 45, 'reasonCode': 'OTHER', 'reasonText': 'doctor'});
      expect(tester.takeException(), isNull);
    });
  });

  group('§33 demo badge', () {
    setUp(() => SharedPreferences.setMockInitialValues({}));

    test('company.demo from replies / config; stored', () async {
      expect(WfCompanyDemo.demoOf({'demo': true}), isTrue);
      expect(WfCompanyDemo.demoOf({'demo': false}), isFalse);
      expect(WfCompanyDemo.demoOf({'name': 'x'}), isNull);
      expect(WfCompanyDemo.demoOf(null), isNull);
      expect(WfSignInReply.fromJson({'company': {'code': 'a', 'demo': true}}).demo, isTrue);
      expect(WfSignInReply.fromJson({'company': {'code': 'a'}}).demo, isNull);
      await WfCompanyDemo.note({'demo': true});
      expect((await SharedPreferences.getInstance()).getBool(WfCompanyDemo.kDemo), isTrue);
      await WfCompanyDemo.note({'name': 'no flag'});   // unchanged
      expect(WfCompanyDemo.isDemo.value, isTrue);
      await WfCompanyDemo.set(false);
      expect(await WfCompanyDemo.load(), isFalse);
    });

    testWidgets('pill only for a demo company', (tester) async {
      await tester.pumpWidget(const MaterialApp(home: Scaffold(body: Row(children: [DemoPill(demo: true), DemoPill(demo: false)]))));
      expect(find.text('DEMO'), findsOneWidget);
      await WfCompanyDemo.set(false);
      await tester.pumpWidget(const MaterialApp(home: Scaffold(body: DemoPill())));
      expect(find.text('DEMO'), findsNothing);
      WfCompanyDemo.isDemo.value = true;
      await tester.pump();
      expect(find.text('DEMO'), findsOneWidget);
      WfCompanyDemo.isDemo.value = false;
    });
  });

  group('§16 server reachable from the last 2xx', () {
    setUp(WfNetMonitor.resetForTest);

    test('2xx marks reachable; 4xx changes nothing; failures make it unreachable', () {
      expect(WfNetMonitor.answeredOk(200), isTrue);
      expect(WfNetMonitor.answeredOk(204), isTrue);
      expect(WfNetMonitor.answeredOk(304), isTrue);
      expect(WfNetMonitor.answeredOk(404), isFalse);
      WfNetMonitor.feedForTest({'transport': 'wifi', 'validated': true, 'wifiLevel': 4, 'at': 'a'});
      WfNetMonitor.noteRequest(error: const SocketException('timeout'));
      WfNetMonitor.noteRequest(error: const SocketException('timeout'));
      expect(WfNetMonitor.view.value.state.kind, NetKind.serverUnreachable);
      WfNetMonitor.noteRequest(status: 404);
      expect(WfNetMonitor.view.value.state.kind, NetKind.serverUnreachable);
      expect(WfNetMonitor.lastServerOkAt.value, isNull);
      WfNetMonitor.noteRequest(status: 200);   // e.g. the /heartbeat
      expect(WfNetMonitor.view.value.state.kind, isNot(NetKind.serverUnreachable));
      expect(WfNetMonitor.lastServerOkAt.value, isNotNull);
    });
  });

  test('early-out amount: minutes under an hour, else hours and minutes', () {
    expect(earlyOutAmount(45), '45 min');
    expect(earlyOutAmount(149), '2 h 29 m');
    expect(earlyOutAmount(120), '2 h');
  });
}
