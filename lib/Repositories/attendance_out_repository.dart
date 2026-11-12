import 'package:connectivity_plus/connectivity_plus.dart';
import '../Services/wf_api.dart';
import '../Services/wf_evidence.dart';
import '../Services/wf_outbox.dart';
import '../Services/wf_queue_lock.dart';
import '../Services/wf_vault.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import '../Services/wf_overtime_rules.dart';
import 'package:flutter/foundation.dart';
import 'package:intl/intl.dart';
import 'package:uuid/uuid.dart';

import '../Database/db_helper.dart';
import 'attendance_repository.dart';
import '../Models/attendanceOut_model.dart';
import '../Services/remote_config_service.dart';
import '../Services/wf_server.dart';
import '../ui/app_strings.dart';

/// Outcome of one POST so the caller can decide retry vs. give-up.
enum _PostOutcome { success, retryable, permanent, rejected }

class AttendanceOutRepository {
  final DBHelper _dbHelper = DBHelper();

  static String get _postApiUrl => '${WfServer.mobile}/attendance/clock-out';

  // ── Server column limits (ATTENDANCE_OUT, BYTE semantics) ────────────────
  static const int _maxAddressBytes      = 480;   // ADDRESS       VARCHAR2(500 BYTE)
  static const int _maxLocationNameBytes = 190;   // LOCATION_NAME VARCHAR2(200 BYTE)
  static const int _maxReasonBytes       = 50;    // REASON        VARCHAR2(50 BYTE)
  static const int _maxIdBytes           = 50;    // ATTENDANCE_OUT_ID VARCHAR2(50)

  /// ORDS implicit VARCHAR2 bind limit is 32,767 bytes. Keep a buffer.
  // v10.5 (audit 4): the new server takes a JPEG up to 2 MB (the old 24 000-char Oracle limit is gone)
  static const int maxImageBase64Chars   = 2800000;

  // ── Retry policy ─────────────────────────────────────────────────────────
  static const int _maxAttemptsPerSync = 3;
  static const Duration _baseBackoff   = Duration(seconds: 2);

  // ── Guard so two timers cannot sync the same rows concurrently ───────────
  static bool _syncInProgress = false;

  // ── Rows being enriched (image/GPS) — sync must not post them half-done ──
  static final Set<String> _held = <String>{};
  /// Device audit (20 Oct): clock-outs [syncOne] is sending right now — the loop skips them
  /// (both posted the same clock-out at once; the server answered the second "duplicate").
  static final Set<String> _sendingOne = <String>{};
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
    // 16 Oct (EMP-0009): ONE clock-out per session. Two automatic paths (the native deadline and
    // the app's deadline poll) both saved one for 15 Oct (20:16 and 20:00); the second was sent a
    // day later as a new clock-out. A row for this session already kept = this one is dropped.
    // device audit (20 Oct): the check and the insert under one lease — the screen and the shift
    // service each made the 17:00 automatic clock-out (both saw no row yet)
    final r = await WfQueueLock.withLease<int>('add-out|${model.attendance_out_id}', () => _addOnce(model),
        wait: const Duration(seconds: 5));
    return r ?? await _addOnce(model);   // never lose a clock-out to a stuck lease
  }

  Future<int> _addOnce(AttendanceOutModel model) async {
    if (await idExists(model.attendance_out_id!)) {
      debugPrint('⏭️ [OutRepo] clock-out for ${model.attendance_out_id} already kept — second one dropped');
      return 0;
    }
    await WfEvidence.remember('out|${model.attendance_out_id}');   // §28: trusted time of the clock-out
    await WfEvidence.rememberFixNow('out|${model.attendance_out_id}', model.lat_out, model.lng_out);   // Work-Force #6: accuracyM of an offline record

    // Company code fallback: a NULL company_code row is invisible to
    // getUnposted() forever, so never let it be null.
    model.company_code ??= await DBHelper.getCompanyCodeAsync();

    // 16 Oct (SESSION_CLOSED): the server closed this session itself — kept on the phone, never sent
    if (model.reason == WfOvertimeRules.serverClosedReason) model.posted = 1;
    final map = model.toMap();
    map['clock_out_image'] = await WfVault.sealText(map['clock_out_image'] as String?);   // v10.6 (audit 3)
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
      // v10.6 (audit 2): the exact instant (rows from before 10.6: null → the date / time text)
      'at_utc'             : m.at_utc ?? (m.attendance_out_time is DateTime ? (m.attendance_out_time as DateTime).toUtc().toIso8601String() : null),
      // §7 (D-107 C): the early-leave reason kept on the row
      if (m.early_out != null) 'early_out': m.early_out,
    };
  }

  // ══════════════════════════════════════════════════════════════════════════
  // POST
  // ══════════════════════════════════════════════════════════════════════════

  /// Interprets the server reply. The PL/SQL handler catches every error and
  /// (on old deployments) still answers HTTP 200 with {"status":"ORA-..."},
  /// so the body MUST be inspected — the status code alone is not proof.
  /// Phase 0 (17 Oct audit E3): the outcome name for [code] / [body] (tests).
  @visibleForTesting
  static String classifyForTest(int code, String body) => _classify(code, body).name;

  static _PostOutcome _classify(int code, String body) {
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

    // New server: 401 → keep queued until the next sign-in (§8.4).
    if (code == 401) return _PostOutcome.retryable;
    // D-86: no accepted consent on the server yet → keep queued (not "already posted").
    if (code == 409 && body.contains('CONSENT_REQUIRED')) return _PostOutcome.retryable;
    // v10.5 (audit 3): "not clocked in" is NOT a success — the server has no open session for this
    // clock-out (e.g. its clock-in was refused). Final state posted = 3, shown, never re-sent.
    if (code == 409 && body.contains('NOT_CLOCKED_IN')) return _PostOutcome.rejected;
    if (code == 423 || code == 426 || code == 429) return _PostOutcome.retryable;
    if (code == 400 || code == 422) return _PostOutcome.rejected;

    // Phase 0 (17 Oct audit E3): a CODED 409 from the new server (AFTER_SIGN_OUT, APP_DISABLED,
    // EMPLOYEE_INACTIVE …) refuses this clock-out — it was counted as posted, then re-queued by
    // the verify for ever. Only the old server's uncoded "duplicate" 409 means "already stored".
    if (code == 409) {
      String c = '';
      try { final j = jsonDecode(body); if (j is Map) c = '${j['code'] ?? ''}'; } catch (_) {}
      if (c == 'ALREADY_CLOCKED_OUT') return _PostOutcome.success;   // the session is closed already
      if (c.isNotEmpty) return _PostOutcome.rejected;
    }

    // Idempotent: already on server → treat as posted.
    if (up.contains('DUPLICATE') ||
        up.contains('ORA-00001') ||
        up.contains('UNIQUE CONSTRAINT') ||
        code == 409) {
      return _PostOutcome.success;
    }

    // Audit 2 (16 Oct): ALREADY_CLOCKED_OUT is a 200 refused reply — the session is closed on the
    // server already, so this row is done (never re-sent)
    if (code == 200 && WfApi.alreadyClockedOut(body)) return _PostOutcome.success;
    // Phase 0 (audit E3): any other 200 refused (the clock-out of a refused clock-in) is stored
    // refused with the same code — final, listed as not accepted, never "sent"
    if ((code == 200 || code == 201) && AttendanceRepository.storedButRefused(body)) return _PostOutcome.rejected;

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
      final resp = await WfApi.clockOutFromLegacy(
          Map<String, dynamic>.from(jsonDecode(jsonBody) as Map))
          .timeout(timeout + const Duration(seconds: 90));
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
          rejected: outcome == _PostOutcome.rejected,
        );
      }
      return outcome;
    } on TimeoutException {
      await _dbHelper.markOutSyncFailure(model.attendance_out_id.toString(), 'timeout ${timeout.inSeconds}s');
      return _PostOutcome.retryable;
    } on SocketException catch (e) {
      await _dbHelper.markOutSyncFailure(model.attendance_out_id.toString(), 'network: ${AppErrors.friendly(e)}');   // owner (19 Oct, errors): no raw text kept
      return _PostOutcome.retryable;
    } catch (e) {
      await _dbHelper.markOutSyncFailure(model.attendance_out_id.toString(), AppErrors.friendly(e));   // owner (19 Oct, errors): no raw text kept
      return _PostOutcome.retryable;
    }
  }

  Future<_PostOutcome> _postWithRetry(AttendanceOutModel model) async {
    model.clock_out_image = await WfVault.openText(model.clock_out_image);   // v10.6: decrypted only to upload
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

  /// Pure (Phase 0, audit C2): the clock-in's posted state → must its clock-out wait?
  /// 0 (unsent) / 2 (to be retried) = wait; sent (1), refused for good (3) or no row on this
  /// phone (null) = the clock-out may go (the server stores a refused clock-in's clock-out refused).
  static bool clockInBlocksClockOut(int? clockInPosted) => clockInPosted == 0 || clockInPosted == 2;

  static Future<bool> _clockOutMustWait(String id) async {
    try {
      return clockInBlocksClockOut(await DBHelper().clockInPosted(id));
    } catch (_) {
      return false;   // unknown: never block a clock-out for ever
    }
  }

  /// Returns (posted, failedPermanently, stillPending).
  /// Pure (build 92): when a clock-out happened (its UTC instant; the local time of older rows).
  static DateTime? occurredAt(AttendanceOutModel m) {
    final u = DateTime.tryParse(m.at_utc ?? '');
    if (u != null) return u;
    final t = m.attendance_out_time;
    if (t is DateTime) return t;
    return DateTime.tryParse('${t ?? ''}');
  }

  /// [before] (build 92, records in the order they happened): only clock-outs made before that
  /// instant are sent in this pass — the rest wait for the clock-ins made before them.
  Future<({int posted, int failed, int pending})> syncUnposted({DateTime? before}) async {
    if (WfOutbox.capturing) await WfOutbox.waitWhile(() => _syncInProgress || _held.isNotEmpty);   // v10.5
    if (_syncInProgress) {
      debugPrint('⏭️ [OutRepo] sync already running — skipped');
      return (posted: 0, failed: 0, pending: 0);
    }
    _syncInProgress = true;
    int posted = 0, failed = 0, pending = 0;
    try {
      final unposted = await getUnposted();
      if (unposted.isEmpty) return (posted: 0, failed: 0, pending: 0);
      // 16 Oct (A32 test): no network at all → no attempts (it retried every 10 s offline, three
      // posts each time); the next sync after the connection returns sends it.
      // Phase 0 (17 Oct audit E1): through WfNet — "online" while a sign-out captures. The direct
      // Connectivity() check returned early offline, so the unsent clock-out was never captured
      // and the wipe deleted it.
      try {
        final c = await WfNet.check();
        if (c.every((x) => x == ConnectivityResult.none)) {
          return (posted: 0, failed: 0, pending: unposted.length);
        }
      } catch (_) {}

      // Dedup by id (REPLACE inserts can't duplicate, but be safe).
      final unique = <String, AttendanceOutModel>{};
      for (final r in unposted) {
        final id = r.attendance_out_id?.toString() ?? '';
        if (id.isEmpty) continue;
        if (_held.contains(id) || _sendingOne.contains(id)) {
          debugPrint('⏭️ [OutRepo] $id held (enrichment / being sent) — skipped this pass');
          pending++;
          continue;
        }
        unique[id] = r;
      }
      debugPrint('🔄 [OutRepo] syncing ${unique.length} record(s)');

      for (final model in unique.values) {
        final id = model.attendance_out_id.toString();
        // Phase 0 (17 Oct audit C2): a clock-out waits for its clock-in. The shift service sent it
        // first; the server had nothing open (409 NOT_CLOCKED_IN, final) and never closed the session.
        if (before != null) {
          final at = occurredAt(model);
          if (at == null || !at.isBefore(before)) { pending++; continue; }
        }
        if (await _clockOutMustWait(id)) {
          pending++;
          debugPrint('⏸️ [OutRepo] $id waits for its clock-in to be sent first');
          continue;
        }
        // device audit (20 Oct): the screen and the shift service both sent the 17:00 automatic
        // clock-out — one send per record across isolates (the other one holds it = it sends it)
        final outcome = await sendLeased(id, () => _sendIfPending(id, model));
        if (outcome == null) {
          if (await isPending(id)) pending++;
          debugPrint('⏭️ [OutRepo] $id sent by the other side of the app — skipped');
          continue;
        }
        switch (outcome) {
          case _PostOutcome.success:
            posted++;
            debugPrint('✅ [OutRepo] $id posted');
          case _PostOutcome.permanent:
            failed++;
            debugPrint('🛑 [OutRepo] $id permanently rejected (posted=2)');
          case _PostOutcome.rejected:
            failed++;
            debugPrint('🛑 [OutRepo] $id refused by the server (posted=3, final)');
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
    // audit (20 Oct): the Sync dialog also keeps the order — a clock-out sent before its clock-in
    // got 409 NOT_CLOCKED_IN and was refused for good (the loop above already waited)
    if (await _clockOutMustWait(id)) return false;
    // …and never at the same time as the loop (the same clock-out posted twice at once)
    await WfOutbox.waitWhile(() => _syncInProgress);
    if (!await isPending(id)) return await _isPosted(id);
    if (!_sendingOne.add(id)) return false;   // already being sent by another syncOne
    try {
      final outcome = await sendLeased(id, () => _sendIfPending(id, model));
      if (outcome == _PostOutcome.success) return true;
      return outcome == null && await _isPosted(id);
    } finally {
      _sendingOne.remove(id);
    }
  }

  /// Device audit (20 Oct): a clock-in is never sent before an EARLIER shift's clock-out that is
  /// still on the phone. Offline "clock out, clock in again" was sent as clock-in first; the
  /// server then closed the NEW session with the old clock-out (its time before that session even
  /// began) and left the old session open. Sends every other waiting clock-out that can go now
  /// (its own clock-in already sent); false = one could not be sent, the clock-in waits.
  Future<bool> sendEarlierClockOutsFirst(String clockInId) async {
    try {
      for (final m in await getUnposted()) {
        final oid = m.attendance_out_id?.toString() ?? '';
        if (oid.isEmpty || oid == clockInId) continue;
        if (!earlierClockOutGoesFirst(clockInPosted: await DBHelper().clockInPosted(oid))) continue;
        if (!await syncOne(m)) return false;
      }
    } catch (e) {
      debugPrint('⚠️ [OutRepo] earlier clock-outs: $e');
    }
    return true;
  }

  /// Device audit (20 Oct): runs a clock-out's send while this phone holds its lease — the UI and
  /// the shift-service isolate never post the same clock-out at once. Null = the other one holds it.
  /// Under the lease: still waiting (the other isolate may have sent it meanwhile) → post it and
  /// mark it sent before the lease is let go. Null = nothing to send.
  Future<_PostOutcome?> _sendIfPending(String id, AttendanceOutModel model) async {
    if (!await isPending(id)) return null;
    final outcome = await _postWithRetry(model);
    if (outcome == _PostOutcome.success) await markAsPosted(id);
    return outcome;
  }

  static Future<T?> sendLeased<T>(String id, Future<T?> Function() send) =>
      WfQueueLock.withLease<T?>('out|$id', send);

  /// Only a clock-out whose own clock-in is already on the server (posted = 1) can go first and
  /// holds a later clock-in; one still waiting for its clock-in (or with none here) never blocks.
  @visibleForTesting
  static bool earlierClockOutGoesFirst({required int? clockInPosted}) => clockInPosted == 1;

  Future<bool> _isPosted(String id) async {
    final db = await _dbHelper.database;
    final res = await db.query(DBHelper.attendanceOutTable, columns: ['posted'],
        where: 'attendance_out_id = ?', whereArgs: [id], limit: 1);
    return res.isNotEmpty && res.first['posted'] == 1;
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

}
