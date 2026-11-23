import '../ui/app_strings.dart';
import '../Services/wf_usage.dart';
import '../ui/app_feedback.dart';
import '../Services/wf_api.dart';
import '../Services/wf_breaks.dart';
import '../Services/wf_day_breaks.dart';
import '../Services/wf_break_limits.dart';
import '../Repositories/short_break_repository.dart';
import '../Services/wf_refresh.dart';
import '../Services/wf_shift_clock.dart';
import '../Services/wf_overtime_rules.dart';
import '../Services/wf_today.dart';
import 'dart:async';
import 'dart:convert';
import '../Services/wf_location_settings.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show PlatformException;
import 'package:intl/intl.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:geolocator/geolocator.dart';
import 'package:get/get.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:timezone/data/latest_all.dart' as tz_data;
import 'package:timezone/timezone.dart' as tz;
import '../Repositories/LoginRepositories/login_repository.dart';
import '../constants.dart';

import '../ui/app_toast.dart';
// ─────────────────────────────────────────────
// Scheduled Break Window
// ─────────────────────────────────────────────
class ScheduledBreak {
  final String breakStart;
  final String breakEnd;
  ScheduledBreak({required this.breakStart, required this.breakEnd});
}

// ─────────────────────────────────────────────
// Break Record Model
// ─────────────────────────────────────────────
class BreakRecord {
  final String userId;
  final String breakDate;
  final String startTime;
  final double startLat;
  final double startLng;
  String? endTime;
  double? endLat;
  double? endLng;
  int? durationMinutes;
  bool isSynced;

  BreakRecord({
    required this.userId,
    required this.breakDate,
    required this.startTime,
    required this.startLat,
    required this.startLng,
    this.endTime,
    this.endLat,
    this.endLng,
    this.durationMinutes,
    this.isSynced = false,
  });

  Map<String, dynamic> toMap() => {
    'userId': userId,
    'breakDate': breakDate,
    'startTime': startTime,
    'startLat': startLat,
    'startLng': startLng,
    'endTime': endTime ?? '',
    'endLat': endLat ?? 0.0,
    'endLng': endLng ?? 0.0,
    'durationMinutes': durationMinutes ?? 0,
    'isSynced': isSynced ? 1 : 0,
  };

  factory BreakRecord.fromMap(Map<String, dynamic> map) => BreakRecord(
    userId: map['userId'] ?? '',
    breakDate: map['breakDate'] ?? '',
    startTime: map['startTime'] ?? '',
    startLat: (map['startLat'] ?? 0.0).toDouble(),
    startLng: (map['startLng'] ?? 0.0).toDouble(),
    endTime: map['endTime'],
    endLat: map['endLat'] != null ? (map['endLat']).toDouble() : null,
    endLng: map['endLng'] != null ? (map['endLng']).toDouble() : null,
    durationMinutes: map['durationMinutes'],
    isSynced: (map['isSynced'] ?? 0) == 1,
  );
}

// ─────────────────────────────────────────────
// ViewModel
// ─────────────────────────────────────────────
class BreakViewModel extends GetxController {
  final RxBool isOnBreak = false.obs;
  final RxBool isLoading = false.obs;
  final Rx<BreakRecord?> activeBreak = Rx<BreakRecord?>(null);
  final RxList<BreakRecord> todayBreaks = <BreakRecord>[].obs;
  final RxString breakElapsed = '00:00'.obs;
  final Rx<ScheduledBreak?> scheduledBreak = Rx<ScheduledBreak?>(null);
  final RxString scheduledBreakInfo = 'Loading...'.obs;
  /// Run 1 (B4): Start Lunch Break looked fully enabled outside the window / when not clocked
  /// in. True only when a tap would start the break (the button still explains why on tap).
  final RxBool canStartNow = false.obs;
  /// E2E 21 Nov: today's lunch has no fixed window ("any time") — its minutes, else null.
  final RxnInt anyTimeMinutes = RxnInt();
  String? _anyTimeId;
  /// Build 99 (iPhone test 23 Nov, owner approved): in an overtime session, the ended shift's overtime
  /// break `{id, name, minutes, afterMinutes, paid, …}` — it takes the place of today's lunch; else null.
  final Rxn<Map<String, dynamic>> overtimeBreak = Rxn<Map<String, dynamic>>();
  DateTime? _otBreakFrom;   // build 99: when the overtime break opens
  /// Build 97 (A16 23 Nov): today's lunch's own minutes from /config (30) — the screen showed the
  /// window's length (15:00–15:40 = 40 minutes) as the allowed duration.
  final RxnInt lunchMinutes = RxnInt();
  int? _lunchMax;   // build 97: the lunch's maxPerDay (null = once a day)
  Timer? _availabilityTimer;

  DateTime? _breakStartTime;
  late String _userId;
  String _empName = '';
  String _depId   = '';   // 🆕 dep_id — SharedPreferences se load hoga (cached_dep_id)
  Timer? _autoStartTimer;
  Timer? _breakScheduleRefreshTimer; // 🆕 har 10 min mein API se break time fetch karo
  StreamSubscription<Set<String>>? _wfRefreshSub;   // 26 Oct (stale-data audit): HR changed the shift
  bool _meSaysNoBreak = false;   // 26 Oct (stale-data audit): /me/shift today = no break

  static const _keyScheduledBreakStart = 'break_scheduled_start'; // 🆕 local save
  static const _keyScheduledBreakEnd   = 'break_scheduled_end';   // 🆕 local save
  // v10.10 (night shifts): the break window as full date-times, placed inside the running shift
  // (/config shifts[]) — a 02:00 break on a 22:00 shift is on the next date. Null = old
  // time-of-day schedule only.
  static const _keyBreakWinStart = 'break_window_start';
  static const _keyBreakWinEnd   = 'break_window_end';
  DateTime? _winStart;
  DateTime? _winEnd;

  // ─────────────────────────────────────────────────────────────────────────
  // 🔔 NOTIFICATION — only new addition, no other logic changed
  // ─────────────────────────────────────────────────────────────────────────
  static const _breakEndNotifId   = 2001;
  static const _breakEndChannelId = 'break_end_channel';
  final _notifPlugin = FlutterLocalNotificationsPlugin();

  static const _keyIsOnBreak   = 'break_is_on_break';
  static const _keyBreakJson   = 'break_active_record';
  static const _keyTodayBreaks = 'break_today_list';



  @override
  void onInit() {
    super.onInit();
    _initBreakNotifications(); // 🔔 NEW: init plugin + create channel
    _loadUserId().then((_) {
      _restoreState();
      _restoreCachedSchedule();          // 🆕 pehle local cache se load karo
      fetchScheduledBreakTime();
      _startBreakScheduleRefreshTimer(); // 🆕 har 10 sec API poll shuru
    });
    // 26 Oct (stale-data audit): a shift / break changed by HR shows at once, not after 10 min
    _wfRefreshSub = WfRefresh.changes.listen((t) {
      if (WfRefresh.matches(t, const {'shift', 'config'})) fetchScheduledBreakTime();
    });
    ever(isOnBreak, (bool onBreak) {
      if (onBreak) _startElapsedTimer();
      refreshAvailability();
    });
    ever(scheduledBreak, (_) => refreshAvailability());
    _availabilityTimer = Timer.periodic(const Duration(seconds: 20), (_) => refreshAvailability());
    refreshAvailability();
  }

  /// Run 1 (B4): recomputes [canStartNow] (clocked in, inside the break window, not on a break).
  Future<void> refreshAvailability() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.reload();
      final clockedIn = prefs.getBool('isClockedIn') ?? false;
      canStartNow.value = clockedIn && !isOnBreak.value && _isBreakAllowedNow() && await _lunchLimit() == null;
    } catch (_) {}
  }

  @override
  void onClose() {
    _autoStartTimer?.cancel();
    _breakScheduleRefreshTimer?.cancel(); // 🆕 cleanup
    _availabilityTimer?.cancel();
    _wfRefreshSub?.cancel();   // 26 Oct (stale-data audit)
    super.onClose();
  }

  // ══════════════════════════════════════════════════════════════════════════
  // 🔔 NEW: Initialize flutter_local_notifications + dedicated break channel
  // ══════════════════════════════════════════════════════════════════════════
  Future<void> _initBreakNotifications() async {
    try {
      tz_data.initializeTimeZones();

      const androidInit = AndroidInitializationSettings('@mipmap/ic_launcher');
      const iosInit = DarwinInitializationSettings(
        requestAlertPermission: true,
        requestSoundPermission: true,
        requestBadgePermission: true,
      );
      await _notifPlugin.initialize(
        const InitializationSettings(android: androidInit, iOS: iosInit),
      );

      // Create the break-end notification channel
      const breakEndChannel = AndroidNotificationChannel(
        _breakEndChannelId,
        'Break Notifications',
        description: 'Notifies when your scheduled break time is over',
        importance: Importance.max,
        enableVibration: true,
        playSound: true,
      );
      await _notifPlugin
          .resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>()
          ?.createNotificationChannel(breakEndChannel);

      // Request POST_NOTIFICATIONS permission (Android 13+)
      await _notifPlugin
          .resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>()
          ?.requestNotificationsPermission();

      debugPrint('[BreakNotif] ✅ Notification plugin ready');
    } catch (e) {
      debugPrint('[BreakNotif] ⚠️ Init error (non-fatal): $e');
    }
  }

  // ══════════════════════════════════════════════════════════════════════════
  // 🔔 NEW: Schedule break-end alarm via Android AlarmManager
  //   Works in-app, background, AND when app is killed (exactAllowWhileIdle)
  // ══════════════════════════════════════════════════════════════════════════
  Future<void> _scheduleBreakEndNotification() async {
    try {
      // E2E 21 Nov: the window's end, or an any-time lunch's start + its minutes
      final scheduledDateTime = _scheduledEndToday();
      if (scheduledDateTime == null) return;
      final now = DateTime.now();
      final end = TimeOfDay.fromDateTime(scheduledDateTime);

      // Skip if break end time has already passed
      if (!scheduledDateTime.isAfter(now)) {
        debugPrint('[BreakNotif] ⏭ Break end already passed — no alarm scheduled');
        return;
      }

      final tzScheduled = tz.TZDateTime.from(scheduledDateTime, tz.local);

      const androidDetails = AndroidNotificationDetails(
        _breakEndChannelId,
        'Break Notifications',
        channelDescription: 'Notifies when your scheduled break time is over',
        importance: Importance.max,
        priority: Priority.high,
        enableVibration: true,
        playSound: true,
        autoCancel: true,
        visibility: NotificationVisibility.public,
        category: AndroidNotificationCategory.reminder,
      );
      const iosDetails = DarwinNotificationDetails(
        presentAlert: true,
        presentBadge: true,
        presentSound: true,
        interruptionLevel: InterruptionLevel.timeSensitive,
      );

      // Phase 0 (17 Oct audit M1): with exact alarms off (the default on Android 14+) the exact
      // schedule throws and there was NO reminder at all — an inexact one is set instead.
      Future<void> at(AndroidScheduleMode mode) => _notifPlugin.zonedSchedule(
        _breakEndNotifId,
        '⏰ Break time ended',
        'Your break has ended — please get back to work.',
        tzScheduled,
        const NotificationDetails(android: androidDetails, iOS: iosDetails),
        androidScheduleMode: mode,
        uiLocalNotificationDateInterpretation:
        UILocalNotificationDateInterpretation.absoluteTime,
      );
      try {
        await at(AndroidScheduleMode.exactAllowWhileIdle);
      } on PlatformException {
        await at(AndroidScheduleMode.inexactAllowWhileIdle);   // exact alarms not allowed on this phone
      }

      debugPrint('[BreakNotif] 🔔 Alarm set for ${_formatTimeOfDay(end)}');
    } catch (e) {
      debugPrint('[BreakNotif] ⚠️ Schedule error (non-fatal): $e');
    }
  }

  // ══════════════════════════════════════════════════════════════════════════
  // 🔔 NEW: Cancel the break-end alarm (user ended break manually early)
  // ══════════════════════════════════════════════════════════════════════════
  Future<void> _cancelBreakEndNotification() async {
    try {
      await _notifPlugin.cancel(_breakEndNotifId);
      debugPrint('[BreakNotif] 🔕 Break-end alarm cancelled');
    } catch (e) {
      debugPrint('[BreakNotif] ⚠️ Cancel error (non-fatal): $e');
    }
  }

  // ══════════════════════════════════════════════════════════════════════════
  // 🆕 Restore break schedule from local SharedPreferences cache
  // ══════════════════════════════════════════════════════════════════════════
  Future<void> _restoreCachedSchedule() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final start = prefs.getString(_keyScheduledBreakStart) ?? '';
      final end   = prefs.getString(_keyScheduledBreakEnd)   ?? '';
      _winStart = DateTime.tryParse(prefs.getString(_keyBreakWinStart) ?? '');
      _winEnd   = DateTime.tryParse(prefs.getString(_keyBreakWinEnd) ?? '');
      if (start.isNotEmpty && end.isNotEmpty) {
        scheduledBreak.value = ScheduledBreak(breakStart: start, breakEnd: end);
        final startTod = _parseTime(start);
        final endTod   = _parseTime(end);
        final startFmt = startTod != null ? _formatTimeOfDay(startTod) : start;
        final endFmt   = endTod   != null ? _formatTimeOfDay(endTod)   : end;
        scheduledBreakInfo.value = '$startFmt – $endFmt';
        debugPrint('[BreakSchedule] ✅ Restored from cache: $startFmt – $endFmt');
      }
    } catch (e) {
      debugPrint('[BreakSchedule] ⚠️ Cache restore error: $e');
    }
  }

  // ══════════════════════════════════════════════════════════════════════════
  // 🆕 Har 10 min mein API se break schedule fetch karo aur locally save karo
  // ══════════════════════════════════════════════════════════════════════════
  void _startBreakScheduleRefreshTimer() {
    _breakScheduleRefreshTimer?.cancel();
    _breakScheduleRefreshTimer = Timer.periodic(const Duration(minutes: 10), (_) async {
      await fetchScheduledBreakTime();
    });
    debugPrint('[BreakSchedule] 🔄 10-minute refresh timer started');
  }

  // ── Day name helper ───────────────────────────────────────────────────────
  // DateTime.weekday: 1=Monday ... 7=Sunday — same order as cached_shift_schedule
  String _todayDayName() {
    const days = [
      'Monday', 'Tuesday', 'Wednesday', 'Thursday',
      'Friday', 'Saturday', 'Sunday'
    ];
    // Contract (15 Oct): the company's day (server time), not the phone's weekday
    return days[(WfToday.lastCompanyToday ?? DateTime.now()).weekday - 1];
  }

  // ── Per-day break time from cached shift schedule ─────────────────────────
  // cached_shift_schedule (set by login_repository) mein aaj ke din ka
  // break_start aur break_end dhundo.
  // Returns true  → mila, scheduledBreak/prefs/info update ho gaya
  // Returns false → nahi mila, caller purani attendancedata API use karega
  // ── Periodic shift schedule refresh ──────────────────────────────────────
  // fetchScheduledBreakTime() har 10 min mein call hoti hai.
  // Har 30 min mein ek baar background mein schedule refresh karo
  // taake admin ka koi bhi break time change live reflect ho.
  DateTime? _lastScheduleRefreshTime;

  void _maybeRefreshScheduleInBackground() {
    final now = DateTime.now();
    if (_lastScheduleRefreshTime == null ||
        now.difference(_lastScheduleRefreshTime!).inMinutes >= 30) { // ✅ FIX: 10 seconds (TESTING) → 30 minutes (production)
      _lastScheduleRefreshTime = now;
      debugPrint('[BreakSchedule] 🔄 30-min periodic schedule refresh triggered');
      _triggerScheduleRefresh();
    }
  }

  // ── Background schedule refresh ───────────────────────────────────────────
  // Already-logged-in users ka old cache (bina break fields ke) detect hone
  // par silently refresh karta hai. Next poll pe automatically kaam karega.
  void _triggerScheduleRefresh() {
    // _userId already loaded in _loadUserId() — prefs se dobara read karne ki zaroorat nahi
    // v7.1: /config on our server knows the employee from the sign-in token —
    // no user id / company code gate (those prefs may not exist on v7).
    SharedPreferences.getInstance().then((prefs) {
      final company = prefs.getString(prefCompanyCode) ?? '';
      debugPrint('[BreakSchedule] 🔄 Triggering background schedule refresh for emp=$_userId company=$company');
      Get.find<LoginRepository>()
          .refreshShiftSchedule(_userId, company)
          .then((_) async {
        debugPrint('[BreakSchedule] ✅ Background schedule refresh complete — applying fresh break time');
        await _applyTodayBreakFromSchedule();
      })
          .catchError((e) {
        debugPrint('[BreakSchedule] ⚠️ Background refresh failed: $e');
        return null;
      });
    });
  }

  /// v10.10 (night shifts): the first break of the shift RUNNING now (/config shifts[], includes
  /// yesterday's), not of the phone's weekday.
  Future<bool> _applyRunningShiftBreak(SharedPreferences prefs) async {
    try {
      final cfg = await WfConfig.cached();
      final shift = WfShiftClock.runningShift(DateTime.now(), (cfg?['shifts'] as List?) ?? const []);
      if (shift == null) return false;
      // D-157 (Work-Force 21 Oct): the running day's own breaks (top-level only on an old server)
      final breaks = WfDayBreaks.select(shift, fallback: cfg?['breaks'] as List?).breaks
          .where((b) => b['start'] != null && b['end'] != null).toList();
      if (breaks.isEmpty) return false;
      final w = WfShiftClock.breakWindow(shift, breaks.first);
      if (w == null) return false;
      lunchMinutes.value = (breaks.first['minutes'] as num?)?.toInt();   // build 97
      _lunchMax = (breaks.first['maxPerDay'] as num?)?.toInt();
      final startTime = DateFormat('HH:mm').format(w.start);
      final endTime = DateFormat('HH:mm').format(w.end);
      _winStart = w.start;
      _winEnd = w.end;
      scheduledBreak.value = ScheduledBreak(breakStart: startTime, breakEnd: endTime);
      await prefs.setString(_keyScheduledBreakStart, startTime);
      await prefs.setString(_keyScheduledBreakEnd, endTime);
      await prefs.setString(_keyBreakWinStart, w.start.toIso8601String());
      await prefs.setString(_keyBreakWinEnd, w.end.toIso8601String());
      scheduledBreakInfo.value =
          '${_formatTimeOfDay(TimeOfDay.fromDateTime(w.start))} – ${_formatTimeOfDay(TimeOfDay.fromDateTime(w.end))}';
      debugPrint('[BreakSchedule] ✅ Running-shift break: ${w.start} – ${w.end}');
      return true;
    } catch (e) {
      debugPrint('[BreakSchedule] ⚠️ running-shift break: $e');
      return false;
    }
  }

  /// Contract (15 Oct): today's /me/shift entry (company day) + its breaks[] (start/end "HH:mm").
  /// true = applied, false = no break today (day off / none), null = no /me/shift copy.
  Future<bool?> _applyMeShiftBreak(SharedPreferences prefs) async {
    try {
      final me = await WfToday.shift();
      if (me == null) return null;
      final today = WfToday.currentEntry(me, WfToday.dayKey(await WfToday.companyToday()), DateTime.now());
      if (today == null) return null;
      final times = WfToday.entryTimes(today);
      if (times == null) return false;
      // D-157 (Work-Force 21 Oct): today's week[] day's breaks, not the top-level policy list
      // (that only when the day has no `breaks` key — old server). [] / none = no break today.
      final brk = WfDayBreaks.fromMeShift(me, today).breaks
          .where((b) => b['start'] != null && b['end'] != null).toList();
      if (brk.isEmpty) return false;
      final w = WfShiftClock.breakWindow({'start': times.start.toIso8601String()}, brk.first);
      if (w == null) return false;
      lunchMinutes.value = (brk.first['minutes'] as num?)?.toInt();   // build 97
      _lunchMax = (brk.first['maxPerDay'] as num?)?.toInt();
      final startTime = DateFormat('HH:mm').format(w.start);
      final endTime = DateFormat('HH:mm').format(w.end);
      _winStart = w.start;
      _winEnd = w.end;
      scheduledBreak.value = ScheduledBreak(breakStart: startTime, breakEnd: endTime);
      await prefs.setString(_keyScheduledBreakStart, startTime);
      await prefs.setString(_keyScheduledBreakEnd, endTime);
      await prefs.setString(_keyBreakWinStart, w.start.toIso8601String());
      await prefs.setString(_keyBreakWinEnd, w.end.toIso8601String());
      scheduledBreakInfo.value =
          '${_formatTimeOfDay(TimeOfDay.fromDateTime(w.start))} – ${_formatTimeOfDay(TimeOfDay.fromDateTime(w.end))}';
      return true;
    } catch (e) {
      debugPrint('[BreakSchedule] ⚠️ /me/shift break: $e');
      return null;
    }
  }

  Future<bool> _applyTodayBreakFromSchedule() async {
    try {
      debugPrint('━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━');
      debugPrint('[BreakSchedule] 🔍 _applyTodayBreakFromSchedule() called');

      final prefs = await SharedPreferences.getInstance();
      _winStart = null;
      _winEnd = null;
      anyTimeMinutes.value = null;
      _anyTimeId = null;
      lunchMinutes.value = null;   // build 97
      _lunchMax = null;
      await prefs.remove(_keyBreakWinStart);
      await prefs.remove(_keyBreakWinEnd);
      if (await _applyRunningShiftBreak(prefs)) return true;
      // Contract (15 Oct): today's shift from GET /me/shift; cached_shift_schedule only offline
      final fromMe = await _applyMeShiftBreak(prefs);
      _meSaysNoBreak = fromMe == false;   // 26 Oct (stale-data audit)
      if (fromMe != null) return fromMe;
      final raw   = prefs.getString('cached_shift_schedule') ?? '';

      if (raw.isEmpty) {
        debugPrint('[BreakSchedule] ❌ cached_shift_schedule is EMPTY — falling back to attendancedata API');
        // ✅ FIX: _triggerScheduleRefresh() yahan se hata diya — infinite loop rokne ke liye
        // Refresh sirf _maybeRefreshScheduleInBackground() se hogi (30-min cooldown par)
        debugPrint('━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━');
        return false;
      }

      debugPrint('[BreakSchedule] 📦 cached_shift_schedule found (${raw.length} chars)');

      final Map<String, dynamic> schedule = jsonDecode(raw);
      final String todayName = _todayDayName();

      debugPrint('[BreakSchedule] 📅 Today = "$todayName"');
      debugPrint('[BreakSchedule] 📅 Available days in cache: ${schedule.keys.toList()}');

      final dynamic todayRaw = schedule[todayName];

      if (todayRaw == null || todayRaw is! Map) {
        debugPrint('[BreakSchedule] ❌ "$todayName" NOT found in 7-day schedule — falling back to attendancedata API');
        debugPrint('━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━');
        return false;
      }

      final Map<String, dynamic> todayData = Map<String, dynamic>.from(todayRaw);
      debugPrint('[BreakSchedule] ✅ "$todayName" found in schedule: $todayData');

      final String bStart = (todayData['break_start'] ?? '').toString().trim();
      final String bEnd   = (todayData['break_end']   ?? '').toString().trim();

      debugPrint('[BreakSchedule] 🕐 Raw break_start="$bStart"  break_end="$bEnd"');

      if (bStart.isEmpty || bEnd.isEmpty) {
        debugPrint('[BreakSchedule] ❌ break_start or break_end is EMPTY for "$todayName" — old cache format detected');
        // ✅ FIX: _triggerScheduleRefresh() yahan se hata diya — infinite loop rokne ke liye
        // Refresh sirf _maybeRefreshScheduleInBackground() se hogi (30-min cooldown par)
        debugPrint('━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━');
        return false;
      }

      final String startTime = _normalizeTime(bStart);
      final String endTime   = _normalizeTime(bEnd);

      debugPrint('[BreakSchedule] 🕐 Normalized → start="$startTime"  end="$endTime"');

      if (startTime.isEmpty || endTime.isEmpty) {
        debugPrint('[BreakSchedule] ❌ Normalization failed for "$todayName" ($bStart–$bEnd) — falling back to attendancedata API');
        debugPrint('━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━');
        return false;
      }

      scheduledBreak.value = ScheduledBreak(breakStart: startTime, breakEnd: endTime);
      await prefs.setString(_keyScheduledBreakStart, startTime);
      await prefs.setString(_keyScheduledBreakEnd,   endTime);

      final startTod = _parseTime(startTime);
      final endTod   = _parseTime(endTime);
      final startFmt = startTod != null ? _formatTimeOfDay(startTod) : startTime;
      final endFmt   = endTod   != null ? _formatTimeOfDay(endTod)   : endTime;
      scheduledBreakInfo.value = '$startFmt – $endFmt';

      debugPrint('[BreakSchedule] ✅ Day-wise break applied for "$todayName": $startFmt – $endFmt');
      debugPrint('[BreakSchedule] 💾 Saved to prefs → start=$startTime  end=$endTime');
      debugPrint('━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━');
      return true;
    } catch (e) {
      debugPrint('[BreakSchedule] ⚠️ _applyTodayBreakFromSchedule error: $e');
      debugPrint('━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━');
      return false;
    }
  }

  // ✅ UPDATED: Using Remote Config for attendance data URL
  Future<void> fetchScheduledBreakTime() async {
    try {
      // ── Periodic background refresh of shift schedule ─────────────────────
      // Har 30 min mein silently shiftdetails API se latest break times fetch
      // karo — admin ka koi bhi change next cycle mein reflect hoga.
      _maybeRefreshScheduleInBackground();
      // ─────────────────────────────────────────────────────────────────────

      // ── Day-wise break from cached_shift_schedule (primary source) ────────
      // Shift schedule ki tarah har din alag break time.
      // Agar aaj ka din schedule mein mila → return (API call skip).
      // Agar nahi mila (7 days mein se bhi nahi) → neeche purani API fallback.
      // Build 99: in an overtime session the shift's overtime break is the break on offer
      if (await _applyOvertimeBreak()) return;

      final bool foundInSchedule = await _applyTodayBreakFromSchedule();
      if (foundInSchedule) return;
      // ─────────────────────────────────────────────────────────────────────

      // v7: the fallback reads today's break from OUR server's /config
      // (shifts[].breaks, local HH:mm) — the old attendancedata/get is gone.
      debugPrint('[BreakSchedule] ⬇️ Using /config breaks as fallback (schedule miss)');
      String breakStartStr = '';
      String breakEndStr = '';
      final cfg = await WfConfig.load();
      final today = DateFormat('yyyy-MM-dd').format(await WfToday.companyToday());   // Contract (15 Oct)
      // D-157 (Work-Force 21 Oct): the day's own breaks; [] / breaksFrom none = no break today
      final dayBreaks = WfDayBreaks.fromConfig(cfg, today);
      for (final b in dayBreaks.breaks) {
        if (b['start'] != null && b['end'] != null) {
          breakStartStr = b['start'].toString();
          breakEndStr = b['end'].toString();
          break;
        }
      }

      if (breakStartStr.isNotEmpty && breakEndStr.isNotEmpty) {
        final startTime = _normalizeTime(breakStartStr);
        final endTime = _normalizeTime(breakEndStr);

        if (startTime.isNotEmpty && endTime.isNotEmpty) {
          scheduledBreak.value = ScheduledBreak(
            breakStart: startTime,
            breakEnd: endTime,
          );

          // 🆕 locally save so app works offline too
          final prefs = await SharedPreferences.getInstance();
          await prefs.setString(_keyScheduledBreakStart, startTime);
          await prefs.setString(_keyScheduledBreakEnd, endTime);

          final startTod = _parseTime(startTime);
          final endTod = _parseTime(endTime);
          final startFmt = startTod != null ? _formatTimeOfDay(startTod) : startTime;
          final endFmt = endTod != null ? _formatTimeOfDay(endTod) : endTime;

          scheduledBreakInfo.value = '$startFmt – $endFmt';
        } else {
          scheduledBreakInfo.value = 'Invalid time format';
        }
      } else if (_applyAnyTimeLunch(WfDayBreaks.anyTimeLunch(dayBreaks.breaks))) {
        // E2E 21 Nov: a 60-min lunch "any time" showed "No break today" and could not start
        if (!isOnBreak.value) await _clearScheduledBreak(keepAnyTime: true);
      } else {
        scheduledBreakInfo.value = dayBreaks.noBreak ? 'No break today' : 'Break time not found';
        // 26 Oct (stale-data audit): no break today → yesterday's / the removed window goes too
        // (it stayed and the break button kept offering it); never during a running break
        if ((dayBreaks.noBreak || _meSaysNoBreak) && !isOnBreak.value) {
          if (_meSaysNoBreak) scheduledBreakInfo.value = 'No break today';
          await _clearScheduledBreak();
        }
      }
    } catch (e, stack) {
      scheduledBreakInfo.value = 'Error loading schedule';
      debugPrint('[BreakSchedule] 💥 Exception: $e\n$stack');
    }
  }

  /// Server 1.14.2: the id of the lunch break (the running shift's, else today's first break with
  /// a window) for BREAK_START; in overtime the shift's overtimeBreak id. Null on an old server or
  /// when it cannot be read.
  Future<String?> _lunchBreakId() async {
    try {
      if (scheduledBreak.value == null && _anyTimeId != null) return _anyTimeId;   // E2E 21 Nov
      final cfg = await WfConfig.cached();
      final ot = WfDayBreaks.overtimeBreakId(DateTime.now(), (cfg?['shifts'] as List?) ?? const []);
      if (ot != null) return ot;
      final day = WfShiftClock.runningShift(DateTime.now(), (cfg?['shifts'] as List?) ?? const []) ??
          WfDayBreaks.configDay(cfg, DateFormat('yyyy-MM-dd').format(await WfToday.companyToday()));
      for (final b in WfDayBreaks.select(day).breaks) {
        if (b['start'] != null && b['end'] != null) return b['id']?.toString();
      }
    } catch (_) {}
    return null;
  }

  /// E2E 21 Nov: today's lunch with no window → offered any time in the shift for its minutes.
  bool _applyAnyTimeLunch(Map<String, dynamic>? b) {
    final m = (b?['minutes'] as num?)?.toInt();
    if (b == null || m == null || m <= 0) return false;
    anyTimeMinutes.value = m;
    _anyTimeId = b['id']?.toString();
    scheduledBreakInfo.value = AppStrings.lunchAnyTime;
    return true;
  }

  /// 26 Oct (stale-data audit): forgets the saved break window (no break today).
  Future<void> _clearScheduledBreak({bool keepAnyTime = false}) async {
    if (!keepAnyTime) {
      anyTimeMinutes.value = null;
      _anyTimeId = null;
    }
    scheduledBreak.value = null;
    _winStart = null;
    _winEnd = null;
    try {
      final prefs = await SharedPreferences.getInstance();
      for (final k in const [_keyScheduledBreakStart, _keyScheduledBreakEnd, _keyBreakWinStart, _keyBreakWinEnd]) {
        await prefs.remove(k);
      }
    } catch (_) {}
  }

  // Auto-start timer removed — break sirf manually start hota hai

  String _normalizeTime(String time) {
    if (time.isEmpty) return '';
    time = time.trim();

    if (RegExp(r'^\d{1,2}:\d{2}(:\d{2})?$').hasMatch(time)) {
      final parts = time.split(':');
      if (parts.length == 2) {
        return '${parts[0].padLeft(2, '0')}:${parts[1]}:00';
      } else if (parts.length == 3) {
        return '${parts[0].padLeft(2, '0')}:${parts[1]}:${parts[2]}';
      }
    }

    try {
      final decimal = double.parse(time);
      final hour = decimal.toInt();
      final minute = ((decimal - hour) * 60).toInt();
      return '${hour.toString().padLeft(2, '0')}:${minute.toString().padLeft(2, '0')}:00';
    } catch (_) {}

    if (time.contains(' ')) {
      final parts = time.split(' ').where((p) => p.isNotEmpty).toList();
      if (parts.length >= 2) {
        try {
          final hour = int.parse(parts[0]);
          final minute = int.parse(parts[1]);
          return '${hour.toString().padLeft(2, '0')}:${minute.toString().padLeft(2, '0')}:00';
        } catch (_) {}
      }
    }

    return '';
  }

  /// Build 97 (A16 23 Nov, C1): why a lunch may not start now (title, words), or null — today's
  /// lunches against the lunch's maxPerDay (once by default), and all of today's breaks against
  /// the day's maxBreaksPerDay (the short ones count too).
  Future<(String, String)?> _lunchLimit() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final today = _formatDateISO(DateTime.now());
      final lunches = WfBreakLimits.lunchesTaken(prefs.getStringList(WfBreakLimits.kLunchList), today);
      final counters = {for (final k in prefs.getKeys().where((k) => k.startsWith('sb_cnt_'))) k: prefs.get(k)};
      int? dayMax = ShortBreakRepository.maxBreaksPerDay;
      if (dayMax == null) {
        final cfg = await WfConfig.cached();
        final shift = WfShiftClock.runningShift(DateTime.now(), (cfg?['shifts'] as List?) ?? const []);
        if (shift != null) dayMax = WfDayBreaks.select(shift, fallback: cfg?['breaks'] as List?).maxBreaksPerDay;
      }
      // build 99: the overtime break is not a lunch — a lunch taken in the shift does not block it
      // (the day's break count still does; the server refuses BREAK_LIMIT over it)
      return WfBreakLimits.lunchRefusal(lunches: overtimeBreak.value != null ? 0 : lunches, lunchMax: _lunchMax,
          shortTaken: WfBreakLimits.shortTaken(counters, today), dayMax: dayMax);
    } catch (_) {
      return null;
    }
  }

  /// Build 97: a lunch finished today — the card says "Lunch taken" instead of "Not started".
  bool get lunchTakenToday => todayBreaks.any(
      (b) => b.breakDate == _formatDateISO(DateTime.now()) && (b.endTime ?? '').trim().isNotEmpty);

  /// Build 99 (iPhone test 23 Nov, owner approved): during an overtime session the ended shift's overtime
  /// break is offered — it never was (Start stayed disabled; only its id went with BREAK_START). It opens
  /// after its afterMinutes of counted overtime, once per overtime stretch, for its own minutes; the server
  /// takes an unpaid one off the overtime whether or not it is taken (Work-Force Dev 23 Nov).
  /// False = not in an overtime session with one (a previous one is cleared).
  Future<bool> _applyOvertimeBreak() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final clockedIn = prefs.getBool('isClockedIn') ?? false;
      final cfg = clockedIn ? await WfConfig.cached() : null;
      final ob = clockedIn ? WfDayBreaks.overtimeBreakOf(DateTime.now(), (cfg?['shifts'] as List?) ?? const []) : null;
      final shiftEnd = DateTime.tryParse('${ob?['shiftEnd'] ?? ''}')?.toLocal();
      if (ob == null || shiftEnd == null) {
        if (overtimeBreak.value != null) {
          overtimeBreak.value = null;
          _otBreakFrom = null;
          if (!isOnBreak.value) {
            anyTimeMinutes.value = null;
            _anyTimeId = null;
          }
        }
        return false;
      }
      // counting starts at this overtime session's own start (kept at the clock-in), else — a session that
      // ran on from the shift — at the shift end + waiting time; a kept start from before this shift is stale
      final kept = DateTime.tryParse(prefs.getString(WfShiftClock.kOtStart) ?? '')?.toLocal();
      final countsFrom = (kept != null && !kept.isBefore(shiftEnd))
          ? kept
          : shiftEnd.add(Duration(minutes: ob['waitingMinutes'] as int));
      final from = WfDayBreaks.overtimeBreakFrom(
          countsFrom: countsFrom, usedBeforeMin: await WfOvertimeRules.usedToday(), afterMinutes: ob['afterMinutes'] as int);
      _otBreakFrom = from;
      overtimeBreak.value = ob;
      anyTimeMinutes.value = ob['minutes'] as int;
      lunchMinutes.value = null;
      _anyTimeId = ob['id'] as String;
      scheduledBreakInfo.value = 'From ${DateFormat('h:mm a').format(from)}';
      if (!isOnBreak.value) await _clearScheduledBreak(keepAnyTime: true);
      return true;
    } catch (_) {
      return false;
    }
  }

  /// Build 99: one overtime break per overtime stretch — a break started since it opened.
  bool _overtimeBreakTaken(DateTime? from) {
    if (from == null) return false;
    for (final b in todayBreaks) {
      final s = DateTime.tryParse('${b.breakDate} ${b.startTime}');
      if (s != null && !s.isBefore(from)) return true;
    }
    return false;
  }

  bool _isBreakAllowedNow() {
    // build 99: the overtime break opens after its counted overtime minutes, once per overtime stretch
    if (overtimeBreak.value != null) {
      final from = _otBreakFrom;
      if (from != null && DateTime.now().isBefore(from)) return false;
      return !_overtimeBreakTaken(from);
    }
    if (scheduledBreak.value == null && anyTimeMinutes.value != null) return true;   // E2E 21 Nov
    if (scheduledBreak.value == null) {
      debugPrint('[BreakCheck] No scheduled break');
      return false;
    }
    final ws = _winStart, we = _winEnd;
    if (ws != null && we != null) {
      final n = DateTime.now();
      return !n.isBefore(ws) && n.isBefore(we.add(const Duration(minutes: 1)));
    }

    final now = TimeOfDay.now();
    final start = _parseTime(scheduledBreak.value!.breakStart);
    final end = _parseTime(scheduledBreak.value!.breakEnd);

    if (start == null || end == null) {
      debugPrint('[BreakCheck] Cannot parse times');
      return false;
    }

    final nowMins = now.hour * 60 + now.minute;
    final startMins = start.hour * 60 + start.minute;
    final endMins = end.hour * 60 + end.minute;

    final allowed = nowMins >= startMins && nowMins <= endMins;
    return allowed;
  }

  TimeOfDay? _parseTime(String t) {
    try {
      final p = t.split(':');
      if (p.length < 2) return null;
      return TimeOfDay(hour: int.parse(p[0]), minute: int.parse(p[1]));
    } catch (_) {
      return null;
    }
  }

  // ══════════════════════════════════════════════════════════════════════════
  // START BREAK  ← ✅ MODIFIED: clock-in check added at the very beginning
  // ══════════════════════════════════════════════════════════════════════════
  /// v10.5 (audit 11): one action at a time (a double tap used to start / end twice).
  bool _actionBusy = false;

  Future<void> startBreak({bool autoTriggered = false}) async {
    if (_actionBusy) return;
    // build 97 (owner 23 Nov): a lunch starts at the employee's tap (an automatic start: now)
    final tappedAt = autoTriggered ? null : DateTime.now();
    _actionBusy = true;
    try {
      await _startBreak(autoTriggered: autoTriggered, tappedAt: tappedAt);
    } finally {
      _actionBusy = false;
    }
  }

  Future<void> endBreak() async {
    if (_actionBusy) return;
    final tappedAt = DateTime.now();   // build 97 (owner 23 Nov): the lunch ends at the tap
    _actionBusy = true;
    try {
      await _endBreak(tappedAt: tappedAt);
    } finally {
      _actionBusy = false;
    }
  }

  Future<void> _startBreak({bool autoTriggered = false, DateTime? tappedAt}) async {
    if (isOnBreak.value) return;
    // v10.5: a short break that is running is ended first (lunch and short breaks never overlap)
    if (await WfBreaks.onBreak()) {
      AppToast.getSnackbar('Already on a break', 'End your current break first.', snackPosition: SnackPosition.TOP);
      return;
    }

    // ──────────────────────────────────────────────────────────────────────────
    // ✅ NEW: Clock-in check — without clock-in, break cannot start
    // ──────────────────────────────────────────────────────────────────────────
    final prefs = await SharedPreferences.getInstance();
    final bool isClockedIn = prefs.getBool('isClockedIn') ?? false;

    if (!isClockedIn) {
      AppToast.getSnackbar(
        AppStrings.clockInRequiredTitle,
        AppStrings.clockInRequiredBody,
        snackPosition: SnackPosition.TOP,
        duration: const Duration(seconds: 4),
        backgroundColor: const Color(0xFFB42318).withOpacity(0.93),
        colorText: Colors.white,
        icon: const Icon(Icons.login_rounded, color: Colors.white),
      );
      debugPrint('❌ [BreakVM] startBreak BLOCKED — user is not clocked in');
      return;
    }
    // ──────────────────────────────────────────────────────────────────────────

    if (!autoTriggered && !_isBreakAllowedNow()) {
      _showBreakNotAllowedMessage();
      return;
    }
    // Build 97 (A16 23 Nov, C1): a second lunch started offline after the first one ended — lunch is
    // once a day, and all breaks together count against the day's maxBreaksPerDay
    if (!autoTriggered) {
      final limit = await _lunchLimit();
      if (limit != null) {
        AppToast.getSnackbar(limit.$1, limit.$2, snackPosition: SnackPosition.TOP, duration: const Duration(seconds: 4));
        return;
      }
    }

    // v10.5 (§7.3, audit 1): a break is an event — the old 'break_clockout' path that clocked the
    // employee out at break time is removed; attendance stays open during the break.

    isLoading.value = true;
    try {
      final position = await _getCurrentLocation();
      final now = WfBreaks.stampFor(tappedAt, DateTime.now());   // build 97: the Start tap

      final record = BreakRecord(
        userId: _userId,
        breakDate: _formatDateISO(now),
        startTime: _formatTime(now),
        startLat: position?.latitude ?? 0.0,
        startLng: position?.longitude ?? 0.0,
      );

      // v10.5: BREAK_START through the break queue (stable clientRef, sent offline later)
      // v10.10 (audit P17): the screen shows "on break" only when the break really started
      final started = await WfBreaks.start(type: 'lunch',
          name: (overtimeBreak.value?['name'] as String?) ?? 'Lunch break',   // build 99: the overtime break's own name
          plannedEnd: _scheduledEndToday(), at: position,
          breakId: await _lunchBreakId(), tappedAt: tappedAt);
      if (!started) {
        if (WfBreaks.lastStartOverLimit) {
          AppToast.getSnackbar('Daily break limit reached', 'No more breaks today.', snackPosition: SnackPosition.TOP);
          return;
        }
        AppToast.getSnackbar('Already on a break', 'End the running break first.',
            snackPosition: SnackPosition.TOP);
        return;
      }

      _breakStartTime = now;
      activeBreak.value = record;
      isOnBreak.value = true;
      await _saveStateLocally();
      unawaited(WfUsage.noteNow('break_start'));   // Phase D (28 Oct): success signal

      // 🔔 NEW: schedule break-end notification — fires even when app is killed
      await _scheduleBreakEndNotification();

      AppFeedback.play(FeedbackKind.selection);   // v10.10 (feel)
      AppToast.getSnackbar(
        autoTriggered ? 'Break started (automatic)' : 'Break started',
        'Started at ${record.startTime}',
        backgroundColor: Colors.orange.shade100,
        colorText: Colors.orange.shade800,
        duration: const Duration(seconds: 3),
        snackPosition: SnackPosition.TOP,
        icon: const Icon(Icons.free_breakfast, color: Colors.orange),
      );
    } catch (e) {
      AppToast.getSnackbar(
        'Error',
        '${AppStrings.breakStartFailed} ${AppErrors.friendly(e)}',
        backgroundColor: Colors.red.shade100,
        colorText: Colors.red.shade800,
      );
    } finally {
      isLoading.value = false;
    }
  }

  void _showBreakNotAllowedMessage() {
    final sb = scheduledBreak.value;
    final now = TimeOfDay.now();
    final nowMins = now.hour * 60 + now.minute;

    String title;
    String message;

    if (sb == null) {
      title = AppStrings.breakNotAllowedTitle;
      // E2E 21 Nov: "wait for your scheduled break" was shown when there is no break today
      message = scheduledBreakInfo.value == 'No break today' ? AppStrings.breakNoneToday : AppStrings.breakNoSchedule;
    } else {
      final start = _parseTime(sb.breakStart);
      final end = _parseTime(sb.breakEnd);
      final startMins = start != null ? start.hour * 60 + start.minute : 9999;

      final startFmt = start != null ? _formatTimeOfDay(start) : sb.breakStart;
      final endFmt = end != null ? _formatTimeOfDay(end) : sb.breakEnd;

      final ws = _winStart;
      if (ws != null ? DateTime.now().isBefore(ws) : nowMins < startMins) {
        title = AppStrings.breakNotAllowedTitle;
        message = AppStrings.breakTooEarly(startFmt, endFmt);
      } else {
        title = AppStrings.breakNotAllowedTitle;
        message = AppStrings.breakTooLate(startFmt, endFmt);
      }
    }

    AppToast.getSnackbar(
      title,
      message,
      backgroundColor: Colors.red.shade50,
      colorText: Colors.red.shade900,
      duration: const Duration(seconds: 6),
      snackPosition: SnackPosition.TOP,
      icon: const Icon(Icons.access_time_filled, color: Colors.red),
    );
  }

  Future<void> _endBreak({DateTime? tappedAt}) async {
    if (!isOnBreak.value || activeBreak.value == null) return;
    isLoading.value = true;

    try {
      final position = await _getCurrentLocation();
      final now = WfBreaks.stampFor(tappedAt, DateTime.now());   // build 97: the End tap
      final record = activeBreak.value!;

      record.endTime = _formatTime(now);
      record.endLat = position?.latitude;
      record.endLng = position?.longitude;
      if (_breakStartTime != null) {
        record.durationMinutes = now.difference(_breakStartTime!).inMinutes;
      }

      // v10.5: BREAK_END through the break queue
      await WfBreaks.end(at: position, tappedAt: tappedAt);

      // 🔔 NEW: cancel alarm — user ended break manually before scheduled end time
      await _cancelBreakEndNotification();

      todayBreaks.add(record);
      isOnBreak.value = false;
      activeBreak.value = null;
      unawaited(WfUsage.noteNow('break_end'));   // Phase D (28 Oct): success signal
      _breakStartTime = null;
      breakElapsed.value = '00:00';
      await _saveStateLocally();

      AppFeedback.play(FeedbackKind.selection);   // v10.10 (feel)
      AppToast.getSnackbar(
        AppStrings.breakEndedTitle,
        'Duration: ${record.durationMinutes} minutes',
        backgroundColor: Colors.green.shade100,
        colorText: Colors.green.shade800,
        duration: const Duration(seconds: 3),
        snackPosition: SnackPosition.TOP,
        icon: const Icon(Icons.check_circle_outline, color: Colors.green),
      );
    } catch (e) {
      AppToast.getSnackbar(
        'Error',
        '${AppStrings.breakEndFailed} ${AppErrors.friendly(e)}',
        backgroundColor: Colors.red.shade100,
        colorText: Colors.red.shade800,
      );
    } finally {
      isLoading.value = false;
    }
  }

  Future<void> _saveStateLocally() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_keyIsOnBreak, isOnBreak.value);
    if (activeBreak.value != null) {
      await prefs.setString(_keyBreakJson, jsonEncode(activeBreak.value!.toMap()));
    } else {
      await prefs.remove(_keyBreakJson);
    }
    await prefs.setStringList(_keyTodayBreaks,
        todayBreaks.map((b) => jsonEncode(b.toMap())).toList());
  }

  Future<void> _restoreState() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.reload();
    // v10.5 (audit 13): a break past its planned end (app killed / phone off) ends at that time
    if (await WfBreaks.expireIfDue()) {
      await prefs.setBool(_keyIsOnBreak, false);
      await prefs.remove(_keyBreakJson);
    }

    final todayList = prefs.getStringList(_keyTodayBreaks) ?? [];
    todayBreaks.value = todayList
        .map((s) => BreakRecord.fromMap(jsonDecode(s)))
        .where((b) => b.breakDate == _formatDateISO(DateTime.now()))
        .toList();

    if ((prefs.getBool(_keyIsOnBreak) ?? false)) {
      final activeJson = prefs.getString(_keyBreakJson);
      if (activeJson != null) {
        final record = BreakRecord.fromMap(jsonDecode(activeJson));
        if (record.breakDate == _formatDateISO(DateTime.now())) {
          activeBreak.value = record;
          isOnBreak.value = true;
          try {
            final p = record.startTime.split(':');
            final n = DateTime.now();
            _breakStartTime =
                DateTime(n.year, n.month, n.day, int.parse(p[0]), int.parse(p[1]));
          } catch (_) {
            _breakStartTime = DateTime.now();
          }
        } else {
          await prefs.remove(_keyBreakJson);
          await prefs.setBool(_keyIsOnBreak, false);
        }
      }
    }
  }

  void _startElapsedTimer() {
    Future.doWhile(() async {
      await Future.delayed(const Duration(seconds: 1));
      if (!isOnBreak.value || _breakStartTime == null) return false;
      final diff = DateTime.now().difference(_breakStartTime!);
      breakElapsed.value =
      '${diff.inMinutes.toString().padLeft(2, '0')}:'
          '${(diff.inSeconds % 60).toString().padLeft(2, '0')}';
      return true;
    });
  }

  Future<void> _loadUserId() async {
    final prefs = await SharedPreferences.getInstance();
    _userId  = prefs.getString('userId') ?? '';
    _empName = prefs.getString('userName') ?? '';
    _depId   = prefs.getString('cached_dep_id') ?? '';  // 🆕 dep_id load
    debugPrint('[Break] userId: $_userId | empName: $_empName | depId: $_depId');
  }

  /// A quick fix for the break event; null (never 0,0) when there is none — the break still starts / ends.
  Future<Position?> _getCurrentLocation() async {
    try {
      if (!await Geolocator.isLocationServiceEnabled()) return null;
      final perm = await Geolocator.checkPermission();
      if (perm == LocationPermission.denied || perm == LocationPermission.deniedForever) return null;
      return await Geolocator.getCurrentPosition(locationSettings: await WfLocationSettings.get(accuracy: LocationAccuracy.high, timeLimit: const Duration(seconds: 8)));
    } catch (_) {
      return null;
    }
  }

  /// Today's scheduled break end (the break is ended there if the app is closed, v10.5).
  DateTime? _scheduledEndToday() {
    final sb = scheduledBreak.value;
    final any = anyTimeMinutes.value;   // E2E 21 Nov: an any-time lunch ends its minutes after it starts
    if (sb == null && any != null) return (_breakStartTime ?? DateTime.now()).add(Duration(minutes: any));
    if (sb != null && _winEnd != null) return _winEnd;
    final t = sb == null ? null : _parseTime(sb.breakEnd);
    if (t == null) return null;
    final n = DateTime.now();
    return DateTime(n.year, n.month, n.day, t.hour, t.minute);
  }

  String _formatDateISO(DateTime dt) => '${dt.year}-${_p(dt.month)}-${_p(dt.day)}';
  String _formatTime(DateTime dt) => '${_p(dt.hour)}:${_p(dt.minute)}:${_p(dt.second)}';
  String _p(int n) => n.toString().padLeft(2, '0');

  String _formatTimeOfDay(TimeOfDay t) {
    final hour = (t.hourOfPeriod == 0 ? 12 : t.hourOfPeriod).toString().padLeft(2, '0');   // 09:05 AM (owner, 30 Oct)
    final min = t.minute.toString().padLeft(2, '0');
    final period = t.period == DayPeriod.am ? 'AM' : 'PM';
    return '$hour:$min $period';
  }


}