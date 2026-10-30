// Prod error monitor (28 Oct): database locked, permission request already running, tunnel 520–530
// and dropped connections tried once more.
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:GPS_Workforce_Monitor/Database/db_helper.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_api.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_permission_request.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('ERR-843N9Z: a locked database is recognised (SQLCipher and plain wording)', () {
    expect(DBHelper.isLocked('DatabaseException(database is locked (code 5): retrycount exceeded)'), isTrue);
    expect(DBHelper.isLocked('SQLITE_BUSY'), isTrue);
    expect(DBHelper.isLocked('DatabaseException(no such table)'), isFalse);
  });

  test('ERR-TW3VMT: 520–530 are gateway gaps like 502–504; the server\'s own 500 is not', () {
    for (final s in [502, 503, 504, 520, 522, 525, 530]) {
      expect(WfApi.gatewayGap(s), isTrue, reason: '$s');
    }
    for (final s in [500, 501, 519, 531, 404]) {
      expect(WfApi.gatewayGap(s), isFalse, reason: '$s');
    }
  });

  test('only the calls safe to send twice are retried', () {
    for (final p in ['/live', '/heartbeat', '/device/heartbeat', '/locations', '/me/shift', '/config', '/config?x=1', '/me/shift/today']) {
      expect(WfApi.retryablePath(p), isTrue, reason: p);
    }
    for (final p in ['/attendance/clock-in', '/breaks', '/errors', '/configure', '/locationsX']) {
      expect(WfApi.retryablePath(p), isFalse, reason: p);
    }
  });

  // 30 Oct (Work-Force): a 500 during a deploy's version switch — retried on the heartbeat only
  test('a 500 is retried on the heartbeat only; gateway gaps everywhere', () {
    expect(WfApi.retryStatus(500, '/heartbeat'), isTrue);
    expect(WfApi.retryStatus(500, '/device/heartbeat?x=1'), isTrue);
    expect(WfApi.retryStatus(500, '/locations'), isFalse);
    expect(WfApi.retryStatus(500, '/config'), isFalse);
    expect(WfApi.retryStatus(502, '/locations'), isTrue);
    expect(WfApi.retryStatus(501, '/heartbeat'), isFalse);
    expect(WfApi.retryStatus(400, '/heartbeat'), isFalse);
  });

  group('ERR-USM7SE: one permission request at a time', () {
    const ch = MethodChannel('flutter.baseflow.com/permissions/methods');
    var calls = 0;
    var throwRunning = false;

    setUp(() {
      calls = 0;
      throwRunning = false;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(ch, (c) async {
        if (c.method == 'requestPermissions') {
          calls++;
          await Future.delayed(const Duration(milliseconds: 20));
          if (throwRunning) throw PlatformException(code: 'PermissionHandler.PermissionManager', message: 'A request for permissions is already running');
          final ids = (c.arguments as List).cast<int>();
          return {for (final i in ids) i: 1};   // granted
        }
        if (c.method == 'checkPermissionStatus') return 0;   // denied
        return null;
      });
    });

    test('a double tap joins the running request', () async {
      final a = Permission.camera.requestOnce();
      final b = Permission.camera.requestOnce();
      expect(await a, PermissionStatus.granted);
      expect(await b, PermissionStatus.granted);
      expect(calls, 1);
    });

    test('another permission waits for the running one', () async {
      final r = await Future.wait([Permission.camera.requestOnce(), Permission.notification.requestOnce()]);
      expect(r, everyElement(PermissionStatus.granted));
      expect(calls, 2);
    });

    test('"already running" reads the status instead of crashing', () async {
      throwRunning = true;
      expect(await Permission.camera.requestOnce(), PermissionStatus.denied);
    });
  });
}
