// Contract (15 Oct): inbox event routing, heartbeat stateMismatch notice, voice-note extension.
import 'package:flutter_test/flutter_test.dart';
import 'package:GPS_Workforce_Monitor/ui/notification_tap.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_recovery.dart';
import 'package:GPS_Workforce_Monitor/Screens/Tasks/chat_thread_screen.dart';

void main() {
  group('inboxRoute', () {
    test('events', () {
      const m = {
        'payslip_ready': 'payslip', 'salary_paid': 'payslip',
        'overtime_approved': 'attendance', 'overtime_rejected': 'attendance',
        'attendance_corrected': 'attendance', 'attendance_correction_rejected': 'attendance',
        'shift_changed': 'shift', 'allocation_added': 'home', 'allocation_ended': 'home',
        'visit_planned': 'schedule', 'visit_changed': 'schedule', 'visit_cancelled': 'schedule',
        'fleet_vehicle_assigned': 'fleet', 'fleet_vehicle_unassigned': 'fleet',
        'fleet_checked_out': 'fleet', 'fleet_defect_fixed': 'fleet',
        'fo_visit_cancelled': 'fo_visits', 'fo_beat_assigned': 'fo_plan', 'fo_beat_ended': 'fo_plan',
        'crm_deal_assigned': 'crm_deal', 'crm_deal_reassigned': 'crm_deal',
        'crm_quote_accepted': 'crm_quotation', 'crm_quote_rejected': 'crm_quotation',
        'crm_target_set': 'crm_target',
        'phone_authorized': 'message', 'phone_rejected': 'message', 'phone_revoked': 'message',
      };
      m.forEach((e, r) => expect(inboxRoute(e, null), r, reason: e));
    });
    test('refType fallback and unknown', () {
      expect(inboxRoute('x', 'payslip'), 'payslip');
      expect(inboxRoute(null, 'work_order'), 'fleet');
      expect(inboxRoute('approved', 'leave_request'), isNull);
      expect(inboxRoute('something_new', 'whatever'), isNull);
      expect(inboxRoute(null, null), isNull);
    });
    test('config reload keys', () {
      expect(kInboxRoutesReloadConfig, containsAll(['shift', 'home', 'fleet']));
    });
  });

  group('stateMismatchNotice', () {
    test('server out, phone in', () {
      expect(stateMismatchNotice({'serverClockedIn': false, 'reason': 'auto_clock_out'}, phoneClockedIn: true),
          'The server shows you clocked out — open Attendance to check');   // 22 Oct: codes never shown
    });
    test('server in, phone out', () {
      expect(stateMismatchNotice({'serverClockedIn': true}, phoneClockedIn: false), contains('clocked in'));
    });
    test('agree / missing / bad', () {
      expect(stateMismatchNotice({'serverClockedIn': true}, phoneClockedIn: true), isNull);
      expect(stateMismatchNotice(null, phoneClockedIn: true), isNull);
      expect(stateMismatchNotice({'serverClockedIn': 'no'}, phoneClockedIn: true), isNull);
    });
  });

  group('voiceNoteExtension', () {
    test('sniffs bytes over metadata', () {
      expect(voiceNoteExtension([0, 0, 0, 0x20, ...'ftypM4A '.codeUnits], mime: 'audio/aac'), '.m4a');
      expect(voiceNoteExtension([0xFF, 0xF1, 0x50, 0x80], mime: 'audio/mp4'), '.aac');
      expect(voiceNoteExtension([...'OggS'.codeUnits, 0]), '.ogg');
    });
    test('falls back to message type, then m4a', () {
      expect(voiceNoteExtension([1, 2, 3], mime: 'audio/aac'), '.aac');
      expect(voiceNoteExtension([1, 2, 3], fileName: 'v.ogg'), '.ogg');
      expect(voiceNoteExtension(const []), '.m4a');
    });
  });
}
