// ═════════════════════════════════════════════════════════════════════════════
// v10.12 (P1 device events): the honest device-event record.
//
// Native (WfDeviceEvents.kt) writes raw FACTS; this file decides what they mean. Pure parts
// (DeviceFactClassifier, SignalTracker, classifyGpsGap, deviceEnvelope) carry the rules and are
// unit-tested; WfDeviceEvents only stores and feeds them.
//
// Honesty rules:
//  • confidence 'verified' only when an OS callback proves the fact; a polled fact is
//    'estimated' (the time is when it was noticed); no evidence = 'unverified'.
//  • "turned off by the employee" (data.byEmployee = true) ONLY when the toggle broadcast/observer
//    fired while the screen was on (interactive) and the radio was usable just before.
//    Otherwise the summary says "switched off" — no blame.
//  • GPS gaps are claimed only between two consecutive point seqs of the same session; a gap
//    with no evidence is cause 'unknown' (unverified). Never guessed.
// Everything is recorded and sent only while WfPolicy.reliabilityV1 is on, through
// WfReliability.drain (same queue / consent / refusal rules as NET_STATE).
// The wire shape is made in ONE place: [deviceEnvelope].
// ═════════════════════════════════════════════════════════════════════════════
import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'dart:io';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart' show getApplicationSupportDirectory;
import 'package:shared_preferences/shared_preferences.dart';

import 'gps_skip_ledger.dart';
import 'wf_queue_lock.dart';
import 'wf_net_monitor.dart';
import 'wf_point_rules.dart';
import 'wf_policy.dart';
import 'wf_dropped.dart';
import 'wf_evidence.dart' show WfEvidence;

/// One classified event (before the wire envelope).
class DevEvent {
  final String type, at, source, confidence;
  final String? endedAt, bootId;
  final int? elapsedMs;
  final Map<String, dynamic> data;
  const DevEvent(this.type, this.at,
      {required this.source, required this.confidence, this.endedAt, this.bootId, this.elapsedMs, this.data = const {}});

  Map<String, dynamic> toJson() => {
        'type': type, 'at': at, 'source': source, 'confidence': confidence, 'endedAt': endedAt,
        'bootId': bootId, 'elapsedMs': elapsedMs, 'data': data,
      };

  /// Engine step 1 (dev check 13 Nov: events had bootId but no elapsedMs): the boot clock at the
  /// event, read when it is QUEUED — right after it happened. Only for an event of this boot that
  /// is at most [freshFor] old; an older one (found after the fact, a flushed window) or one from
  /// another boot keeps no elapsedMs rather than a value worked out from the phone's clock.
  static const freshFor = Duration(minutes: 2);
  static DevEvent stamped(DevEvent e, Map<String, dynamic>? clock, DateTime now) {
    if (e.elapsedMs != null || clock == null) return e;
    final id = clock['bootId'], el = clock['elapsedMs'];
    if (id == null || el is! num) return e;
    if (e.bootId != null && e.bootId != '$id') return e;
    final at = DateTime.tryParse(e.at);
    if (at == null) return e;
    final back = now.difference(at).inMilliseconds;
    if (back < -5000 || back > freshFor.inMilliseconds) return e;
    final ms = el.toInt() - (back < 0 ? 0 : back);
    if (ms < 0) return e;
    return DevEvent(e.type, e.at, source: e.source, confidence: e.confidence, endedAt: e.endedAt,
        bootId: e.bootId ?? '$id', elapsedMs: ms, data: e.data);
  }
}

/// THE wire mapping (MOBILE_API §9.4/9.5 envelope + at + data). Change only here.
Map<String, dynamic> deviceEnvelope({required String clientRef, required DevEvent e, required int seq}) => {
      'clientRef': clientRef,
      'type': e.type,
      'at': e.at,
      if (e.endedAt != null) 'endedAt': e.endedAt,
      'seq': seq,
      'bootId': e.bootId,
      'elapsedMs': e.elapsedMs,
      'source': e.source,
      'confidence': e.confidence,
      'data': e.data,
    };

/// Every event type this file can produce (sent to Work-Force for the contract).
const List<String> kDeviceEventTypes = [
  'WIFI_TURNED_OFF', 'MOBILE_DATA_TURNED_OFF', 'AIRPLANE_MODE', 'SIGNAL_WEAK', 'SIGNAL_UNSTABLE', 'NO_SIGNAL',
  'LOCATION_SERVICES_OFF', 'LOCATION_PERMISSION_CHANGED', 'GPS_GAP', 'MOCK_LOCATION', 'APP_KILLED',
  'PHONE_REBOOT', 'APP_PROCESS_START', 'APP_UPDATED', 'BATTERY_MODE', 'DOZE', 'BATTERY_OPTIMIZATION_CHANGED',
  'TIME_CHANGED_MANUALLY', 'TIME_CHANGED', 'TIMEZONE_CHANGED', 'AUTO_TIME_TOGGLED',
  // Phase 1 (17 Oct audit, owner-approved)
  'SCREEN_ON', 'SCREEN_OFF', 'SCREEN_UNLOCKED', 'CHARGING', 'APP_NETWORK_BLOCKED', 'APP_BACKGROUND_DATA_RESTRICTED',
  'APP_BATTERY_RESTRICTED', 'APP_STANDBY_BUCKET', 'NOTIFICATIONS_BLOCKED', 'DO_NOT_DISTURB', 'USB_DEBUGGING',
  'DATA_USAGE', 'APP_SWIPED_AWAY', 'EVENTS_DROPPED', 'LOCATION_ACCURACY', 'BACKGROUND_LOCATION', 'VPN',
  // 17 Oct (owner): weak internet measured on the app's own requests (SIM_CHANGED removed 29 Oct, owner)
  'NET_WEAK',
  // 21 Oct (owner): tracker ticks that saved no point, counted by reason (GpsSkipLedger)
  'GPS_FIX_SKIPPED',
  // 23 Oct (v1.14.0): the old store app's kept records after the switch (Employee 360)
  'LEGACY_IMPORT_REPORT',
  // Build 97 (D-186 full, §38): the iPhone app was swiped away; found at the next open
  'APP_CLOSED_BY_USER',
];

/// Pure (Phase 1): Android's app standby bucket number → its name (null = unknown).
String? standbyBucketName(int? b) => switch (b) {
      5 => 'exempted', 10 => 'active', 20 => 'working_set', 30 => 'frequent', 40 => 'rare', 45 => 'restricted', 50 => 'never',
      _ => null,
    };

bool? _b(dynamic v) => v is bool ? v : null;
int? _i(dynamic v) => v is num ? v.toInt() : null;
/// §9.7 TIME_CHANGED_MANUALLY: the phone clock before / after the change (epoch ms).
Map<String, dynamic> _fromTo(dynamic at, int? shiftMs) {
  final to = _t(at)?.millisecondsSinceEpoch;
  if (to == null || shiftMs == null) return const {};
  return {'fromMs': to - shiftMs, 'toMs': to};
}
DateTime? _t(dynamic v) => v == null ? null : DateTime.tryParse('$v')?.toUtc();

// ── 1. native facts → events ─────────────────────────────────────────────────

/// Pure, with serialisable state (the open intervals).
class DeviceFactClassifier {
  /// interval key → {type, at, bootId, elapsedMs, data}
  final Map<String, Map<String, dynamic>> open;
  DeviceFactClassifier([Map<String, Map<String, dynamic>>? open]) : open = open ?? {};

  factory DeviceFactClassifier.fromJson(Map m) =>
      DeviceFactClassifier({for (final e in m.entries) '${e.key}': Map<String, dynamic>.from(e.value as Map)});
  Map<String, dynamic> toJson() => open;

  static String _src(Map f) => '${f['source'] ?? 'os_callback'}';

  DevEvent _point(Map f, String type, Map<String, dynamic> data, {String? confidence, String? at}) => DevEvent(
        type, at ?? '${f['at']}',
        source: _src(f), confidence: confidence ?? (_src(f) == 'os_callback' ? 'verified' : 'estimated'),
        bootId: f['bootId']?.toString(), elapsedMs: _i(f['elapsedMs']), data: data,
      );

  /// Opens (on == true) or closes an interval.
  /// Phase 1 (17 Oct audit, real time): the START is sent at once ({phase:'start', episodeId}, no
  /// endedAt); the end comes as the full interval ({phase:'end', same episodeId}). Before, an
  /// interval reached the server only when it ended — airplane mode left on all day showed nothing.
  List<DevEvent> _interval(Map f, String key, String type, bool on, Map<String, dynamic> data,
      {Map<String, dynamic> endData = const {}}) {
    if (on) {
      if (open.containsKey(key)) return const [];
      final episode = '${key}_${f['at']}';
      open[key] = {'type': type, 'at': '${f['at']}', 'bootId': f['bootId'], 'elapsedMs': f['elapsedMs'], 'data': data, 'episodeId': episode};
      return [_point(f, type, {...data, 'phase': 'start', 'episodeId': episode})];
    }
    final o = open.remove(key);
    if (o == null) return const [];
    return [
      DevEvent(type, '${o['at']}', endedAt: '${f['at']}', source: _src(f), confidence: _src(f) == 'os_callback' ? 'verified' : 'estimated',
          bootId: o['bootId']?.toString(), elapsedMs: _i(o['elapsedMs']),
          data: {...Map<String, dynamic>.from(o['data'] as Map? ?? const {}), ...endData, 'durationMs': _durMs(o['at'], f['at']),
            'phase': 'end', if (o['episodeId'] != null) 'episodeId': o['episodeId']}),
    ];
  }

  static int? _durMs(dynamic a, dynamic b) {
    final x = _t(a), y = _t(b);
    return x == null || y == null ? null : y.difference(x).inMilliseconds;
  }

  List<DevEvent> feed(Map f) {
    final interactive = _b(f['interactive']);
    switch ('${f['kind']}') {
      case 'wifi_state':
        if (_b(f['enabled']) != false) return const [];
        final before = f['before'] is Map ? f['before'] as Map : const {};
        final replaced = _i(f['wifiReplacedAgoMs']);
        final wasWifi = before['transport'] == 'wifi' || before['underlying'] == 'wifi';
        final usable = wasWifi && _b(before['validated']) == true && (replaced == null || replaced <= 15000);
        final byEmployee = usable && interactive == true;
        return [
          _point(f, 'WIFI_TURNED_OFF', {
            'wifiWasConnected': wasWifi && (replaced == null || replaced <= 15000),
            'wifiWasValidated': wasWifi ? _b(before['validated']) : null,
            'rssiBefore': wasWifi ? _i(before['wifiRssi']) : null,
            'screenOn': interactive,
            if (byEmployee) 'byEmployee': true,   // §9.7: only when the phone saw the switch
            'summary': byEmployee ? 'Wi-Fi turned off by the employee' : 'Wi-Fi switched off',
          }),
        ];
      case 'mobile_data':
        final now = _i(f['setting']), prev = _i(f['prevSetting']);
        if (now != 0 || prev == 0) return const [];   // only an observed change to "off"
        final before = f['before'] is Map ? f['before'] as Map : const {};
        final level = _i(before['cellLevel']);
        final usable = _b(before['hasSim']) == true && (level ?? 0) > 0 && _b(before['airplane']) != true &&
            _b(before['cellOutOfService']) != true;
        final byEmployee = usable && interactive == true && prev == 1;
        return [
          _point(f, 'MOBILE_DATA_TURNED_OFF', {
            'settingBefore': prev, 'settingNow': now, 'dataEnabledApi': _b(f['dataEnabled']),
            'signalLevelBefore': level,   // 29 Oct (owner): no SIM details sent
            'inServiceBefore': before['cellOutOfService'] == null ? null : before['cellOutOfService'] != true,
            'screenOn': interactive, if (byEmployee) 'byEmployee': true,
            'summary': byEmployee ? 'Mobile data turned off by the employee' : 'Mobile data switched off',
          }, confidence: prev == null ? 'estimated' : 'verified'),
        ];
      case 'airplane':
        final on = _b(f['on']) ?? false;
        return _interval(f, 'airplane', 'AIRPLANE_MODE', on, {'on': true, 'screenOn': interactive, 'summary': 'Airplane mode was on'});
      case 'location_mode':
        final en = _b(f['enabled']), gps = _b(f['gps']), net = _b(f['network']);
        final off = en == false || (en == null && gps == false && net == false);
        return _interval(f, 'location', 'LOCATION_SERVICES_OFF', off,
            {'gpsProvider': gps, 'networkProvider': net, 'summary': 'Location services were off'});
      case 'power_save':
        return _interval(f, 'power_save', 'BATTERY_MODE', _b(f['on']) ?? false, {'mode': 'power_save', 'summary': 'Battery saver was on'});
      case 'device_idle':
        return _interval(f, 'doze', 'DOZE', _b(f['on']) ?? false, {'on': true, 'summary': 'Phone was in Doze (deep idle)'});
      case 'battery_opt':
        final ex = _b(f['exempt']);
        return [
          _point(f, 'BATTERY_OPTIMIZATION_CHANGED', {
            'exempt': ex, 'noticedAt': f['at'],
            'summary': ex == true ? 'App is now exempt from battery optimisation' : 'App is no longer exempt from battery optimisation',
          }),
        ];
      case 'permission':
        final fine = _b(f['fine']) ?? false, coarse = _b(f['coarse']) ?? false, bg = _b(f['background']);
        final prev = '${f['prev'] ?? ''}'.split('|');
        final prevFine = prev.isNotEmpty && prev[0] == 'true';
        final prevAny = prevFine || (prev.length > 1 && prev[1] == 'true');
        final prevBg = prev.length > 2 ? (prev[2] == 'true' ? true : prev[2] == 'false' ? false : null) : null;
        final String change;
        if (!fine && !coarse) {
          change = prevAny ? 'revoked' : 'unchanged';
        } else if ((prevFine && !fine) || (prevBg == true && bg == false)) {
          change = 'downgraded';
        } else if (!prevAny) {
          change = 'granted';
        } else {
          change = 'upgraded';
        }
        return [
          _point(f, 'LOCATION_PERMISSION_CHANGED',
              {'precise': fine, 'approximate': coarse, 'background': bg, 'previous': f['prev'], 'change': change, 'noticedAt': f['at']}),
          // Phase 1 (Work-Force §9.2, 17 Oct): the two changes the company is alerted to on a shift
          if (prevAny && (fine || coarse) && prevFine != fine)
            _point(f, 'LOCATION_ACCURACY', {'precise': fine, 'summary': fine ? 'Precise location turned on' : 'Location set to approximate'}),
          if (prevBg != null && bg != null && prevBg != bg)
            _point(f, 'BACKGROUND_LOCATION', {'granted': bg, 'summary': bg ? '"Allow all the time" turned on' : '"Allow all the time" removed'}),
        ];
      case 'time_set':
        final auto = _b(f['autoTime']);
        final shift = _i(f['shiftMs']);
        if (auto == true) return const [];                    // network time sync, not a manual change
        if (shift != null && shift.abs() < 1000) return const [];
        return [
          auto == false
              ? _point(f, 'TIME_CHANGED_MANUALLY', {'autoTime': false, 'shiftMs': shift, ..._fromTo(f['at'], shift), 'summary': 'Clock set by hand (automatic time off)'})
              : _point(f, 'TIME_CHANGED', {'autoTime': null, 'shiftMs': shift, 'manual': null, 'summary': 'Clock changed (cause unknown)'},
                  confidence: 'unverified'),
        ];
      case 'timezone':
        final auto = _b(f['autoZone']);
        return [
          _point(f, 'TIMEZONE_CHANGED', {'tz': f['tz'], 'autoZone': auto, 'manual': auto == null ? null : !auto}),
        ];
      case 'auto_time':
        return [_point(f, 'AUTO_TIME_TOGGLED', {'kind': f['which'], 'enabled': _b(f['enabled'])})];
      case 'process_start':
        final out = <DevEvent>[_point(f, 'APP_PROCESS_START',
            {'versionCode': f['versionCode'], 'versionName': f['versionName'], 'powerSave': _b(f['powerSave'])})];
        final prevBoot = f['prevBootId']?.toString();
        if (prevBoot != null && prevBoot != '${f['bootId']}') {
          out.add(_point(f, 'PHONE_REBOOT', {'prevBootId': prevBoot, 'bootId': f['bootId'], 'summary': 'Phone restarted'},
              at: '${f['bootAt'] ?? f['at']}'));
          // the states before the restart cannot be followed across it: closed at the boot (estimated end)
          for (final k in open.keys.toList()) {
            final o = open.remove(k)!;
            out.add(DevEvent('${o['type']}', '${o['at']}', endedAt: '${f['bootAt'] ?? f['at']}', source: 'inferred',
                confidence: 'estimated', bootId: o['bootId']?.toString(), elapsedMs: _i(o['elapsedMs']),
                data: {...Map<String, dynamic>.from(o['data'] as Map? ?? const {}), 'endReason': 'phone_restarted'}));
          }
        }
        final vc = _i(f['versionCode']), pvc = _i(f['prevVersionCode']);
        if (vc != null && pvc != null && vc != pvc) {
          out.add(_point(f, 'APP_UPDATED', {'fromVersionCode': pvc, 'toVersionCode': vc, 'toBuild': vc, 'versionName': f['versionName']},
              at: '${f['lastUpdateAt'] ?? f['at']}'));
        }
        return out;
      // ── Phase 1 (17 Oct audit, owner-approved tracking) ──
      case 'screen':
        final st = '${f['state']}';
        final type = st == 'on' ? 'SCREEN_ON' : st == 'off' ? 'SCREEN_OFF' : st == 'unlock' ? 'SCREEN_UNLOCKED' : null;
        return type == null ? const [] : [_point(f, type, {'state': st})];
      case 'charging':
        return _interval(f, 'charging', 'CHARGING', _b(f['on']) ?? false,
            {'plug': f['plug'], 'summary': 'Phone was charging'});
      case 'net_blocked':
        return _interval(f, 'net_blocked', 'APP_NETWORK_BLOCKED', _b(f['blocked']) ?? false,
            {'summary': "Android blocked the app's internet (Data Saver, background data off or battery restriction)"});
      case 'restrict_bg':
        return _interval(f, 'restrict_bg', 'APP_BACKGROUND_DATA_RESTRICTED', '${f['status']}' == 'on',
            {'initial': _b(f['initial']), 'summary': 'Data Saver restricted the app in the background'});
      case 'bg_restricted':
        return _interval(f, 'bg_restricted', 'APP_BATTERY_RESTRICTED', _b(f['on']) ?? false,
            {'initial': _b(f['initial']), 'summary': 'Battery use for the app was set to "Restricted"'});
      case 'standby_bucket':
        final b = _i(f['bucket']);
        return [_point(f, 'APP_STANDBY_BUCKET', {'bucket': b, 'name': standbyBucketName(b), 'initial': _b(f['initial'])})];
      case 'notifications':
        final en = _b(f['enabled']);
        final chans = (f['blockedChannels'] as List? ?? const []).map((e) => '$e').toList();
        return _interval(f, 'notifications', 'NOTIFICATIONS_BLOCKED', en == false || chans.isNotEmpty,
            {'appNotificationsOff': en == false, 'blockedChannels': chans, 'summary': 'App notifications were blocked'});
      case 'dnd':
        final filter = _i(f['filter']);
        return _interval(f, 'dnd', 'DO_NOT_DISTURB', filter != null && filter > 1,
            {'filter': filter, 'summary': 'Do Not Disturb was on'});
      case 'usb_debugging':
        return _interval(f, 'usb_debugging', 'USB_DEBUGGING', _b(f['on']) ?? false,
            {'initial': _b(f['initial']), 'summary': 'USB debugging was on'});
      case 'data_usage':
        int n(String k) => _i(f[k]) ?? 0;
        return [
          _point(f, 'DATA_USAGE', {
            'mobileBytes': n('mobileRx') + n('mobileTx'), 'wifiBytes': n('wifiRx') + n('wifiTx'), 'otherBytes': n('otherRx') + n('otherTx'),
            'mobileRx': n('mobileRx'), 'mobileTx': n('mobileTx'), 'wifiRx': n('wifiRx'), 'wifiTx': n('wifiTx'),
            // D-128: Work-Force groups a shift's data by `since` — the clock-in time (stable all shift)
            'since': DateTime.tryParse('${f['clockIn'] ?? ''}')?.toUtc().toIso8601String() ??
                (f['sinceMs'] is num ? DateTime.fromMillisecondsSinceEpoch(n('sinceMs'), isUtc: true).toIso8601String() : null),
            'shiftEnded': _b(f['shiftEnded']), 'method': f['method'],
            'summary': 'Data used by the app this shift (sampled by network in use)',
          }, confidence: 'estimated'),
        ];
      case 'vpn':
        return _interval(f, 'vpn', 'VPN', _b(f['on']) ?? false, {'summary': 'A VPN was on'});
      case 'sim':
        return const [];   // 29 Oct (owner): SIM change removed from the product; old queued facts send nothing
      case 'net_weak':
        // 17 Oct (owner): from [NetWeakTracker] — the start carries what made it weak, the end how it ended
        final on = _b(f['on']) ?? false;
        final d = Map<String, dynamic>.from(f['data'] as Map? ?? const {});
        return _interval(f, 'net_weak', 'NET_WEAK', on, on ? d : const {}, endData: on ? const {} : d);
      case 'ios_bg_refresh':   // 24 Oct (owner): iPhone Background App Refresh (location keeps working)
        final st = '${f['status'] ?? ''}';
        return [_point(f, 'BATTERY_MODE', {'backgroundRefresh': st, 'platform': 'ios',
          'summary': st == 'available' ? 'Background App Refresh turned on' : 'Background App Refresh turned off'})];
      case 'task_removed':
        return [_point(f, 'APP_SWIPED_AWAY', {'clockedIn': _b(f['clockedIn']), 'summary': 'App swiped away from recent apps'})];
      case 'ios_closed_by_user':   // build 97 (§38): swiped away; at = the next open
        return [_point(f, 'APP_CLOSED_BY_USER', {'platform': 'ios', 'stoppedFromMs': _i(f['stoppedFromMs']),
          'stoppedToMs': _i(f['stoppedToMs']), 'summary': 'App closed by user (found on next open)'})];
      case 'ios_relaunch':   // 23 Oct (prod data): iOS ended the app while clocked in; the gap window
        final from = _i(f['stoppedFromMs']), to = _i(f['stoppedToMs']);
        return [_point(f, 'APP_KILLED', {'platform': 'ios', 'stoppedFromMs': from, 'stoppedToMs': to,
          'stoppedMin': from != null && to != null ? ((to - from) / 60000).round() : null,
          'summary': 'iOS ended the app while clocked in; recording resumed when it relaunched'})];
      case 'facts_dropped':
        return [_point(f, 'EVENTS_DROPPED', {'count': _i(f['count']), 'summary': 'Phone events were dropped: the store was full'},
            confidence: 'verified')];
      case 'app_exit':
        final r = _i(f['reason']) ?? 0;
        if (r == 1 || r == 15 || r == 16) return const [];   // exit by itself / package change / update
        return [
          _point(f, 'APP_KILLED', {
            'reason': r, 'reasonText': f['reasonText'], 'description': f['description'],
            'forceStopped': r == 10,
            'summary': r == 10 ? 'App force-stopped (recorded by Android)' : 'App process ended by Android (${f['reasonText']})',
          }, at: '${f['exitAt'] ?? f['at']}'),
        ];
    }
    return const [];
  }
}

// ── 2b. weak internet, measured (17 Oct, owner) ──────────────────────────────

/// Pure, serialisable. NET_WEAK = connected, but the app's own small requests to Work-Force are
/// slow: over the last [minSamples]+ requests within [windowMs] the median round trip is ≥ [slowMs],
/// or [timeoutsWeak] of them timed out. It ends after [fastInRow] requests in a row under [fastMs],
/// when the network is lost ('offline'), or after [staleMs] with no request ('no_requests', ended
/// at the last request). No extra traffic: only the app's real requests are timed.
class NetWeakTracker {
  static const int windowMs = 5 * 60000, slowMs = 2000, fastMs = 1000, minSamples = 3, maxSamples = 6,
      timeoutsWeak = 2, fastInRow = 3, staleMs = 10 * 60000, timeoutRttMs = 30000;
  static const String rule = 'median round trip >= 2000 ms over the last 3-6 app requests within 5 min, '
      'or 2 timeouts; ends after 3 requests in a row under 1000 ms';

  List<Map<String, dynamic>> samples;   // {atMs, at, rttMs|null, timedOut}
  Map<String, dynamic>? episode;        // {count, maxRttMs, timeouts, lastAtMs, lastAt}
  int fastRun;
  NetWeakTracker({List<Map<String, dynamic>>? samples, this.episode, this.fastRun = 0}) : samples = samples ?? [];

  bool get weak => episode != null;

  factory NetWeakTracker.fromJson(Map m) => NetWeakTracker(
        samples: [for (final x in (m['samples'] as List? ?? const [])) Map<String, dynamic>.from(x as Map)],
        episode: m['episode'] is Map ? Map<String, dynamic>.from(m['episode'] as Map) : null,
        fastRun: _i(m['fastRun']) ?? 0,
      );
  Map<String, dynamic> toJson() => {'samples': samples, 'episode': episode, 'fastRun': fastRun};

  static int _rtt(Map s) => s['timedOut'] == true ? timeoutRttMs : (_i(s['rttMs']) ?? 0);

  static int median(List<int> v) {
    if (v.isEmpty) return 0;
    final s = [...v]..sort();
    return s.length.isOdd ? s[s.length ~/ 2] : ((s[s.length ~/ 2 - 1] + s[s.length ~/ 2]) / 2).round();
  }

  Map<String, dynamic> _fact(bool on, String at, Map<String, dynamic> data) =>
      {'kind': 'net_weak', 'on': on, 'at': at, 'source': 'app_measured', 'data': data};

  Map<String, dynamic> _end(String at, String reason) {
    final e = episode!;
    final f = _fact(false, at, {
      'endReason': reason, 'requests': e['count'], 'timeouts': e['timeouts'], 'maxRttMs': e['maxRttMs'],
    });
    episode = null;
    fastRun = 0;
    return f;
  }

  /// One timed request ([rttMs] null when it [timedOut]). Returns net_weak facts for the classifier.
  List<Map<String, dynamic>> feed({required int atMs, required String at, int? rttMs, bool timedOut = false,
      String? transport, int? cellLevel, int? wifiLevel}) {
    final out = <Map<String, dynamic>>[];
    if (weak && atMs - (_i(episode!['lastAtMs']) ?? atMs) > staleMs) {
      out.add(_end('${episode!['lastAt']}', 'no_requests'));
      samples.clear();
    }
    final s = {'atMs': atMs, 'at': at, 'rttMs': timedOut ? null : rttMs, 'timedOut': timedOut};
    samples.add(s);
    samples.removeWhere((x) => atMs - (_i(x['atMs']) ?? 0) > windowMs || (_i(x['atMs']) ?? 0) > atMs);
    while (samples.length > maxSamples) {
      samples.removeAt(0);
    }
    final rtt = _rtt(s);
    if (weak) {
      final e = episode!;
      e['count'] = (_i(e['count']) ?? 0) + 1;
      if (timedOut) e['timeouts'] = (_i(e['timeouts']) ?? 0) + 1;
      if (rtt > (_i(e['maxRttMs']) ?? 0)) e['maxRttMs'] = rtt;
      e['lastAtMs'] = atMs;
      e['lastAt'] = at;
      fastRun = (!timedOut && rtt < fastMs) ? fastRun + 1 : 0;
      if (fastRun >= fastInRow) out.add(_end(at, 'recovered'));
      return out;
    }
    final timeouts = samples.where((x) => x['timedOut'] == true).length;
    final med = median([for (final x in samples) _rtt(x)]);
    if (samples.length >= minSamples && (med >= slowMs || timeouts >= timeoutsWeak)) {
      episode = {'count': samples.length, 'timeouts': timeouts,
        'maxRttMs': samples.map(_rtt).reduce((a, b) => a > b ? a : b), 'lastAtMs': atMs, 'lastAt': at};
      fastRun = 0;
      out.add(_fact(true, '${samples.first['at']}', {
        'transport': transport, 'medianRttMs': med, 'timeouts': timeouts, 'sampleCount': samples.length,
        'samples': [for (final x in samples) {'at': x['at'], 'rttMs': x['rttMs'], 'timedOut': x['timedOut']}],
        'cellLevel': cellLevel, 'wifiLevel': wifiLevel, 'rule': rule,
        'summary': 'Internet was weak (slow replies from Work-Force)',
      }));
    }
    return out;
  }

  /// The network went away: an open weak period ends ('offline'); the next network starts fresh.
  List<Map<String, dynamic>> networkLost(String at) {
    samples.clear();
    return weak ? [_end(at, 'offline')] : const [];
  }
}

// ── 2. signal intervals (from the NET facts) ─────────────────────────────────

/// Pure, serialisable. Per sample: 'none' | 'weak' | 'ok' | null (not applicable: airplane, no SIM).
class SignalTracker {
  static const int unstableWindowMs = 60000, unstableChanges = 4, maxSamples = 30;
  Map<String, dynamic>? openWeak, openNone, openUnstable;
  List<int> changes;   // elapsedMs of level changes in the window
  int? lastLevel;
  SignalTracker({this.openWeak, this.openNone, this.openUnstable, List<int>? changes, this.lastLevel}) : changes = changes ?? [];

  factory SignalTracker.fromJson(Map m) => SignalTracker(
        openWeak: m['weak'] is Map ? Map<String, dynamic>.from(m['weak']) : null,
        openNone: m['none'] is Map ? Map<String, dynamic>.from(m['none']) : null,
        openUnstable: m['unstable'] is Map ? Map<String, dynamic>.from(m['unstable']) : null,
        changes: (m['changes'] as List? ?? const []).map((e) => (e as num).toInt()).toList(),
        lastLevel: _i(m['lastLevel']),
      );
  Map<String, dynamic> toJson() => {'weak': openWeak, 'none': openNone, 'unstable': openUnstable, 'changes': changes, 'lastLevel': lastLevel};

  static String? bucket(Map f) {
    if (_b(f['airplane']) == true || _b(f['hasSim']) != true) return null;
    if (_b(f['cellOutOfService']) == true) return 'none';
    final l = _i(f['cellLevel']);
    if (l == null) return null;
    if (l <= 0) return 'none';
    return l == 1 ? 'weak' : 'ok';
  }

  Map<String, dynamic> _open(Map f) => {
        'at': f['at'], 'bootId': f['bootId'], 'elapsedMs': f['elapsedMs'],
        'outOfServiceKnown': f['cellOutOfService'] != null, 'samples': <Map<String, dynamic>>[],
        if (f['lat'] is num && f['lng'] is num) 'lat': f['lat'],
        if (f['lat'] is num && f['lng'] is num) 'lng': f['lng'],
      };

  void _sample(Map<String, dynamic>? o, Map f) {
    if (o == null) return;
    final s = (o['samples'] as List).cast<dynamic>();
    s.add({'at': f['at'], 'level': _i(f['cellLevel'])});
    if (s.length > maxSamples) s.removeAt(0);
  }

  DevEvent _close(String type, Map<String, dynamic> o, Map f, {bool inferred = false}) => DevEvent(
        type, '${o['at']}', endedAt: '${f['at']}',
        source: inferred ? 'inferred' : 'os_callback', confidence: inferred ? 'estimated' : 'verified',
        bootId: o['bootId']?.toString(), elapsedMs: _i(o['elapsedMs']),
        data: {
          'samples': o['samples'],
          'durationMs': DeviceFactClassifier._durMs(o['at'], f['at']),
          if (o['changes'] != null) 'levelChanges': o['changes'],
          if (type == 'NO_SIGNAL') 'basis': o['outOfServiceKnown'] == true ? 'service_state' : 'signal_level_0',
          if (o['dataEnabled'] != null) 'mobileDataEnabled': o['dataEnabled'],
          if (type == 'NO_SIGNAL' && o['lat'] is num) 'lat': o['lat'],
          if (type == 'NO_SIGNAL' && o['lng'] is num) 'lng': o['lng'],
        },
      );

  List<DevEvent> feed(Map f) {
    final out = <DevEvent>[];
    final b = bucket(f);
    final ms = _i(f['elapsedMs']) ?? 0;
    final level = _i(f['cellLevel']);
    // unstable: many level changes in a minute
    if (level != null && lastLevel != null && level != lastLevel) changes.add(ms);
    lastLevel = level;
    changes.removeWhere((t) => ms - t > unstableWindowMs || t > ms);
    if (openUnstable == null && changes.length >= unstableChanges) {
      openUnstable = _open(f)..['changes'] = changes.length;
    } else if (openUnstable != null) {
      openUnstable!['changes'] = (_i(openUnstable!['changes']) ?? 0) + (changes.isNotEmpty && changes.last == ms ? 1 : 0);
      if (changes.length < 2) { out.add(_close('SIGNAL_UNSTABLE', openUnstable!, f)); openUnstable = null; }
    }
    _sample(openUnstable, f);

    if (b == 'weak') {
      openWeak ??= _open(f);
    } else if (openWeak != null) {
      _sample(openWeak, f);
      out.add(_close('SIGNAL_WEAK', openWeak!, f));
      openWeak = null;
    }
    if (b == 'none') {
      openNone ??= _open(f)..['dataEnabled'] = _b(f['mobileDataEnabled']);
    } else if (openNone != null) {
      _sample(openNone, f);
      // level 0 without a service state is "no usable signal or unknown": inferred, not verified
      out.add(_close('NO_SIGNAL', openNone!, f, inferred: openNone!['outOfServiceKnown'] != true));
      openNone = null;
    }
    _sample(openWeak, f);
    _sample(openNone, f);
    return out;
  }
}

// ── 3. GPS gaps ──────────────────────────────────────────────────────────────

/// Pure: why no points came between [start] and [end] — only from recorded [facts]
/// (native fact maps + Dart 'break' facts). Returns {cause, causes[], confidence, source, evidence}.
Map<String, dynamic> classifyGpsGap({
  required DateTime start, required DateTime end, required List<Map> facts,
  bool mockAround = false, String? bootBefore, String? bootAfter,
}) {
  bool inGap(Map f) { final t = _t(f['at']); return t != null && !t.isBefore(start) && !t.isAfter(end); }
  // state of an on/off fact kind during the gap: on before the gap (last fact) or turned on inside it
  bool onDuring(String kind, bool Function(Map) isOn) {
    Map? last;
    for (final f in facts) {
      final t = _t(f['at']);
      if (f['kind'] != kind || t == null) continue;
      if (t.isBefore(start)) { last = f; continue; }
      if (inGap(f) && isOn(f)) return true;
    }
    return last != null && isOn(last);
  }
  final causes = <Map<String, dynamic>>[];
  void add(String cause, String confidence, String source, [Map<String, dynamic>? ev]) =>
      causes.add({'cause': cause, 'confidence': confidence, 'source': source, if (ev != null) 'evidence': ev});

  // break overlap
  if (onDuring('break', (f) => _b(f['on']) == true)) add('tracker_paused_break', 'verified', 'user');
  // reboot
  final reboot = facts.where((f) => f['kind'] == 'process_start' && inGap(f) && f['prevBootId'] != null && f['prevBootId'] != f['bootId']);
  if (reboot.isNotEmpty || (bootBefore != null && bootAfter != null && bootBefore != bootAfter)) {
    add('phone_rebooted', 'verified', 'os_callback', {'bootBefore': bootBefore, 'bootAfter': bootAfter});
  }
  // app killed
  for (final f in facts.where((f) => f['kind'] == 'app_exit')) {
    final t = _t(f['exitAt'] ?? f['at']);
    if (t != null && !t.isBefore(start) && !t.isAfter(end) && _i(f['reason']) != 1) {
      add(_i(f['reason']) == 10 ? 'app_force_stopped' : 'app_killed', 'verified', 'os_callback', {'reasonText': f['reasonText']});
      break;
    }
  }
  if (onDuring('location_mode', (f) => _b(f['enabled']) == false || (_b(f['enabled']) == null && _b(f['gps']) == false))) {
    add('location_services_off', 'verified', 'os_callback');
  }
  final perm = facts.where((f) => f['kind'] == 'permission' && inGap(f));
  for (final f in perm) {
    if (_b(f['fine']) != true && _b(f['coarse']) != true) { add('permission_revoked', 'estimated', 'poll'); break; }
    if (_b(f['background']) == false || _b(f['fine']) == false) { add('permission_downgraded', 'estimated', 'poll'); break; }
  }
  final gnss = facts.where((f) => f['kind'] == 'gnss' && inGap(f) && f['used'] != null).toList();
  if (gnss.isNotEmpty && gnss.every((f) => (_i(f['used']) ?? 0) < 4)) {
    add('gps_no_fix', 'estimated', 'os_callback', {
      'satellitesInView': gnss.map((f) => _i(f['inView'])).toList(),
      'satellitesUsed': gnss.map((f) => _i(f['used'])).toList(),
    });
  }
  if (onDuring('power_save', (f) => _b(f['on']) == true)) add('battery_saver_on', 'estimated', 'os_callback');
  if (onDuring('device_idle', (f) => _b(f['on']) == true)) add('doze', 'estimated', 'os_callback');
  if (mockAround) add('mock_location', 'estimated', 'os_callback');

  if (causes.isEmpty) {
    return {'cause': 'unknown', 'causes': const [], 'confidence': 'unverified', 'source': 'inferred', 'summary': 'Gap, cause unknown'};
  }
  return {
    'cause': causes.first['cause'], 'causes': causes,
    'confidence': causes.first['confidence'], 'source': causes.first['source'],
  };
}

/// Pure: GPS_GAP / MOCK_LOCATION events from points in seq order. A pair counts only when the
/// seqs are consecutive (nothing missing from our view) and both are in the same session.
List<DevEvent> gpsGapEvents(List<Map> points, List<Map> facts, {int gapMs = WfDeviceEvents.gapMs}) {
  final out = <DevEvent>[];
  final ps = [...points]..sort((a, b) => (_i(a['seq']) ?? 0).compareTo(_i(b['seq']) ?? 0));
  Map? mockStart;
  for (var k = 0; k < ps.length; k++) {
    final p = ps[k];
    final mock = _i(p['mock']) == 1 || p['mock'] == true;
    if (mock && mockStart == null) mockStart = p;
    final last = k == ps.length - 1;
    if (mockStart != null && (!mock || last)) {
      final endP = mock ? p : ps[k - 1];
      out.add(DevEvent('MOCK_LOCATION', '${mockStart['at']}', endedAt: '${endP['at']}', source: 'os_callback', confidence: 'verified',
          data: {'points': (_i(endP['seq']) ?? 0) - (_i(mockStart['seq']) ?? 0) + 1, 'summary': 'Points came from a mock location provider'}));
      mockStart = null;
    }
    if (k == 0) continue;
    final a = ps[k - 1];
    if ((_i(p['seq']) ?? -1) != (_i(a['seq']) ?? -9) + 1) continue;
    final sa = a['session']?.toString(), sb = p['session']?.toString();
    if (sa == null || sb == null || sa.isEmpty || sa != sb) continue;
    final ta = _t(a['at']), tb = _t(p['at']);
    if (ta == null || tb == null || tb.difference(ta).inMilliseconds < gapMs) continue;
    final c = classifyGpsGap(start: ta, end: tb, facts: facts,
        mockAround: _i(a['mock']) == 1 || _i(p['mock']) == 1);
    out.add(DevEvent('GPS_GAP', ta.toUtc().toIso8601String(), endedAt: tb.toUtc().toIso8601String(),
        source: '${c['source']}', confidence: '${c['confidence']}',
        data: {'durationMs': tb.difference(ta).inMilliseconds, 'seqBefore': a['seq'], 'seqAfter': p['seq'], ...c}));
  }
  return out;
}

// ── 4. storage + wiring ──────────────────────────────────────────────────────

class WfDeviceEvents {
  WfDeviceEvents._();

  static const MethodChannel _ch = MethodChannel('com.metaxperts.GPS_Workforce_Monitor/net_monitor');
  static const String kQueue = 'wf_dev_queue', kState = 'wf_dev_state', kHistory = 'wf_dev_history', kPoints = 'wf_dev_points';
  static const int maxQueued = 500, maxHistory = 1500, maxPoints = 3000, gapMs = 10 * 60 * 1000;
  static const Duration historyAge = Duration(days: 3);

  static Future<void> _lock = Future.value();
  static Future<T> _serial<T>(Future<T> Function() f) {
    final r = _lock.then((_) => f());
    _lock = r.then((_) {}, onError: (_) {});
    return r;
  }

  static Future<void> _enqueue(SharedPreferences prefs, List<DevEvent> events) async {
    if (events.isEmpty) return;
    final add = <String>[];
    Map<String, dynamic>? clock;
    try { clock = await WfEvidence.clockNow(); } catch (_) {}
    final now = DateTime.now();
    for (final raw in events) {
      final e = DevEvent.stamped(raw, clock, now);
      final seq = (prefs.getInt(WfNetMonitor.kSeq) ?? 0) + 1;
      await prefs.setInt(WfNetMonitor.kSeq, seq);
      add.add(jsonEncode(deviceEnvelope(
          clientRef: 'dev-${e.type.toLowerCase()}-${e.bootId ?? 'x'}-$seq-${DateTime.now().microsecondsSinceEpoch}', e: e, seq: seq)));
    }
    // sync audit (20 Oct, risk 1): under the shared queue lock
    var over = 0;
    await WfQueueLock.edit(kQueue, (q) {
      q.addAll(add);
      over = WfDropped.over(q.length, maxQueued);
      return q.length > maxQueued ? q.sublist(q.length - maxQueued) : q;
    });
    await WfDropped.note('device_events', over);   // Phase 1 (E6)
  }

  static Map<String, dynamic> _state(SharedPreferences p) {
    try { return Map<String, dynamic>.from(jsonDecode(p.getString(kState) ?? '{}') as Map); } catch (_) { return {}; }
  }

  static Future<void> _addHistory(SharedPreferences p, List<Map> facts) async {
    if (facts.isEmpty) return;
    final cut = DateTime.now().toUtc().subtract(historyAge);
    final h = [...(p.getStringList(kHistory) ?? const <String>[]), ...facts.map(jsonEncode)]
        .where((l) { try { final t = _t((jsonDecode(l) as Map)['at']); return t == null || t.isAfter(cut); } catch (_) { return false; } })
        .toList();
    await p.setStringList(kHistory, h.length > maxHistory ? h.sublist(h.length - maxHistory) : h);
  }

  static List<Map> _history(SharedPreferences p) => [
        for (final l in p.getStringList(kHistory) ?? const <String>[])
          if (() { try { return jsonDecode(l) is Map; } catch (_) { return false; } }()) jsonDecode(l) as Map,
      ];

  static Timer? _timer;

  /// Run 2 (F42): facts are classified on a local timer too — before, only a successful heartbeat
  /// drained them, so nothing was recorded while the server was unreachable. Sending still
  /// happens with the next drain.
  static void startTimer() {
    _timer ??= Timer.periodic(const Duration(minutes: 1), (_) => collect());
  }

  /// Drains native facts, classifies them, then looks for GPS gaps. Called by WfReliability.drain.
  static Future<void> collect() => _serial(() async {
        if (!WfPolicy.reliabilityV1) return;
        try {
          List<String> lines;
          try {
            lines = await _ch.invokeListMethod<String>('devDrain') ?? const [];
          } on MissingPluginException {
            // Phase 1 (17 Oct audit): no screen (the shift service) — the fact file is taken
            // directly (atomic rename; Kotlin starts a new file), so events go out in real time
            lines = await _takeFactFile();
          }
          final facts = <Map>[];
          for (final l in lines) { try { facts.add(jsonDecode(l) as Map); } catch (_) {} }
          final prefs = await SharedPreferences.getInstance();
          // Phase 1 (Work-Force, 17 Oct): the screen side and the shift service both classify facts;
          // without a reload each read its own stale copy of the open intervals and sent a second
          // "start" for an episode the other had already opened (3 Data Saver starts in a row)
          await prefs.reload();
          final st = _state(prefs);
          final c = DeviceFactClassifier.fromJson(st['open'] as Map? ?? const {});
          final events = <DevEvent>[for (final f in facts) ...c.feed(f)];
          st['open'] = c.toJson();
          await prefs.setString(kState, jsonEncode(st));
          await _addHistory(prefs, facts);
          await _enqueue(prefs, events);
          await _scanGaps(prefs);
        } on MissingPluginException {
          // no MainActivity engine (headless / tests): facts stay on the phone for the next run
        } catch (e) {
          debugPrint('⚠️ [DeviceEvents] $e');
        }
      });

  /// Phase 1: the native fact file (files/wf_dev/facts.jsonl), taken by rename then read.
  static Future<List<String>> _takeFactFile() async {
    try {
      final dir = Directory(p.join((await getApplicationSupportDirectory()).path, 'wf_dev'));
      final f = File(p.join(dir.path, 'facts.jsonl'));
      if (await f.exists() && await f.length() > 0) {
        await f.rename(p.join(dir.path, 'taken-${DateTime.now().millisecondsSinceEpoch}.jsonl'));
      }
      if (!await dir.exists()) return const [];
      final taken = (await dir.list().where((e) => e is File && p.basename(e.path).startsWith('taken-')).cast<File>().toList())
        ..sort((a, b) => a.path.compareTo(b.path));
      final out = <String>[];
      for (final t in taken) {
        out.addAll((await t.readAsLines()).where((l) => l.trim().isNotEmpty));
        await t.delete();
      }
      return out;
    } catch (_) {
      return const [];
    }
  }

  /// From WfNetMonitor: every NET fact sample feeds the signal intervals.
  static Future<void> onNetFacts(Map f) => _serial(() async {
        if (!WfPolicy.reliabilityV1) return;
        try {
          final prefs = await SharedPreferences.getInstance();
          await prefs.reload();   // Phase 1: it writes the whole state back — never a stale copy
          final st = _state(prefs);
          final t = SignalTracker.fromJson(st['signal'] as Map? ?? const {});
          // the last accepted point's position: where a NO_SIGNAL started (§9.7 no-signal map)
          final pos = st['lastPos'];
          final ev = t.feed(pos is Map ? {...f, 'lat': pos['lat'], 'lng': pos['lng']} : f);
          st['signal'] = t.toJson();
          // 17 Oct (owner): no network → a weak-internet period ends here ('offline')
          if ('${f['transport'] ?? ''}' == 'none') {
            final w = NetWeakTracker.fromJson(st['netWeak'] as Map? ?? const {});
            final facts = w.networkLost('${f['at'] ?? DateTime.now().toUtc().toIso8601String()}');
            st['netWeak'] = w.toJson();
            if (facts.isNotEmpty) {
              final c = DeviceFactClassifier.fromJson(st['open'] as Map? ?? const {});
              ev.addAll([for (final x in facts) ...c.feed({...x, 'bootId': f['bootId']})]);
              st['open'] = c.toJson();
            }
          }
          await prefs.setString(kState, jsonEncode(st));
          await _enqueue(prefs, ev);
        } catch (_) {}
      });

  /// 17 Oct (owner): Work-Force requests NOT timed — their time follows the upload size.
  static bool timedPath(String path) {
    final p = path.split('?').first;
    return !(p.startsWith('/locations') || p.startsWith('/files') || p.startsWith('/device/logs') || p.startsWith('/live'));
  }

  /// 17 Oct (owner): one Work-Force request's round trip ([rttMs]; null when it [timedOut]) for
  /// NET_WEAK. A timeout counts only when the phone says a network is connected (else it is
  /// offline, recorded elsewhere).
  static Future<void> noteRequestTime(String path, {int? rttMs, bool timedOut = false}) => _serial(() async {
        if (!WfPolicy.reliabilityV1 || !timedPath(path)) return;
        try {
          final facts = WfNetMonitor.view.value.facts;
          final transport = facts.at == null ? null : facts.effectiveTransport;
          if (timedOut && (transport == null || transport == 'none')) return;
          final prefs = await SharedPreferences.getInstance();
          await prefs.reload();
          final st = _state(prefs);
          final w = NetWeakTracker.fromJson(st['netWeak'] as Map? ?? const {});
          final now = DateTime.now();
          final out = w.feed(atMs: now.millisecondsSinceEpoch, at: now.toUtc().toIso8601String(), rttMs: rttMs,
              timedOut: timedOut, transport: transport, cellLevel: facts.cellLevel, wifiLevel: facts.wifiLevel);
          st['netWeak'] = w.toJson();
          final ev = <DevEvent>[];
          if (out.isNotEmpty) {
            final c = DeviceFactClassifier.fromJson(st['open'] as Map? ?? const {});
            final boot = prefs.getString('wf_last_boot_id');
            for (final x in out) {
              ev.addAll(c.feed({...x, 'bootId': boot}));
            }
            st['open'] = c.toJson();
          }
          await prefs.setString(kState, jsonEncode(st));
          await _enqueue(prefs, ev);
        } catch (_) {}
      });

  /// Dart-side facts (break start/end) for the GPS gap evidence.
  static Future<void> noteFact(String kind, Map<String, dynamic> data, {DateTime? at}) => _serial(() async {
        if (!WfPolicy.reliabilityV1) return;
        try {
          final prefs = await SharedPreferences.getInstance();
          await _addHistory(prefs, [{'kind': kind, 'at': (at ?? DateTime.now()).toUtc().toIso8601String(), 'source': 'user', ...data}]);
        } catch (_) {}
      });

  /// 23 Oct (v1.14.0 contract): a one-off event from outside this file (LEGACY_IMPORT_REPORT).
  static Future<void> add(DevEvent e) => _serial(() async {
        try { await _enqueue(await SharedPreferences.getInstance(), [e]); } catch (_) {}
      });

  static const String kGpsSkips = 'wf_gps_skips';

  /// 21 Oct (owner): a tracker tick saved no point (or a recorded point will never reach the
  /// server: [seq]). Printed at once; counted, and sent as one GPS_FIX_SKIPPED event per
  /// [GpsSkipLedger.windowMs] window. [flush] sends a window that is not full yet.
  static Future<void> noteGpsSkip(String reason, {double? accuracyM, int? seq, bool flush = false}) => _serial(() async {
        debugPrint('⏭️ [GPS] no point: $reason${accuracyM != null ? ' ±${accuracyM.toStringAsFixed(0)} m' : ''}${seq != null ? ' seq=$seq' : ''}');
        try {
          final prefs = await SharedPreferences.getInstance();
          await prefs.reload();
          GpsSkipLedger l;
          try {
            l = GpsSkipLedger.fromJson(jsonDecode(prefs.getString(kGpsSkips) ?? '{}') as Map);
          } catch (_) {
            l = GpsSkipLedger();
          }
          final now = DateTime.now().millisecondsSinceEpoch;
          l.add(reason, nowMs: now, accuracyM: accuracyM, seq: seq);
          final due = l.takeDue(nowMs: now, force: flush);
          await prefs.setString(kGpsSkips, jsonEncode(l.toJson()));
          if (due != null) {
            await _enqueue(prefs, [
              DevEvent('GPS_FIX_SKIPPED', due['at'] as String, endedAt: due['endedAt'] as String,
                  source: 'poll', confidence: 'verified', data: Map<String, dynamic>.from(due['data'] as Map)),
            ]);
          }
        } catch (_) {}
      });

  /// The uploader hands every accepted point here before deleting it (time + seq only).
  static Future<void> notePoints(List<Map<String, dynamic>> rows) => _serial(() async {
        if (!WfPolicy.reliabilityV1) return;
        try {
          final prefs = await SharedPreferences.getInstance();
          final l = prefs.getStringList(kPoints) ?? <String>[];
          Map<String, dynamic>? lastPos;
          for (final r in rows) {
            final seq = _i(r['seq']) ?? _i(r['id']);
            if (seq == null) continue;
            final at = WfPointRules.pointTime(r);
            final lat = double.tryParse('${r['lat_in'] ?? ''}'), lng = double.tryParse('${r['lng_in'] ?? ''}');
            if (lat != null && lng != null && !(lat == 0 && lng == 0)) lastPos = {'lat': lat, 'lng': lng};
            l.add(jsonEncode({'seq': seq, 'at': at.toIso8601String(), 'session': r['session_id'], 'mock': _i(r['is_mock']) ?? 0}));
          }
          await prefs.setStringList(kPoints, l.length > maxPoints ? l.sublist(l.length - maxPoints) : l);
          if (lastPos != null) {
            final st = _state(prefs)..['lastPos'] = lastPos;
            await prefs.setString(kState, jsonEncode(st));
          }
        } catch (_) {}
      });

  static Future<void> _scanGaps(SharedPreferences prefs) async {
    final raw = prefs.getStringList(kPoints) ?? const <String>[];
    if (raw.length < 2) return;
    final pts = <Map>[];
    for (final l in raw) { try { pts.add(jsonDecode(l) as Map); } catch (_) {} }
    pts.sort((a, b) => (_i(a['seq']) ?? 0).compareTo(_i(b['seq']) ?? 0));
    final events = gpsGapEvents(pts, _history(prefs));
    await _enqueue(prefs, events);
    // keep only the newest point: the next pair starts from it
    await prefs.setStringList(kPoints, [jsonEncode(pts.last)]);
  }

  @visibleForTesting
  static Future<List<Map<String, dynamic>>> queued() async {
    final p = await SharedPreferences.getInstance();
    return [for (final l in p.getStringList(kQueue) ?? const <String>[]) Map<String, dynamic>.from(jsonDecode(l) as Map)];
  }
}
