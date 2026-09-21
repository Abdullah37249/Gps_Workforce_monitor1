import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:intl/intl.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:uuid/uuid.dart';

import '../Database/db_helper.dart';
import 'attendance_repository.dart';
import '../Models/attendanceOut_model.dart';
import '../Services/remote_config_service.dart';

/// Outcome of one POST so the caller can decide retry vs. give-up.
enum _PostOutcome { success, retryable, permanent }

class AttendanceOutRepository {
  final DBHelper _dbHelper = DBHelper();

  static String get _postApiUrl => RemoteConfigService.getAttendanceOutUrl();

  // ── Server column limits (ATTENDANCE_OUT, BYTE semantics) ────────────────
  static const int _maxAddressBytes      = 480;   // ADDRESS       VARCHAR2(500 BYTE)
  static const int _maxLocationNameBytes = 190;   // LOCATION_NAME VARCHAR2(200 BYTE)
  static const int _maxReasonBytes       = 50;    // REASON        VARCHAR2(50 BYTE)
  static const int _maxIdBytes           = 50;    // ATTENDANCE_OUT_ID VARCHAR2(50)

  /// ORDS implicit VARCHAR2 bind limit is 32,767 bytes. Keep a buffer.
  static const int maxImageBase64Chars   = 24000;

  // ── Retry policy ─────────────────────────────────────────────────────────
  static const int _maxAttemptsPerSync = 3;
  static const Duration _baseBackoff   = Duration(seconds: 2);

  // ── Guard so two timers cannot sync the same rows concurrently ───────────
  static bool _syncInProgress = false;

  // ── Rows being enriched (image/GPS) — sync must not post them half-done ──
  static final Set<String> _held = <String>{};
  static void hold(String id)    => _held.add(id);
  static void release(String id) => _held.remove(id);

  // ══════════════════════════════════════════════════════════════════════════
  // READ
  // ══════════════════════════════════════════════════════════════════════════

  Future<List<AttendanceOutModel>> getAll() async {
    try {
      final rows = await _dbHelper.getAll(DBHelper.attendanceOutTable);
      debugPrint('📊 [OutRepo] getAll: ${rows.length} row(s)');
      return rows.map((r) => AttendanceOutModel.fromMap(r)).toList();
    } catch (e, st) {
      debugPrint('❌ [OutRepo] getAll: $e\n$st');
      return [];
    }
  }

  Future<List<AttendanceOutModel>> getUnposted() async {
    try {
      final rows = await _dbHelper.getUnposted(DBHelper.attendanceOutTable);
      debugPrint('📊 [OutRepo] getUnposted: ${rows.length} row(s)');
      return rows.map((r) => AttendanceOutModel.fromMap(r)).toList();
    } catch (e, st) {
      debugPrint('❌ [OutRepo] getUnposted: $e\n$st');
      return [];
    }
  }

  /// Rows the server permanently rejected (posted = 2).
  Future<List<Map<String, dynamic>>> getFailed() =>
      _dbHelper.getFailedAttendanceOut();

  Future<AttendanceOutModel?> getById(String id) async {
    final all = await getAll();
    try {
      return all.firstWhere((r) => r.attendance_out_id?.toString() == id);
    } catch (_) {
      return null;
    }
  }

  Future<bool> idExists(String id) async {
    try {
      final db = await _dbHelper.database;
      final res = await db.rawQuery(
        'SELECT COUNT(*) AS cnt FROM ${DBHelper.attendanceOutTable} '
            'WHERE attendance_out_id = ?',
        [id],
      );
      return ((res.first['cnt'] as int?) ?? 0) > 0;
    } catch (e) {
      debugPrint('❌ [OutRepo] idExists: $e');
      return false;
    }
  }

  // ══════════════════════════════════════════════════════════════════════════
  // WRITE
  // ══════════════════════════════════════════════════════════════════════════

  Future<int> add(AttendanceOutModel model) async {
    model.attendance_out_id ??= const Uuid().v4();
    model.reason ??= 'manual';

    // Company code fallback: a NULL company_code row is invisible to
    // getUnposted() forever, so never let it be null.
    model.company_code ??= await DBHelper.getCompanyCodeAsync();

    final map = model.toMap();
    debugPrint('📝 [OutRepo] add id=${model.attendance_out_id} '
        'emp=${model.emp_id} reason=${model.reason} '
        'image=${model.clock_out_image?.length ?? 0} chars');
    try {
      final result = await _dbHelper.insert(DBHelper.attendanceOutTable, map);
      debugPrint('✅ [OutRepo] SQLite insert rowId=$result');
      return result;
    } catch (e, st) {
      debugPrint('❌ [OutRepo] SQLite insert failed: $e\n$st');
      rethrow;
    }
  }

  /// Updates enrichment fields on an already-inserted row without touching
  /// posted / id. Used by the two-phase fast clock-out (row first, GPS later).
  Future<int> updateEnrichment(
      String id, {
        String? latOut,
        String? lngOut,
        String? address,
        String? locationName,
        String? clockOutImage,
        String? totalTime,
      }) async {
    final db = await _dbHelper.database;
    final values = <String, Object?>{
      if (latOut != null) 'lat_out': latOut,
      if (lngOut != null) 'lng_out': lngOut,
      if (address != null) 'address': address,
      if (locationName != null) 'location_name': locationName,
      if (clockOutImage != null) 'clock_out_image': clockOutImage,
      if (totalTime != null) 'total_time': totalTime,
    };
    if (values.isEmpty) return 0;
    // Only enrich rows that are still pending — never rewrite a posted row.
    return await db.update(
      DBHelper.attendanceOutTable,
      values,
      where: 'attendance_out_id = ? AND posted = 0',
      whereArgs: [id],
    );
  }

  Future<int> markAsPosted(String id) =>
      _dbHelper.markAsPosted(DBHelper.attendanceOutTable, 'attendance_out_id', id);

  Future<int> delete(String id) =>
      _dbHelper.delete(DBHelper.attendanceOutTable, 'attendance_out_id', id);

  Future<int> requeue(String id) => _dbHelper.requeueAttendanceOut(id);

  // ══════════════════════════════════════════════════════════════════════════
  // PAYLOAD — explicit, string-typed, byte-clipped, locale-proof
  // ══════════════════════════════════════════════════════════════════════════

  static String _clipBytes(String? s, int maxBytes) {
    if (s == null || s.isEmpty) return '';
    if (utf8.encode(s).length <= maxBytes) return s;
    // Walk back by code points until it fits — never split a UTF-8 sequence.
    final runes = s.runes.toList();
    var end = runes.length;
    while (end > 0) {
      final candidate = String.fromCharCodes(runes.sublist(0, end));
      if (utf8.encode(candidate).length <= maxBytes) return candidate;
      end--;
    }
    return '';
  }

  static String _dateString(dynamic v) {
    // Server does TO_DATE(:d, 'DD-Mon-YYYY') → month must be English.
    final fmt = DateFormat('dd-MMM-yyyy', 'en_US');
    if (v is DateTime) return fmt.format(v);
    if (v is String && v.isNotEmpty) {
      try { return fmt.format(DateTime.parse(v)); } catch (_) {}
      try { return fmt.format(DateFormat('dd-MMM-yyyy', 'en_US').parse(v)); } catch (_) {}
      return v; // already in server format
    }
    return fmt.format(DateTime.now());
  }

  static String _timeString(dynamic v) {
    if (v is DateTime) return DateFormat('HH:mm:ss').format(v);
    if (v is String && v.isNotEmpty) {
      try { return DateFormat('HH:mm:ss').format(DateTime.parse(v)); } catch (_) {}
      return v;
    }
    return DateFormat('HH:mm:ss').format(DateTime.now());
  }

  static String _distanceString(dynamic v) {
    final d = v is num ? v.toDouble() : double.tryParse(v?.toString() ?? '') ?? 0.0;
    if (d.isNaN || d.isInfinite || d < 0) return '0.000';
    return d.toStringAsFixed(3); // always '.' decimal separator
  }

  Map<String, dynamic> buildPayload(AttendanceOutModel m) {
    String? image = m.clock_out_image;
    if (image != null && (image.isEmpty || image.length > maxImageBase64Chars)) {
      // Oversize image would fail the ORDS 32 KB bind. Drop it rather than
      // lose the whole clock-out; the VM compresses on capture so this is a
      // safety net for legacy rows only.
      debugPrint('⚠️ [OutRepo] image ${image.length} chars > $maxImageBase64Chars — dropped');
      image = null;
    }
    return {
      'attendance_out_id'  : _clipBytes(m.attendance_out_id?.toString(), _maxIdBytes),
      'attendance_out_date': _dateString(m.attendance_out_date),
      'attendance_out_time': _timeString(m.attendance_out_time),
      'total_time'         : (m.total_time?.toString() ?? '00:00:00'),
      'emp_id'             : (m.emp_id ?? '').toString(),
      'lat_out'            : (m.lat_out?.toString() ?? ''),
      'lng_out'            : (m.lng_out?.toString() ?? ''),
      'total_distance'     : _distanceString(m.total_distance),
      'address'            : _clipBytes(m.address?.toString(), _maxAddressBytes),
      'reason'             : _clipBytes(m.reason ?? 'manual', _maxReasonBytes),
      'company_code'       : m.company_code ?? '',
      'location_name'      : _clipBytes(m.location_name, _maxLocationNameBytes),
      'clock_out_image'    : image,                       // null, never ''
      'battery_used'       : m.battery_used?.toString(),  // VARCHAR2 on server
      'attendance_mode'    : m.attendance_mode ?? 'online',
    };
  }

  // ══════════════════════════════════════════════════════════════════════════
  // POST
  // ══════════════════════════════════════════════════════════════════════════

  /// Interprets the server reply. The PL/SQL handler catches every error and
  /// (on old deployments) still answers HTTP 200 with {"status":"ORA-..."},
  /// so the body MUST be inspected — the status code alone is not proof.
  _PostOutcome _classify(int code, String body) {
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
    final up = status.toUpperCase();

    // Idempotent: already on server → treat as posted.
    if (up.contains('DUPLICATE') ||
        up.contains('ORA-00001') ||
        up.contains('UNIQUE CONSTRAINT') ||
        code == 409) {
      return _PostOutcome.success;
    }

    if (code == 200 || code == 201) {
      if (up.contains('SUCCESS')) return _PostOutcome.success;
      if (up.contains('ORA-') || error.isNotEmpty) {
        debugPrint('❌ [OutRepo] HTTP 200 but server reported failure: $status');
        return _PostOutcome.permanent;
      }
      // Body did not say SUCCESS. Older handler versions sometimes return an
      // empty body on success; accept only if there is no error signal.
      return status.trim().isEmpty ? _PostOutcome.success : _PostOutcome.permanent;
    }

    // Handler now says RETRY (500) for transient DB errors.
    if (up.contains('RETRY') || error.toUpperCase().contains('RETRY')) {
      return _PostOutcome.retryable;
    }
    // Not-found / timeout / rate-limit are NOT payload errors — keep retrying.
    if (code == 404 || code == 408 || code == 425 || code == 429) {
      return _PostOutcome.retryable;
    }
    // Server rejected the payload → same bytes will never succeed.
    if (code >= 400 && code < 500) return _PostOutcome.permanent;

    // 5xx, 555 (ORDS), 0 → transient.
    return _PostOutcome.retryable;
  }

  Future<_PostOutcome> _postOnce(AttendanceOutModel model, String jsonBody) async {
    final timeout = Duration(seconds: max(15, RemoteConfigService.getApiTimeout()));
    try {
      final Stopwatch sw = Stopwatch()..start();
      final resp = await http
          .post(
        Uri.parse(_postApiUrl),
        headers: const {
          'Content-Type': 'application/json',
          'Accept'      : 'application/json',
        },
        body: jsonBody,
      )
          .timeout(timeout);
      sw.stop();
      AttendanceRepository.uploadBytes += utf8.encode(jsonBody).length;
      AttendanceRepository.uploadMs    += sw.elapsedMilliseconds;

      final bodyPreview = resp.body.length > 300 ? '${resp.body.substring(0, 300)}…' : resp.body;
      debugPrint('📡 [OutRepo] ${model.attendance_out_id} → HTTP ${resp.statusCode}: $bodyPreview');

      final outcome = _classify(resp.statusCode, resp.body);
      if (outcome != _PostOutcome.success) {
        await _dbHelper.markOutSyncFailure(
          model.attendance_out_id.toString(),
          'HTTP ${resp.statusCode}: $bodyPreview',
          permanent: outcome == _PostOutcome.permanent,
        );
      }
      return outcome;
    } on TimeoutException {
      await _dbHelper.markOutSyncFailure(model.attendance_out_id.toString(), 'timeout ${timeout.inSeconds}s');
      return _PostOutcome.retryable;
    } on SocketException catch (e) {
      await _dbHelper.markOutSyncFailure(model.attendance_out_id.toString(), 'network: ${e.message}');
      return _PostOutcome.retryable;
    } catch (e) {
      await _dbHelper.markOutSyncFailure(model.attendance_out_id.toString(), e.toString());
      return _PostOutcome.retryable;
    }
  }

  Future<_PostOutcome> _postWithRetry(AttendanceOutModel model) async {
    final payload  = buildPayload(model);
    final jsonBody = jsonEncode(payload);

    final safeLog = Map<String, dynamic>.from(payload)
      ..['clock_out_image'] = '[${payload['clock_out_image']?.length ?? 0} chars]';
    debugPrint('📡 [OutRepo] POST $_postApiUrl (${(jsonBody.length / 1024).toStringAsFixed(1)} KB) $safeLog');

    for (int attempt = 1; attempt <= _maxAttemptsPerSync; attempt++) {
      final outcome = await _postOnce(model, jsonBody);
      if (outcome != _PostOutcome.retryable) return outcome;
      if (attempt < _maxAttemptsPerSync) {
        final wait = _baseBackoff * pow(2, attempt - 1).toInt();
        debugPrint('⏳ [OutRepo] attempt $attempt failed — retry in ${wait.inSeconds}s');
        await Future.delayed(wait);
      }
    }
    return _PostOutcome.retryable; // caller leaves posted=0 for the next sync
  }

  // ══════════════════════════════════════════════════════════════════════════
  // SYNC
  // ══════════════════════════════════════════════════════════════════════════

  /// Returns (posted, failedPermanently, stillPending).
  Future<({int posted, int failed, int pending})> syncUnposted() async {
    if (_syncInProgress) {
      debugPrint('⏭️ [OutRepo] sync already running — skipped');
      return (posted: 0, failed: 0, pending: 0);
    }
    _syncInProgress = true;
    int posted = 0, failed = 0, pending = 0;
    try {
      final unposted = await getUnposted();
      if (unposted.isEmpty) return (posted: 0, failed: 0, pending: 0);

      // Dedup by id (REPLACE inserts can't duplicate, but be safe).
      final unique = <String, AttendanceOutModel>{};
      for (final r in unposted) {
        final id = r.attendance_out_id?.toString() ?? '';
        if (id.isEmpty) continue;
        if (_held.contains(id)) {
          debugPrint('⏭️ [OutRepo] $id held (enrichment in progress) — skipped this pass');
          pending++;
          continue;
        }
        unique[id] = r;
      }
      debugPrint('🔄 [OutRepo] syncing ${unique.length} record(s)');

      for (final model in unique.values) {
        final id = model.attendance_out_id.toString();
        switch (await _postWithRetry(model)) {
          case _PostOutcome.success:
            await markAsPosted(id);
            posted++;
            debugPrint('✅ [OutRepo] $id posted');
          case _PostOutcome.permanent:
            failed++;
            debugPrint('🛑 [OutRepo] $id permanently rejected (posted=2)');
          case _PostOutcome.retryable:
            pending++;
            debugPrint('⏸️ [OutRepo] $id still pending');
        }
      }
      debugPrint('📊 [OutRepo] sync done — posted=$posted failed=$failed pending=$pending');
      return (posted: posted, failed: failed, pending: pending);
    } finally {
      _syncInProgress = false;
    }
  }

  /// Posts ONE record (used by the Sync dialog). True = now on server.
  Future<bool> syncOne(AttendanceOutModel model) async {
    final id = model.attendance_out_id?.toString() ?? '';
    if (id.isEmpty || _held.contains(id)) return false;
    final outcome = await _postWithRetry(model);
    if (outcome == _PostOutcome.success) {
      await markAsPosted(id);
      return true;
    }
    return false;
  }

  /// Is *this* record still waiting? (Callers used to check "any unposted",
  /// which let one stuck row keep everyone's restore flags alive.)
  Future<bool> isPending(String id) async {
    final db = await _dbHelper.database;
    final res = await db.rawQuery(
      'SELECT COUNT(*) AS c FROM ${DBHelper.attendanceOutTable} '
          'WHERE attendance_out_id = ? AND posted = 0',
      [id],
    );
    return ((res.first['c'] as int?) ?? 0) > 0;
  }

  // ══════════════════════════════════════════════════════════════════════════
  // ONE-TIME RECOVERY of rows lost to the HTTP-200-on-error handler
  // ══════════════════════════════════════════════════════════════════════════

  /// Rows marked posted=1 by the old code may never have reached Oracle.
  /// Re-posting is safe: the server answers DUPLICATE for rows it already has.
  /// Runs once per install (pref-gated), only for the last [days] days.
  Future<void> recoverPossiblyLostRecords({int days = 7, int maxRows = 10}) async {
    const prefKey = 'out_recovery_v18_done';
    final prefs = await SharedPreferences.getInstance();
    if (prefs.getBool(prefKey) ?? false) return;

    try {
      final db = await _dbHelper.database;
      final cutoff = DateTime.now().subtract(Duration(days: days));
      final rows = await db.query(
        DBHelper.attendanceOutTable,
        // rows already re-verified keep last_sync_error = 'recovery: …'
        where: "posted = 1 AND (last_sync_error IS NULL OR last_sync_error NOT LIKE 'recovery%')",
        orderBy: 'rowid DESC',
      );

      int requeued = 0;
      for (final r in rows) {
        if (requeued >= maxRows) break; // small batches; rest on next launch
        final dateStr = r['attendance_out_date']?.toString() ?? '';
        DateTime? d;
        try { d = DateFormat('dd-MMM-yyyy', 'en_US').parse(dateStr); } catch (_) {}
        if (d == null || d.isBefore(cutoff)) continue;
        await db.update(
          DBHelper.attendanceOutTable,
          {'posted': 0, 'last_sync_error': 'recovery: re-verify with server'},
          where: 'attendance_out_id = ?',
          whereArgs: [r['attendance_out_id']],
        );
        requeued++;
      }
      debugPrint('🩹 [OutRepo] recovery: re-queued $requeued row(s) from last $days days');
      // Only mark done when nothing was left to re-queue in this pass.
      if (requeued < maxRows) await prefs.setBool(prefKey, true);
      if (requeued > 0) await syncUnposted();
    } catch (e) {
      debugPrint('❌ [OutRepo] recovery error: $e');
    }
  }
}
