// D-147 (email sign-in): the reply fields read in one place, the old-ID path (company code
// PK-PUN-SKT-MX01 + old id "1" kept as typed), the new error texts, the one-time email notice,
// and old-app punches matched on employee id AND company.
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:GPS_Workforce_Monitor/Screens/code_screen.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_auth.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_errors.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_login_email_notice.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_saved_login.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_server_switch.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_session_end.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_wipe.dart';

TextEditingValue _type(TextInputFormatter f, String text) =>
    f.formatEditUpdate(TextEditingValue.empty, TextEditingValue(text: text, selection: TextSelection.collapsed(offset: text.length)));

void main() {
  group('sign-in body', () {
    test('email body: trimmed, lower-case, no company / employee code', () {
      final b = WfSignInReply.body(email: '  Ali.Khan@Metax.COM ', password: ' p w ');
      expect(b, {'email': 'ali.khan@metax.com', 'password': ' p w '});
    });
    test('old body during the legacy window', () {
      final b = WfSignInReply.body(companyCode: ' pk-pun-skt-mx01 ', employeeCode: ' 1 ', password: 'x');
      expect(b, {'companyCode': 'PK-PUN-SKT-MX01', 'employeeCode': '1', 'password': 'x'});
    });
  });

  group('reply fields', () {
    test('company, employee code and loginEmail', () {
      final r = WfSignInReply.fromJson({
        'token': 't',
        'company': {'code': 'metax1', 'id': 42, 'name': 'Metax'},
        'employee': {'id': 7, 'code': 'EMP-0007'},
        'loginEmail': 'A@B.com',
      });
      expect(r.companyCode, 'METAX1');
      expect(r.companyId, '42');
      expect(r.companyName, 'Metax');
      expect(r.employeeCode, 'EMP-0007');
      expect(r.loginEmail, 'a@b.com');
      expect(r.emailMissing, isFalse);
    });
    test('old body: emailMissing, missing fields are null', () {
      final r = WfSignInReply.fromJson({'emailMissing': true, 'employee': {'id': 1}});
      expect(r.emailMissing, isTrue);
      expect(r.companyCode, isNull);
      expect(r.loginEmail, isNull);
      expect(WfSignInReply.fromJson(null).companyCode, isNull);
    });
    test('/config employee.loginEmail', () {
      expect(WfSignInReply.loginEmailOfConfig({'employee': {'loginEmail': 'X@Y.com'}}), 'x@y.com');
      expect(WfSignInReply.loginEmailOfConfig({'employee': {}}), isNull);
      expect(WfSignInReply.loginEmailOfConfig(null), isNull);
    });
  });

  group('error texts (never the raw server text)', () {
    test('new codes have their own words', () {
      for (final c in ['EMAIL_INCORRECT', 'PASSWORD_INCORRECT', 'LEGACY_ID_USED', 'LEGACY_ID_EXPIRED', 'EMAIL_MISSING']) {
        expect(WfErrors.serverTexts[c], isNotNull, reason: c);
        expect(WfSignInReply.messageFor(c, {'message': 'ORA-00001 raw'}), isNot(contains('ORA')));
      }
    });
    test('attemptsLeft and emailHint are added', () {
      expect(WfSignInReply.messageFor('PASSWORD_INCORRECT', {'attemptsLeft': 2}), 'Wrong password. 2 tries left.');
      expect(WfSignInReply.messageFor('PASSWORD_INCORRECT', {'attemptsLeft': 1}), endsWith('1 try left.'));
      expect(WfSignInReply.messageFor('PASSWORD_INCORRECT', {}), 'Wrong password.');
      expect(WfSignInReply.messageFor('LEGACY_ID_USED', {'emailHint': 'a***@example.com'}), contains('a***@example.com'));
      expect(WfSignInReply.messageFor('LEGACY_ID_USED', {'newEmployeeCode': 'EMP-0001'}), isNot(contains('EMP-0001')));
    });
    test('other codes keep the existing handling', () {
      expect(WfSignInReply.messageFor('DEVICE_NOT_AUTHORIZED', {}), isNull);
      // review: codes with their own sign-in handling are not taken over
      for (final c in ['APP_ACCESS_OFF', 'APP_UPDATE_REQUIRED', 'HTTP_429', 'ACCOUNT_FROZEN']) {
        expect(WfSignInReply.messageFor(c, {}), isNull);
      }
    });
    test('push SIGN_OUT {reason: LEGACY_WINDOW_ENDED}', () {
      expect(WfSessionEnd.messageOf({'reason': 'LEGACY_WINDOW_ENDED'}), contains('sign in with your email'));
    });
  });

  group('email field', () {
    test('normalized and checked', () {
      expect(WfSavedLogin.normalizeEmail('  A@B.Com '), 'a@b.com');
      expect(WfSavedLogin.looksLikeEmail(' a@b.com '), isTrue);
      expect(WfSavedLogin.looksLikeEmail('EMP-0007'), isFalse);
      expect(WfSavedLogin.looksLikeEmail('a@b'), isFalse);
      expect(WfSavedLogin.looksLikeEmail('a b@c.com'), isFalse);
    });
  });

  group('old-ID path: PK-PUN-SKT-MX01 + 1', () {
    test('company code: hyphens kept, upper-case, no length cut', () {
      expect(_type(CompanyCodeFormatter(), 'pk-pun-skt-mx01').text, 'PK-PUN-SKT-MX01');
      expect(_type(CompanyCodeFormatter(), 'PK-PUN-SKT-MX02').text, 'PK-PUN-SKT-MX02');
      const long = 'PK-PUN-SKT-MX01-ABCDEFGHIJKLMN';   // 30 characters
      expect(_type(CompanyCodeFormatter(), long).text, long);
    });
    test('old employee id: 1–6 digits unchanged', () {
      for (final id in ['1', '2', '42', '4711', '123456']) {
        expect(_type(EmployeeCodeFormatter('EMP'), id).text, id);
        expect(EmployeeCodeFormatter.normalize(id, 'EMP', 4, oldId: true), id);
      }
      expect(EmployeeCodeFormatter.normalize(' 4711 ', 'EMP', 4, oldId: true), '4711');
      // the new codes still work on the same field
      expect(EmployeeCodeFormatter.normalize('emp-7', 'EMP', 4, oldId: true), 'EMP-0007');
      // outside the old-ID path nothing changed
      expect(EmployeeCodeFormatter.normalize('4711', 'EMP', 4), 'EMP-4711');
    });
  });

  test('email notice after an old-ID sign-in', () {
    expect(WfLoginEmailNotice.text(email: 'x@y.com'), 'From now on, sign in with x@y.com');
    expect(WfLoginEmailNotice.text(missing: true),
        'Your company has not added your email yet. Please contact your admin.');
    expect(WfLoginEmailNotice.text(), '');
  });

  group('kept old-app punches: same employee AND same company', () {
    test('sameCompany', () {
      expect(WfServerSwitch.sameCompany('PK-PUN-SKT-MX01', [null, ' pk-pun-skt-mx01 ']), isTrue);
      expect(WfServerSwitch.sameCompany('PK-PUN-SKT-MX01', ['PK-PUN-SKT-MX02']), isFalse);
      expect(WfServerSwitch.sameCompany(null, ['PK-PUN-SKT-MX01']), isFalse);
      expect(WfServerSwitch.sameCompany('', ['']), isFalse);
    });
    test('employee 1 of MX02 never gets employee 1 of MX01', () {
      expect(WfWipe.shouldSendKept(keptEmp: '1', keptCompany: 'PK-PUN-SKT-MX01', legacyId: '1',
          companies: ['PK-PUN-SKT-MX01', 'METAX1']), isTrue);
      expect(WfWipe.shouldSendKept(keptEmp: '1', keptCompany: 'PK-PUN-SKT-MX01', legacyId: '1',
          companies: ['PK-PUN-SKT-MX02', 'METAX2']), isFalse);
      expect(WfWipe.shouldSendKept(keptEmp: '1', keptCompany: 'PK-PUN-SKT-MX01', legacyId: '2',
          companies: ['PK-PUN-SKT-MX01']), isFalse);
      // no kept company code → deleted, not sent
      expect(WfWipe.shouldSendKept(keptEmp: '1', keptCompany: null, legacyId: '1', companies: ['PK-PUN-SKT-MX01']), isFalse);
    });
  });

  group('login email added later', () {
    test('old-ID sign-in without email waits for the admin; with email it does not', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      await WfLoginEmailNotice.note(prefs, const WfSignInReply(emailMissing: true));
      expect(prefs.getString(WfLoginEmailNotice.kAwaiting), '1');
      await WfLoginEmailNotice.note(prefs, const WfSignInReply(loginEmail: 'ali@x.com'));
      expect(prefs.getString(WfLoginEmailNotice.kAwaiting), isNull);
    });
  });
}
