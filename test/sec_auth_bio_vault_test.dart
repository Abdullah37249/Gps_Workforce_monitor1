// owner (19 Oct, MASVS auth): fingerprint sign-in keeps ONLY the vault blob (no readable password);
// migration of the earlier '1' opt-in; native error codes → what the app does.
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_saved_login.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final store = <String, String>{};
  final vaultCalls = <String>[];
  String? vaultError;   // next encrypt / decrypt fails with this native code

  setUp(() {
    store.clear();
    vaultCalls.clear();
    vaultError = null;
    messenger.setMockMethodCallHandler(const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'), (c) async {
      final a = (c.arguments as Map?) ?? {};
      switch (c.method) {
        case 'read':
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
    messenger.setMockMethodCallHandler(WfBioVault.channel, (c) async {
      vaultCalls.add(c.method);
      final a = (c.arguments as Map?) ?? {};
      switch (c.method) {
        case 'available':
          return 'ok';
        case 'delete':
          return true;
        case 'encrypt':
          if (vaultError != null) throw PlatformException(code: vaultError!);
          return 'BLOB(${a['text']})';
        case 'decrypt':
          if (vaultError != null) throw PlatformException(code: vaultError!);
          final b = a['blob'] as String;
          return b.substring(5, b.length - 1);
      }
      return null;
    });
  });

  test('native error codes map to app decisions', () {
    expect(WfBioVault.errorFor(null), WfBioError.none);
    expect(WfBioVault.errorFor('CANCELLED'), WfBioError.cancelled);
    expect(WfBioVault.errorFor('LOCKOUT'), WfBioError.lockout);
    expect(WfBioVault.errorFor('LOCKOUT_PERMANENT'), WfBioError.lockoutPermanent);
    expect(WfBioVault.errorFor('KEY_INVALIDATED'), WfBioError.invalidated);
    expect(WfBioVault.errorFor('BAD_BLOB'), WfBioError.invalidated);
    expect(WfBioVault.errorFor('NOT_AVAILABLE'), WfBioError.unavailable);
    expect(WfBioVault.errorFor('NO_ACTIVITY'), WfBioError.unavailable);
    expect(WfBioVault.errorFor('WHATEVER'), WfBioError.failed);
    // only a dead key turns fingerprint sign-in off; cancel / lockout keep it
    expect(WfBioVault.turnsOff(WfBioError.invalidated), isTrue);
    for (final e in [WfBioError.cancelled, WfBioError.lockout, WfBioError.lockoutPermanent, WfBioError.unavailable, WfBioError.failed]) {
      expect(WfBioVault.turnsOff(e), isFalse);
    }
    for (final e in WfBioError.values) {
      final m = WfBioVault.messageFor(e, 'Fingerprint');
      expect(m.isEmpty, e == WfBioError.none);
      expect(m.toLowerCase(), isNot(contains('error')));
    }
  });

  test('enrolment keeps only the blob — never a readable password', () async {
    await WfSavedLogin.save('EMP-0001', 'secret');
    expect(store['wf_saved_password'], 'secret');   // plain "Remember password" (owner feature) unchanged
    expect(await WfSavedLogin.enrollFromSaved('Confirm'), WfBioError.none);
    expect(store.containsKey('wf_saved_password'), isFalse);
    expect(store.values.any((v) => v == 'secret'), isFalse);
    expect(store['wf_saved_bio_blob'], 'BLOB(secret)');
    expect(await WfSavedLogin.biometricOn(), isTrue);
    expect(await WfSavedLogin.passwordFor('EMP-0001'), isNull);
    expect(await WfSavedLogin.hasPasswordFor('emp-0001'), isTrue);
    // a later password sign-in (box ticked) does not write a readable copy next to the vault
    await WfSavedLogin.save('EMP-0001', 'secret');
    expect(store.containsKey('wf_saved_password'), isFalse);
    final r = await WfSavedLogin.unlockPassword('EMP-0001', 'Sign in');
    expect(r.error, WfBioError.none);
    expect(r.password, 'secret');
  });

  test('cancelled enrolment keeps the plain remembered password and leaves fingerprint off', () async {
    await WfSavedLogin.save('EMP-0001', 'secret');
    vaultError = 'CANCELLED';
    expect(await WfSavedLogin.enrollFromSaved('Confirm'), WfBioError.cancelled);
    expect(await WfSavedLogin.biometricOn(), isFalse);
    expect(await WfSavedLogin.passwordFor('EMP-0001'), 'secret');
  });

  test('no remembered password: the side menu cannot enrol', () async {
    expect(await WfSavedLogin.enrollFromSaved('Confirm'), WfBioError.noPassword);
    expect(vaultCalls, isNot(contains('encrypt')));
  });

  test('migration: the old "1" with a readable password → fingerprint off, offered again', () async {
    store['wf_saved_code'] = 'EMP-0001';
    store['wf_saved_password'] = 'secret';
    store['wf_saved_biometric'] = '1';
    store['wf_saved_bio_asked'] = '1';
    expect(await WfSavedLogin.biometricOn(), isFalse);
    expect(store.containsKey('wf_saved_biometric'), isFalse);
    expect(store.containsKey('wf_saved_bio_asked'), isFalse);   // the next password sign-in asks again
    expect(await WfSavedLogin.passwordFor('EMP-0001'), 'secret');   // still the plain remembered one
    expect(vaultCalls, isNot(contains('decrypt')));
  });

  test('new fingerprint enrolled (key invalidated) → vault removed, offered again', () async {
    await WfSavedLogin.save('EMP-0001', 'secret');
    await WfSavedLogin.enrollFromSaved('Confirm');
    store['wf_saved_bio_asked'] = '1';
    vaultError = 'KEY_INVALIDATED';
    final r = await WfSavedLogin.unlockPassword('EMP-0001', 'Sign in');
    expect(r.error, WfBioError.invalidated);
    expect(r.password, isNull);
    expect(await WfSavedLogin.biometricOn(), isFalse);
    expect(store.containsKey('wf_saved_bio_blob'), isFalse);
    expect(store.containsKey('wf_saved_bio_asked'), isFalse);
    expect(vaultCalls, contains('delete'));
  });

  test('cancel / lockout keep fingerprint sign-in', () async {
    await WfSavedLogin.save('EMP-0001', 'secret');
    await WfSavedLogin.enrollFromSaved('Confirm');
    for (final code in ['CANCELLED', 'LOCKOUT', 'LOCKOUT_PERMANENT']) {
      vaultError = code;
      final r = await WfSavedLogin.unlockPassword('EMP-0001', 'Sign in');
      expect(r.password, isNull);
      expect(await WfSavedLogin.biometricOn(), isTrue, reason: code);
    }
  });

  test('another employee code or forget() removes the vault', () async {
    await WfSavedLogin.save('EMP-0001', 'secret');
    await WfSavedLogin.enrollFromSaved('Confirm');
    expect((await WfSavedLogin.unlockPassword('EMP-0002', 'Sign in')).error, WfBioError.noPassword);
    await WfSavedLogin.save('EMP-0002', 'other');
    expect(store.containsKey('wf_saved_bio_blob'), isFalse);
    expect(await WfSavedLogin.biometricOn(), isFalse);
    await WfSavedLogin.enrollFromSaved('Confirm');
    await WfSavedLogin.forget();
    expect(store.keys.where((k) => k.startsWith('wf_saved_') && k != 'wf_saved_bio_asked'), isEmpty);
  });

  test('no vault on this phone (channel missing) → unavailable, never a crash', () async {
    messenger.setMockMethodCallHandler(WfBioVault.channel, null);
    expect(await WfBioVault.available(), isFalse);
    expect((await WfBioVault.decrypt('x', 'r')).error, WfBioError.unavailable);
    await WfBioVault.delete();
  });
}
