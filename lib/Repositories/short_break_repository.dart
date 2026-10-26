// lib/Repositories/short_break_repository.dart

import '../Services/wf_api.dart';
import '../Services/wf_day_breaks.dart';
import '../Services/wf_today.dart';
import 'package:flutter/foundation.dart';

import '../Models/short_break_model.dart';

class ShortBreakRepository {
  /// Today's limit of breaks of any kind (/config shifts[].maxBreaksPerDay; null = no limit).
  static int? maxBreaksPerDay;
  /// v7.1: whether /config could be read at the last fetch (false = offline / error, not "no breaks").
  static bool lastLoadOk = false;
  /// D-157 (Work-Force 21 Oct): today's entry says no break at all ([] or breaksFrom none).
  static bool noBreakToday = false;


  // ── Break policy ─────────────────────────────────────────────────────────
  // v7: read from OUR server's /config (today's shifts[].breaks). Breaks without
  // a fixed time window are the short breaks (tea, prayer, smoke …), each for its
  // minutes; all breaks together at most maxBreaksPerDay a day (null = no limit). The old shortbreak/get is gone.
  Future<List<ShortBreakModel>> fetchBreakPolicy({
    required String depId,
    required String companyCode,
  }) async {
    try {
      // 26 Oct (stale-data audit): the break rules as the server has them now (a 304 is cheap),
      // the kept copy when it cannot answer in time; today by the company day
      Map<String, dynamic>? cfg;
      try {
        cfg = await WfConfig.load(force: true).timeout(const Duration(seconds: 8));
      } catch (_) {}
      cfg ??= await WfConfig.cached();
      lastLoadOk = cfg != null;
      final today = WfToday.dayKey(await WfConfig.companyToday());
      final out = <ShortBreakModel>[];
      // D-157 (Work-Force 21 Oct): the day's own effective breaks ([] / breaksFrom none = no break
      // today); the top-level policy list only when the day has no `breaks` key (old server).
      final day = WfDayBreaks.fromConfig(cfg, today);
      maxBreaksPerDay = day.maxBreaksPerDay;   // §18.11: the day's limit for all breaks together
      noBreakToday = cfg != null && day.noBreak;
      for (final b in day.breaks) {
        if (b['start'] != null) continue;
        final minutes = (b['minutes'] as num?)?.toInt() ?? 15;
        out.add(ShortBreakModel(breakType: (b['name'] ?? 'Break').toString(), countLimit: maxBreaksPerDay ?? 99,
            shortBreakTime: '${minutes.toString().padLeft(2, '0')}:00'));
      }
      debugPrint('🟡 [SHORT BREAK] ${out.length} short break(s) from /config');
      return out;
    } catch (e) {
      lastLoadOk = false;
      noBreakToday = false;
      debugPrint('❌ [SHORT BREAK] /config read failed: $e');
      return [];
    }
  }

}