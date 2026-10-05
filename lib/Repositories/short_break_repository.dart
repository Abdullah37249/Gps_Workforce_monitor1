// lib/Repositories/short_break_repository.dart

import '../Services/wf_api.dart';
import 'dart:typed_data';
import 'dart:convert';
import 'package:flutter/foundation.dart';

import '../Models/short_break_model.dart';
import '../Services/wf_server.dart';

class ShortBreakRepository {
  /// Today's limit of breaks of any kind (/config shifts[].maxBreaksPerDay; null = no limit).
  static int? maxBreaksPerDay;
  /// v7.1: whether /config could be read at the last fetch (false = offline / error, not "no breaks").
  static bool lastLoadOk = false;

  static const String _startUrl =
      '${WfServer.mobile}/events';
  static const String _endUrl =
      '${WfServer.mobile}/events';

  // ── Break policy ─────────────────────────────────────────────────────────
  // v7: read from OUR server's /config (today's shifts[].breaks). Breaks without
  // a fixed time window are the short breaks (tea, prayer, smoke …), each for its
  // minutes; all breaks together at most maxBreaksPerDay a day (null = no limit). The old shortbreak/get is gone.
  Future<List<ShortBreakModel>> fetchBreakPolicy({
    required String depId,
    required String companyCode,
  }) async {
    try {
      final cfg = await WfConfig.load();
      lastLoadOk = cfg != null;
      final now = DateTime.now();
      final today = '${now.year.toString().padLeft(4, '0')}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}';
      final out = <ShortBreakModel>[];
      maxBreaksPerDay = null;
      for (final d in (cfg?['shifts'] as List? ?? const [])) {
        if (d is! Map || d['date'] != today) continue;
        // §18.11: the day's limit for all breaks together (null = no limit)
        maxBreaksPerDay = (d['maxBreaksPerDay'] as num?)?.toInt();
        for (final b in (d['breaks'] as List? ?? const [])) {
          if (b is! Map || b['start'] != null) continue;
          final minutes = (b['minutes'] as num?)?.toInt() ?? 15;
          out.add(ShortBreakModel(breakType: (b['name'] ?? 'Break').toString(), countLimit: maxBreaksPerDay ?? 99,
              shortBreakTime: '${minutes.toString().padLeft(2, '0')}:00'));
        }
      }
      debugPrint('🟡 [SHORT BREAK] ${out.length} short break(s) from /config');
      return out;
    } catch (e) {
      lastLoadOk = false;
      debugPrint('❌ [SHORT BREAK] /config read failed: $e');
      return [];
    }
  }

  // ── POST break start ──────────────────────────────────────────────────────
  Future<bool> postBreakStart({
    required String empId,
    required String empName,
    required String companyCode,
    required String breakType,
    required String startTimestamp,
    required double lat,
    required double lng,
  }) async {
    try {
      final body = jsonEncode({
        'emp_id': empId,
        'emp_name': empName,
        'company_code': companyCode,
        'break_type': breakType,
        'start_timestamp': startTimestamp,
        'lat': lat,
        'lng': lng,
      });
      debugPrint('📤 [SHORT BREAK START] POST: $_startUrl');
      debugPrint('📤 [SHORT BREAK START] Body: $body');

      final response = await WfApi.eventPost('BREAK_START', Uri.parse(_startUrl),
          headers: {'Content-Type': 'application/json'}, body: body)
          .timeout(const Duration(seconds: 15));

      debugPrint('📤 [SHORT BREAK START] Status  : ${response.statusCode}');
      debugPrint('📤 [SHORT BREAK START] Response: ${response.body}');
      return response.statusCode == 200 || response.statusCode == 201;
    } catch (e) {
      debugPrint('❌ [SHORT BREAK START] Error: $e');
      return false;
    }
  }

  // ── POST break end ──────────────────────────────────────────────────────────
  // Oracle ORDS uses :body for BLOB (selfie) and query-params for all other fields.
  // So: text fields → URL query parameters, selfie → raw binary POST body.
  Future<bool> postBreakEnd({
    required String empId,
    required String empName,
    required String companyCode,
    required String depId,
    required String breakType,
    required String startTimestamp,
    required String endTimestamp,
    required String totalBreakTime,
    required double startLat,
    required double startLng,
    required double endLat,
    required double endLng,
    required String selfieBase64,
  }) async {
    try {
      // ── All text fields as URL query parameters → Oracle :bind_variables ──
      final uri = Uri.parse(_endUrl).replace(queryParameters: {
        'emp_id':          empId,
        'emp_name':        empName,
        'company_code':    companyCode,
        'dep_id':          depId,
        'break_type':      breakType,
        'start_timestamp': startTimestamp,
        'end_timestamp':   endTimestamp,
        'total_break_time': totalBreakTime,
        'start_lat':       startLat.toString(),
        'start_lng':       startLng.toString(),
        'end_lat':         endLat.toString(),
        'end_lng':         endLng.toString(),
      });

      // ── Selfie as raw bytes → Oracle :body reads it directly as BLOB ──────
      final imageBytes = selfieBase64.isNotEmpty
          ? base64Decode(selfieBase64)
          : <int>[];

      debugPrint('📤 [SHORT BREAK END] POST: $uri');
      debugPrint('📤 [SHORT BREAK END] empId=$empId  empName="$empName"');
      debugPrint('📤 [SHORT BREAK END] companyCode="$companyCode"  depId="$depId"');
      debugPrint('📤 [SHORT BREAK END] breakType="$breakType"');
      debugPrint('📤 [SHORT BREAK END] startTimestamp="$startTimestamp"');
      debugPrint('📤 [SHORT BREAK END] endTimestamp="$endTimestamp"');
      debugPrint('📤 [SHORT BREAK END] totalBreakTime="$totalBreakTime"');
      debugPrint('📤 [SHORT BREAK END] startLat=$startLat  startLng=$startLng');
      debugPrint('📤 [SHORT BREAK END] endLat=$endLat  endLng=$endLng');
      debugPrint('📤 [SHORT BREAK END] selfie raw bytes=${imageBytes.length}');

      final response = await WfApi.breakEnd(
        breakType: breakType,
        startTimestamp: startTimestamp,
        endTimestamp: endTimestamp,
        endLat: endLat,
        endLng: endLng,
        selfie: Uint8List.fromList(imageBytes),
      ).timeout(const Duration(seconds: 90));

      debugPrint('📤 [SHORT BREAK END] Status  : ${response.statusCode}');
      debugPrint('📤 [SHORT BREAK END] Response: ${response.body}');
      return response.statusCode == 200 || response.statusCode == 201;
    } catch (e) {
      debugPrint('❌ [SHORT BREAK END] Error: $e');
      return false;
    }
  }
}