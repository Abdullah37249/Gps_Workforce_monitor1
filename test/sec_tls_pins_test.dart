// owner (19 Oct, MASVS network): the certificate pin (lib/Services/wf_tls.dart).
// Pure checks always run; the live checks (real handshakes to our two servers and to www.amazon.com, whose Amazon CA is not pinned — example.com is Cloudflare + SSL.com, now pinned)
// run when the test machine has internet and are skipped quietly otherwise.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_server.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_tls.dart';

Future<bool> _online() async {
  try {
    final r = await InternetAddress.lookup(WfServer.devHost).timeout(const Duration(seconds: 5));
    return r.isNotEmpty;
  } catch (_) {
    return false;
  }
}

/// Status code of a GET to [url] over [client]; throws on a TLS failure.
Future<int> _get(HttpClient client, String url) async {
  final req = await client.getUrl(Uri.parse(url)).timeout(const Duration(seconds: 20));
  final res = await req.close().timeout(const Duration(seconds: 20));
  await res.drain<void>();
  return res.statusCode;
}

void main() {
  group('own hosts', () {
    test('only our two servers are pinned', () {
      expect(WfTls.isOwnHost(WfServer.prodHost), isTrue);
      expect(WfTls.isOwnHost(WfServer.devHost), isTrue);
      expect(WfTls.isOwnHost('GPS.MetaXperts.net'), isTrue);
      expect(WfTls.isOwnHost('gps.metaxperts.net.'), isTrue);
      expect(WfTls.isOwnHost('metaxperts.net'), isFalse);
      expect(WfTls.isOwnHost('www.metaxperts.net'), isFalse);
      expect(WfTls.isOwnHost('gps.metaxperts.net.evil.com'), isFalse);
      expect(WfTls.isOwnHost('evilgps.metaxperts.net'), isFalse);
      expect(WfTls.isOwnHost('www.google.com'), isFalse);
      expect(WfTls.isOwnHost(''), isFalse);
    });
    test('contextFor: pinned only for our hosts', () {
      final fallback = SecurityContext();
      expect(WfTls.contextFor('www.google.com', fallback), same(fallback));
      expect(WfTls.contextFor('www.google.com'), isNull);
    });
  });

  group('expiry + debug escape', () {
    test('pins on before the date, off from it', () {
      expect(WfTls.pinsActive(DateTime.utc(2026, 10, 19), debugBuild: false), isTrue);
      expect(WfTls.pinsActive(DateTime.utc(2027, 6, 29, 23, 59), debugBuild: false), isTrue);
      expect(WfTls.pinsActive(DateTime.utc(2027, 6, 30), debugBuild: false), isFalse);
      expect(WfTls.pinsActive(DateTime.utc(2030, 1, 1), debugBuild: false), isFalse);
    });
    test('WF_NO_PIN only in a debug build', () {
      final now = DateTime.utc(2026, 10, 19);
      expect(WfTls.pinsActive(now, debugBuild: true, noPinDefine: true), isFalse);
      expect(WfTls.pinsActive(now, debugBuild: false, noPinDefine: true), isTrue);
      expect(WfTls.pinsActive(now, debugBuild: true, noPinDefine: false), isTrue);
    });
    test('pin expiry matches network_security_config.xml', () {
      final xml = File('android/app/src/main/res/xml/network_security_config.xml').readAsStringSync();
      expect(xml, contains('expiration="2027-06-30"'));
      expect(WfTls.pinsValidUntil, DateTime.utc(2027, 6, 30));
    });
  });

  group('bundled roots', () {
    test('the Dart constants are byte for byte assets/certs/*.pem', () {
      final files = WfTls.rootFiles.map((n) => File('assets/certs/$n').readAsStringSync()).join();
      expect(WfTls.rootsPem, files);
      expect(Directory('assets/certs').listSync().whereType<File>().where((f) => f.path.endsWith('.pem')).length,
          WfTls.rootFiles.length);
      expect('BEGIN CERTIFICATE'.allMatches(WfTls.rootsPem).length, WfTls.rootFiles.length);
    });
    test('load into a context that trusts nothing else', () {
      expect(WfTls.buildPinnedContext, returnsNormally);
      // each root alone loads too (a broken file would otherwise hide in the bundle)
      for (final n in WfTls.rootFiles) {
        SecurityContext(withTrustedRoots: false)
            .setTrustedCertificatesBytes(utf8.encode(File('assets/certs/$n').readAsStringSync()));
      }
    });
    test('the pinned context is on today', () {
      expect(WfTls.pinnedContext, isNotNull);
      expect(WfTls.contextFor(WfServer.prodHost), same(WfTls.pinnedContext));
    });
  });

  group('live handshakes', () {
    late bool online;
    setUpAll(() async => online = await _online());

    test('our servers pass with ONLY the pinned roots; www.amazon.com is refused', () async {
      if (!online) {
        markTestSkipped('no internet');
        return;
      }
      final pinned = HttpClient(context: WfTls.buildPinnedContext());
      try {
        expect(await _get(pinned, 'https://${WfServer.devHost}/'), greaterThan(0));
        expect(await _get(pinned, 'https://${WfServer.prodHost}/'), greaterThan(0));
        await expectLater(_get(pinned, 'https://www.amazon.com/'), throwsA(isA<HandshakeException>()));
      } finally {
        pinned.close(force: true);
      }
    }, timeout: const Timeout(Duration(seconds: 90)));

    test('the HttpOverrides: our hosts pinned, other hosts keep system trust', () async {
      if (!online) {
        markTestSkipped('no internet');
        return;
      }
      await HttpOverrides.runWithHttpOverrides(() async {
        final c = HttpClient();
        try {
          expect(await _get(c, 'https://${WfServer.devHost}/'), greaterThan(0));
          expect(await _get(c, 'https://${WfServer.prodHost}/'), greaterThan(0));
          expect(await _get(c, 'https://www.amazon.com/'), greaterThan(0));   // system trust, not the pin
        } finally {
          c.close(force: true);
        }
      }, WfPinnedHttpOverrides());
    }, timeout: const Timeout(Duration(seconds: 90)));

    test('the HttpOverrides really enforce the pin (www.amazon.com treated as ours is refused)', () async {
      if (!online) {
        markTestSkipped('no internet');
        return;
      }
      await HttpOverrides.runWithHttpOverrides(() async {
        final c = HttpClient();
        try {
          await expectLater(_get(c, 'https://www.amazon.com/'), throwsA(isA<HandshakeException>()));
          expect(await _get(c, 'https://${WfServer.prodHost}/'), greaterThan(0));   // not ours here: system trust
        } finally {
          c.close(force: true);
        }
      }, WfPinnedHttpOverrides(isOwnHost: (h) => h == 'www.amazon.com'));
    }, timeout: const Timeout(Duration(seconds: 90)));
  });
}
