// Engine step 2 (owner "start renewal", 14 Nov): background sign-in renewal (MOBILE_API §37).
import 'package:flutter_test/flutter_test.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_renewal.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_auth_state.dart';

void main() {
  group('reply pair', () {
    test('sign-in / renew reply with renewal fields → pair', () {
      final p = WfRenewal.pairOf({
        'token': 'acc', 'renewalToken': 'wfr_x_y',
        'accessExpiresAt': '2026-11-14T20:00:00.000Z', 'renewalExpiresAt': '2027-01-13T08:00:00.000Z',
      })!;
      expect(p.token, 'acc');
      expect(p.renewalToken, 'wfr_x_y');
      expect(p.accessExpiresAt, DateTime.utc(2026, 11, 14, 20));
    });
    test('reply without renewalToken (older server / no opt-in) → none, today\'s long token kept', () {
      expect(WfRenewal.pairOf({'token': 'acc'}), isNull);
      expect(WfRenewal.pairOf(null), isNull);
      expect(WfRenewal.pairOf({'token': '', 'renewalToken': 'r'}), isNull);
    });
  });

  group('when to renew', () {
    final now = DateTime.utc(2026, 11, 14, 12);
    test('under 1 h left → renew early', () {
      expect(WfRenewal.dueEarly(now.add(const Duration(minutes: 59)), now), isTrue);
      expect(WfRenewal.dueEarly(now.subtract(const Duration(minutes: 5)), now), isTrue);   // already expired
    });
    test('more than 1 h left or expiry unknown → not yet', () {
      expect(WfRenewal.dueEarly(now.add(const Duration(hours: 2)), now), isFalse);
      expect(WfRenewal.dueEarly(null, now), isFalse);
    });
  });

  group('renew answers', () {
    test('200 → renewed', () => expect(WfRenewal.outcomeOf(200, ''), RenewOutcome.renewed));
    test('every §37.5 refusal → refused (sign in again; never a clock-out)', () {
      for (final c in ['RENEWAL_INVALID', 'RENEWAL_EXPIRED', 'RENEWAL_REUSED', 'SIGNED_IN_ELSEWHERE', 'DEVICE_REVOKED',
        'PASSWORD_RESET', 'TRIAL_ENDED', 'TOKEN_EXPIRED', 'TOKEN_REVOKED', 'APP_ACCESS_OFF']) {
        expect(WfRenewal.outcomeOf(401, c), RenewOutcome.refused, reason: c);
      }
      for (final c in ['EMPLOYEE_INACTIVE', 'APP_ACCESS_OFF', 'TENANT_DEACTIVATED']) {
        expect(WfRenewal.outcomeOf(403, c), RenewOutcome.refused, reason: c);
      }
    });
    test('no network / 5xx / 429 / proxy page → failed: keep everything, try later (never a sign-out)', () {
      expect(WfRenewal.outcomeOf(0, ''), RenewOutcome.failed);
      expect(WfRenewal.outcomeOf(500, ''), RenewOutcome.failed);
      expect(WfRenewal.outcomeOf(502, ''), RenewOutcome.failed);
      expect(WfRenewal.outcomeOf(429, 'RATE_LIMITED'), RenewOutcome.failed);
      expect(WfRenewal.outcomeOf(401, 'SOMETHING_ELSE'), RenewOutcome.failed);
    });
    test('refused renewal codes end the session through the existing sign-in screen', () {
      for (final c in ['RENEWAL_INVALID', 'RENEWAL_EXPIRED', 'RENEWAL_REUSED', 'TRIAL_ENDED']) {
        expect(WfAuthState.sessionEnded.contains(c), isTrue, reason: c);
      }
      expect(WfAuthState.sessionEnded.contains('ACCESS_EXPIRED'), isFalse);   // renewed, never a sign-out
    });
  });

  group('back-off', () {
    test('30 s, 1 min, 2 min … at most 15 min; Retry-After wins', () {
      expect(WfRenewal.backoff(1), const Duration(seconds: 30));
      expect(WfRenewal.backoff(2), const Duration(seconds: 60));
      expect(WfRenewal.backoff(3), const Duration(seconds: 120));
      expect(WfRenewal.backoff(20), const Duration(minutes: 15));
      expect(WfRenewal.backoff(1, retryAfterSec: 90), const Duration(seconds: 90));
    });
  });

  group('lock between the app\'s engines', () {
    final now = DateTime.fromMillisecondsSinceEpoch(1000000);
    test('held until its time; free after; free when absent or unreadable', () {
      expect(WfRenewal.lockHeld('a|1000500', now), isTrue);
      expect(WfRenewal.lockHeld('a|999999', now), isFalse);
      expect(WfRenewal.lockHeld(null, now), isFalse);
      expect(WfRenewal.lockHeld('garbage', now), isFalse);
    });
  });
}
