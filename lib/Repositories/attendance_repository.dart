import '../Services/wf_api.dart';
import '../Services/wf_evidence.dart';
import '../Services/wf_outbox.dart';
import '../Services/wf_vault.dart';
import '../Services/wf_today.dart';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter_image_compress/flutter_image_compress.dart';
import 'package:intl/intl.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:http/http.dart' as http;
import 'package:sqflite/sqflite.dart' show Sqflite;
import 'package:uuid/uuid.dart';

import '../Database/db_helper.dart';
import 'attendance_out_repository.dart';
import '../Services/wf_queue_lock.dart';
import '../Models/attendance_Model.dart';
import '../Services/remote_config_service.dart';
import '../Services/wf_server.dart';
import '../ui/app_strings.dart';

/// Outcome of one POST — mirrors attendance_out_repository.
enum _InPostOutcome { success, retryable, permanent, collision, rejected }

/// v10.5 (audit 3): the answer to an online clock-in.
class ClockInPostResult {
  final bool ok, rejected;
  final int status;
  final String code, message;
  final num? distanceM;
  /// D-125 (17 Oct): 409 ALREADY_CLOCKED_IN carries the open session's clock-in time.
  final DateTime? openSince;
  /// Build 92: the open session the server named in 409 ALREADY_CLOCKED_IN (sessionId, clockInAt, installId, onBreak).
  final Map<String, dynamic>? openSession;
  /// 28 Oct (§7): GEOFENCE_REFUSED geo.reason (OUTSIDE, NOT_ALLOCATED_HERE, NO_ALLOCATION, WEAK_GPS, MOCK_LOCATION …).
  final String? geoReason;
  /// 28 Oct (§7.1): the reply's phone checks [{check, passed, severity, blocking, message, exemptUntil?}].
  final List<Map<String, dynamic>> checks;
  const ClockInPostResult({required this.ok, required this.rejected, required this.status, required this.code, required this.message, this.distanceM, this.openSince, this.openSession, this.geoReason, this.checks = const []});

  /// Pure (§7.1): the server's words for the failed phone checks, worst first. Never blocking; an
  /// exempt test (severity info + exemptUntil) and passed tests give no warning.
  static List<String> warnings(List<Map<String, dynamic>> checks) {
    const rank = {'high': 0, 'medium': 1, 'low': 2};
    final bad = [
      for (final c in checks)
        if (c['passed'] != true && rank.containsKey(c['severity']) && c['exemptUntil'] == null && '${c['message'] ?? ''}'.trim().isNotEmpty) c,
    ]..sort((a, b) => rank[a['severity']]!.compareTo(rank[b['severity']]!));
    return [for (final c in bad) '${c['message']}'.trim()];
  }
}

class AttendanceRepository {
  final DBHelper _dbHelper = DBHelper();

  // Oracle column widths (bytes) — ATTENDANCE_IN table
  static const int _maxIdBytes       = 50;
  static const int _maxEmpBytes      = 50;
  static const int _maxNameBytes     = 100;   // EMP_NAME / JOB / CITY
  static const int _maxAddressBytes  = 500;
  static const int _maxLocNameBytes  = 200;
  static const int _maxLatLngBytes   = 30;

  /// Upload target for the clock-in selfie (server column is BLOB via CLOB
  /// bind, so no hard cap — this is purely for upload time on slow networks).
  static const int _uploadTargetBytes = 200 * 1024;

  static const int _maxAttemptsPerSync = 3;
  static const Duration _baseBackoff   = Duration(seconds: 2);
  static bool _syncInProgress = false;

  // ── Upload meter (shared by IN + OUT repos) → shown as "Upload speed" ──
  static int uploadBytes = 0;
  static int uploadMs    = 0;
  static void resetUploadMeter() { uploadBytes = 0; uploadMs = 0; }
  static double get uploadKBps =>
      uploadMs <= 0 ? 0 : (uploadBytes / 1024) / (uploadMs / 1000);

  // ── Hold: ids whose row is still being enriched (GPS / address / photo) ──
  // A held row must NOT be posted yet — posting the placeholder and then
  // replacing it with the enriched row would reset posted/verified flags.
  static final Set<String> _held = <String>{};
  static void hold(String id)    { if (id.isNotEmpty) _held.add(id); }
  static void release(String id) { _held.remove(id); }
  static bool isHeld(String id)  => _held.contains(id);

  /// Waits until [id] is released (max [timeout]). Returns false on timeout.
  static Future<bool> waitForRelease(String id,
      {Duration timeout = const Duration(seconds: 90)}) async {
    final end = DateTime.now().add(timeout);
    while (_held.contains(id)) {
      if (DateTime.now().isAfter(end)) return false;
      await Future.delayed(const Duration(milliseconds: 500));
    }
    return true;
  }

  // ── Byte-safe clip (UTF-8) — same as OUT repo ────────────────────────────
  static String clipBytes(String? s, int maxBytes) {
    if (s == null || s.isEmpty) return '';
    final bytes = utf8.encode(s);
    if (bytes.length <= maxBytes) return s;
    int end = maxBytes;
    while (end > 0 && (bytes[end] & 0xC0) == 0x80) {
      end--;
    }
    return utf8.decode(bytes.sublist(0, end));
  }

  // ── Selfie file store (survives app restart) ─────────────────────────────
  static Future<File> selfieFile(String attendanceId) async {
    final dir = await getApplicationDocumentsDirectory();
    final folder = Directory('${dir.path}/selfies');
    if (!await folder.exists()) await folder.create(recursive: true);
    final safe = attendanceId.replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '_');
    return File('${folder.path}/$safe.jpg');
  }

  static Future<void> saveSelfie(String attendanceId, Uint8List bytes) async {
    try {
      final f = await selfieFile(attendanceId);
      await WfVault.writeFile(f, bytes);   // v10.6 (audit 3): encrypted while waiting
    } catch (e) {
      debugPrint('⚠️ [AttendanceRepo] saveSelfie failed: $e');
    }
  }

  static Future<Uint8List?> readSelfie(String attendanceId) async {
    try {
      final f = await selfieFile(attendanceId);
      if (await f.exists()) return await WfVault.readFile(f);
    } catch (_) {}
    return null;
  }

  static Future<void> deleteSelfie(String attendanceId) async {
    try {
      final f = await selfieFile(attendanceId);
      if (await f.exists()) await f.delete();
    } catch (_) {}
  }

  /// JPEG ~640px q60 → typically 60–150 KB. Returns original on failure.
  static Future<Uint8List> compressForUpload(Uint8List original) async {
    if (original.length <= _uploadTargetBytes) return original;
    try {
      final out = await FlutterImageCompress.compressWithList(
        original,
        minWidth: 640,
        minHeight: 640,
        quality: 60,
        format: CompressFormat.jpeg,
        autoCorrectionAngle: true,
      );
      if (out.isNotEmpty) {
        debugPrint('📸 [AttendanceRepo] selfie ${original.length} B → ${out.length} B');
        return out;
      }
    } catch (e) {
      debugPrint('⚠️ [AttendanceRepo] compressForUpload failed: $e');
    }
    return original;
  }

  // ✅ UPDATED: Using Remote Config for API URL
  static String get _postApiUrl => '${WfServer.mobile}/attendance/clock-in';

  // ─────────────────────────────────────────────────────────────────────────
  // FETCH MAX SERIAL NUMBER FROM SERVER
  // API: GET /attendanceinserial/get/:emp_id?company_code=xxx
  // ✅ UPDATED: Using Remote Config for base URL
  // ─────────────────────────────────────────────────────────────────────────
  // Audit (15 Oct): returns null when the server could not be asked, never a
  // silent 0 — the caller then falls back to the local DB max.
  /// The highest serial among today's clock-ins in a GET /attendance/today reply
  /// ({items[{id, clientRef, eventType, …, refused}]}): matched by clientRef ([refToSerial]),
  /// else by an id that starts with [prefix]. Refused ones and other event types are skipped.
  /// 0 = none today; null = the reply could not be read.
  static int? todaySerialMax(String body, Map<String, int> refToSerial, String prefix) {
    dynamic j;
    try { j = jsonDecode(body); } catch (_) { return null; }
    final items = j is Map ? j['items'] : j;
    if (items is! List) return null;
    var max = 0;
    for (final it in items) {
      if (it is! Map || it['refused'] == true) continue;
      final type = '${it['eventType'] ?? ''}'.toLowerCase().replaceAll('-', '_');
      // server types (16 Oct): clock_in / overtime_in; *_refused ones also carry refused:true
      if (type.isNotEmpty && !const {'clock_in', 'overtime_in', 'in', 'clockin'}.contains(type)) continue;
      int? n = refToSerial['${it['clientRef'] ?? ''}'];
      final id = '${it['id'] ?? ''}';
      if (n == null && prefix.isNotEmpty && id.startsWith('$prefix-')) {
        n = int.tryParse(id.split('-').last);
      }
      if (n != null && n > max) max = n;
    }
    return max;
  }

  Future<int?> fetchMaxSerialFromServer({
    required String empId,
    required String companyCode,
  }) async {
    // v7: asks OUR server (POST /attendance/verify) which of today's possible
    // attendance ids it already has — the old attendanceinserial/get is gone.
    // After a reinstall the counter then continues after the highest serial
    // the server knows, so a new clock-in never reuses an earlier id (whose
    // clientRef the server would treat as a re-send).
    try {
      // UI (15 Oct): serial-id day = company day (format unchanged).
      final now = await WfToday.companyToday();
      final day = DateFormat('dd').format(now);
      final month = DateFormat('MMM').format(now);
      final year = DateFormat('yy').format(now);
      final empPart = WfIds.attendancePart(empId);   // v9.5: same id format as the clock-in
      final prefix = companyCode.isNotEmpty ? '$companyCode-ATD-$empPart' : 'ATD-$empPart';
      await WfIds.ensure();
      final ids = <String, int>{};
      for (var n = 1; n <= 99; n++) {
        final id = '$prefix-$day-$month-$year-${n.toString().padLeft(3, '0')}';
        ids[WfApi.ref('in|$id')] = n;
      }
      // 16 Oct (server): GET /attendance/today lists today's own records — the serial comes from
      // the clock-ins there. The 99-ref verify below is only for an older server (404 here).
      final t = await WfApi.get('/attendance/today')
          .timeout(Duration(seconds: RemoteConfigService.getApiTimeout()));
      if (t.statusCode == 200) {
        final max = todaySerialMax(t.body, ids, prefix);
        if (max == null) return null;
        debugPrint('✅ [AttendanceRepo] fetchMaxSerial (today) → $max');
        return max;
      }
      if (t.statusCode != 404) return null;
      final r = await WfApi.post('/attendance/verify', {'refs': ids.keys.toList()})
          .timeout(Duration(seconds: RemoteConfigService.getApiTimeout()));
      if (r.statusCode != 200) return null;
      // v10.5 (audit 2): found[] holds objects {ref, id, …}
      final found = WfApi.verifyFound(r.body).keys;
      var max = 0;
      for (final ref in found) {
        final n = ids[ref] ?? 0;
        if (n > max) max = n;
      }
      debugPrint('✅ [AttendanceRepo] fetchMaxSerial (new server) → $max');
      return max;
    } catch (e) {
      debugPrint('⚠️ [AttendanceRepo] fetchMaxSerial error: $e');
      return null;
    }
  }

  // ─────────────────────────────────────────────────────────────────────────
  // CHECK IF EMPLOYEE HAS ANY ATTENDANCE RECORDS
  // Uses attendanceinserial API - if max ID is null, no records exist
  // ✅ UPDATED: Using Remote Config for base URL
  // ─────────────────────────────────────────────────────────────────────────
  Future<bool> employeeHasAttendance({
    required String empId,
    required String companyCode,
  }) async {
    // v7: today's records on OUR server (see fetchMaxSerialFromServer).
    return ((await fetchMaxSerialFromServer(empId: empId, companyCode: companyCode)) ?? 0) > 0;
  }

  // ─────────────────────────────────────────────────────────────────────────
  // FETCH LATEST ATTENDANCE RECORD FROM SERVER
  // ─────────────────────────────────────────────────────────────────────────
  Future<Map<String, dynamic>?> fetchLatestAttendance({
    required String empId,
    required String companyCode,
  }) async {
    try {
      final maxSerial = await fetchMaxSerialFromServer(
        empId: empId,
        companyCode: companyCode,
      );

      if (maxSerial == null || maxSerial == 0) return null;

      final now = await WfToday.companyToday();   // Contract (15 Oct): same day as the clock-in id
      final day = DateFormat('dd').format(now);
      final month = DateFormat('MMM').format(now);
      final serial = maxSerial.toString().padLeft(3, '0');
      final year = DateFormat('yy').format(now);
      final latestId = '$companyCode-ATD-${WfIds.attendancePart(empId)}-$day-$month-$year-$serial';

      debugPrint('📡 [AttendanceRepo] Latest attendance ID: $latestId');

      return {
        'attendance_in_id': latestId,
        'attendance_in_date': DateFormat('MM/dd/yyyy').format(now),
        'attendance_in_time': '00:00:00',
      };
    } catch (e) {
      debugPrint('⚠️ [AttendanceRepo] fetchLatestAttendance error: $e');
      return null;
    }
  }

  // ─────────────────────────────────────────────
  // READ – all records
  // ─────────────────────────────────────────────
  Future<List<AttendanceModel>> getAll() async {
    final rows = await _dbHelper.getAll(DBHelper.attendanceTable);
    return rows.map((row) => AttendanceModel.fromMap(row)).toList();
  }

  // ─────────────────────────────────────────────
  // READ – unposted records only
  // ─────────────────────────────────────────────
  /// Build 92: the earliest instant of a clock-in still waiting (null = none).
  Future<DateTime?> oldestUnpostedAt() async {
    DateTime? first;
    for (final m in await getUnposted()) {
      final at = occurredAt(m);
      if (at != null && (first == null || at.isBefore(first))) first = at;
    }
    return first;
  }

  /// Pure (build 92): when a clock-in happened (its UTC instant; the local time of older rows).
  static DateTime? occurredAt(AttendanceModel m) {
    final u = DateTime.tryParse(m.at_utc ?? '');
    if (u != null) return u;
    final t = m.attendance_in_time;
    if (t is DateTime) return t;
    return DateTime.tryParse('${t ?? ''}');
  }

  Future<List<AttendanceModel>> getUnposted() async {
    final rows = await _dbHelper.getUnposted(DBHelper.attendanceTable);
    return rows.map((row) => AttendanceModel.fromMap(row)).toList();
  }

  // ─────────────────────────────────────────────
  // INSERT
  // ─────────────────────────────────────────────
  Future<int> add(AttendanceModel model) async {
    model.attendance_in_id ??= const Uuid().v4();
    await WfEvidence.remember('in|${model.attendance_in_id}');   // §28: trusted time of the clock-in
    await WfEvidence.rememberFixNow('in|${model.attendance_in_id}', model.lat_in, model.lng_in);   // Work-Force #6: accuracyM of an offline record
    final map = model.toMap();
    map['profile'] = await WfVault.sealText(map['profile'] as String?);   // v10.6 (audit 3): encrypted while waiting
    return await _dbHelper.insert(DBHelper.attendanceTable, map);
  }

  // ─────────────────────────────────────────────
  // MARK AS POSTED (local DB)
  // ─────────────────────────────────────────────
  Future<int> markAsPosted(String id) async {
    return await _dbHelper.markAsPosted(
      DBHelper.attendanceTable,
      'attendance_in_id',
      id,
    );
  }

  // ─────────────────────────────────────────────
  // DELETE
  // ─────────────────────────────────────────────
  Future<int> delete(String id) async {
    return await _dbHelper.delete(
      DBHelper.attendanceTable,
      'attendance_in_id',
      id,
    );
  }

  // ─────────────────────────────────────────────
  // CHECK IF ID EXISTS
  // ─────────────────────────────────────────────
  /// Highest serial used TODAY on this device (IN and OUT tables), so the
  /// counter can never go backwards even when the server's string-MAX lies.
  Future<int> maxLocalSerialToday() async {
    try {
      final db = await _dbHelper.database;
      final now = DateTime.now();
      final tag = '-${DateFormat('dd').format(now)}-${DateFormat('MMM').format(now)}-';
      int best = 0;
      for (final q in [
        'SELECT attendance_in_id  AS id FROM ${DBHelper.attendanceTable}    WHERE attendance_in_id  LIKE ?',
        'SELECT attendance_out_id AS id FROM ${DBHelper.attendanceOutTable} WHERE attendance_out_id LIKE ?',
      ]) {
        for (final r in await db.rawQuery(q, ['%$tag%'])) {
          final s = int.tryParse(r['id'].toString().split('-').last);
          if (s != null && s > best) best = s;
        }
      }
      return best;
    } catch (_) {
      return 0;
    }
  }

  /// True if the id is already used locally by a clock-in OR a clock-out.
  Future<bool> idExists(String id) async {
    try {
      final db = await _dbHelper.database;
      final result = await db.rawQuery(
        'SELECT (SELECT COUNT(*) FROM ${DBHelper.attendanceTable}    WHERE attendance_in_id  = ?) + '
            '       (SELECT COUNT(*) FROM ${DBHelper.attendanceOutTable} WHERE attendance_out_id = ?) AS cnt',
        [id, id],
      );
      final count = Sqflite.firstIntValue(result) ?? 0;
      return count > 0;
    } catch (e) {
      debugPrint('❌ [AttendanceRepo] idExists error: $e');
      return false;
    }
  }

  // ─────────────────────────────────────────────
  // CLEANUP – wipe oversized profile blobs
  // ─────────────────────────────────────────────
  Future<void> cleanupLargeProfiles() async {
    try {
      final db = await _dbHelper.database;

      final posted = await db.rawUpdate(
        "UPDATE ${DBHelper.attendanceTable} "
            "SET profile = NULL "
            "WHERE posted = 1 AND profile IS NOT NULL",
      );

      // v10.5 (audit 4): a selfie of a record NOT yet sent is never deleted (it is the evidence)
      const unposted = 0;

      debugPrint(
        '🧹 [AttendanceRepo] cleanupLargeProfiles: '
            'cleared $posted posted rows + $unposted unposted rows',
      );
    } catch (e) {
      debugPrint('❌ [AttendanceRepo] cleanupLargeProfiles error: $e');
    }
  }

  // ─────────────────────────────────────────────────────────────────────────
  // COMPRESS FOR API
  // ─────────────────────────────────────────────────────────────────────────
  // v10.5: _compressForApi (PNG, Oracle 32 KB limit) removed — compressForUpload (JPEG) is used.

  // ─────────────────────────────────────────────────────────────────────────
  // POST – Single JSON method
  // ✅ UPDATED: Using Remote Config for API URL
  // ─────────────────────────────────────────────────────────────────────────
  /// Phase 0 (17 Oct audit A1/A2): the outcome name for [code] / [body] (tests).
  @visibleForTesting
  static String classifyForTest(int code, String body) => _classify(code, body).name;

  /// Pure (Phase 0, audit A2): a 200 that STORED the record but refused it — §30.1 receipt
  /// status 'refused' or {refused:true} (e.g. an offline clock-in after the shift, outside the
  /// fence, without the required selfie). It is final and never counted: not a success.
  static bool storedButRefused(String body) {
    try {
      final j = jsonDecode(body);
      if (j is! Map) return false;
      if (j['refused'] == true) return true;
      final r = j['receipt'];
      return r is Map && '${r['status'] ?? ''}' == 'refused';
    } catch (_) {
      return false;
    }
  }

  /// Interprets the server reply (handler now returns status/error/status_code).
  static _InPostOutcome _classify(int code, String body) {
    String status = '';
    String error  = '';
    try {
      final j = jsonDecode(body);
      if (j is Map) {
        status = (j['status'] ?? j['STATUS'] ?? '').toString();
        error  = (j['error']  ?? j['ERROR']  ?? '').toString();
      }
    } catch (_) {
      status = body;
    }
    final up = (status + ' ' + error).toUpperCase();

    // ── New server (Mobile API v1 §3.2, §7.1) ──
    if (code == 401 || code == 423 || code == 426) return _InPostOutcome.retryable; // sign in again / blocked: keep it queued
    if (code == 409) {
      String c = '';
      try { final j = jsonDecode(body); if (j is Map) c = (j['code'] ?? '').toString(); } catch (_) {}
      // Phase 0 (17 Oct audit A1): NOT a success. The server already has a DIFFERENT open session;
      // this record was not stored. Before, the phone said "clocked in", marked it verified /
      // "Synced" and deleted its selfie. Final (posted = 3), listed as not accepted.
      if (c == 'ALREADY_CLOCKED_IN') return _InPostOutcome.rejected;
      if (c == 'CONSENT_REQUIRED') {
        // No accepted consent on the server (D-86): keep the clock-in queued; it is
        // sent after the employee accepts the notice at the next sign-in.
        return _InPostOutcome.retryable;
      }
      return _InPostOutcome.rejected; // GEOFENCE_REFUSED, SELFIE_REQUIRED, TIMEZONE_NOT_ALLOWED: final
    }
    if (code == 400 || code == 422) return _InPostOutcome.rejected;   // v10.5: the payload can never pass

    if (up.contains('ID_COLLISION')) return _InPostOutcome.collision;
    if (up.contains('DUPLICATE')) return _InPostOutcome.success;

    // Phase 0 (audit A2): stored but refused (offline rules, §30.9) — final, never "Synced"
    if ((code == 200 || code == 201) && storedButRefused(body)) return _InPostOutcome.rejected;
    if (code == 200 || code == 201) {
      if (up.contains('SUCCESS')) return _InPostOutcome.success;
      if (up.contains('ORA-') || error.isNotEmpty) return _InPostOutcome.permanent;
      return status.trim().isEmpty ? _InPostOutcome.success : _InPostOutcome.permanent;
    }
    if (up.contains('RETRY')) return _InPostOutcome.retryable;
    if (code == 404 || code == 408 || code == 425 || code == 429) {
      return _InPostOutcome.retryable;
    }
    if (code >= 400 && code < 500) return _InPostOutcome.permanent;
    return _InPostOutcome.retryable; // 5xx / 555 / 0
  }

  http.Response? _lastResponse;

  /// v10.5 (audit 3): ONLINE clock-in — sends this record now and tells the caller what the server
  /// said, so the phone shows "clocked in" only after the server accepted it. A refusal comes back
  /// with the server's code and message (and geo.distanceM); the caller undoes the local record.
  Future<ClockInPostResult> postNow(AttendanceModel model, Uint8List? uploadBytes) async {
    final id = model.attendance_in_id?.toString() ?? '';
    if (uploadBytes != null && uploadBytes.isNotEmpty) model.profile = base64Encode(uploadBytes);
    _lastResponse = null;
    final outcome = await _postToApi(model);
    final r = _lastResponse;
    String code = '', message = '';
    num? distance;
    DateTime? openSince;
    Map<String, dynamic>? openSession;
    String? geoReason;
    var checks = const <Map<String, dynamic>>[];
    try {
      final j = jsonDecode(r?.body ?? '');
      if (j is Map) {
        code = '${j['code'] ?? ''}';
        message = j['message'] is List ? (j['message'] as List).join('\n') : '${j['message'] ?? ''}';
        final geo = j['geo'];
        if (geo is Map && geo['distanceM'] is num) distance = geo['distanceM'] as num;
        if (geo is Map && geo['reason'] is String) geoReason = geo['reason'] as String;
        final cl = j['checks'];
        if (cl is List) checks = [for (final c in cl) if (c is Map) Map<String, dynamic>.from(c)];
        final ses = j['session'];
        if (ses is Map) {
          openSince = DateTime.tryParse('${ses['clockInAt'] ?? ''}')?.toLocal();
          openSession = Map<String, dynamic>.from(ses);
        }
      }
    } catch (_) {}
    if (outcome == _InPostOutcome.success) {
      await markAsPosted(id);
      // v10.10: the server's 200 for this exact record IS the confirmation — mark it verified, or
      // the clock-out sync dialog listed an accepted clock-in as "Pending" (seen on a test phone)
      try { await _dbHelper.markVerified(DBHelper.attendanceTable, 'attendance_in_id', id); } catch (_) {}
      await deleteSelfie(id);
    }
    return ClockInPostResult(ok: outcome == _InPostOutcome.success, rejected: outcome == _InPostOutcome.rejected,
        status: r?.statusCode ?? 0, code: code, message: message, distanceM: distance, openSince: openSince, openSession: openSession, geoReason: geoReason, checks: checks);
  }

  /// v10.5: the date / time strings exactly as sent (the clientRef seed, WfApi.clockInSeed).
  Map<String, String> refFields(AttendanceModel m) =>
      {'attendance_in_date': _getDateString(m.attendance_in_date), 'attendance_in_time': _getTimeString(m.attendance_in_time)};

  Future<_InPostOutcome> _postToApi(AttendanceModel model) async {
    if (model.attendance_in_id == null ||
        model.attendance_in_id.toString().isEmpty) {
      model.attendance_in_id = const Uuid().v4();
      debugPrint('⚠️ [AttendanceRepo] Generated new ID: ${model.attendance_in_id}');
    }

    try {
      final String dateStr = _getDateString(model.attendance_in_date);
      final String timeStr = _getTimeString(model.attendance_in_time);

      debugPrint('🌐 [AttendanceRepo] POST → $_postApiUrl');
      debugPrint('🆔 ID: ${model.attendance_in_id}');
      debugPrint('📅 Date: $dateStr');
      debugPrint('🕐 Time: $timeStr');
      debugPrint('👤 Emp: ${model.emp_id} | ${model.emp_name}');
      debugPrint('🏢 Co: ${model.company_code}');

      final Map<String, dynamic> payload = {
        'attendance_in_id': clipBytes(model.attendance_in_id?.toString(), _maxIdBytes),
        'attendance_in_date': dateStr,
        'attendance_in_time': timeStr,
        'emp_id': clipBytes(model.emp_id?.toString(), _maxEmpBytes),
        'emp_name': clipBytes(model.emp_name?.toString(), _maxNameBytes),
        'job': clipBytes(model.job?.toString(), _maxNameBytes),
        'lat_in': clipBytes(model.lat_in?.toString(), _maxLatLngBytes),
        'lng_in': clipBytes(model.lng_in?.toString(), _maxLatLngBytes),
        'city': clipBytes(model.city?.toString(), _maxNameBytes),
        'address': clipBytes(model.address?.toString(), _maxAddressBytes),
        'location_name': clipBytes(model.location_name?.toString(), _maxLocNameBytes),
        'company_code': model.company_code ?? '',
        'attendance_mode': (model.attendance_mode ?? 'online').toString(),
        // v10.6 (audit 2): the exact instant (rows from before 10.6: null → the date / time text)
        'at_utc': model.at_utc ?? (model.attendance_in_time is DateTime ? (model.attendance_in_time as DateTime).toUtc().toIso8601String() : null),
      };

      Uint8List? rawProfileBytes = await _getProfileBytes(model.profile);
      if (rawProfileBytes != null && rawProfileBytes.isNotEmpty) {
        rawProfileBytes = await compressForUpload(rawProfileBytes);
        final String b64 = base64Encode(rawProfileBytes);
        payload['profile'] = b64;
        debugPrint(
          '📸 [AttendanceRepo] Profile (full quality): ${rawProfileBytes.length} B '
              '→ ${b64.length} chars base64',
        );
      } else {
        debugPrint('📸 [AttendanceRepo] No profile image');
      }

      debugPrint('📦 [AttendanceRepo] Payload keys: ${payload.keys.toList()}');

      final String jsonBody = jsonEncode(payload);
      final Stopwatch sw = Stopwatch()..start();
      // New server: selfie → POST /files, then POST /attendance/clock-in
      final response = await WfApi.clockInFromLegacy(payload)
          .timeout(const Duration(seconds: 120));
      sw.stop();
      uploadBytes += utf8.encode(jsonBody).length;
      uploadMs    += sw.elapsedMilliseconds;

      final bodyPreview = response.body.length > 300
          ? '${response.body.substring(0, 300)}…'
          : response.body;
      debugPrint('📡 [AttendanceRepo] Response ${response.statusCode}: $bodyPreview');

      final outcome = _classify(response.statusCode, response.body);
      _lastResponse = response;
      if (outcome != _InPostOutcome.success) {
        await _dbHelper.markInSyncFailure(
          model.attendance_in_id.toString(),
          'HTTP ${response.statusCode}: $bodyPreview',
          permanent: outcome == _InPostOutcome.permanent,
          rejected: outcome == _InPostOutcome.rejected,
        );
      }
      return outcome;
    } catch (e) {
      debugPrint('❌ [AttendanceRepo] Exception: $e');
      await _dbHelper.markInSyncFailure(
          model.attendance_in_id.toString(), 'EXC: ${AppErrors.friendly(e)}');   // owner (19 Oct, errors): no raw text kept
      return _InPostOutcome.retryable;
    }
  }

  /// Retry only transient failures, with backoff. Collision/permanent return
  /// immediately.
  Future<_InPostOutcome> _postWithRetry(AttendanceModel model) async {
    _InPostOutcome last = _InPostOutcome.retryable;
    for (int attempt = 1; attempt <= _maxAttemptsPerSync; attempt++) {
      last = await _postToApi(model);
      if (last != _InPostOutcome.retryable) return last;
      if (attempt < _maxAttemptsPerSync) {
        await Future.delayed(_baseBackoff * attempt);
      }
    }
    return last;
  }

  /// Server said another clock-in already owns this id (ID_COLLISION).
  /// Bump the serial in the id, move the local row and any live prefs to it.
  Future<String?> _resolveCollision(String oldId) async {
    final parts = oldId.split('-');
    final int? serial = int.tryParse(parts.last);
    if (serial == null) return null;
    String newId = oldId;
    int next = serial;
    for (int i = 0; i < 20; i++) {
      next++;
      parts[parts.length - 1] = next.toString().padLeft(3, '0');
      newId = parts.join('-');
      if (!await idExists(newId)) break;
    }
    if (newId == oldId) return null;

    await _dbHelper.renameAttendanceInId(oldId, newId);
    // Keep a clock-out written under the old id attached to this session.
    try {
      final db = await _dbHelper.database;
      await db.rawUpdate(
        'UPDATE ${DBHelper.attendanceOutTable} SET attendance_out_id = ? '
            'WHERE attendance_out_id = ? AND posted = 0',
        [newId, oldId],
      );
    } catch (_) {}

    final prefs = await SharedPreferences.getInstance();
    for (final k in ['currentAttendanceId', 'attendanceId', 'clockInAttendanceId']) {
      if (prefs.getString(k) == oldId) await prefs.setString(k, newId);
    }
    final int localSerial = prefs.getInt('attendanceSerialCounter') ?? 1;
    if (next + 1 > localSerial) await prefs.setInt('attendanceSerialCounter', next + 1);

    // move the stored selfie with the row
    try {
      final f = await selfieFile(oldId);
      if (await f.exists()) await f.rename((await selfieFile(newId)).path);
    } catch (_) {}

    debugPrint('🔁 [AttendanceRepo] ID_COLLISION: $oldId → $newId');
    return newId;
  }

  // ─────────────────────────────────────────────
  // SYNC – push all unposted records to API
  // ─────────────────────────────────────────────
  Future<void> syncUnposted() async {
    await syncUnpostedWithBytes({});
  }

  Future<void> syncUnpostedWithBytes(Map<String, Uint8List> bytesCache) async {
    if (WfOutbox.capturing) await WfOutbox.waitWhile(() => _syncInProgress);   // v10.5: sign-out waits
    if (_syncInProgress) {
      debugPrint('⏭️ [AttendanceRepo] sync already running — skipped');
      return;
    }
    _syncInProgress = true;
    try {
      final unposted = await getUnposted();

      if (unposted.isEmpty) {
        debugPrint('ℹ️ [AttendanceRepo] No unposted records to sync.');
        return;
      }

      debugPrint('🔄 [AttendanceRepo] Syncing ${unposted.length} unposted record(s)...');

      for (final model in unposted) {
        await _syncOne(model, bytesCache);
      }
    } finally {
      _syncInProgress = false;
    }
  }

  /// Posts ONE record (used by the sync loop and the Sync dialog).
  /// Returns true when the row is now posted on the server.
  Future<bool> syncOne(AttendanceModel model, Map<String, Uint8List> bytesCache) async {
    final id = model.attendance_in_id?.toString() ?? '';
    if (id.isEmpty) return false;
    // sync audit (20 Oct, risk 3): like the clock-out — never at the same time as the loop
    // (the same clock-in posted twice at once); the loop may have sent it meanwhile
    await WfOutbox.waitWhile(() => _syncInProgress);
    final state = await _postedState(id);
    if (state == 1) return true;
    if (state != 0) return false;   // gone, or refused for good by the loop just now
    return _syncOne(model, bytesCache);
  }

  /// The row's `posted` value (null when the row is gone; 0 = still waiting, 1 = sent).
  Future<int?> _postedState(String id) async {
    final db = await _dbHelper.database;
    final res = await db.query(DBHelper.attendanceTable, columns: ['posted'],
        where: 'attendance_in_id = ?', whereArgs: [id], limit: 1);
    return res.isEmpty ? null : (res.first['posted'] as num?)?.toInt() ?? 0;
  }

  Future<bool> _syncOne(AttendanceModel model, Map<String, Uint8List> bytesCache) async {
    String id = model.attendance_in_id?.toString() ?? '';
    if (id.isEmpty) return false;
    if (_held.contains(id) && WfOutbox.capturing) await waitForRelease(id);   // v10.5: sign-out waits
    if (_held.contains(id)) {
      debugPrint('⏸️ [AttendanceRepo] $id still being enriched — not posted yet');
      return false;
    }

    // Full-quality selfie: RAM cache first, then the on-disk copy
    // (survives restarts). Falls back to the DB thumbnail.
    Uint8List? bytes = bytesCache[id] ?? await readSelfie(id);
    if (bytes != null && bytes.isNotEmpty) {
      model.profile = base64Encode(bytes);
      debugPrint('📸 [AttendanceRepo] Using stored selfie for $id (${bytes.length} B)');
    }

    // device audit (20 Oct): an earlier shift's clock-out still on the phone goes first — sent
    // after this clock-in, the server closed THIS new session with it
    if (!await AttendanceOutRepository().sendEarlierClockOutsFirst(id)) {
      debugPrint('⏸️ [AttendanceRepo] $id waits for the earlier clock-out to be sent first');
      return false;
    }

    // device audit (20 Oct): one send per clock-in across the screen and the shift service — the
    // other isolate holding its lease is sending it; under the lease, a row it sent meanwhile is
    // not sent again
    final leaseKey = 'in|$id';
    final r = await WfQueueLock.withLease<bool>(leaseKey, () async {
      final now = await _postedState(id);
      if (now != 0) return now == 1;
      return _postAndMark(model, id, bytesCache);
    });
    if (r == null) debugPrint('⏭️ [AttendanceRepo] $id sent by the other side of the app — skipped');
    return r ?? false;
  }

  Future<bool> _postAndMark(AttendanceModel model, String id, Map<String, Uint8List> bytesCache) async {
    _InPostOutcome outcome = await _postWithRetry(model);

    if (outcome == _InPostOutcome.collision) {
      final newId = await _resolveCollision(id);
      if (newId != null) {
        model.attendance_in_id = newId;
        id = newId;
        outcome = await _postWithRetry(model);
      }
    }

    switch (outcome) {
      case _InPostOutcome.success:
        await markAsPosted(id);
        // The server's answer (200, or duplicate: true = "already stored") is the
        // confirmation (guide §5.4, Mobile API §3.4): no separate verify for clock-in.
        // /attendance/verify does not return clock-in refs, so without this the row
        // was re-queued forever and blocked the clock-out sync gate.
        await _dbHelper.markVerified(DBHelper.attendanceTable, 'attendance_in_id', id);
        bytesCache.remove(id);
        await deleteSelfie(id);
        debugPrint('✅ [AttendanceRepo] Marked posted: $id');
        return true;
      case _InPostOutcome.permanent:
        debugPrint('🛑 [AttendanceRepo] permanently rejected (posted=2): $id');
        return false;
      case _InPostOutcome.rejected:
        debugPrint('🛑 [AttendanceRepo] refused by the server (posted=3, final): $id');
        return false;
      case _InPostOutcome.collision:
      case _InPostOutcome.retryable:
        debugPrint('⏸️ [AttendanceRepo] still pending: $id');
        return false;
    }
  }

  Future<List<Map<String, dynamic>>> getFailed() =>
      _dbHelper.getFailedAttendanceIn();

  Future<int> requeue(String id) => _dbHelper.requeueAttendanceIn(id);

  // ─────────────────────────────────────────────
  // HELPER – Date → "MM/dd/yyyy"
  // ─────────────────────────────────────────────
  String _getDateString(dynamic value) => sentDate(value);

  /// Pure: a clock-in date as it is SENT (MM/dd/yyyy) — also the clientRef seed, so Sync details
  /// rebuilds the same ref from the stored row (16 Oct: "16-Oct-2026" gave another ref and every
  /// clock-in read "Not received yet").
  static String sentDate(dynamic value) {
    final fmt = DateFormat('MM/dd/yyyy');
    if (value == null) return '';
    if (value is DateTime) return fmt.format(value);
    if (value is String && value.isNotEmpty) {
      try {
        fmt.parse(value);
        return value;
      } catch (_) {}
      try {
        return fmt.format(DateFormat('dd-MMM-yyyy').parse(value));
      } catch (_) {}
      try {
        return fmt.format(DateTime.parse(value));
      } catch (_) {}
      return value;
    }
    return '';
  }

  // ─────────────────────────────────────────────
  // HELPER – Time → "HH:mm:ss"
  // ─────────────────────────────────────────────
  String _getTimeString(dynamic value) {
    if (value == null) return '';
    if (value is DateTime) {
      return '${value.hour.toString().padLeft(2, '0')}:'
          '${value.minute.toString().padLeft(2, '0')}:'
          '${value.second.toString().padLeft(2, '0')}';
    }
    return value.toString();
  }

  // ─────────────────────────────────────────────
  // HELPER – Profile: Uint8List or base64 String
  // ─────────────────────────────────────────────
  Future<Uint8List?> _getProfileBytes(dynamic profile) async {
    if (profile == null) return null;
    if (profile is Uint8List) return WfVault.open(profile);
    if (profile is List<int>) return WfVault.open(profile);
    if (profile is String && profile.isNotEmpty) {
      try {
        return base64Decode((await WfVault.openText(profile))!);   // v10.6: decrypted only to upload
      } catch (_) {
        return null;
      }
    }
    return null;
  }
}
