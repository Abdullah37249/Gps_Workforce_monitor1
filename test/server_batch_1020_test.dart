// Server batch (next release): diagnostics 429 / 400 + heartbeat `unsent`, new inbox events and
// the session-end notices whose text the sign-in screen keeps.
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:GPS_Workforce_Monitor/Screens/Performance/my_reviews_screen.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_diagnostics.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_refresh.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_session_end.dart';
import 'package:GPS_Workforce_Monitor/ui/notification_tap.dart';

void main() {
  final now = DateTime.utc(2026, 10, 20, 12);
  DiagReport report() => DiagReport(at: now, streams: [DiagStream(WfDiagnostics.attendanceStream, 2, now)]);

  group('diagnostics', () {
    tearDown(() {
      WfDiagnostics.debugPost = null;
      WfDiagnostics.debugPostResponse = null;
      WfDiagnostics.debugCollect = null;
    });

    test('Retry-After: seconds or an HTTP date', () {
      expect(WfDiagnostics.retryAfterUntil('120', now), now.add(const Duration(minutes: 2)));
      expect(WfDiagnostics.retryAfterUntil('Tue, 20 Oct 2026 13:00:00 GMT', now), DateTime.utc(2026, 10, 20, 13));
      expect(WfDiagnostics.retryAfterUntil(null, now), isNull);
      expect(WfDiagnostics.retryAfterUntil('soon', now), isNull);
    });

    test('429 RATE_LIMITED: Retry-After stored, try-later text, no post until it passes', () async {
      SharedPreferences.setMockInitialValues({});
      var posts = 0;
      WfDiagnostics.debugPostResponse = (_) async {
        posts++;
        return http.Response('{"code":"RATE_LIMITED"}', 429, headers: {'retry-after': '600'});
      };
      expect(await WfDiagnostics.upload(report()), DiagSendResult.tooSoon);
      expect(WfDiagnostics.sendText(DiagSendResult.tooSoon), WfDiagnostics.tooSoonText);
      final p = await SharedPreferences.getInstance();
      expect(DateTime.parse(p.getString(WfDiagnostics.kRetryAfterUntil)!).isAfter(DateTime.now()), isTrue);
      expect(await WfDiagnostics.upload(report()), DiagSendResult.tooSoon);
      expect(posts, 1);
    });

    test('400 → the quiet "couldn\'t send"', () async {
      SharedPreferences.setMockInitialValues({});
      WfDiagnostics.debugPostResponse = (_) async => http.Response('{"code":"VALIDATION"}', 400);
      expect(await WfDiagnostics.upload(report()), DiagSendResult.notNow);
    });

    test('heartbeat unsent: counts + oldest times, at most once per 15 min', () async {
      SharedPreferences.setMockInitialValues({});
      WfDiagnostics.debugCollect = () async => report();
      final u = await WfDiagnostics.heartbeatUnsent(now);
      expect(u!.keys.toSet(), {'clock', 'points', 'events', 'files', 'requests'});
      expect(u['clock'], {'count': 2, 'oldestAt': now.toIso8601String()});
      expect(await WfDiagnostics.heartbeatUnsent(now.add(const Duration(minutes: 14))), isNull);
      expect(await WfDiagnostics.heartbeatUnsent(now.add(const Duration(minutes: 15))), isNotNull);
    });
  });

  group('inbox events', () {
    test('routes', () {
      expect(inboxRoute('crm_activity_assigned', 'crm_activity'), 'crm_activity');
      expect(inboxRoute('new_one', 'crm_activity'), 'crm_activity');
      expect(inboxRoute('fo_beat_changed', 'fo_beat'), 'fo_plan');
      expect(inboxRoute('fo_beat_ended', null), 'fo_plan');
      expect(inboxRoute('performance_review_opened', 'performance_review'), 'review');
      expect(inboxRoute('performance_review_published', 'performance_review'), 'review');
      for (final e in ['account_deactivated', 'app_access_off', 'password_reset_by_admin', 'phone_revoked']) {
        expect(inboxRoute(e, 'employee'), 'message');
      }
      expect(inboxRoute('something_new', 'something'), isNull);   // generic inbox item
    });

    test('refresh topics', () {
      expect(WfRefresh.topicOfNotice('crm_activity_assigned', 'crm_activity'), 'crm');
      expect(WfRefresh.topicOfNotice('fo_beat_changed', 'fo_beat'), 'fieldops');
      expect(WfRefresh.topicOfNotice('fo_beat_ended', 'fo_beat'), 'fieldops');
      expect(WfRefresh.topicOfNotice('something_new', 'something'), isNull);
    });

    test('review notice text for a review that cannot be loaded', () {
      expect(ReviewDetailScreen.noticeText({'title': 'Review published', 'body': 'Your Q3 review is ready'}),
          'Review published\n\nYour Q3 review is ready');
      expect(ReviewDetailScreen.noticeText({'title': null, 'body': ' '}), isNull);
      expect(ReviewDetailScreen.noticeText(null), isNull);
    });
  });

  group('session-end notices', () {
    const body = 'Your account was deactivated by HR on 20 Oct.';

    test('the notice text survives the SIGN_OUT and a later 401', () async {
      SharedPreferences.setMockInitialValues({});
      await WfSessionEnd.noteNotice('account_deactivated', body);
      expect(await WfSessionEnd.keptMessage(), body);
      // SIGN_OUT with the server's clock-out (D-132): the shift sentence is added
      await WfSessionEnd.note({'reason': 'admin_signout', 'clockOut': true, 'closedAt': '2026-10-20T10:42:00Z'}, code: 'SIGN_OUT');
      final m = (await WfSessionEnd.keptMessage())!;
      expect(m, startsWith(body));
      expect(m, contains('Your company ended your shift'));
      // a later plain 401 never replaces it
      await WfSessionEnd.note(const {'code': 'TOKEN_INVALID'}, code: 'TOKEN_INVALID');
      expect(await WfSessionEnd.keptMessage(), m);
      final p = await SharedPreferences.getInstance();
      expect((jsonDecode(p.getString(WfSessionEnd.kInfo)!) as Map)['clockOut'], isTrue);
    });

    test('each event, also when the SIGN_OUT came first', () async {
      for (final e in WfSessionEnd.noticeReasons.keys) {
        SharedPreferences.setMockInitialValues({});
        await WfSessionEnd.note(const {'reason': 'admin_signout'}, code: 'SIGN_OUT');
        await WfSessionEnd.noteNotice(e, 'Text of $e');
        expect(await WfSessionEnd.keptMessage(), 'Text of $e');
      }
    });

    test('other events / empty body / stale notices are not kept', () {
      expect(WfSessionEnd.withNotice(null, 'leave_approved', 'x', now), isNull);
      expect(WfSessionEnd.withNotice(null, 'phone_revoked', ' ', now), isNull);
      final kept = WfSessionEnd.withNotice(null, 'phone_revoked', body, now)!;
      expect(WfSessionEnd.merged(kept, const {'reason': 'device_revoked'}, now: now.add(const Duration(minutes: 5)))['message'], body);
      expect(WfSessionEnd.merged(kept, const {'reason': 'device_revoked'}, now: now.add(const Duration(hours: 2)))['message'],
          isNot(body));
    });
  });
}
