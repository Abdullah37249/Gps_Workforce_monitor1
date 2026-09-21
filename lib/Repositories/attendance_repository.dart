//
//
// import 'dart:convert';
// import 'dart:typed_data';
// import 'dart:ui' as ui;
// import 'package:flutter/foundation.dart';
// import 'package:http/http.dart' as http;
// import 'package:intl/intl.dart';
// import 'package:sqflite/sqflite.dart' show Sqflite;
// import 'package:uuid/uuid.dart';
//
// import '../Database/db_helper.dart';
// import '../Models/attendance_Model.dart';
//
// class AttendanceRepository {
//   final DBHelper _dbHelper = DBHelper();
//
//   static const String _postApiUrl =
//       'http://oracle.metaxperts.net/ords/gps_workforce/attendanceinpost/post/';
//
//   // ─────────────────────────────────────────────────────────────────────────
//   // FETCH MAX SERIAL NUMBER FROM SERVER
//   // API: GET /attendanceinserial/get/:emp_id?company_code=xxx
//   // ─────────────────────────────────────────────────────────────────────────
//   Future<int> fetchMaxSerialFromServer({
//     required String empId,
//     required String companyCode,
//   }) async {
//     try {
//       final uri = Uri.parse(
//           'http://oracle.metaxperts.net/ords/gps_workforce'
//               '/attendanceinserial/get/$empId'
//       ).replace(queryParameters: {
//         'company_code': companyCode,
//       });
//
//       debugPrint('📡 [AttendanceRepo] fetchMaxSerial → $uri');
//
//       final response = await http
//           .get(uri, headers: {'Accept': 'application/json'})
//           .timeout(const Duration(seconds: 15));
//
//       debugPrint('📡 [AttendanceRepo] fetchMaxSerial status: ${response.statusCode}');
//       debugPrint('📡 [AttendanceRepo] fetchMaxSerial body: ${response.body}');
//
//       if (response.statusCode != 200) return 0;
//
//       final decoded = jsonDecode(response.body);
//       String? maxId;
//
//       if (decoded is Map<String, dynamic>) {
//         if (decoded['items'] is List && decoded['items'].isNotEmpty) {
//           final items = decoded['items'] as List;
//           if (items.isNotEmpty && items.first is Map) {
//             final firstItem = items.first as Map<String, dynamic>;
//             maxId = firstItem['max(attendance_in_id)']?.toString();
//           }
//         }
//       }
//
//       if (maxId == null || maxId.isEmpty || maxId == 'null') {
//         debugPrint('ℹ️ [AttendanceRepo] fetchMaxSerial: no records yet → serial starts at 0');
//         return 0;
//       }
//
//       final parts = maxId.split('-');
//       if (parts.isNotEmpty) {
//         final lastPart = parts.last.trim();
//         final serial = int.tryParse(lastPart);
//         if (serial != null) {
//           debugPrint('✅ [AttendanceRepo] fetchMaxSerial → maxId=$maxId serial=$serial');
//           return serial;
//         }
//       }
//
//       debugPrint('⚠️ [AttendanceRepo] fetchMaxSerial: could not parse serial from "$maxId"');
//       return 0;
//     } catch (e) {
//       debugPrint('⚠️ [AttendanceRepo] fetchMaxSerial error: $e');
//       return 0;
//     }
//   }
//
//   // ─────────────────────────────────────────────────────────────────────────
//   // CHECK IF EMPLOYEE HAS ANY ATTENDANCE RECORDS
//   // Uses attendanceinserial API - if max ID is null, no records exist
//   // ─────────────────────────────────────────────────────────────────────────
//   Future<bool> employeeHasAttendance({
//     required String empId,
//     required String companyCode,
//   }) async {
//     try {
//       final uri = Uri.parse(
//           'http://oracle.metaxperts.net/ords/gps_workforce'
//               '/attendanceinserial/get/$empId'
//       ).replace(queryParameters: {
//         'company_code': companyCode,
//       });
//
//       debugPrint('📡 [AttendanceRepo] employeeHasAttendance → $uri');
//
//       final response = await http
//           .get(uri, headers: {'Accept': 'application/json'})
//           .timeout(const Duration(seconds: 15));
//
//       if (response.statusCode != 200) return false;
//
//       final decoded = jsonDecode(response.body);
//
//       if (decoded is Map<String, dynamic>) {
//         if (decoded['items'] is List && decoded['items'].isNotEmpty) {
//           final items = decoded['items'] as List;
//           if (items.isNotEmpty && items.first is Map) {
//             final firstItem = items.first as Map<String, dynamic>;
//             final maxId = firstItem['max(attendance_in_id)']?.toString();
//             if (maxId != null && maxId.isNotEmpty && maxId != 'null') {
//               debugPrint('✅ [AttendanceRepo] Employee has existing records: $maxId');
//               return true;
//             }
//           }
//         }
//       }
//
//       debugPrint('ℹ️ [AttendanceRepo] No existing records for employee');
//       return false;
//     } catch (e) {
//       debugPrint('⚠️ [AttendanceRepo] employeeHasAttendance error: $e');
//       return false;
//     }
//   }
//
//   // ─────────────────────────────────────────────────────────────────────────
//   // FETCH LATEST ATTENDANCE RECORD FROM SERVER
//   // ─────────────────────────────────────────────────────────────────────────
//   Future<Map<String, dynamic>?> fetchLatestAttendance({
//     required String empId,
//     required String companyCode,
//   }) async {
//     try {
//       final maxSerial = await fetchMaxSerialFromServer(
//         empId: empId,
//         companyCode: companyCode,
//       );
//
//       if (maxSerial == 0) return null;
//
//       final now = DateTime.now();
//       final day = DateFormat('dd').format(now);
//       final month = DateFormat('MMM').format(now);
//       final serial = maxSerial.toString().padLeft(3, '0');
//       final latestId = '$companyCode-ATD-EMP-${empId.padLeft(2, '0')}-$day-$month-$serial';
//
//       debugPrint('📡 [AttendanceRepo] Latest attendance ID: $latestId');
//
//       return {
//         'attendance_in_id': latestId,
//         'attendance_in_date': DateFormat('MM/dd/yyyy').format(now),
//         'attendance_in_time': '00:00:00',
//       };
//     } catch (e) {
//       debugPrint('⚠️ [AttendanceRepo] fetchLatestAttendance error: $e');
//       return null;
//     }
//   }
//
//   // ─────────────────────────────────────────────────────────────────────────
//   // Oracle UTL_RAW.CAST_TO_RAW limit = 32 767 bytes.
//   // Base64 inflates by ~33 %, so raw bytes must stay under 24 500 bytes
//   // ─────────────────────────────────────────────────────────────────────────
//   static const int _maxApiBytes = 22000;
//   static const int _maxBase64Chars = 24000;
//
//   // ─────────────────────────────────────────────
//   // READ – all records
//   // ─────────────────────────────────────────────
//   Future<List<AttendanceModel>> getAll() async {
//     final rows = await _dbHelper.getAll(DBHelper.attendanceTable);
//     return rows.map((row) => AttendanceModel.fromMap(row)).toList();
//   }
//
//   // ─────────────────────────────────────────────
//   // READ – unposted records only
//   // ─────────────────────────────────────────────
//   Future<List<AttendanceModel>> getUnposted() async {
//     final rows = await _dbHelper.getUnposted(DBHelper.attendanceTable);
//     return rows.map((row) => AttendanceModel.fromMap(row)).toList();
//   }
//
//   // ─────────────────────────────────────────────
//   // INSERT
//   // ─────────────────────────────────────────────
//   Future<int> add(AttendanceModel model) async {
//     model.attendance_in_id ??= const Uuid().v4();
//     return await _dbHelper.insert(
//       DBHelper.attendanceTable,
//       model.toMap(),
//     );
//   }
//
//   // ─────────────────────────────────────────────
//   // MARK AS POSTED (local DB)
//   // ─────────────────────────────────────────────
//   Future<int> markAsPosted(String id) async {
//     return await _dbHelper.markAsPosted(
//       DBHelper.attendanceTable,
//       'attendance_in_id',
//       id,
//     );
//   }
//
//   // ─────────────────────────────────────────────
//   // DELETE
//   // ─────────────────────────────────────────────
//   Future<int> delete(String id) async {
//     return await _dbHelper.delete(
//       DBHelper.attendanceTable,
//       'attendance_in_id',
//       id,
//     );
//   }
//
//   // ─────────────────────────────────────────────
//   // CHECK IF ID EXISTS
//   // ─────────────────────────────────────────────
//   Future<bool> idExists(String id) async {
//     try {
//       final db = await _dbHelper.database;
//       final result = await db.rawQuery(
//         'SELECT COUNT(*) as cnt FROM ${DBHelper.attendanceTable} '
//             'WHERE attendance_in_id = ?',
//         [id],
//       );
//       final count = Sqflite.firstIntValue(result) ?? 0;
//       return count > 0;
//     } catch (e) {
//       debugPrint('❌ [AttendanceRepo] idExists error: $e');
//       return false;
//     }
//   }
//
//   // ─────────────────────────────────────────────
//   // CLEANUP – wipe oversized profile blobs
//   // ─────────────────────────────────────────────
//   Future<void> cleanupLargeProfiles() async {
//     try {
//       final db = await _dbHelper.database;
//
//       final posted = await db.rawUpdate(
//         "UPDATE ${DBHelper.attendanceTable} "
//             "SET profile = NULL "
//             "WHERE posted = 1 AND profile IS NOT NULL",
//       );
//
//       final unposted = await db.rawUpdate(
//         "UPDATE ${DBHelper.attendanceTable} "
//             "SET profile = NULL "
//             "WHERE posted = 0 AND profile IS NOT NULL "
//             "AND length(profile) > 50000",
//       );
//
//       debugPrint(
//         '🧹 [AttendanceRepo] cleanupLargeProfiles: '
//             'cleared $posted posted rows + $unposted unposted rows',
//       );
//     } catch (e) {
//       debugPrint('❌ [AttendanceRepo] cleanupLargeProfiles error: $e');
//     }
//   }
//
//   // ─────────────────────────────────────────────────────────────────────────
//   // COMPRESS FOR API
//   // ─────────────────────────────────────────────────────────────────────────
//   Future<Uint8List?> _compressForApi(Uint8List original) async {
//     if (original.length <= _maxApiBytes) {
//       debugPrint('📸 [AttendanceRepo] Image already small (${original.length} B) — no compression needed');
//       return original;
//     }
//
//     const List<int> sizes = [200, 150, 120, 100, 80, 64];
//
//     for (final size in sizes) {
//       try {
//         final ui.Codec codec = await ui.instantiateImageCodec(
//           original,
//           targetWidth: size,
//           targetHeight: size,
//         );
//         final ui.FrameInfo frame = await codec.getNextFrame();
//         final ByteData? byteData = await frame.image.toByteData(
//           format: ui.ImageByteFormat.png,
//         );
//         frame.image.dispose();
//         codec.dispose();
//
//         if (byteData == null) continue;
//
//         final Uint8List compressed = byteData.buffer.asUint8List();
//         final String b64 = base64Encode(compressed);
//
//         debugPrint(
//           '🗜️ [AttendanceRepo] Tried ${size}x$size → '
//               '${compressed.length} B raw / ${b64.length} chars base64',
//         );
//
//         if (b64.length <= _maxBase64Chars) {
//           debugPrint(
//             '✅ [AttendanceRepo] Compression OK at ${size}x$size — '
//                 'original: ${original.length} B → compressed: ${compressed.length} B '
//                 '→ base64: ${b64.length} chars',
//           );
//           return compressed;
//         }
//       } catch (e) {
//         debugPrint('⚠️ [AttendanceRepo] Compression attempt ${size}x$size failed: $e');
//       }
//     }
//
//     debugPrint('⚠️ [AttendanceRepo] All sizes tried — sending smallest available (64x64)');
//     try {
//       final ui.Codec codec = await ui.instantiateImageCodec(
//         original,
//         targetWidth: 64,
//         targetHeight: 64,
//       );
//       final ui.FrameInfo frame = await codec.getNextFrame();
//       final ByteData? byteData = await frame.image.toByteData(
//         format: ui.ImageByteFormat.png,
//       );
//       frame.image.dispose();
//       codec.dispose();
//       if (byteData != null) return byteData.buffer.asUint8List();
//     } catch (_) {}
//
//     return null;
//   }
//
//   // ─────────────────────────────────────────────────────────────────────────
//   // POST – Single JSON method
//   // ─────────────────────────────────────────────────────────────────────────
//   Future<bool> _postToApi(AttendanceModel model) async {
//     if (model.attendance_in_id == null ||
//         model.attendance_in_id.toString().isEmpty) {
//       model.attendance_in_id = const Uuid().v4();
//       debugPrint('⚠️ [AttendanceRepo] Generated new ID: ${model.attendance_in_id}');
//     }
//
//     try {
//       final String dateStr = _getDateString(model.attendance_in_date);
//       final String timeStr = _getTimeString(model.attendance_in_time);
//
//       debugPrint('🌐 [AttendanceRepo] POST → $_postApiUrl');
//       debugPrint('🆔 ID: ${model.attendance_in_id}');
//       debugPrint('📅 Date: $dateStr');
//       debugPrint('🕐 Time: $timeStr');
//       debugPrint('👤 Emp: ${model.emp_id} | ${model.emp_name}');
//       debugPrint('🏢 Co: ${model.company_code}');
//
//       final Map<String, dynamic> payload = {
//         'attendance_in_id': model.attendance_in_id?.toString() ?? '',
//         'attendance_in_date': dateStr,
//         'attendance_in_time': timeStr,
//         'emp_id': model.emp_id?.toString() ?? '',
//         'emp_name': model.emp_name?.toString() ?? '',
//         'job': model.job?.toString() ?? '',
//         'lat_in': model.lat_in?.toString() ?? '',
//         'lng_in': model.lng_in?.toString() ?? '',
//         'city': model.city?.toString() ?? '',
//         'address': model.address?.toString() ?? '',
//         'location_name': model.location_name?.toString() ?? '',
//         'company_code': model.company_code ?? '',
//       };
//
//       final Uint8List? rawProfileBytes = _getProfileBytes(model.profile);
//       if (rawProfileBytes != null && rawProfileBytes.isNotEmpty) {
//         final Uint8List? apiBytes = await _compressForApi(rawProfileBytes);
//         if (apiBytes != null && apiBytes.isNotEmpty) {
//           final String b64 = base64Encode(apiBytes);
//           payload['profile'] = b64;
//           debugPrint(
//             '📸 [AttendanceRepo] Profile: ${rawProfileBytes.length} B → '
//                 '${apiBytes.length} B compressed → ${b64.length} chars base64',
//           );
//         } else {
//           debugPrint('📸 [AttendanceRepo] Compression returned null — sending without profile');
//         }
//       } else {
//         debugPrint('📸 [AttendanceRepo] No profile image');
//       }
//
//       debugPrint('📦 [AttendanceRepo] Payload keys: ${payload.keys.toList()}');
//
//       final response = await http.post(
//         Uri.parse(_postApiUrl),
//         headers: {
//           'Content-Type': 'application/json',
//           'Accept': 'application/json',
//         },
//         body: jsonEncode(payload),
//       );
//
//       debugPrint('📡 [AttendanceRepo] Response ${response.statusCode}: ${response.body}');
//
//       if (response.statusCode == 200 || response.statusCode == 201) {
//         debugPrint('✅ [AttendanceRepo] Posted: ${model.attendance_in_id}');
//         return true;
//       }
//
//       if (response.body.contains('ORA-00001') ||
//           response.body.contains('unique constraint')) {
//         debugPrint('⚠️ [AttendanceRepo] Already exists — marking posted');
//         return true;
//       }
//
//       debugPrint('❌ [AttendanceRepo] Failed: ${response.statusCode}');
//       return false;
//     } catch (e) {
//       debugPrint('❌ [AttendanceRepo] Exception: $e');
//       return false;
//     }
//   }
//
//   // ─────────────────────────────────────────────
//   // SYNC – push all unposted records to API
//   // ─────────────────────────────────────────────
//   Future<void> syncUnposted() async {
//     await syncUnpostedWithBytes({});
//   }
//
//   Future<void> syncUnpostedWithBytes(Map<String, Uint8List> bytesCache) async {
//     final unposted = await getUnposted();
//
//     if (unposted.isEmpty) {
//       debugPrint('ℹ️ [AttendanceRepo] No unposted records to sync.');
//       return;
//     }
//
//     debugPrint('🔄 [AttendanceRepo] Syncing ${unposted.length} unposted record(s)...');
//
//     for (final model in unposted) {
//       final String id = model.attendance_in_id?.toString() ?? '';
//
//       if (bytesCache.containsKey(id)) {
//         model.profile = base64Encode(bytesCache[id]!);
//         debugPrint('📸 [AttendanceRepo] Using full-res bytes for $id (${bytesCache[id]!.length} B)');
//       }
//
//       final success = await _postToApi(model);
//
//       if (success) {
//         await markAsPosted(id);
//         debugPrint('✅ [AttendanceRepo] Marked posted: $id');
//       } else {
//         debugPrint('⚠️ [AttendanceRepo] Skipped (will retry later): $id');
//       }
//     }
//   }
//
//   // ─────────────────────────────────────────────
//   // HELPER – Date → "MM/dd/yyyy"
//   // ─────────────────────────────────────────────
//   String _getDateString(dynamic value) {
//     final fmt = DateFormat('MM/dd/yyyy');
//     if (value == null) return '';
//     if (value is DateTime) return fmt.format(value);
//     if (value is String && value.isNotEmpty) {
//       try {
//         fmt.parse(value);
//         return value;
//       } catch (_) {}
//       try {
//         return fmt.format(DateFormat('dd-MMM-yyyy').parse(value));
//       } catch (_) {}
//       try {
//         return fmt.format(DateTime.parse(value));
//       } catch (_) {}
//       return value;
//     }
//     return '';
//   }
//
//   // ─────────────────────────────────────────────
//   // HELPER – Time → "HH:mm:ss"
//   // ─────────────────────────────────────────────
//   String _getTimeString(dynamic value) {
//     if (value == null) return '';
//     if (value is DateTime) {
//       return '${value.hour.toString().padLeft(2, '0')}:'
//           '${value.minute.toString().padLeft(2, '0')}:'
//           '${value.second.toString().padLeft(2, '0')}';
//     }
//     return value.toString();
//   }
//
//   // ─────────────────────────────────────────────
//   // HELPER – Profile: Uint8List or base64 String
//   // ─────────────────────────────────────────────
//   Uint8List? _getProfileBytes(dynamic profile) {
//     if (profile == null) return null;
//     if (profile is Uint8List) return profile;
//     if (profile is List<int>) return Uint8List.fromList(profile);
//     if (profile is String && profile.isNotEmpty) {
//       try {
//         return base64Decode(profile);
//       } catch (_) {
//         return null;
//       }
//     }
//     return null;
//   }
// }

///firebase
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:flutter/foundation.dart';
import 'package:flutter_image_compress/flutter_image_compress.dart';
import 'package:http/http.dart' as http;
import 'package:intl/intl.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite/sqflite.dart' show Sqflite;
import 'package:uuid/uuid.dart';

import '../Database/db_helper.dart';
import '../Models/attendance_Model.dart';
import '../Services/remote_config_service.dart';

/// Outcome of one POST — mirrors attendance_out_repository.
enum _InPostOutcome { success, retryable, permanent, collision }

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
    while (end > 0 && (bytes[end] & 0xC0) == 0x80) end--;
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
      await f.writeAsBytes(bytes, flush: true);
    } catch (e) {
      debugPrint('⚠️ [AttendanceRepo] saveSelfie failed: $e');
    }
  }

  static Future<Uint8List?> readSelfie(String attendanceId) async {
    try {
      final f = await selfieFile(attendanceId);
      if (await f.exists()) return await f.readAsBytes();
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
  static String get _postApiUrl => RemoteConfigService.getAttendanceInUrl();

  // ─────────────────────────────────────────────────────────────────────────
  // FETCH MAX SERIAL NUMBER FROM SERVER
  // API: GET /attendanceinserial/get/:emp_id?company_code=xxx
  // ✅ UPDATED: Using Remote Config for base URL
  // ─────────────────────────────────────────────────────────────────────────
  Future<int> fetchMaxSerialFromServer({
    required String empId,
    required String companyCode,
  }) async {
    try {
      final baseUrl = RemoteConfigService.getApiBaseUrl();
      final uri = Uri.parse(
          '$baseUrl/attendanceinserial/get/$empId'
      ).replace(queryParameters: {
        'company_code': companyCode,
      });

      debugPrint('📡 [AttendanceRepo] fetchMaxSerial → $uri');

      final response = await http
          .get(uri, headers: {'Accept': 'application/json'})
          .timeout(Duration(seconds: RemoteConfigService.getApiTimeout()));

      debugPrint('📡 [AttendanceRepo] fetchMaxSerial status: ${response.statusCode}');
      debugPrint('📡 [AttendanceRepo] fetchMaxSerial body: ${response.body}');

      if (response.statusCode != 200) return 0;

      final decoded = jsonDecode(response.body);
      String? maxId;

      if (decoded is Map<String, dynamic>) {
        if (decoded['items'] is List && decoded['items'].isNotEmpty) {
          final items = decoded['items'] as List;
          if (items.isNotEmpty && items.first is Map) {
            final firstItem = items.first as Map<String, dynamic>;
            maxId = firstItem['max(attendance_in_id)']?.toString();
          }
        }
      }

      if (maxId == null || maxId.isEmpty || maxId == 'null') {
        debugPrint('ℹ️ [AttendanceRepo] fetchMaxSerial: no records yet → serial starts at 0');
        return 0;
      }

      final parts = maxId.split('-');
      if (parts.isNotEmpty) {
        final lastPart = parts.last.trim();
        final serial = int.tryParse(lastPart);
        if (serial != null) {
          debugPrint('✅ [AttendanceRepo] fetchMaxSerial → maxId=$maxId serial=$serial');
          return serial;
        }
      }

      debugPrint('⚠️ [AttendanceRepo] fetchMaxSerial: could not parse serial from "$maxId"');
      return 0;
    } catch (e) {
      debugPrint('⚠️ [AttendanceRepo] fetchMaxSerial error: $e');
      return 0;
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
    try {
      final baseUrl = RemoteConfigService.getApiBaseUrl();
      final uri = Uri.parse(
          '$baseUrl/attendanceinserial/get/$empId'
      ).replace(queryParameters: {
        'company_code': companyCode,
      });

      debugPrint('📡 [AttendanceRepo] employeeHasAttendance → $uri');

      final response = await http
          .get(uri, headers: {'Accept': 'application/json'})
          .timeout(Duration(seconds: RemoteConfigService.getApiTimeout()));

      if (response.statusCode != 200) return false;

      final decoded = jsonDecode(response.body);

      if (decoded is Map<String, dynamic>) {
        if (decoded['items'] is List && decoded['items'].isNotEmpty) {
          final items = decoded['items'] as List;
          if (items.isNotEmpty && items.first is Map) {
            final firstItem = items.first as Map<String, dynamic>;
            final maxId = firstItem['max(attendance_in_id)']?.toString();
            if (maxId != null && maxId.isNotEmpty && maxId != 'null') {
              debugPrint('✅ [AttendanceRepo] Employee has existing records: $maxId');
              return true;
            }
          }
        }
      }

      debugPrint('ℹ️ [AttendanceRepo] No existing records for employee');
      return false;
    } catch (e) {
      debugPrint('⚠️ [AttendanceRepo] employeeHasAttendance error: $e');
      return false;
    }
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

      if (maxSerial == 0) return null;

      final now = DateTime.now();
      final day = DateFormat('dd').format(now);
      final month = DateFormat('MMM').format(now);
      final serial = maxSerial.toString().padLeft(3, '0');
      final year = DateFormat('yy').format(now);
      final latestId = '$companyCode-ATD-EMP-${empId.padLeft(2, '0')}-$day-$month-$year-$serial';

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

  // ─────────────────────────────────────────────────────────────────────────
  // Oracle UTL_RAW.CAST_TO_RAW limit = 32 767 bytes.
  // Base64 inflates by ~33 %, so raw bytes must stay under 24 500 bytes
  // ─────────────────────────────────────────────────────────────────────────
  static const int _maxApiBytes = 22000;
  static const int _maxBase64Chars = 24000;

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
  Future<List<AttendanceModel>> getUnposted() async {
    final rows = await _dbHelper.getUnposted(DBHelper.attendanceTable);
    return rows.map((row) => AttendanceModel.fromMap(row)).toList();
  }

  // ─────────────────────────────────────────────
  // INSERT
  // ─────────────────────────────────────────────
  Future<int> add(AttendanceModel model) async {
    model.attendance_in_id ??= const Uuid().v4();
    return await _dbHelper.insert(
      DBHelper.attendanceTable,
      model.toMap(),
    );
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

      final unposted = await db.rawUpdate(
        "UPDATE ${DBHelper.attendanceTable} "
            "SET profile = NULL "
            "WHERE posted = 0 AND profile IS NOT NULL "
            "AND length(profile) > 50000",
      );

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
  Future<Uint8List?> _compressForApi(Uint8List original) async {
    if (original.length <= _maxApiBytes) {
      debugPrint('📸 [AttendanceRepo] Image already small (${original.length} B) — no compression needed');
      return original;
    }

    const List<int> sizes = [200, 150, 120, 100, 80, 64];

    for (final size in sizes) {
      try {
        final ui.Codec codec = await ui.instantiateImageCodec(
          original,
          targetWidth: size,
          targetHeight: size,
        );
        final ui.FrameInfo frame = await codec.getNextFrame();
        final ByteData? byteData = await frame.image.toByteData(
          format: ui.ImageByteFormat.png,
        );
        frame.image.dispose();
        codec.dispose();

        if (byteData == null) continue;

        final Uint8List compressed = byteData.buffer.asUint8List();
        final String b64 = base64Encode(compressed);

        debugPrint(
          '🗜️ [AttendanceRepo] Tried ${size}x$size → '
              '${compressed.length} B raw / ${b64.length} chars base64',
        );

        if (b64.length <= _maxBase64Chars) {
          debugPrint(
            '✅ [AttendanceRepo] Compression OK at ${size}x$size — '
                'original: ${original.length} B → compressed: ${compressed.length} B '
                '→ base64: ${b64.length} chars',
          );
          return compressed;
        }
      } catch (e) {
        debugPrint('⚠️ [AttendanceRepo] Compression attempt ${size}x$size failed: $e');
      }
    }

    debugPrint('⚠️ [AttendanceRepo] All sizes tried — sending smallest available (64x64)');
    try {
      final ui.Codec codec = await ui.instantiateImageCodec(
        original,
        targetWidth: 64,
        targetHeight: 64,
      );
      final ui.FrameInfo frame = await codec.getNextFrame();
      final ByteData? byteData = await frame.image.toByteData(
        format: ui.ImageByteFormat.png,
      );
      frame.image.dispose();
      codec.dispose();
      if (byteData != null) return byteData.buffer.asUint8List();
    } catch (_) {}

    return null;
  }

  // ─────────────────────────────────────────────────────────────────────────
  // POST – Single JSON method
  // ✅ UPDATED: Using Remote Config for API URL
  // ─────────────────────────────────────────────────────────────────────────
  /// Interprets the server reply (handler now returns status/error/status_code).
  _InPostOutcome _classify(int code, String body) {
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

    if (code == 409 || up.contains('ID_COLLISION')) return _InPostOutcome.collision;
    if (up.contains('DUPLICATE')) return _InPostOutcome.success;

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
      };

      Uint8List? rawProfileBytes = _getProfileBytes(model.profile);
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
      final response = await http.post(
        Uri.parse(_postApiUrl),
        headers: {
          'Content-Type': 'application/json',
          'Accept': 'application/json',
        },
        body: jsonBody,
      ).timeout(Duration(seconds: RemoteConfigService.getApiTimeout()));
      sw.stop();
      uploadBytes += utf8.encode(jsonBody).length;
      uploadMs    += sw.elapsedMilliseconds;

      final bodyPreview = response.body.length > 300
          ? '${response.body.substring(0, 300)}…'
          : response.body;
      debugPrint('📡 [AttendanceRepo] Response ${response.statusCode}: $bodyPreview');

      final outcome = _classify(response.statusCode, response.body);
      if (outcome != _InPostOutcome.success) {
        await _dbHelper.markInSyncFailure(
          model.attendance_in_id.toString(),
          'HTTP ${response.statusCode}: $bodyPreview',
          permanent: outcome == _InPostOutcome.permanent,
        );
      }
      return outcome;
    } catch (e) {
      debugPrint('❌ [AttendanceRepo] Exception: $e');
      await _dbHelper.markInSyncFailure(
          model.attendance_in_id.toString(), 'EXC: $e');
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
        await syncOne(model, bytesCache);
      }
    } finally {
      _syncInProgress = false;
    }
  }

  /// Posts ONE record (used by the sync loop and the Sync dialog).
  /// Returns true when the row is now posted on the server.
  Future<bool> syncOne(AttendanceModel model, Map<String, Uint8List> bytesCache) async {
    String id = model.attendance_in_id?.toString() ?? '';
    if (id.isEmpty) return false;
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
        bytesCache.remove(id);
        await deleteSelfie(id);
        debugPrint('✅ [AttendanceRepo] Marked posted: $id');
        return true;
      case _InPostOutcome.permanent:
        debugPrint('🛑 [AttendanceRepo] permanently rejected (posted=2): $id');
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
  String _getDateString(dynamic value) {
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
  Uint8List? _getProfileBytes(dynamic profile) {
    if (profile == null) return null;
    if (profile is Uint8List) return profile;
    if (profile is List<int>) return Uint8List.fromList(profile);
    if (profile is String && profile.isNotEmpty) {
      try {
        return base64Decode(profile);
      } catch (_) {
        return null;
      }
    }
    return null;
  }
}
