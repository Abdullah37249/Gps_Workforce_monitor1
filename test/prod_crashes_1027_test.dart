// 27 Oct (prod Error monitoring): network noise is not a crash, gateway gaps are not reported,
// a database closed by another engine is forgotten (reopened on the next use).
import 'package:flutter_test/flutter_test.dart';
import 'package:GPS_Workforce_Monitor/Database/db_helper.dart';
import 'package:GPS_Workforce_Monitor/Services/crash_log_service.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_api.dart';

void main() {
  test('network failures that escape are not crashes (ERR-DQ5SQ2)', () {
    for (final e in ['SocketException: timeout', 'TimeoutException after 0:00:30.000000: Future not completed',
        'ClientException: Connection closed', 'HandshakeException: Connection terminated during handshake']) {
      expect(CrashLogService.isNetworkNoise(e), isTrue, reason: e);
    }
    for (final e in ["Null check operator used on a null value", 'DatabaseException(database_closed 2)',
        "MissingPluginException(No implementation found)", 'FormatException: SocketException in text']) {
      expect(CrashLogService.isNetworkNoise(e), isFalse, reason: e);
    }
  });

  test('502 / 503 / 504 are gateway gaps; 500 is the server', () {
    expect([502, 503, 504].every(WfApi.gatewayGap), isTrue);
    expect(WfApi.gatewayGap(500), isFalse);
    expect(WfApi.gatewayGap(501), isFalse);
  });

  test('database_closed is recognised (ERR-WUAZL7 / ERR-ZY39MJ)', () {
    expect(DBHelper.forgetIfClosed('DatabaseException(database_closed 2)'), isTrue);
    expect(DBHelper.forgetIfClosed('DatabaseException(no such table: x)'), isFalse);
    expect(DBHelper.forgetIfClosed(null), isFalse);
  });
}
