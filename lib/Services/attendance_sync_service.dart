import 'dart:async';
import 'dart:convert';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite/sqflite.dart';

import '../Database/db_helper.dart';
import '../Models/attendanceOut_model.dart';
import '../Models/attendance_Model.dart';
import '../Repositories/attendance_out_repository.dart';
import '../Repositories/attendance_repository.dart';
import '../Services/sync_report_service.dart';
import '../Services/wf_api.dart';
import 'wf_outbox.dart';

/// Sync state of one half (IN or OUT) of a session.
/// Mirrors the SQLite `posted` column: 0 pending, 1 synced, 2 failed.
/// `verified` = posted=1 AND the server confirmed it holds the row.
/// Phase 0 (17 Oct audit A5): [refused] = refused by the server for good (posted = 3). It showed as
/// "Pending" ("will be sent automatically"), which it never is.
enum RecordSync { pending, synced, verified, failed, missing, refused }

/// One complete Clock-in → Clock-out session, paired by attendance id
/// (attendance_out_id == attendance_in_id).
class AttendanceSession {
  final String id;
  final String? inDate, inTime, latIn, lngIn, addressIn, locationName;
  final String? outDate, outTime, latOut, lngOut, addressOut, totalTime,
      totalDistance, reason;
  final bool hasSelfieIn, hasSelfieOut;
  /// Build 97: the clock-out had no fix of its own; latOut/lngOut are the last known place it was sent with.
  final bool outLastKnown;
  RecordSync inStatus;
  RecordSync outStatus;
  String? inError, outError;
  String? inServerTime, outServerTime;   // what HR sees (after server triggers)
  String? verifiedAt;

  AttendanceSession({
    required this.id,
    this.inDate, this.inTime, this.latIn, this.lngIn, this.addressIn,
    this.locationName,
    this.outDate, this.outTime, this.latOut, this.lngOut, this.addressOut,
    this.totalTime, this.totalDistance, this.reason,
    this.hasSelfieIn = false,
    this.hasSelfieOut = false,
    this.outLastKnown = false,
    this.inStatus = RecordSync.missing,
    this.outStatus = RecordSync.missing,
    this.inError, this.outError,
    this.inServerTime, this.outServerTime, this.verifiedAt,
  });

  bool get hasIn  => inStatus  != RecordSync.missing;
  bool get hasOut => outStatus != RecordSync.missing;

  /// Whole-session status shown to the employee.
  RecordSync get status {
    final parts = [if (hasIn) inStatus, if (hasOut) outStatus];
    if (parts.isEmpty) return RecordSync.missing;
    if (parts.any((p) => p == RecordSync.refused)) return RecordSync.refused;
    if (parts.any((p) => p == RecordSync.failed)) return RecordSync.failed;
    if (parts.any((p) => p == RecordSync.pending)) return RecordSync.pending;
    if (parts.every((p) => p == RecordSync.verified)) return RecordSync.verified;
    return RecordSync.synced;
  }

  /// Employee-facing status: only server-verified counts as "Synced";
  /// everything else (pending, failed, synced-but-not-verified) is "Pending".
  bool get isConfirmed => status == RecordSync.verified;

  bool get needsSync =>
      inStatus == RecordSync.pending || inStatus == RecordSync.failed ||
          outStatus == RecordSync.pending || outStatus == RecordSync.failed;

  /// Number of individual rows (IN + OUT) that still need posting.
  int get pendingRows =>
      (inStatus  == RecordSync.pending || inStatus  == RecordSync.failed ? 1 : 0) +
          (outStatus == RecordSync.pending || outStatus == RecordSync.failed ? 1 : 0);
}

/// Progress snapshot emitted while syncing.
class SyncProgress {
  final int total, done, synced, failed;
  final String? currentId;
  final bool finished;
  final String? message;
  final double uploadKBps;   // measured over the POSTs made in this run
  SyncProgress({
    required this.total, required this.done, required this.synced,
    required this.failed, this.currentId, this.finished = false, this.message,
    double? uploadKBps,
  }) : uploadKBps = uploadKBps ?? AttendanceRepository.uploadKBps;
  int get percent => total == 0 ? 100 : ((done * 100) / total).round();
}

class AttendanceSyncService {
  AttendanceSyncService._();
  static final AttendanceSyncService instance = AttendanceSyncService._();

  final DBHelper _db = DBHelper();
  final AttendanceRepository _inRepo = AttendanceRepository();
  final AttendanceOutRepository _outRepo = AttendanceOutRepository();
  bool _running = false;

  static RecordSync _fromPosted(dynamic v, {dynamic verifiedAt}) {
    switch ((v as num?)?.toInt() ?? 0) {
      case 1:
        return (verifiedAt != null && verifiedAt.toString().isNotEmpty)
            ? RecordSync.verified
            : RecordSync.synced;
      case 2:  return RecordSync.failed;
      case 3:  return RecordSync.refused;   // Phase 0 (audit A5): final — never "Pending"
      default: return RecordSync.pending;
    }
  }

  Future<bool> isOnline() async {
    try {
      final r = await WfNet.check();
      return r.isNotEmpty && r.any((e) => e != ConnectivityResult.none);
    } catch (_) {
      return true;
    }
  }

  /// Today in the format the rows are stored in (dd-MMM-yyyy).
  static String _todayStr() {
    const months = ['Jan','Feb','Mar','Apr','May','Jun','Jul','Aug','Sep','Oct','Nov','Dec'];
    final n = DateTime.now();
    return '${n.day.toString().padLeft(2, '0')}-${months[n.month - 1]}-${n.year}';
  }

  /// Loads sessions (newest first). Excludes soft-deleted rows (posted = -1).
  ///
  /// Rule: every PENDING / FAILED row is included regardless of date;
  /// SYNCED rows are included only for today.
  /// Blobs are NOT loaded — only a has-image flag — so this is cheap.
  Future<List<AttendanceSession>> loadSessions({int limit = 500}) async {
    final Database db = await _db.database;
    final String? cc = DBHelper.getCompanyCode();
    final String today = _todayStr();
    final bool hasCc = cc != null && cc.isNotEmpty;

    // posted: 0 pending, 2 failed → always; 1 synced → only today
    final String whereIn =
        '(posted IN (0, 2) OR (posted = 1 AND attendance_in_date = ?))'
        '${hasCc ? ' AND (company_code = ? OR company_code IS NULL)' : ''}';
    final String whereOut =
        '(posted IN (0, 2) OR (posted = 1 AND attendance_out_date = ?))'
        '${hasCc ? ' AND (company_code = ? OR company_code IS NULL)' : ''}';
    final List<dynamic> args = hasCc ? [today, cc] : [today];

    final ins = await db.rawQuery('''
      SELECT attendance_in_id, attendance_in_date, attendance_in_time,
             lat_in, lng_in, address, location_name, posted, last_sync_error, verified_at, server_time,
             CASE WHEN profile IS NOT NULL AND length(profile) > 0 THEN 1 ELSE 0 END AS has_selfie
        FROM ${DBHelper.attendanceTable}
       WHERE $whereIn
       ORDER BY rowid DESC LIMIT $limit''', args);

    final outs = await db.rawQuery('''
      SELECT attendance_out_id, attendance_out_date, attendance_out_time,
             lat_out, lng_out, address, location_name, total_time, total_distance,
             reason, posted, last_sync_error, verified_at, server_time,
             CASE WHEN clock_out_image IS NOT NULL AND length(clock_out_image) > 0 THEN 1 ELSE 0 END AS has_selfie
        FROM ${DBHelper.attendanceOutTable}
       WHERE $whereOut
       ORDER BY rowid DESC LIMIT $limit''', args);

    // A pending OUT needs its (already synced, older) IN for display, and
    // vice-versa — fetch the missing halves by id so a session is never
    // shown with one side "Not recorded" just because that side was synced.
    final Set<String> idsIn  = ins.map((r) => r['attendance_in_id']?.toString() ?? '').toSet();
    final Set<String> idsOut = outs.map((r) => r['attendance_out_id']?.toString() ?? '').toSet();
    final List<String> needIn  = idsOut.where((id) => id.isNotEmpty && !idsIn.contains(id)).toList();
    final List<String> needOut = idsIn.where((id) => id.isNotEmpty && !idsOut.contains(id)).toList();

    final List<Map<String, Object?>> extraIns = [];
    for (int i = 0; i < needIn.length; i += 200) {
      final chunk = needIn.sublist(i, (i + 200).clamp(0, needIn.length));
      final ph = List.filled(chunk.length, '?').join(',');
      extraIns.addAll(await db.rawQuery('''
        SELECT attendance_in_id, attendance_in_date, attendance_in_time,
               lat_in, lng_in, address, location_name, posted, last_sync_error, verified_at, server_time,
               CASE WHEN profile IS NOT NULL AND length(profile) > 0 THEN 1 ELSE 0 END AS has_selfie
          FROM ${DBHelper.attendanceTable}
         WHERE posted <> -1 AND attendance_in_id IN ($ph)''', chunk));
    }
    final List<Map<String, Object?>> extraOuts = [];
    for (int i = 0; i < needOut.length; i += 200) {
      final chunk = needOut.sublist(i, (i + 200).clamp(0, needOut.length));
      final ph = List.filled(chunk.length, '?').join(',');
      extraOuts.addAll(await db.rawQuery('''
        SELECT attendance_out_id, attendance_out_date, attendance_out_time,
               lat_out, lng_out, address, location_name, total_time, total_distance,
               reason, posted, last_sync_error, verified_at, server_time,
               CASE WHEN clock_out_image IS NOT NULL AND length(clock_out_image) > 0 THEN 1 ELSE 0 END AS has_selfie
          FROM ${DBHelper.attendanceOutTable}
         WHERE posted <> -1 AND attendance_out_id IN ($ph)''', chunk));
    }
    final allIns  = [...ins, ...extraIns];
    final allOuts = [...outs, ...extraOuts];

    final Map<String, AttendanceSession> byId = {};

    for (final r in allIns) {
      final id = r['attendance_in_id']?.toString() ?? '';
      if (id.isEmpty) continue;
      bool selfie = (r['has_selfie'] as int? ?? 0) == 1;
      if (!selfie) selfie = (await AttendanceRepository.readSelfie(id)) != null;
      byId[id] = AttendanceSession(
        id: id,
        inDate: r['attendance_in_date']?.toString(),
        inTime: r['attendance_in_time']?.toString(),
        latIn: r['lat_in']?.toString(),
        lngIn: r['lng_in']?.toString(),
        addressIn: r['address']?.toString(),
        locationName: r['location_name']?.toString(),
        hasSelfieIn: selfie,
        inStatus: _fromPosted(r['posted'], verifiedAt: r['verified_at']),
        inError: r['last_sync_error']?.toString(),
        inServerTime: r['server_time']?.toString(),
        verifiedAt: r['verified_at']?.toString(),
      );
    }

    // Build 97 (A16 23 Nov): last known places sent with automatic clock-outs (WfApi.kOutSentFix)
    Map<String, dynamic> sentFix = const {};
    try {
      sentFix = Map<String, dynamic>.from(jsonDecode((await SharedPreferences.getInstance()).getString(WfApi.kOutSentFix) ?? '{}') as Map);
    } catch (_) {}
    for (final r in allOuts) {
      final id = r['attendance_out_id']?.toString() ?? '';
      if (id.isEmpty) continue;
      final existing = byId[id];
      final s = AttendanceSession(
        id: id,
        inDate: existing?.inDate, inTime: existing?.inTime,
        latIn: existing?.latIn, lngIn: existing?.lngIn,
        addressIn: existing?.addressIn, locationName: existing?.locationName,
        hasSelfieIn: existing?.hasSelfieIn ?? false,
        inStatus: existing?.inStatus ?? RecordSync.missing,
        inError: existing?.inError,
        inServerTime: existing?.inServerTime,
        verifiedAt: existing?.verifiedAt ?? r['verified_at']?.toString(),
        outDate: r['attendance_out_date']?.toString(),
        outTime: r['attendance_out_time']?.toString(),
        latOut: outPlace(r['lat_out']?.toString(), r['lng_out']?.toString(), sentFix[id]?.toString()).lat,
        lngOut: outPlace(r['lat_out']?.toString(), r['lng_out']?.toString(), sentFix[id]?.toString()).lng,
        outLastKnown: outPlace(r['lat_out']?.toString(), r['lng_out']?.toString(), sentFix[id]?.toString()).lastKnown,
        addressOut: r['address']?.toString(),
        totalTime: r['total_time']?.toString(),
        totalDistance: r['total_distance']?.toString(),
        reason: r['reason']?.toString(),
        hasSelfieOut: (r['has_selfie'] as int? ?? 0) == 1,
        outStatus: _fromPosted(r['posted'], verifiedAt: r['verified_at']),
        outError: r['last_sync_error']?.toString(),
        outServerTime: r['server_time']?.toString(),
      );
      byId[id] = s;
    }

    final list = byId.values.toList();
    // Newest first: rows were fetched rowid DESC, keep insertion order of IN
    // then OUT; final sort by date/time string when parseable.
    list.sort((a, b) => _sortKey(b).compareTo(_sortKey(a)));
    return list;
  }

  static String _sortKey(AttendanceSession s) {
    final d = s.inDate ?? s.outDate ?? '';
    final t = s.inTime ?? s.outTime ?? '';
    // dd-MMM-yyyy → yyyy-MM-dd for lexical sort
    final m = RegExp(r'^(\d{2})-(\w{3})-(\d{4})').firstMatch(d);
    if (m != null) {
      const months = ['Jan','Feb','Mar','Apr','May','Jun','Jul','Aug','Sep','Oct','Nov','Dec'];
      final mi = months.indexOf(m.group(2)!);
      return '${m.group(3)}-${(mi + 1).toString().padLeft(2, '0')}-${m.group(1)} $t';
    }
    return '$d $t';
  }

  /// Syncs every pending/failed row of [sessions], one at a time, emitting a
  /// [SyncProgress] after each row. Records are never deleted on failure.
  Stream<SyncProgress> syncSessions(
      List<AttendanceSession> sessions, {
        Map<String, Uint8List>? inBytesCache,
      }) async* {
    if (_running) {
      yield SyncProgress(total: 0, done: 0, synced: 0, failed: 0,
          finished: true, message: 'A sync is already running.');
      return;
    }
    _running = true;
    AttendanceRepository.resetUploadMeter();
    try {
      final work = sessions.where((s) => s.needsSync).toList();
      final int total = work.fold(0, (n, s) => n + s.pendingRows);
      int done = 0, synced = 0, failed = 0;

      if (total == 0) {
        yield SyncProgress(total: 0, done: 0, synced: 0, failed: 0,
            finished: true, message: 'All attendance data has been successfully synced.');
        return;
      }

      if (!await isOnline()) {
        yield SyncProgress(total: total, done: 0, synced: 0, failed: 0,
            finished: true,
            message: 'Sync failed. No internet connection. '
                'Please check your internet connection and try again.');
        return;
      }

      final Database db = await _db.database;

      // Oldest first so the server receives IN before OUT of the same day.
      for (final s in work.reversed) {
        // ── IN ──
        if (s.inStatus == RecordSync.pending || s.inStatus == RecordSync.failed) {
          yield SyncProgress(total: total, done: done, synced: synced,
              failed: failed, currentId: s.id,
              message: AttendanceRepository.isHeld(s.id)
                  ? 'Finishing clock-in (GPS / photo)… please wait'
                  : null);
          // A just-created clock-in may still be collecting GPS/photo.
          await AttendanceRepository.waitForRelease(s.id);
          if (s.inStatus == RecordSync.failed) await _db.requeueAttendanceIn(s.id);
          final rows = await db.query(DBHelper.attendanceTable,
              where: 'attendance_in_id = ?', whereArgs: [s.id], limit: 1);
          bool ok = false;
          if (rows.isNotEmpty) {
            ok = await _inRepo.syncOne(
                AttendanceModel.fromMap(rows.first), inBytesCache ?? {});
          }
          done++;
          if (ok) { synced++; s.inStatus = RecordSync.synced; s.inError = null; }
          else {
            failed++;
            s.inStatus = RecordSync.failed;
            final e = await db.query(DBHelper.attendanceTable,
                columns: ['last_sync_error', 'posted'],
                where: 'attendance_in_id = ?', whereArgs: [s.id], limit: 1);
            if (e.isNotEmpty) {
              s.inError = e.first['last_sync_error']?.toString();
              // still retryable on server side → show as pending, not failed
              if ((e.first['posted'] as int? ?? 0) == 0) s.inStatus = RecordSync.pending;
            }
          }
          yield SyncProgress(total: total, done: done, synced: synced,
              failed: failed, currentId: s.id);
        }

        // ── OUT ──
        if (s.outStatus == RecordSync.pending || s.outStatus == RecordSync.failed) {
          yield SyncProgress(total: total, done: done, synced: synced,
              failed: failed, currentId: s.id);
          if (s.outStatus == RecordSync.failed) await _outRepo.requeue(s.id);
          final m = await _outRepo.getById(s.id);
          final ok = m != null && await _outRepo.syncOne(m);
          done++;
          if (ok) { synced++; s.outStatus = RecordSync.synced; s.outError = null; }
          else {
            failed++;
            s.outStatus = RecordSync.failed;
            final e = await db.query(DBHelper.attendanceOutTable,
                columns: ['last_sync_error', 'posted'],
                where: 'attendance_out_id = ?', whereArgs: [s.id], limit: 1);
            if (e.isNotEmpty) {
              s.outError = e.first['last_sync_error']?.toString();
              if ((e.first['posted'] as int? ?? 0) == 0) s.outStatus = RecordSync.pending;
            }
          }
          yield SyncProgress(total: total, done: done, synced: synced,
              failed: failed, currentId: s.id);
        }
      }

      final String msg = failed == 0
          ? 'All attendance data has been successfully synced.'
          : 'Some attendance records could not be synced. '
          'Please check your internet connection and try again.';
      yield SyncProgress(total: total, done: done, synced: synced,
          failed: failed, finished: true, message: msg);
    } catch (e, st) {
      debugPrint('❌ [AttendanceSync] $e\n$st');
      yield SyncProgress(total: 0, done: 0, synced: 0, failed: 0,
          finished: true, message: 'Sync stopped unexpectedly. Please try again.');   // Audit (core): no raw error text
    } finally {
      _running = false;
    }
  }

  // ═══════════════════════════════════════════════════════════════════════
  // SERVER VERIFICATION — "does the server really have what I marked synced?"
  // ═══════════════════════════════════════════════════════════════════════

  static const String _prefLastVerify = 'attendance_last_verify_at';
  static const String prefLastSync    = 'attendance_last_sync_at';

  static Future<DateTime?> lastSyncAt() async {
    final prefs = await SharedPreferences.getInstance();
    final s = prefs.getString(prefLastSync);
    return s == null ? null : DateTime.tryParse(s);
  }

  /// Asks the server which of the locally-synced IDs it actually holds.
  /// Found → verified_at stamped (+ server time). Not found → posted=0 again.
  /// Returns (verified, requeued). Never deletes anything.
  ///
  /// [syncType] is what the server's sync report will show ('Auto'/'Manual').
  /// Every successful verification posts one report row whose sync_time is
  /// exactly the "Verified" time shown in the app.
  Future<({int verified, int requeued, String? error})> verify(
      {int maxIds = 100, String syncType = 'Auto'}) async {
    final Map<String, int> before = await SyncReportService.captureSnapshot();
    final r = await _verifyInner(maxIds: maxIds);
    if (r.error == null) {
      unawaited(SyncReportService.postReport(
          syncType: syncType, beforeCounts: before, force: true));
    }
    return r;
  }

  Future<({int verified, int requeued, String? error})> _verifyInner({int maxIds = 100}) async {
    if (!await isOnline()) {
      return (verified: 0, requeued: 0, error: 'No internet connection.');
    }
    final prefs = await SharedPreferences.getInstance();
    final String empId = (prefs.get('emp_id') ?? prefs.getString('userId') ?? '').toString();
    final String companyCode = DBHelper.getCompanyCode() ?? prefs.getString('companyCode') ?? '';
    if (empId.isEmpty || companyCode.isEmpty) {
      return (verified: 0, requeued: 0, error: 'Employee / company not set.');
    }

    final inIds  = await _db.getIdsToVerify(DBHelper.attendanceTable, 'attendance_in_id', limit: maxIds);
    final outIds = await _db.getIdsToVerify(DBHelper.attendanceOutTable, 'attendance_out_id', limit: maxIds);
    final Set<String> all = {...inIds, ...outIds};
    if (all.isEmpty) {
      await prefs.setString(_prefLastVerify, DateTime.now().toIso8601String());
      return (verified: 0, requeued: 0, error: null);
    }

    // New server (Mobile API §7.5): POST /attendance/verify with the clientRefs the
    // app used when it sent each record (clock-in: ref('in|<id>'), clock-out:
    // ref('out|<id>|<date>|<time>') from the same payload). The old server's
    // attendanceverify/post never saw these records and always answered "not found",
    // so every record was re-queued and stayed "Pending".
    int verified = 0, requeued = 0;
    try {
      final refToRow = <String, ({String table, String column, String id})>{};
      if (inIds.isNotEmpty) {
        // v10.5: the same seed as the clock-in itself (its date and time from 10.5 on)
        await WfApi.loadRefV2();
        await WfIds.ensure();
        final db = await _db.database;
        final rows = await db.query(DBHelper.attendanceTable,
            where: 'attendance_in_id IN (${List.filled(inIds.length, '?').join(',')})', whereArgs: inIds);
        for (final r in rows) {
          final id = r['attendance_in_id'].toString();
          final p = _inRepo.refFields(AttendanceModel.fromMap(r));
          refToRow[WfApi.ref(WfApi.clockInSeed(id, p['attendance_in_date'], p['attendance_in_time']))] =
              (table: DBHelper.attendanceTable, column: 'attendance_in_id', id: id);
        }
      }
      if (outIds.isNotEmpty) {
        final db = await _db.database;
        final rows = await db.query(DBHelper.attendanceOutTable,
            where: 'attendance_out_id IN (${List.filled(outIds.length, '?').join(',')})', whereArgs: outIds);
        for (final r in rows) {
          final id = r['attendance_out_id'].toString();
          final p = _outRepo.buildPayload(AttendanceOutModel.fromMap(r));
          refToRow[WfApi.ref('out|$id|${p['attendance_out_date']}|${p['attendance_out_time']}')] =
              (table: DBHelper.attendanceOutTable, column: 'attendance_out_id', id: id);
        }
      }

      // Rows posted in the last 2 minutes are NOT re-queued when missing —
      // they simply stay "unverified" and the next verify() pass picks them up.
      final ls = await lastSyncAt();
      final bool justPosted = ls != null && DateTime.now().difference(ls) < const Duration(minutes: 2);

      final refs = refToRow.keys.toList();
      for (int i = 0; i < refs.length; i += 500) {
        final chunk = refs.sublist(i, (i + 500).clamp(0, refs.length));
        final resp = await WfApi.post('/attendance/verify', {'refs': chunk}).timeout(const Duration(seconds: 30));
        if (resp.statusCode != 200) {
          return (verified: verified, requeued: requeued, error: 'Server error ${resp.statusCode} during verification.');
        }
        final found = WfApi.verifyFound(resp.body);   // {found[{ref,id,event_type,at,received_at}], missing[ref]}
        for (final ref in chunk) {
          final row = refToRow[ref]!;
          if (found.containsKey(ref)) {
            await _db.markVerified(row.table, row.column, row.id, serverTime: found[ref]);
            verified++;
          } else if (!justPosted) {
            await _db.markNotOnServer(row.table, row.column, row.id);
            requeued++;
          }
        }
        debugPrint('🔎 [AttendanceVerify] refs=${chunk.length} found=${found.length}');
      }
      await prefs.setString(_prefLastVerify, DateTime.now().toIso8601String());
      verifiedChanged.value++;   // v10.10: the header pill shows the same time at once
      debugPrint('🔎 [AttendanceVerify] verified=$verified requeued=$requeued');
      return (verified: verified, requeued: requeued, error: null);
    } catch (e) {
      debugPrint('❌ [AttendanceVerify] $e');
      final String friendly = e is TimeoutException
          ? 'Verification timed out. Will retry automatically.'
          : 'Verification failed. Will retry automatically.';
      return (verified: verified, requeued: requeued, error: friendly);
    }
  }

  /// Bumped after every server verification, so every place showing "verified" refreshes.
  static final ValueNotifier<int> verifiedChanged = ValueNotifier<int>(0);

  static Future<DateTime?> lastVerifiedAt() async {
    final prefs = await SharedPreferences.getInstance();
    final s = prefs.getString(_prefLastVerify);
    return s == null ? null : DateTime.tryParse(s);
  }

  /// One-line summary for snackbar / notification.
  static String summary(List<AttendanceSession> sessions) {
    final total = sessions.length;
    if (total == 0) return 'No attendance records on this device.';
    final synced  = sessions.where((s) => s.isConfirmed).length;
    if (synced == total) return 'All attendance data has been successfully synced.';
    final pct = ((synced * 100) / total).round();
    return 'Your attendance data is $pct% synced — $synced of $total records successfully posted.';
  }
}
/// Pure (build 97, A16 23 Nov): a clock-out's own place, else (0,0 / none) the last known place it
/// was sent with ("lat,lng"), marked lastKnown — the list said "No location" while the server had it.
({String? lat, String? lng, bool lastKnown}) outPlace(String? lat, String? lng, String? sent) {
  final a = double.tryParse((lat ?? '').trim()), b = double.tryParse((lng ?? '').trim());
  final own = a != null && b != null && !(a.abs() < 0.001 && b.abs() < 0.001);
  if (own || sent == null) return (lat: lat, lng: lng, lastKnown: false);
  final parts = sent.split(',');
  if (parts.length != 2 || double.tryParse(parts[0]) == null || double.tryParse(parts[1]) == null) {
    return (lat: lat, lng: lng, lastKnown: false);
  }
  return (lat: parts[0], lng: parts[1], lastKnown: true);
}
