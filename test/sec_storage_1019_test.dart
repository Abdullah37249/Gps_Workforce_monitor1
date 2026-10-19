// owner (19 Oct, MASVS STORAGE): what the phone keeps is encrypted or deleted
// (run: flutter test test/sec_storage_1019_test.dart)
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' show sha256;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:GPS_Workforce_Monitor/Screens/SalarySlipScreen.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_read_cache.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_vault.dart';

void main() {
  late Directory tmp;
  File fileFor(String path) =>
      File('${tmp.path}/${WfReadCache.dirName}/${sha256.convert(utf8.encode(path))}.json');

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('sec_storage_');
    WfReadCache.debugBaseDir = tmp;
    WfVault.debugKey = List<int>.generate(32, (i) => i);
  });
  tearDown(() {
    WfReadCache.debugBaseDir = null;
    try { tmp.deleteSync(recursive: true); } catch (_) {}
  });

  group('WfReadCache encrypted', () {
    test('kept reply is sealed on disk and served back decrypted', () async {
      const body = '{"items":[{"net":"123456.78","month":"2026-09"}]}';
      await WfReadCache.keep('/me/payslips', http.Response(body, 200));
      final raw = fileFor('/me/payslips').readAsBytesSync();
      expect(WfVault.isSealed(raw), isTrue);
      expect(utf8.decode(raw, allowMalformed: true).contains('123456.78'), isFalse);

      final r = await WfReadCache.serve('/me/payslips');
      expect(r, isNotNull);
      expect(r!.statusCode, 200);
      final j = jsonDecode(r.body) as Map;
      expect(j['items'][0]['net'], '123456.78');
      expect(j['_cached'], isTrue);
      expect(WfReadCache.staleSince.value, isNotNull);
    });

    test('an old plaintext copy counts as no copy and is deleted', () async {
      final f = fileFor('/me/attendance');
      f.parent.createSync(recursive: true);
      f.writeAsStringSync(jsonEncode({'at': DateTime.now().toUtc().toIso8601String(), 'body': '{"a":1}'}));
      expect(await WfReadCache.serve('/me/attendance'), isNull);
      expect(f.existsSync(), isFalse);
    });

    test('a copy that does not open (other key) counts as no copy and is deleted', () async {
      await WfReadCache.keep('/me/location', http.Response('{"p":[1,2]}', 200));
      WfVault.debugKey = List<int>.filled(32, 9);
      expect(await WfReadCache.serve('/me/location'), isNull);
      expect(fileFor('/me/location').existsSync(), isFalse);
    });

    test('old sha1-named plaintext files are purged on first use', () async {
      final dir = Directory('${tmp.path}/${WfReadCache.dirName}')..createSync(recursive: true);
      final old = File('${dir.path}/${'a' * 40}.json')..writeAsStringSync('{"body":"x"}');
      WfReadCache.debugBaseDir = tmp;   // fresh run
      await WfReadCache.keep('/me/x', http.Response('{}', 200));
      expect(old.existsSync(), isFalse);
      expect(fileFor('/me/x').existsSync(), isTrue);
    });

    test('file names', () {
      expect(WfReadCache.isCurrentName('${'0f' * 32}.json'), isTrue);
      expect(WfReadCache.isCurrentName('${'a' * 40}.json'), isFalse);
    });

    test('public rules unchanged', () {
      expect(WfReadCache.keeps('/config'), isFalse);
      expect(WfReadCache.keeps('/me/payslips?x=1'), isTrue);
      expect(WfReadCache.fallsBack(status: 503), isTrue);
      expect(WfReadCache.fallsBack(status: 404), isFalse);
    });

    test('clear removes everything', () async {
      await WfReadCache.keep('/me/a', http.Response('{}', 200));
      await WfReadCache.clear();
      expect(Directory('${tmp.path}/${WfReadCache.dirName}').existsSync(), isFalse);
      expect(await WfReadCache.serve('/me/a'), isNull);
    });
  });

  group('payslip PDF temp file', () {
    test('month from the server is reduced to a plain name', () {
      expect(payslipPdfName('2026-09'), 'payslip-2026-09.pdf');
      expect(payslipPdfName('../../shared_prefs/FlutterSharedPreferences'), 'payslip-FlutterSharedPreferences.pdf');
      expect(payslipPdfName('..'), 'payslip-month.pdf');
      expect(payslipPdfName(null), 'payslip-month.pdf');
      expect(payslipPdfName('a\u0000b'), 'payslip-ab.pdf');
      expect(isPayslipPdfName(payslipPdfName('../x')), isTrue);
    });

    test('purge deletes only payslip PDFs', () async {
      final a = File('${tmp.path}/payslip-2026-09.pdf')..writeAsStringSync('%PDF');
      final keep = File('${tmp.path}/other.pdf')..writeAsStringSync('%PDF');
      await purgePayslipPdfs(tmp);
      expect(a.existsSync(), isFalse);
      expect(keep.existsSync(), isTrue);
    });
  });

  group('no plaintext employee rows / photo', () {
    test('cached_employees_ is no longer written', () {
      final src = File('lib/Repositories/LoginRepositories/login_repository.dart').readAsStringSync();
      expect(src.contains("setString('cached_employees_"), isFalse);
      expect(src.contains("remove('cached_employees_\$companyCode')"), isTrue);
    });

    test('profile photo is kept only sealed', () {
      final src = File('lib/Services/wf_my_photo.dart').readAsStringSync();
      expect(src.contains('setString(kBytes, base64Encode'), isFalse);
      expect(src.contains('WfVault.sealText'), isTrue);
    });
  });
}
