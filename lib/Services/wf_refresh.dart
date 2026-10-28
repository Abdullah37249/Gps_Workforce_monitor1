// ═════════════════════════════════════════════════════════════════════════════
// wf_refresh.dart — owner (17 Oct): "change everything through push notification". When HR
// changes something about the employee, the phone follows at once — no sign-in again, no
// screen to reopen.
//
// Three layers, so a change always arrives (pushes are held back on some phones):
//   1. push  { v:"1", type:"REFRESH", id, employeeId, payload:{ topics:[…] } }  — instant;
//   2. the same command in the heartbeat's commands[] (same id → runs once, WfCommandSeen);
//   3. when the app comes back on screen: /config (name, designation, sites, shift, modules).
// A NOTIFY push (leave / loan / expense decision, payslip, correction …) also refreshes its topic.
//
// Topics: profile · config · sites · shift · features · attendance · leave · payslip · loans ·
// expenses · tasks · crm · helpdesk · fieldops · schedule · team · news · timekeeper · all.
// Open screens listen ([WfRefresh.changes] / [WfRefreshOnChange]) and reload quietly; a failed
// reload keeps what is on screen (never an error — owner rule).
// ═════════════════════════════════════════════════════════════════════════════
import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../constants.dart';
import '../Database/util.dart' as util;
import '../ui/app_toast.dart';
import '../ui/notification_tap.dart' show inboxRoute;
import 'wf_api.dart';
import 'wf_field_ops.dart';
import 'wf_my_photo.dart';
import 'wf_timekeeper.dart';
import 'wf_today.dart';

class WfRefresh {
  WfRefresh._();

  static const String all = 'all';

  /// Topics that live in /config (re-read it for any of them).
  static const Set<String> configTopics = {'profile', 'config', 'sites', 'shift', 'features'};

  /// 26 Oct (stale-data audit): topics that re-read /config as well, but are still told to the open
  /// screens themselves (fleet: features.fleet may change; the Fleet hub reloads either way).
  static const Set<String> configAlsoTopics = {'fleet'};

  /// Pure (26 Oct, stale-data audit): does a change of [topics] re-read /config?
  static bool needsConfig(Set<String> topics) =>
      topics.contains(all) || topics.any(configTopics.contains) || topics.any(configAlsoTopics.contains);

  /// Pure (26 Oct, stale-data audit): may a change of [topics] have given the timekeeper role back
  /// (the sticky wf_tk_off is re-checked)?
  static bool rechecksTimekeeper(Set<String> topics) =>
      topics.contains(all) || topics.contains('timekeeper') || topics.contains('features') || topics.contains('config');

  static final StreamController<Set<String>> _changes = StreamController<Set<String>>.broadcast();

  /// Every refresh that was applied (open screens listen).
  static Stream<Set<String>> get changes => _changes.stream;

  /// Bumped when the employee's name / designation / photo changed (Home re-reads them).
  static final ValueNotifier<int> profile = ValueNotifier<int>(0);

  /// Pure: the topics of a REFRESH command / payload — {topics:[…]} or {topic:"…"}; none = all.
  static Set<String> topicsOf(Map? m) {
    final p = m?['payload'] is Map ? m!['payload'] as Map : m;
    final raw = p?['topics'] ?? p?['topic'];
    final list = raw is List ? raw : (raw == null ? const [] : '$raw'.split(','));
    final t = {for (final e in list) '$e'.trim().toLowerCase()}..remove('');
    return t.isEmpty ? {all} : t;
  }

  /// Pure: does a change of [changed] concern a screen that shows [mine]?
  static bool matches(Set<String> changed, Set<String> mine) =>
      changed.contains(all) || changed.any(mine.contains);

  /// Pure: the topic a NOTIFY (inbox notice) is about, from its event / refType; null = none.
  static String? topicOfNotice(String? event, String? refType) {
    switch (inboxRoute(event, refType)) {
      case 'payslip': return 'payslip';
      case 'attendance': return 'attendance';
      case 'shift': return 'shift';
      case 'home': return 'sites';   // allocation added / ended
      case 'schedule' || 'fo_visits': return 'schedule';
      case 'fo_plan': return 'fieldops';   // server batch: beats assigned / changed / ended
      case 'fleet': return 'fleet';   // 26 Oct (stale-data audit): was 'features' — an unchanged /config told no open screen
      case 'crm_deal' || 'crm_quotation' || 'crm_target' || 'crm_activity': return 'crm';
      case 'review': return 'performance';
      case 'survey': return 'surveys';   // 26 Oct (stale-data audit): survey_open / refType survey
      case 'tk_attendance': return 'timekeeper';
    }
    final t = refType ?? '';
    if (t == 'leave_request') return 'leave';
    if (t == 'loan') return 'loans';
    if (t == 'expense_claim') return 'expenses';
    // 26 Oct (stale-data audit): HR answered / resolved a complaint (refType 'case' / complaint*)
    if (t == 'case' || t.startsWith('complaint') || (event ?? '').startsWith('complaint')) return 'complaints';
    if (t.startsWith('task')) return 'tasks';
    if (t.startsWith('hd_') || (event ?? '').startsWith('hd_')) return 'helpdesk';   // §26.6 hd_sla_* too
    if (t.startsWith('crm')) return 'crm';
    if (t.startsWith('fo_')) return 'fieldops';
    if (t == 'announcement') return 'news';
    if ((event ?? '').startsWith('tk_')) return 'timekeeper';
    return null;
  }

  /// Applies a change: re-reads /config (forced) when it holds the topic, the photo for a
  /// profile change, then tells the open screens. Safe offline (the saved copies stay).
  static Future<void> apply(Set<String> topics, {String source = ''}) async {
    debugPrint('🔄 [REFRESH] ${topics.join(',')} ($source)');
    if (needsConfig(topics)) {
      try { await WfConfig.load(force: true); } catch (_) {}   // applyToLegacyPrefs → name, sites, shift, modules
    }
    // 26 Oct (stale-data audit): after /config, so features.timekeeper is current
    if (rechecksTimekeeper(topics)) unawaited(WfTimekeeper.recheckRole());
    if (topics.contains(all) || topics.contains('profile')) {
      unawaited(WfMyPhoto.load(force: true));
    }
    // 26 Oct (stale-data audit): a shift change lives in /me/shift, which /config does not carry
    if (topics.contains(all) || topics.contains('shift')) {
      try { await WfToday.shift(refresh: true).timeout(const Duration(seconds: 15)); } catch (_) {}
      if (!_changes.isClosed) _changes.add(const {'shift'});
    }
    // server 1.15.1 (§20.2): shop visibility / beat changes — the saved shop list and plan follow
    // at once, also with no Field Operations screen open (the offline picker uses that copy)
    if (topics.contains(all) || topics.contains('fieldops')) unawaited(WfFieldOps.warmCache(force: true));
    // config topics are announced by the load itself, only when /config really changed
    final rest = topics.difference(configTopics);
    if (rest.isNotEmpty && !_changes.isClosed) _changes.add(rest);
  }

  /// A new /config was applied (any route: push, heartbeat, resume, the 5-min refresh).
  static void configChanged() {
    if (!_changes.isClosed) _changes.add(configTopics);
  }

  /// Called from WfConfig.applyToLegacyPrefs: the name / designation from /config.employee.
  /// Returns true when something changed (Home and the side menu follow).
  static Future<bool> applyProfile(SharedPreferences prefs, Map? employee) async {
    if (employee == null) return false;
    final name = '${employee['name'] ?? ''}'.trim();
    final job = '${employee['designation'] ?? ''}'.trim();
    var changed = false;
    if (name.isNotEmpty && name != (prefs.getString(prefUserName) ?? '')) {
      await prefs.setString(prefUserName, name);
      util.emp_name = name;
      changed = true;
    }
    if (job != (prefs.getString(prefUserDesignation) ?? '') && (job.isNotEmpty || employee.containsKey('designation'))) {
      await prefs.setString(prefUserDesignation, job);
      util.emp_job = job;
      changed = true;
    }
    if (changed) profile.value++;
    return changed;
  }

  /// A push handled with the app closed saved the new name / designation; the open app follows
  /// it when it comes back (WfConfigRefresher on resume).
  static Future<void> followSavedProfile() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.reload();
      final name = prefs.getString(prefUserName) ?? '', job = prefs.getString(prefUserDesignation) ?? '';
      if (name == util.emp_name && job == util.emp_job) return;
      util.emp_name = name;
      util.emp_job = job;
      profile.value++;
    } catch (_) {}
  }

  // ── Removed / changed work site and shift (owner: "remove from app as well") ──

  static const List<String> selectedSiteKeys = [
    WfConfig.kSelectedLocationId, 'selected_location_name', 'selected_lat', 'selected_lng',
    'selected_radius', 'selected_shape_coords', 'selected_shape_type',
  ];

  /// Set when the picked site was removed: Home says "pick your site again" once.
  static const String kSiteRemovedNotice = 'wf_site_removed_notice';

  /// Pure: the site the employee picked, found again in [sites] (legacy geofence rows: location_id,
  /// location_name …) by id, else by name; null when it is no longer allocated.
  static Map<String, dynamic>? findPicked(String? id, String? name, List<Map<String, dynamic>> sites) {
    if (id != null && id.isNotEmpty) {
      for (final s in sites) {
        if ('${s['location_id']}' == id) return s;
      }
      return null;   // an id that is gone is gone (a namesake is another site)
    }
    final n = (name ?? '').trim().toLowerCase();
    if (n.isEmpty) return null;
    for (final s in sites) {
      if ('${s['location_name'] ?? ''}'.trim().toLowerCase() == n) return s;
    }
    return null;
  }

  /// Keeps the picked site in step with /config: changed → the new outline / name; removed →
  /// forgotten (not while clocked in — the shift goes on and the server judges it; the next
  /// refresh after the clock-out removes it). Returns 'kept' / 'updated' / 'removed' / 'none'.
  static Future<String> reconcileSite(SharedPreferences prefs, List<Map<String, dynamic>> sites) async {
    final id = prefs.getString(WfConfig.kSelectedLocationId);
    final name = prefs.getString('selected_location_name');
    if ((id == null || id.isEmpty) && (name == null || name.trim().isEmpty)) return 'none';
    final s = findPicked(id, name, sites);
    if (s == null) {
      if (prefs.getBool('isClockedIn') ?? false) return 'kept';
      for (final k in selectedSiteKeys) {
        await prefs.remove(k);
      }
      await prefs.setString(kSiteRemovedNotice, (name ?? '').trim());
      return 'removed';
    }
    var changed = false;
    Future<void> setD(String k, dynamic v) async {
      final d = v is num ? v.toDouble() : double.tryParse('$v');
      if (d != null && prefs.getDouble(k) != d) { await prefs.setDouble(k, d); changed = true; }
    }
    Future<void> setS(String k, dynamic v) async {
      final t = '${v ?? ''}';
      if (t.isEmpty) {
        if (prefs.containsKey(k)) { await prefs.remove(k); changed = true; }
      } else if (prefs.getString(k) != t) {
        await prefs.setString(k, t);
        changed = true;
      }
    }
    await setS('selected_location_name', s['location_name']);
    await setD('selected_lat', s['lat_in']);
    await setD('selected_lng', s['lng_in']);
    await setD('selected_radius', s['radius']);
    await setS('selected_shape_type', s['shape_type']);
    await setS('selected_shape_coords', s['shape_coords']);
    return changed ? 'updated' : 'kept';
  }

  /// Owner (17 Oct): a module the company switched off closes with a short note (back to Home).
  static void closeTurnedOff(BuildContext context, String module) {
    final nav = Navigator.of(context);
    nav.popUntil((r) => r.isFirst);
    AppToast.getSnackbar(
      '$module turned off',
      'Your company turned $module off for you.',
      snackPosition: SnackPosition.TOP,
      duration: const Duration(seconds: 5),
    );
  }

  /// Pure (Work-Force 17 Oct): no shift [today] — /config.shifts always lists 8 days, a day with
  /// no shift has start: null; an empty list (older server) means none at all.
  static bool noShiftToday(Map<String, dynamic> cfg, String today) {
    final shifts = cfg['shifts'];
    if (shifts is! List) return false;   // not said → keep what is saved
    if (shifts.isEmpty) return true;
    for (final s in shifts) {
      if (s is Map && '${s['date']}' == today) return s['start'] == null;
    }
    return false;
  }

  /// When the employee has no shift today any more, the old saved times go too (the legacy
  /// fallback used them); the next /config with a shift writes them again.
  static Future<bool> reconcileShift(SharedPreferences prefs, Map<String, dynamic> cfg, {DateTime? today}) async {
    final d = today ?? WfToday.lastCompanyToday ?? DateTime.now();
    final key = '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
    if (!noShiftToday(cfg, key)) return false;
    var removed = false;
    for (final k in const ['cached_entry_time', 'cached_end_time']) {
      if (prefs.containsKey(k)) { await prefs.remove(k); removed = true; }
    }
    if ((cfg['shifts'] as List).isEmpty && prefs.containsKey('cached_shift_schedule')) {
      await prefs.remove('cached_shift_schedule');
      removed = true;
    }
    return removed;
  }
}

/// An open screen that reloads by itself when HR changes what it shows.
///   class _XState extends State<X> with WfRefreshOnChange { refreshTopics => {'leave'}; onServerChange() => _load(); }
mixin WfRefreshOnChange<T extends StatefulWidget> on State<T> {
  StreamSubscription<Set<String>>? _wfRefreshSub;

  Set<String> get refreshTopics;
  void onServerChange();

  @override
  void initState() {
    super.initState();
    _wfRefreshSub = WfRefresh.changes.listen((t) {
      if (mounted && WfRefresh.matches(t, refreshTopics)) onServerChange();
    });
  }

  @override
  void dispose() {
    _wfRefreshSub?.cancel();
    super.dispose();
  }
}
