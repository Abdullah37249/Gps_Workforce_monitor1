// MOBILE_API §30 (16 Oct): receipts, the eight sync states, /setup replies.
import 'package:flutter_test/flutter_test.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_setup.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_sync.dart';

void main() {
  group('receipts', () {
    test('points: stored / duplicate leave, refused listed, missing kept', () {
      final rows = [for (var i = 1; i <= 6; i++) {'id': i, 'seq': 100 + i}];
      final r = WfSync.pointsReceipt(rows,
          '{"receipt":{"stored":[[101,102]],"duplicate":[[103,103]],"refused":[{"seq":104,"code":"ACCOUNT_FROZEN"}]}}');
      expect(r.done.map((e) => e['seq']), [101, 102, 103]);
      expect(r.refused.single.code, 'ACCOUNT_FROZEN');
      expect(r.keep.map((e) => e['seq']), [105, 106]);
    });
    test('points: an older server without a receipt takes everything', () {
      final r = WfSync.pointsReceipt([{'id': 1, 'seq': 1}], '{"lastSeq":1}');
      expect(r.done.length, 1);
      expect(r.keep, isEmpty);
    });
    test('clock receipt', () {
      expect(WfSync.clockReceipt('{"receipt":{"clientRef":"a","status":"refused","code":"NO_SHIFT"}}').code, 'NO_SHIFT');
      expect(WfSync.clockReceipt('{"id":"x"}').status, '');
    });
  });

  group('eight states', () {
    SyncView d({String phone = '', String? setup, bool online = true, int pending = 0, Map<String, dynamic>? server, int unseen = 0}) =>
        WfSync.decide(phone: phone, setupFailed: setup, online: online, pending: pending, server: server, unseenRefused: unseen);
    test('order', () {
      expect(d(phone: 'signed_out_elsewhere', online: false).state, 'signed_out_elsewhere');
      expect(d(phone: 'update_required').state, 'update_required');
      expect(d(setup: 'Location allowed all the time').text, 'Finish set-up: Location allowed all the time');
      expect(d(online: false, pending: 3, server: {'lastFullSyncAt': null}).text, 'Offline — 3 records waiting');
      expect(d(server: {'state': 'rules_outdated'}).state, 'rules_outdated');
      expect(d(pending: 2, server: {'state': 'synced'}).text, 'Sending 2 records…');
      expect(d(server: {'state': 'refused_items', 'refused': [{}]}).text, '1 record not accepted — tap to see why');
      expect(d(server: {'state': 'synced'}).text, 'All sent');
      expect(d(server: {'state': 'sending', 'pending': 1}).text, 'Nothing waiting on this phone');
    });
    test('never synced without the server', () {
      expect(d().state, 'unknown');
      expect(d(server: {'state': 'unknown'}).state, 'unknown');
    });
  });

  test('pending body uses the five agreed keys', () {
    expect(WfSync.pendingBody({'points': 4, 'other': 2}),
        {'attendance': 0, 'events': 0, 'points': 4, 'files': 0, 'requests': 2});
  });

  test('/setup reply', () {
    final r = WfSetup.parse('{"ready":false,"checks":[{"key":"notifications","ok":false,"required":false,"text":"N","fix":"f"},'
        '{"key":"location","ok":false,"required":true,"text":"Location allowed all the time","fix":"Allow"}]}')!;
    expect(r.ready, isFalse);
    expect(r.firstFailed!.key, 'location');
    expect(WfSetup.locationValue(always: false, whileUsing: true), 'while_using');
  });
}
