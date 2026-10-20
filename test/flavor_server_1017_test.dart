// Owner (17 Oct): dev / prod split — the server comes from the build flavour; production is the
// default; a prod build can never point at the development server; a phone that moves to another
// server forgets the old one's data and sends it nothing.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:GPS_Workforce_Monitor/constants.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_pacing.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_server.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_server_switch.dart';

void main() {
  test('the flavour chooses the server; production is the default', () {
    expect(WfServer.hostFor('dev'), 'workforce.metaxperts.net');
    expect(WfServer.hostFor('prod'), 'gps.metaxperts.net');
    expect(WfServer.hostFor(null), 'gps.metaxperts.net');
    expect(WfServer.hostFor(''), 'gps.metaxperts.net');
    expect(WfServer.hostFor('Dev'), 'gps.metaxperts.net');   // only the exact dev flavour
  });

  test('a build without a flavour (tests, a forgotten flag) talks to production', () {
    expect(WfServer.host, WfServer.prodHost);
    expect(WfServer.mobile, 'https://gps.metaxperts.net/api/v1/mobile');
    expect(WfServer.isDevelopment, isFalse);
  });

  test('production never resolves to the development host (same rule as the Gradle check)', () {
    expect(WfServer.prodHost, isNot(WfServer.devHost));
    expect(WfServer.prodHost, isNot('workforce.metaxperts.net'));
    final src = File('lib/Services/wf_server.dart').readAsStringSync();
    expect(RegExp(r"appFlavor\s*==\s*'dev'\s*\?\s*devHost\s*:\s*prodHost").hasMatch(src), isTrue);
    expect(src.contains('String.fromEnvironment'), isFalse, reason: 'no build flag can override the server');
  });

  test('every flavour has its build files', () {
    final g = File('android/app/build.gradle').readAsStringSync();
    expect(g.contains('applicationIdSuffix ".dev"'), isTrue);
    expect(g.contains('applicationId "com.metaxperts.GPS_Workforce_Monitor"'), isTrue);   // the store ID never changes
    expect(g.contains('checkProdServer'), isTrue);
    expect(File('android/app/src/prod/google-services.json').readAsStringSync(), contains('"com.metaxperts.GPS_Workforce_Monitor"'));
    expect(File('android/app/google-services.json').existsSync(), isFalse, reason: 'a shared file would be used by dev too');
  });

  test('the Mobile API address can only point at the app\'s own server', () {
    final now = DateTime(2026, 10, 17);
    const own = 'https://gps.metaxperts.net/api/v1/mobile';
    expect(apiBase(builtIn: own, apiUrl: 'https://workforce.metaxperts.net/api/v1/mobile', failingSince: null, now: now), own);
    expect(apiBase(builtIn: own, apiUrl: 'https://evil.example.com/api', failingSince: null, now: now), own);
    expect(apiBase(builtIn: own, apiUrl: 'https://gps.metaxperts.net/api/v2/mobile/', failingSince: null, now: now),
        'https://gps.metaxperts.net/api/v2/mobile');
    expect(apiBase(builtIn: own, apiUrl: '', failingSince: null, now: now), own);
  });

  test('server switch: data from another server (or a build before the split) is forgotten', () {
    // builds before the split all talked to the dev host and saved none
    expect(WfServerSwitch.changed(saved: null, hasData: true, current: 'gps.metaxperts.net'), isTrue);
    expect(WfServerSwitch.changed(saved: null, hasData: true, current: 'workforce.metaxperts.net'), isFalse);
    expect(WfServerSwitch.changed(saved: null, hasData: false, current: 'gps.metaxperts.net'), isFalse);   // new install
    expect(WfServerSwitch.changed(saved: 'gps.metaxperts.net', hasData: true, current: 'gps.metaxperts.net'), isFalse);
    expect(WfServerSwitch.changed(saved: 'workforce.metaxperts.net', hasData: true, current: 'gps.metaxperts.net'), isTrue);
  });

  test('until cleared nothing is signed: the token is withheld in every process', () async {
    SharedPreferences.setMockInitialValues({prefCompanyCode: 'METAX1', WfServerSwitch.kHost: 'workforce.metaxperts.net'});
    expect(await WfServerSwitch.blocked(), isTrue);
    await WfServerSwitch.settle();
    expect(await WfServerSwitch.blocked(), isFalse);
    final p = await SharedPreferences.getInstance();
    expect(p.getString(WfServerSwitch.kHost), WfServer.host);
  });

  test('the wipe for a new server sends nothing (no sync, no sign-out call)', () {
    final src = File('lib/Services/wf_wipe.dart').readAsStringSync();
    final start = src.indexOf('static Future<void> forNewServer()');
    final end = src.indexOf('static Future<void> afterSignInOnNewServer');   // 20 Oct: the after-sign-in send is separate
    final body = src.substring(start, end);
    for (final banned in ['syncAll', 'postLogout', 'WfAuth.signOut', 'keepUnsent', 'sendStores']) {
      expect(body.contains(banned), isFalse, reason: banned);
    }
    expect(body.contains('WfAuth.wipeEverything'), isTrue);
    expect(body.contains('WfOutbox.deleteAllStores'), isTrue);
    expect(body.contains('WfReadCache.clear'), isTrue);
  });
}
