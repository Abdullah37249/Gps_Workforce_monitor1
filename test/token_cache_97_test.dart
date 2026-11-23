// Build 97 (23 Nov phone test, DCODE): every call read the sign-in values from the secure store,
// one read at a time — a call waited 2–6 s before it was sent. They are now read at most once per
// 10 s in each isolate; writes and deletes drop the copy; the renewal reads them fresh.
import 'package:GPS_Workforce_Monitor/Services/wf_auth.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_renewal.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final store = <String, String>{};
  var reads = 0;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    store.clear();
    reads = 0;
    WfAuth.dropHotForTest();
    messenger.setMockMethodCallHandler(const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'), (c) async {
      final a = (c.arguments as Map?) ?? {};
      switch (c.method) {
        case 'read':
          reads++;
          await Future<void>.delayed(const Duration(milliseconds: 5));
          return store[a['key']];
        case 'write':
          store[a['key'] as String] = a['value'] as String;
          return null;
        case 'delete':
          store.remove(a['key']);
          return null;
        case 'readAll':
          return Map<String, String>.from(store);
        case 'deleteAll':
          store.clear();
          return null;
        case 'containsKey':
          return store.containsKey(a['key']);
      }
      return null;
    });
  });

  test('twenty calls at once read the token from the store once', () async {
    store['wf_token'] = 'A';
    final r = await Future.wait([for (var i = 0; i < 20; i++) WfAuth.token()]);
    expect(r.toSet(), {'A'});
    expect(reads, 1);
    expect(await WfAuth.token(), 'A');
    expect(reads, 1);   // still the kept copy
  });

  test('a token saved here is read again (never the old copy)', () async {
    store['wf_token'] = 'A';
    expect(await WfAuth.token(), 'A');
    await WfAuth.saveToken('B');
    expect(await WfAuth.token(), 'B');
    await WfAuth.clearToken();
    expect(await WfAuth.token(), isNull);
  });

  test('the other isolate renewed: the kept copy may lag, a fresh read sees it and is kept', () async {
    store['wf_token'] = 'A';
    expect(await WfAuth.token(), 'A');
    store['wf_token'] = 'B';   // written by the shift service
    expect(await WfAuth.token(), 'A');
    expect(await WfAuth.token(fresh: true), 'B');
    expect(await WfAuth.token(), 'B');
  });

  test('renewal fields: kept for calls; renewal token written / deleted here drops the copy', () async {
    store[WfRenewal.kRenewalToken] = 'R1';
    expect(await WfRenewal.renewalToken(), 'R1');
    expect(await WfRenewal.renewalToken(), 'R1');
    expect(reads, 1);
    await WfAuth.secureWrite(WfRenewal.kRenewalToken, 'R2');
    expect(await WfRenewal.renewalToken(), 'R2');
    await WfAuth.secureDelete(WfRenewal.kRenewalToken);
    expect(await WfRenewal.renewalToken(), isNull);
    store[WfRenewal.kRenewalToken] = 'R3';   // the other isolate
    expect(await WfRenewal.renewalToken(fresh: true), 'R3');
  });

  test('other secure values (the renewal lock, database keys) are always read from the store', () async {
    store[WfRenewal.kLock] = 'x|1';
    expect(await WfAuth.secureRead(WfRenewal.kLock), 'x|1');
    store[WfRenewal.kLock] = 'y|2';
    expect(await WfAuth.secureRead(WfRenewal.kLock), 'y|2');
  });

  test('a read that started before a write does not keep the old value', () async {
    store['wf_token'] = 'A';
    final f = WfAuth.token();   // on its way
    await WfAuth.saveToken('B');
    await f;
    expect(await WfAuth.token(), 'B');
  });
}
