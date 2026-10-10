// lib/Repositories/short_break_repository.dart

import '../Services/wf_api.dart';
import 'package:flutter/foundation.dart';

import '../Models/short_break_model.dart';

class ShortBreakRepository {
  /// Today's limit of breaks of any kind (/config shifts[].maxBreaksPerDay; null = no limit).
  static int? maxBreaksPerDay;
  /// v7.1: whether /config could be read at the last fetch (false = offline / error, not "no breaks").
  static bool lastLoadOk = false;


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

}