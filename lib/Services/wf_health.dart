// ═════════════════════════════════════════════════════════════════════════════
// v10.12 (P1 health): device health checks[] and the STORAGE_LOW guard.
//
// • Pure part (tested in test/v1012_p1_health_test.dart): buildHealthChecks(), healthChecksWire(),
//   storageDecision(), storageLowEnvelope().
// • Runtime part: WfHealth.gather() reads the phone (permissions, GPS, battery, time check, net
//   monitor, free storage) and WfStorageGuard.check() records STORAGE_LOW locally (at most once a
//   day). Sent only while WfPolicy.reliabilityV1 is on (P1 send): STORAGE_LOW by WfReliability,
//   checks[] by WfHealth.sendIfDue() → POST /device/health.
// • Unsent records are NEVER deleted here; a full phone only gets a warning.
// ═════════════════════════════════════════════════════════════════════════════
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:geolocator/geolocator.dart' as geo;
import 'package:permission_handler/permission_handler.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'wf_queue_lock.dart';
import 'wf_dropped.dart';

import 'background_location_permission.dart';
import 'wf_api.dart';
import 'wf_net_monitor.dart';
import 'wf_net_state.dart';
import 'wf_outbox.dart';
import 'wf_policy.dart';
import 'wf_time_check.dart';

/// What a one-tap fix opens (the widget maps it to an intent).
enum HealthFix { none, wifiSettings, appSettings, locationSettings, batterySettings, dateSettings, notificationSettings, storageSettings, retry }

class HealthCheck {
  final String key;
  /// true = good, false = needs fixing, null = not known / not used (never treated as bad).
  final bool? ok;
  final Map<String, dynamic> observed;
  final String? fixHint;      // short machine hint (wire)
  final String title;         // plain English
  final String explain;       // plain English: what it means right now
  final HealthFix fix;
  const HealthCheck(this.key, this.ok, this.observed, this.fixHint,
      {required this.title, required this.explain, this.fix = HealthFix.none});
}

/// Raw facts for the checks; null = could not be read.
class HealthInputs {
  final NetState? net;
  final NetFacts? facts;
  final String? lastApiError;
  final bool? locationPermission, backgroundLocation, backgroundNeeded, batteryOptOff, gpsOn, notifications;
  final TimeCheck? time;
  final int? freeMb;
  final int? pendingRecords;
  const HealthInputs({
    this.net, this.facts, this.lastApiError, this.locationPermission, this.backgroundLocation,
    this.backgroundNeeded, this.batteryOptOff, this.gpsOn, this.notifications, this.time, this.freeMb,
    this.pendingRecords,
  });
}

// ── STORAGE_LOW thresholds (pure) ────────────────────────────────────────────
const int kStorageLowMb = 500;
const int kStorageCriticalMb = 200;
const int kPendingHigh = 2000;

class StorageDecision {
  final bool low;        // under 500 MB or more than 2,000 pending
  final bool record;     // record a STORAGE_LOW event now (not yet recorded today)
  final bool warnUser;   // under 200 MB: show the banner
  const StorageDecision(this.low, this.record, this.warnUser);
}

String _day(DateTime t) => t.toIso8601String().substring(0, 10);

/// [lastRecordedDay] = 'yyyy-mm-dd' of the last STORAGE_LOW (local date), null = never.
StorageDecision storageDecision({int? freeMb, int pending = 0, String? lastRecordedDay, required DateTime now}) {
  final low = (freeMb != null && freeMb < kStorageLowMb) || pending > kPendingHigh;
  final warn = freeMb != null && freeMb < kStorageCriticalMb;
  return StorageDecision(low, low && lastRecordedDay != _day(now), warn);
}

/// THE wire mapping for STORAGE_LOW (Work-Force §9.2 — change only here). [clientRef] is the
/// local id; it becomes the /events seed.
Map<String, dynamic> storageLowEnvelope({
  required String clientRef, required String startedAt, required int seq, int? freeMb, required int pendingRecords,
  String? bootId, int? elapsedMs,
}) =>
    {
      'clientRef': clientRef,
      'type': 'STORAGE_LOW',
      'at': startedAt,
      'seq': seq,
      'bootId': bootId,
      'elapsedMs': elapsedMs,
      'source': 'poll',
      'confidence': freeMb == null ? 'estimated' : 'verified',
      'data': {'freeMb': freeMb, 'pendingRecords': pendingRecords},
    };

// ── checks (pure) ────────────────────────────────────────────────────────────
List<HealthCheck> buildHealthChecks(HealthInputs i) {
  final out = <HealthCheck>[];
  final net = i.net, f = i.facts;
  final knownNet = net != null && net.kind != NetKind.unknown;

  // network: is the phone on any network at all
  final onNet = !knownNet ? null : f?.effectiveTransport != 'none';
  out.add(HealthCheck('network', onNet, {
    if (f != null) 'transport': f.effectiveTransport,
    if (knownNet) 'state': net.wire,
    if (net?.reasonWire != null) 'reason': net!.reasonWire,
  }, onNet == false ? 'turn_on_wifi_or_data' : null,
      title: 'Network',
      explain: onNet == null
          ? 'Checking the connection.'
          : onNet
              ? 'Connected (${f?.effectiveTransport == 'wifi' ? 'Wi-Fi' : f?.effectiveTransport == 'cellular' ? 'mobile data' : f?.effectiveTransport}).'
              : '${net!.label}. Records are kept on the phone and sent later.',
      fix: onNet == false ? HealthFix.wifiSettings : HealthFix.none));

  // internet_validated: Android confirmed real internet on that network
  final validated = !knownNet || onNet != true ? null : (f?.captive == true ? false : f?.validated);
  out.add(HealthCheck('internet_validated', validated, {
    'validated': f?.validated,
    'captive': f?.captive,
  }..removeWhere((_, v) => v == null),
      validated == false ? (f?.captive == true ? 'sign_in_to_wifi' : 'switch_network') : null,
      title: 'Internet',
      explain: validated == null
          ? (onNet == false ? 'Not checked — the phone has no network.' : 'Not known yet.')
          : validated
              ? 'The phone confirmed it can reach the internet.'
              : f?.captive == true
                  ? 'This Wi-Fi needs a sign-in page. Open Wi-Fi and sign in.'
                  : 'Connected, but this network has no internet. Try another Wi-Fi or mobile data.',
      fix: validated == false ? HealthFix.wifiSettings : HealthFix.none));

  // api_reachable: Work-Force answered the recent requests
  // DS-BD3 test (30 Oct): with no internet the server cannot be checked — not "OK" (was green offline)
  final apiOk = !knownNet ? null : net.kind == NetKind.serverUnreachable ? false : net.online ? true : null;
  out.add(HealthCheck('api_reachable', apiOk, {
    if (i.lastApiError != null) 'lastError': i.lastApiError,
    if (net?.kind == NetKind.serverUnreachable && net?.reasonWire != null) 'reason': net!.reasonWire,
  }, apiOk == false ? 'retry_later' : null,
      title: 'Work-Force server',
      explain: apiOk == null
          ? (knownNet && !net.online ? 'Not checked — no internet. Your records are saved and sent later.' : 'Not checked yet.')
          : apiOk
              ? 'The server is answering.'
              : 'The server is not answering (${net!.reasonWire ?? i.lastApiError ?? 'unknown'}). Your records are safe and will be sent later.',
      fix: apiOk == false ? HealthFix.retry : HealthFix.none));

  out.add(HealthCheck('location_permission', i.locationPermission, const {}, i.locationPermission == false ? 'allow_location' : null,
      title: 'Location permission',
      explain: i.locationPermission == null
          ? 'Could not be read.'
          : i.locationPermission!
              ? 'The app may use your location.'
              : 'Allow Location for this app so attendance can be recorded.',
      fix: i.locationPermission == false ? HealthFix.appSettings : HealthFix.none));

  final bgOk = i.backgroundNeeded == false ? true : i.backgroundLocation;
  out.add(HealthCheck('background_location', bgOk, {
    if (i.backgroundNeeded != null) 'needed': i.backgroundNeeded,
  }, bgOk == false ? 'allow_all_the_time' : null,
      title: 'Background location',
      explain: i.backgroundNeeded == false
          ? 'Not needed by your company.'
          : bgOk == null
              ? 'Could not be read.'
              : bgOk
                  ? 'Allowed all the time, so the route is recorded with the screen off.'
                  : defaultTargetPlatform == TargetPlatform.iOS   // iPhone test (30 Oct): the iPhone's word
                      ? 'Choose "Always" (Settings › Location) so the route is recorded with the screen off.'
                      : 'Choose "Allow all the time" so the route is recorded with the screen off.',
      fix: bgOk == false ? HealthFix.appSettings : HealthFix.none));

  out.add(HealthCheck('battery_optimisation', i.batteryOptOff, const {}, i.batteryOptOff == false ? 'disable_battery_optimisation' : null,
      title: 'Battery optimisation',
      explain: i.batteryOptOff == null
          ? 'Could not be read.'
          : i.batteryOptOff!
              ? 'Off (good): the phone will not stop tracking.'
              : 'On: the phone may stop tracking in the background. Turn it off for this app.',
      fix: i.batteryOptOff == false ? HealthFix.batterySettings : HealthFix.none));

  out.add(HealthCheck('gps_on', i.gpsOn, const {}, i.gpsOn == false ? 'turn_on_location' : null,
      title: 'GPS',
      explain: i.gpsOn == null ? 'Could not be read.' : i.gpsOn! ? 'Location is on.' : 'Location is off. Turn it on.',
      fix: i.gpsOn == false ? HealthFix.locationSettings : HealthFix.none));

  // auto time: an unreadable setting is unknown, never "off"
  final t = i.time;
  final timeOk = t == null
      ? null
      : t.verdict == TimeVerdict.ok
          ? true
          : t.blocks
              ? false
              : null;
  out.add(HealthCheck('auto_time', timeOk, t == null ? const {} : WfTimeCheck.toWire(t),
      timeOk == false ? (t!.verdict == TimeVerdict.autoTimeOff ? 'turn_on_auto_time' : 'fix_clock') : null,
      title: 'Date & time',
      // iOS (21 Oct): apps can't read the automatic-time setting; iOS sets it, the server offset is the guard
      explain: t == null ? 'Not checked yet.' : (timeOk == true ? 'Automatic and correct.'
          : timeOk == null && defaultTargetPlatform == TargetPlatform.iOS ? 'Set by iOS.' : WfTimeCheck.message(t).title +
          (WfTimeCheck.message(t).fix == null ? '' : '. ${WfTimeCheck.message(t).fix}')),
      fix: timeOk == false ? HealthFix.dateSettings : HealthFix.none));

  out.add(HealthCheck('notifications', i.notifications, const {}, i.notifications == false ? 'allow_notifications' : null,
      title: 'Notifications',
      explain: i.notifications == null
          ? 'Could not be read.'
          : i.notifications!
              ? 'Allowed: you will see reminders and the tracking notice.'
              : 'Blocked: you may miss reminders. Allow notifications for this app.',
      fix: i.notifications == false ? HealthFix.notificationSettings : HealthFix.none));

  final sd = storageDecision(freeMb: i.freeMb, pending: i.pendingRecords ?? 0, now: DateTime(2000));
  final storageOk = i.freeMb == null && i.pendingRecords == null ? null : !sd.low;
  out.add(HealthCheck('storage', storageOk, {
    'freeMb': i.freeMb,
    'pendingRecords': i.pendingRecords,
  }..removeWhere((_, v) => v == null), storageOk == false ? 'free_space' : null,
      title: 'Storage',
      explain: storageOk == null
          ? 'Could not be read.'
          : storageOk
              ? '${i.freeMb ?? '?'} MB free, ${i.pendingRecords ?? 0} records waiting to send.'
              : '${i.freeMb ?? '?'} MB free, ${i.pendingRecords ?? 0} records waiting. Unsent records are kept safe; please free some space.',
      fix: storageOk == false ? HealthFix.storageSettings : HealthFix.none));
  return out;
}

/// Run 2 (F4): pure — the POST /device/health body (§5.5).
Map<String, dynamic> healthReportBody(String clientRef, DateTime at, List<Map<String, dynamic>> checks) =>
    {'clientRef': clientRef, 'at': at.toUtc().toIso8601String(), 'checks': checks};

/// THE wire mapping for checks[] on POST /device/health (Work-Force §5.5 — change only here).
/// {key, ok (true|false|null), observed}; the server answers with the fix text, so fixHint stays local.
List<Map<String, dynamic>> healthChecksWire(List<HealthCheck> checks) => [
      for (final c in checks)
        {
          'key': c.key,
          'ok': c.ok,
          'observed': c.observed,
        }
    ];

/// v10.12 (P1 send): a server-graded check from the /device/health reply (§5.5).
class ServerCheck {
  final String key;
  final String? level, title, text, fix;   // level: red | amber | ok | unknown
  const ServerCheck(this.key, {this.level, this.title, this.text, this.fix});

  static List<ServerCheck> listFrom(Object? reply) {
    final l = reply is Map ? reply['checks'] : reply;
    if (l is! List) return const [];
    String? s(Object? v) => v is String && v.trim().isNotEmpty ? v : null;
    return [
      for (final x in l)
        if (x is Map && s(x['key']) != null)
          ServerCheck(x['key'] as String, level: s(x['level']), title: s(x['title']), text: s(x['text']), fix: s(x['fix'])),
    ];
  }

  Map<String, dynamic> toMap() => {'key': key, 'level': level, 'title': title, 'text': text, 'fix': fix};
}

/// Pure: the server's fix name → the local one-tap fix (null = unknown name, keep the local fix).
HealthFix? healthFixFromServer(String? fix) {
  if (fix == null) return null;
  final k = fix.replaceAll(RegExp(r'[_\-\s]'), '').toLowerCase();
  for (final f in HealthFix.values) {
    if (f.name.toLowerCase() == k) return f;
  }
  return const {
    'wifi': HealthFix.wifiSettings, 'network': HealthFix.wifiSettings, 'app': HealthFix.appSettings,
    'permission': HealthFix.appSettings, 'location': HealthFix.locationSettings, 'gps': HealthFix.locationSettings,
    'battery': HealthFix.batterySettings, 'date': HealthFix.dateSettings, 'time': HealthFix.dateSettings,
    'datetime': HealthFix.dateSettings, 'notifications': HealthFix.notificationSettings,
    'storage': HealthFix.storageSettings,
  }[k];
}

/// Pure: the local checks with the server's title / text / fix where it sent them (the local
/// wording is the fallback). The local `ok` stays: it is the newer reading.
List<HealthCheck> withServerText(List<HealthCheck> local, List<ServerCheck> server) {
  if (server.isEmpty) return local;
  final by = {for (final s in server) s.key: s};
  // DS-BD3 test (30 Oct): the server's words are up to 3 h old — in Airplane mode a red "Network"
  // read "OK" from when it was fine. They are used only while they describe the same state.
  bool same(HealthCheck c, ServerCheck s) => switch (s.level) {
        'ok' => c.ok == true,
        'red' || 'amber' => c.ok == false,
        'unknown' => c.ok == null,
        _ => true,
      };
  return [
    for (final c in local)
      // iOS (21 Oct): the server's auto-time wording ("could not check") doesn't apply to iPhones
      by[c.key] == null || !same(c, by[c.key]!) ||
              (c.key == 'auto_time' && c.ok != false && defaultTargetPlatform == TargetPlatform.iOS)
          ? c
          : HealthCheck(c.key, c.ok, c.observed, c.fixHint,
              title: by[c.key]!.title ?? c.title,
              explain: by[c.key]!.text ?? c.explain,
              fix: healthFixFromServer(by[c.key]!.fix) ?? c.fix),
  ];
}

// ── runtime ──────────────────────────────────────────────────────────────────
class WfHealth {
  WfHealth._();
  static const MethodChannel _net = MethodChannel('com.metaxperts.GPS_Workforce_Monitor/net_monitor');
  static const MethodChannel _loc = MethodChannel('com.metaxperts.GPS_Workforce_Monitor/location_monitor');

  static Future<int?> freeMb() async {
    if (!Platform.isAndroid) return null;
    try {
      final v = await _net.invokeMethod<num>('freeStorageMb').timeout(const Duration(seconds: 3));
      return v?.toInt();
    } catch (_) {
      return null;
    }
  }

  /// Every unsent record the app holds: DB queues (incl. tracker points), native event queue,
  /// field ops, outbox store, NET_STATE queue.
  static Future<int> pendingRecords() async {
    var n = 0;
    try { n += (await WfOutbox.pendingCounts()).values.fold<int>(0, (a, b) => a + b); } catch (_) {}
    try { n += await WfOutbox.storedCount(); } catch (_) {}
    try { n += (await WfNetMonitor.takeQueued()).length; } catch (_) {}
    try {
      final prefs = await SharedPreferences.getInstance();
      n += (prefs.getStringList(WfStorageGuard.kQueue) ?? const []).length;
    } catch (_) {}
    return n;
  }

  static Future<T?> _try<T>(Future<T> Function() f) async {
    try { return await f(); } catch (_) { return null; }
  }

  static Future<List<HealthCheck>> gather() async {
    final v = WfNetMonitor.view.value;
    final snap = WfNetMonitor.currentSnapshot();
    final perm = await _try(() => geo.Geolocator.checkPermission());
    final bgNeeded = await _try(() => BackgroundLocationPermission.needed());
    final checks = buildHealthChecks(HealthInputs(
      net: v.state,
      facts: v.facts,
      lastApiError: snap['lastApiError'] as String?,
      locationPermission: perm == null ? null : (perm == geo.LocationPermission.always || perm == geo.LocationPermission.whileInUse),
      backgroundLocation: perm == null ? null : perm == geo.LocationPermission.always,
      backgroundNeeded: bgNeeded,
      batteryOptOff: await _try(() async =>
          (await _loc.invokeMethod<bool>('isBatteryOptimizationIgnored')) ?? (await Permission.ignoreBatteryOptimizations.status).isGranted),
      gpsOn: await _try(() => geo.Geolocator.isLocationServiceEnabled()),
      notifications: await _try(() async => (await Permission.notification.status).isGranted),
      // 21 Oct (iPhone): right after a sign-in no check is kept yet ("Not checked yet") — run one now
      time: await _try<TimeCheck?>(() async => await WfTimeCheck.last() ?? await WfTimeCheck.run()),
      freeMb: await freeMb(),
      pendingRecords: await _try(() => pendingRecords()),
    ));
    // v10.12 (P1 send): with reliabilityV1 on, the server's wording (last /device/health reply)
    if (WfPolicy.reliabilityV1) return withServerText(checks, await serverChecks());
    return checks;
  }

  // ── v10.12 (P1 send): POST /device/health (§5.5), every 3 h, only with reliabilityV1 on ──
  static const String kServerChecks = 'wf_health_server_checks', kLastSent = 'wf_health_last_sent';
  static const Duration every = Duration(hours: 3);

  static Future<List<ServerCheck>> serverChecks() async {
    try {
      final raw = (await SharedPreferences.getInstance()).getString(kServerChecks);
      return raw == null ? const [] : ServerCheck.listFrom(jsonDecode(raw));
    } catch (_) {
      return const [];
    }
  }

  static bool _sending = false;

  /// Sends checks[] when 3 h have passed since the last accepted send; stores the server's checks.
  static Future<void> sendIfDue({bool force = false}) async {
    if (!WfPolicy.reliabilityV1 || _sending) return;
    _sending = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      final last = DateTime.tryParse(prefs.getString(kLastSent) ?? '');
      if (!force && last != null && DateTime.now().difference(last).abs() < every) return;
      // Run 2 (F4): the server needs clientRef + at on every report (400 VALIDATION_FAILED without)
      final r = await WfApi.post('/device/health', healthReportBody(WfApi.newRef(), DateTime.now(), healthChecksWire(await gather())))
          .timeout(const Duration(seconds: 20));
      if (r.statusCode >= 400 && r.statusCode < 500 && r.statusCode != 408 && r.statusCode != 409 && r.statusCode != 429) {
        // refused for good: wait the full 3 h instead of re-posting at every heartbeat (run 2: 7× in 5 min)
        debugPrint('⚠️ [HEALTH] /device/health refused ${r.statusCode}: ${r.body}');
        await prefs.setString(kLastSent, DateTime.now().toIso8601String());
        return;
      }
      if (r.statusCode < 200 || r.statusCode >= 300) return;   // tried again at a later heartbeat
      await prefs.setString(kLastSent, DateTime.now().toIso8601String());
      final server = ServerCheck.listFrom(jsonDecode(r.body));
      if (server.isNotEmpty) await prefs.setString(kServerChecks, jsonEncode([for (final c in server) c.toMap()]));
    } catch (e) {
      debugPrint('⚠️ [HEALTH] /device/health not sent: $e');
    } finally {
      _sending = false;
    }
  }
}

class WfStorageGuard {
  WfStorageGuard._();
  static const String kQueue = 'wf_storage_low_queue', kLastDay = 'wf_storage_low_day', kSeq = 'wf_storage_low_seq';
  static const int maxQueued = 60;

  /// true while under 200 MB free: the banner shows.
  static final ValueNotifier<bool> warn = ValueNotifier(false);
  static final ValueNotifier<int?> freeMbNow = ValueNotifier(null);

  /// Reads free space + pending records; records STORAGE_LOW at most once a day. Never deletes.
  static Future<StorageDecision?> check({int? freeMb, int? pending}) async {
    try {
      final free = freeMb ?? await WfHealth.freeMb();
      final p = pending ?? await WfHealth.pendingRecords();
      final prefs = await SharedPreferences.getInstance();
      final now = DateTime.now();
      final d = storageDecision(freeMb: free, pending: p, lastRecordedDay: prefs.getString(kLastDay), now: now);
      freeMbNow.value = free;
      warn.value = d.warnUser;
      if (d.record) {
        final seq = (prefs.getInt(kSeq) ?? 0) + 1;
        final env = storageLowEnvelope(
          clientRef: 'storage-$seq-${now.microsecondsSinceEpoch}',
          startedAt: now.toUtc().toIso8601String(),
          seq: seq,
          freeMb: free,
          pendingRecords: p,
        );
        await prefs.setInt(kSeq, seq);
        var over = 0;   // sync audit (20 Oct, risk 1): under the shared queue lock
        await WfQueueLock.edit(kQueue, (q) {
          q.add(jsonEncode(env));
          over = WfDropped.over(q.length, maxQueued);
          return q.length > maxQueued ? q.sublist(q.length - maxQueued) : q;
        });
        await WfDropped.note('device_health', over);   // Phase 1 (E6)
        await prefs.setString(kLastDay, _day(now));
        // sent by WfReliability.drain() while reliabilityV1 is on
      }
      return d;
    } catch (_) {
      return null;
    }
  }
}
