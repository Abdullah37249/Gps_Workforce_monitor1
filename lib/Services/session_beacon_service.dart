import 'wf_api.dart';
import 'dart:async';
import 'dart:convert';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:intl/intl.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:uuid/uuid.dart';

import '../Database/db_helper.dart';
import 'wf_outbox.dart';
import 'wf_server.dart';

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
  static const _kLastHb     = 'beacon_last_heartbeat_at';
  static const _kRecovChk   = 'session_recovery_checked_at';

  /// Single endpoint; the `action` field selects BEACON / HEARTBEAT / STATE / RESOLVE.
  static String _url() =>
      '${WfServer.mobile}/heartbeat';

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
      final r = await WfNet.check();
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
      if (await _postJson(_url(), body)) {
        await prefs.setString(_kLastHb, DateTime.now().toIso8601String());
      }
    } catch (e) {
      debugPrint('⚠️ [Beacon] heartbeat $e');
    }
  }

  Future<bool> _postJson(String url, Map<String, String> body) async {
    if (!await _online()) return false;
    try {
      final r = await WfApi.legacySessionRecovery(Uri.parse(url),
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
  /// Pure (build 92): the server's open session is offered unless it is this install's and the
  /// phone still shows it, or this phone holds its clock-out waiting to be sent.
  @visibleForTesting
  static bool offerable({required bool sameInstall, required bool phoneClockedIn, required bool outWaitingForIt}) =>
      !(sameInstall && phoneClockedIn) && !outWaitingForIt;

  /// Pure (build 94): this phone made a clock-out at or after [clockIn] → that session is not lost.
  @visibleForTesting
  static bool closedHereSince(DateTime? clockIn, DateTime? latestOutUtc) =>
      clockIn != null && latestOutUtc != null && !latestOutUtc.isBefore(clockIn.toUtc());

  static Future<DateTime?> _latestOutUtc() async {
    try {
      final db = await DBHelper().database;
      final r = await db.rawQuery('SELECT MAX(at_utc) AS m FROM ${DBHelper.attendanceOutTable} WHERE at_utc IS NOT NULL');
      final m = r.isNotEmpty ? r.first['m'] : null;
      return m == null ? null : DateTime.tryParse('$m')?.toUtc();
    } catch (_) {
      return null;
    }
  }

  static Future<bool> _outWaiting(String attendanceId) async {
    try {
      final db = await DBHelper().database;
      final r = await db.rawQuery(
          'SELECT COUNT(*) AS c FROM ${DBHelper.attendanceOutTable} WHERE attendance_out_id = ? AND posted = 0', [attendanceId]);
      return ((r.isNotEmpty ? r.first['c'] as int? : 0) ?? 0) > 0;
    } catch (_) {
      return true;   // unsure → as before (nothing offered)
    }
  }

  Future<ServerSession?> fetchRecoverableSession({bool force = false}) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (prefs.getBool('isClockedIn') ?? false) { debugPrint('🔎 [Beacon] none (step 1)'); return null; } // device knows the shift
      if (!force) {
        final last = DateTime.tryParse(prefs.getString(_kRecovChk) ?? '');
        if (last != null && DateTime.now().difference(last).inMinutes < 10) { debugPrint('🔎 [Beacon] none (step 2)'); return null; }
      }
      final id = _identity(prefs);
      if (id['emp_id']!.isEmpty || id['company_code']!.isEmpty) { debugPrint('🔎 [Beacon] none (step 3)'); return null; }
      if (!await _online()) { debugPrint('🔎 [Beacon] none (step 4)'); return null; }

      final r = await WfApi.legacySessionRecovery(Uri.parse(_url()),
          headers: const {'Content-Type': 'application/json', 'Accept': 'application/json'},
          body: jsonEncode({'action': 'STATE', ...id}))
          .timeout(const Duration(seconds: 12));
      await prefs.setString(_kRecovChk, DateTime.now().toIso8601String());
      if (r.statusCode != 200) { debugPrint('🔎 [Beacon] none (step 5)'); return null; }

      final j = jsonDecode(r.body);
      if (j is! Map || (j['status'] ?? '').toString().toUpperCase() != 'SUCCESS') { debugPrint('🔎 [Beacon] none (step 6)'); return null; }
      final s = ServerSession.fromJson(Map<String, dynamic>.from(j));

      final myInstall = await installId();
      if (s.status != 'OPEN') { debugPrint('🔎 [Beacon] none (step 7)'); return null; }
      // same install: local state is authoritative — unless it was lost (22 Oct, iPhone: a wipe
      // after clock-in left "Not clocked in" while the server held the shift). Records still
      // waiting to be sent may be that clock-out, so then nothing is offered.
      // Build 92 (prod 12 Nov, INDUG1 EMP-0004): other records waiting no longer hide the open
      // session — only a clock-out of THAT session still waiting on this phone does (the queue
      // keeps sending in the background either way).
      if (!offerable(sameInstall: s.installId == myInstall, phoneClockedIn: prefs.getBool('isClockedIn') ?? false,
          outWaitingForIt: s.attendanceId.isNotEmpty && await _outWaiting(s.attendanceId))) {
        { debugPrint('🔎 [Beacon] none (step 8)'); return null; }
      }
      // v10.5 (audit 5): a session with no install id was not started by the app (biometric device,
      // HR entry, import) — it is never offered for closing here.
      if (s.installId.isEmpty) { debugPrint('🔎 [Beacon] none (step 9)'); return null; }
      if (s.attendanceId.isEmpty || s.clockInTime == null) { debugPrint('🔎 [Beacon] none (step 10)'); return null; }
      if (s.outRowExists) { debugPrint('🔎 [Beacon] none (step 11)'); return null; }             // already closed server-side
      // Build 94 (Pixel 14 Nov): the lookup still named the 13:11 session closed at 13:16, and its
      // answer came back after a new clock-in. Re-read the phone: clocked in now → nothing; a
      // clock-out made on this phone after that session began → it is closed, nothing offered.
      await prefs.reload();
      if (prefs.getBool('isClockedIn') ?? false) { debugPrint('🔎 [Beacon] none (step 12: clocked in meanwhile)'); return null; }
      if (closedHereSince(s.clockInTime, await _latestOutUtc())) { debugPrint('🔎 [Beacon] none (step 13: clocked out here since)'); return null; }
      debugPrint('🔎 [Beacon] offer ${s.attendanceId} since ${s.clockInTime}');
      return s;
    } catch (e) {
      debugPrint('⚠️ [Beacon] fetchRecoverableSession $e');
      return null;
    }
  }

  /// v10.5: returns true when the server took it (CLOSE = one clock-out with the session id).
  Future<bool> resolve({required ServerSession s, required String action}) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final id = _identity(prefs);
      return await _postJson(_url(), {
        'action': 'RESOLVE',
        ...id,
        'attendance_id': s.attendanceId,
        'resolution': action, // 'RESUME' | 'CLOSE'
        'install_id': await installId(),
      });
    } catch (_) {
      return false;
    }
  }
}

class ServerSession {
  final String attendanceId, installId, status, lastLat, lastLng;
  final DateTime? clockInTime, lastSeen;
  final bool inRowExists, outRowExists, onBreak;
  ServerSession({
    required this.attendanceId, required this.installId, required this.status,
    required this.lastLat, required this.lastLng,
    this.clockInTime, this.lastSeen,
    required this.inRowExists, required this.outRowExists, this.onBreak = false,
  });
  /// Build 92 (prod 12 Nov, INDUG1 EMP-0004): from the `session` of a 409 ALREADY_CLOCKED_IN
  /// reply. The legacy STATE lookup did not report these sessions as open, so after a lost
  /// clock-in nothing was ever offered.
  static ServerSession? fromRefusal(Map<String, dynamic>? j) {
    if (j == null) return null;
    final id = '${j['sessionId'] ?? ''}'.trim();
    final at = DateTime.tryParse('${j['clockInAt'] ?? ''}');
    if (id.isEmpty || at == null) return null;
    return ServerSession(attendanceId: id, installId: '${j['installId'] ?? ''}', status: 'OPEN', lastLat: '', lastLng: '',
        clockInTime: at, inRowExists: true, outRowExists: false, onBreak: j['onBreak'] == true);
  }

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
    onBreak: (j['on_break'] ?? 0).toString() == '1',
  );
}
