import 'dart:async';
import 'dart:convert';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:intl/intl.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:uuid/uuid.dart';

import '../Database/db_helper.dart';
import 'remote_config_service.dart';

/// Server-side shift state so a shift survives "clear storage" / uninstall.
///
///  • beacon(IN/OUT)  — ~200 B, sent the instant the button is tapped,
///                       before photo/GPS/geocode. Queued in prefs if offline.
///  • heartbeat        — every ~5 min while clocked in (piggybacks on the
///                       existing IN sync timer). Tells the server "still alive".
///  • fetchServerSession — after login / fresh install: "do you have an OPEN
///                       shift for me from another installation?"
///  • resolve          — how the user answered the recovery dialog.
///
/// The server job PRC_ATTENDANCE_RECOVERY rebuilds IN/OUT rows for devices
/// that stop reporting; this class only feeds it and reads its state.
class SessionBeaconService {
  SessionBeaconService._();
  static final SessionBeaconService instance = SessionBeaconService._();

  static const _kInstallId  = 'install_id';
  static const _kQueue      = 'beacon_queue_v1';
  static const _kLastHb     = 'beacon_last_heartbeat_at';
  static const _kRecovChk   = 'session_recovery_checked_at';

  /// Single endpoint; the `action` field selects BEACON / HEARTBEAT / STATE / RESOLVE.
  static String _url() =>
      RemoteConfigService.getApiBaseUrl().replaceAll(RegExp(r'/+$'), '') + '/sessionrecovery/post/';

  // ── Install identity ─────────────────────────────────────────────────────
  /// Random id created on first launch; a wipe/reinstall produces a new one,
  /// which is exactly how the server detects "different installation".
  static Future<String> installId() async {
    final prefs = await SharedPreferences.getInstance();
    String? id = prefs.getString(_kInstallId);
    if (id == null || id.isEmpty) {
      id = const Uuid().v4();
      await prefs.setString(_kInstallId, id);
      debugPrint('🆔 [Beacon] new install_id = $id');
    }
    return id;
  }

  static Future<bool> _online() async {
    try {
      final r = await Connectivity().checkConnectivity();
      return r.isNotEmpty && r.any((e) => e != ConnectivityResult.none);
    } catch (_) {
      return true;
    }
  }

  static Map<String, String> _identity(SharedPreferences prefs) => {
    'emp_id': (prefs.get('emp_id') ?? prefs.getString('userId') ?? '').toString(),
    'company_code': DBHelper.getCompanyCode() ?? prefs.getString('companyCode') ?? '',
  };

  static String _fmt(DateTime d) => DateFormat('yyyy-MM-dd HH:mm:ss').format(d);

  // ── Beacon ───────────────────────────────────────────────────────────────
  /// Fire-and-forget. Never throws. Queued locally if it can't be sent now.
  Future<void> beacon({
    required String attendanceId,
    required String punch, // 'IN' | 'OUT'
    required DateTime punchTime,
    required String attendanceMode, // 'online' | 'offline'
    double? lat,
    double? lng,
  }) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final id = _identity(prefs);
      if (id['emp_id']!.isEmpty || id['company_code']!.isEmpty || attendanceId.isEmpty) return;
      final body = {
        'action': 'BEACON',
        ...id,
        'attendance_id': attendanceId,
        'punch': punch,
        'punch_time': _fmt(punchTime),
        'attendance_mode': attendanceMode,
        'install_id': await installId(),
        'lat': lat?.toString() ?? '',
        'lng': lng?.toString() ?? '',
      };
      if (!await _postJson(_url(), body)) {
        await _enqueue(prefs, body);
      }
    } catch (e) {
      debugPrint('⚠️ [Beacon] $e');
    }
  }

  // ── Heartbeat ────────────────────────────────────────────────────────────
  /// Call from a periodic path while clocked in. Self-throttles to ≥ 4 min.
  Future<void> heartbeatIfClockedIn({double? lat, double? lng}) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (!(prefs.getBool('isClockedIn') ?? false)) return;
      final last = DateTime.tryParse(prefs.getString(_kLastHb) ?? '');
      if (last != null && DateTime.now().difference(last).inMinutes < 4) return;

      final id = _identity(prefs);
      final attendanceId = prefs.getString('currentAttendanceId') ??
          prefs.getString('clockInAttendanceId') ?? prefs.getString('attendanceId') ?? '';
      final clockIn = DateTime.tryParse(prefs.getString('clockInTime') ?? '');
      final body = {
        'action': 'HEARTBEAT',
        ...id,
        'attendance_id': attendanceId,
        'clock_in_time_in': clockIn == null ? '' : _fmt(clockIn),
        'install_id': await installId(),
        'lat': lat?.toString() ?? '',
        'lng': lng?.toString() ?? '',
      };
      await flushQueue(); // any beacon that was stuck offline goes first
      if (await _postJson(_url(), body)) {
        await prefs.setString(_kLastHb, DateTime.now().toIso8601String());
      }
    } catch (e) {
      debugPrint('⚠️ [Beacon] heartbeat $e');
    }
  }

  // ── Offline queue (prefs; tiny) ──────────────────────────────────────────
  Future<void> _enqueue(SharedPreferences prefs, Map<String, String> body) async {
    final list = _readQueue(prefs)..add(body);
    if (list.length > 200) list.removeRange(0, list.length - 200);
    await prefs.setString(_kQueue, jsonEncode(list));
    debugPrint('📥 [Beacon] queued (${list.length} pending)');
  }

  List<Map<String, String>> _readQueue(SharedPreferences prefs) {
    try {
      final raw = prefs.getString(_kQueue);
      if (raw == null || raw.isEmpty) return [];
      return (jsonDecode(raw) as List)
          .map((e) => Map<String, String>.from(e as Map))
          .toList();
    } catch (_) {
      return [];
    }
  }

  /// Sends queued beacons oldest-first; stops at the first failure.
  Future<void> flushQueue() async {
    final prefs = await SharedPreferences.getInstance();
    final list = _readQueue(prefs);
    if (list.isEmpty || !await _online()) return;
    while (list.isNotEmpty) {
      if (!await _postJson(_url(), list.first)) break;
      list.removeAt(0);
      await prefs.setString(_kQueue, jsonEncode(list));
    }
  }

  Future<bool> _postJson(String url, Map<String, String> body) async {
    if (!await _online()) return false;
    try {
      final r = await http
          .post(Uri.parse(url),
          headers: const {'Content-Type': 'application/json', 'Accept': 'application/json'},
          body: jsonEncode(body))
          .timeout(const Duration(seconds: 12));
      final ok = r.statusCode == 200 && r.body.toUpperCase().contains('SUCCESS');
      if (!ok) debugPrint('⚠️ [Beacon] $url → ${r.statusCode} ${r.body}');
      return ok;
    } catch (e) {
      debugPrint('⚠️ [Beacon] $url → $e');
      return false;
    }
  }

  // ── Recovery lookup ──────────────────────────────────────────────────────
  /// Returns the server's OPEN shift for this employee when it belongs to a
  /// different installation and this device is not clocked in. Else null.
  Future<ServerSession?> fetchRecoverableSession({bool force = false}) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (prefs.getBool('isClockedIn') ?? false) return null; // device knows the shift
      if (!force) {
        final last = DateTime.tryParse(prefs.getString(_kRecovChk) ?? '');
        if (last != null && DateTime.now().difference(last).inMinutes < 10) return null;
      }
      final id = _identity(prefs);
      if (id['emp_id']!.isEmpty || id['company_code']!.isEmpty) return null;
      if (!await _online()) return null;

      final r = await http
          .post(Uri.parse(_url()),
          headers: const {'Content-Type': 'application/json', 'Accept': 'application/json'},
          body: jsonEncode({'action': 'STATE', ...id}))
          .timeout(const Duration(seconds: 12));
      await prefs.setString(_kRecovChk, DateTime.now().toIso8601String());
      if (r.statusCode != 200) return null;

      final j = jsonDecode(r.body);
      if (j is! Map || (j['status'] ?? '').toString().toUpperCase() != 'SUCCESS') return null;
      final s = ServerSession.fromJson(Map<String, dynamic>.from(j));

      final myInstall = await installId();
      if (s.status != 'OPEN') return null;
      if (s.installId == myInstall) return null; // same install; local state is authoritative
      if (s.attendanceId.isEmpty || s.clockInTime == null) return null;
      if (s.outRowExists) return null;             // already closed server-side
      return s;
    } catch (e) {
      debugPrint('⚠️ [Beacon] fetchRecoverableSession $e');
      return null;
    }
  }

  Future<void> resolve({required ServerSession s, required String action}) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final id = _identity(prefs);
      await _postJson(_url(), {
        'action': 'RESOLVE',
        ...id,
        'attendance_id': s.attendanceId,
        'resolution': action, // 'RESUME' | 'CLOSE'
        'install_id': await installId(),
      });
    } catch (_) {}
  }
}

class ServerSession {
  final String attendanceId, installId, status, lastLat, lastLng;
  final DateTime? clockInTime, lastSeen;
  final bool inRowExists, outRowExists;
  ServerSession({
    required this.attendanceId, required this.installId, required this.status,
    required this.lastLat, required this.lastLng,
    this.clockInTime, this.lastSeen,
    required this.inRowExists, required this.outRowExists,
  });
  factory ServerSession.fromJson(Map<String, dynamic> j) => ServerSession(
    attendanceId: (j['attendance_id_out'] ?? '').toString(),
    installId: (j['install_id_out'] ?? '').toString(),
    status: (j['session_status'] ?? '').toString().toUpperCase(),
    lastLat: (j['last_lat'] ?? '').toString(),
    lastLng: (j['last_lng'] ?? '').toString(),
    clockInTime: DateTime.tryParse((j['clock_in_time'] ?? '').toString().replaceFirst(' ', 'T')),
    lastSeen: DateTime.tryParse((j['last_seen'] ?? '').toString().replaceFirst(' ', 'T')),
    inRowExists: (j['in_row_exists'] ?? 0).toString() == '1',
    outRowExists: (j['out_row_exists'] ?? 0).toString() == '1',
  );
}
