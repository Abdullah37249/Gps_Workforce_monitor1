// D-182 (owner 13/14 Nov, MOBILE_API §38): "Clock-In After Shift End While Absent During Shift".
import 'package:flutter_test/flutter_test.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_overtime_rules.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_my_views.dart';

void main() {
  final n = DateTime.utc(2026, 11, 14, 14, 0);   // 7:00 PM PKT
  group('/config afterShift decides the clock-in after the shift end (works offline)', () {
    test('allowed → clock-in OK (overtime, needs approval)', () {
      final r = WfOvertimeRules.afterShiftRefusal({'allowed': true, 'windowEndsAt': '2026-11-14T20:00:00Z'}, n)!;
      expect(r.allowed, isTrue);
    });
    test('not allowed → refused with the server\'s own message', () {
      final r = WfOvertimeRules.afterShiftRefusal({'allowed': false, 'code': 'AFTER_SHIFT_NOT_ALLOWED',
        'message': 'Clock-in after shift end is not allowed for you. Please contact your admin.'}, n)!;
      expect(r.allowed, isFalse);
      expect(r.refusal!.message, 'Clock-in after shift end is not allowed for you. Please contact your admin.');
    });
    test('"overtime starts at 6:30 PM" blocks before, allows from that time (offline too)', () {
      final b = {'allowed': false, 'code': 'OVERTIME_NOT_STARTED', 'overtimeStartsAt': '2026-11-14T13:30:00Z',
        'message': 'Your overtime starts at 6:30 PM. Clock-in after shift end will be allowed from 6:30 PM.'};
      expect(WfOvertimeRules.afterShiftRefusal(b, DateTime.utc(2026, 11, 14, 13, 0))!.allowed, isFalse);
      expect(WfOvertimeRules.afterShiftRefusal(b, n)!.allowed, isTrue);
    });
    test('after windowEndsAt, or no block (days without shift hours) → the older rules decide', () {
      expect(WfOvertimeRules.afterShiftRefusal({'allowed': false, 'windowEndsAt': '2026-11-14T13:00:00Z'}, n), isNull);
      expect(WfOvertimeRules.afterShiftRefusal(null, n), isNull);
    });
    test('no message → plain fallback by code', () {
      final r = WfOvertimeRules.afterShiftRefusal({'allowed': false, 'code': 'OVERTIME_LIMIT_USED'}, n)!;
      expect(r.refusal!.message, contains('overtime limit'));
    });
  });

  group('clock-in reply note', () {
    test('afterShift overtime → the server\'s note, else the default', () {
      expect(WfOvertimeRules.afterShiftNoteOf({'afterShift': {'overtime': true, 'note': 'Overtime session — paid only after approval.'}}),
          'Overtime session — paid only after approval.');
      expect(WfOvertimeRules.afterShiftNoteOf({'afterShift': {'overtime': true}}), WfOvertimeRules.afterShiftDefault);
    });
    test('ordinary clock-in → no note', () {
      expect(WfOvertimeRules.afterShiftNoteOf({'sessionId': 'x'}), isNull);
      expect(WfOvertimeRules.afterShiftNoteOf(null), isNull);
    });
  });

  group('day overtime decision in plain words', () {
    test('pending / approved / rejected', () {
      expect(WfMyViews.overtimeWords('pending', null), ' · waiting for approval');
      expect(WfMyViews.overtimeWords('approved', 45), startsWith(' · approved '));
      expect(WfMyViews.overtimeWords('approved', 0), ' · approved');
      expect(WfMyViews.overtimeWords('rejected', null), ' · not approved');
      expect(WfMyViews.overtimeWords(null, null), '');
    });
  });
}
