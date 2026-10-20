// push audit (20 Oct): the pure parts of the Work-Force push contract.
import 'package:flutter_test/flutter_test.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_push.dart';
import 'package:GPS_Workforce_Monitor/ui/notification_tap.dart';

Map<String, dynamic> msg(String type, {String emp = '42', String v = '1', String? payload}) =>
    {'v': v, 'type': type, 'id': 'c1', 'employeeId': emp, 'at': '2026-10-20T10:00:00Z', if (payload != null) 'payload': payload};

void main() {
  test('v1 for me parses with a string payload', () {
    final m = WfPush.parse(msg('refresh', payload: '{"topics":["shift"]}'), '42')!;
    expect(m.type, 'REFRESH');
    expect(m.id, 'c1');
    expect(m.payload['topics'], ['shift']);
  });
  test('another employee, unknown version or no identity is ignored', () {
    expect(WfPush.parse(msg('SIGN_OUT', emp: '7'), '42'), isNull);
    expect(WfPush.parse(msg('SIGN_OUT', v: '2'), '42'), isNull);
    expect(WfPush.parse(msg('SIGN_OUT'), null), isNull);
    expect(WfPush.parse(msg('SIGN_OUT'), ''), isNull);
  });
  test('a broken payload still gives the command', () {
    final m = WfPush.parse(msg('SYNC_NOW', payload: '{oops'), '42')!;
    expect(m.payload, isEmpty);
  });
  test('every command of the contract is known', () {
    for (final t in ['SIGN_OUT', 'SIGNED_IN_ELSEWHERE', 'WIPE', 'SESSION_CLOSED', 'SYNC_NOW', 'RELOAD_CONFIG', 'SEND_LOGS', 'UPDATE_APP', 'REFRESH']) {
      expect(WfPush.commands.contains(t), isTrue, reason: t);
    }
    expect(WfPush.commands.contains('NOTIFY'), isFalse);
  });
  test('NOTIFY with no title and no body is not shown', () {
    expect(WfPush.shows({}), isFalse);
    expect(WfPush.shows({'title': ' ', 'body': ''}), isFalse);
    expect(WfPush.shows({'body': 'Leave approved'}), isTrue);
  });
  test('the NOTIFY tap payload opens the inbox', () {
    expect(notificationRoute('${WfPush.payloadPrefix}9'), 'inbox');
    expect(notificationRoute('${WfPush.payloadPrefix}'), 'inbox');
  });
}
