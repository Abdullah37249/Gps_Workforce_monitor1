// ═════════════════════════════════════════════════════════════════════════════
// WfTimekeeper — attendance of wagers and crews by a timekeeper (v10.10, D-117, MOBILE_API §27)
//
//   • enabled()            /config.features.timekeeper (company module AND I am a timekeeper today)
//   • home()               GET  /timekeeper/home     counts, my sites, rules, lists (saved for offline)
//   • crew(day, q)         GET  /timekeeper/crew     people assigned to me (saved copy for today)
//   • mark(…)              POST /timekeeper/marks    1–200 marks per call, one result per mark
//   • addWager(…)          POST /timekeeper/wagers   pending until HR approves
//   • requests()           GET  /timekeeper/wagers/requests
//   • leaveInfo / leave()  GET / POST /timekeeper/leave
//   • terminate()          POST /timekeeper/terminations
//   • crewRequests(kind)   GET  /timekeeper/requests?kind=leave|termination&status=   (v10.11)
//
// Writes go through the Field Operations queue (clientRef + recordedAt, camera photos first as
// POST /files kind tk_photo): sent now, or kept on the phone and sent later in order. Marks kept on
// the phone are sent with offline: true (never refused for the person's state, flagged
// state_conflict). A mark's photo goes into its own mark (`photoFileId@i`), or one batch photo into
// every mark (`photoFileId@*`) when rules.groupPhoto.
// ═════════════════════════════════════════════════════════════════════════════
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:intl/intl.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'wf_api.dart';
import 'wf_evidence.dart';
import 'wf_field_ops.dart';
import 'wf_geo_fence.dart';
import 'wf_identity.dart';
import 'wf_modules.dart';
import 'wf_errors.dart';

/// The `timekeeper_rules` policy in force (§27.1). Defaults: photo at clock-in required.
class TkRules {
  final bool photoAtIn, photoAtOut, groupPhoto, markAllPresent;
  /// Round 7: I must be clocked in myself before marking my crew.
  final bool requireOwnClockIn;
  /// Work-Force (28 Oct, §27): this timekeeper has a running photo exception — no photo needed for
  /// any mark (in or out), for anyone.
  final bool photoExempt;
  final String siteCheck;
  final int maxBackdateHours;
  const TkRules({this.photoAtIn = true, this.photoAtOut = false, this.groupPhoto = false, this.siteCheck = 'flag',
      this.maxBackdateHours = 12, this.markAllPresent = true, this.requireOwnClockIn = false, this.photoExempt = false});

  factory TkRules.fromJson(dynamic j) {
    if (j is! Map) return const TkRules();
    bool b(String k, bool d) => j[k] is bool ? j[k] as bool : d;
    return TkRules(
      photoAtIn: b('photoAtIn', true),
      photoAtOut: b('photoAtOut', false),
      groupPhoto: b('groupPhoto', false),
      markAllPresent: b('markAllPresent', true),
      siteCheck: '${j['siteCheck'] ?? 'flag'}',
      maxBackdateHours: (j['maxBackdateHours'] as num?)?.toInt() ?? 12,
      requireOwnClockIn: b('requireOwnClockIn', false),
      photoExempt: b('photoExempt', false),
    );
  }

  /// Pure: does a mark of [kind] ('in' | 'out') need a photo?
  bool photoFor(String kind) => !photoExempt && (kind == 'in' ? photoAtIn : photoAtOut);
}

/// One person to mark (from the crew list).
class TkPerson {
  final String id, name, code;
  final bool pending;   // a wager request not yet approved: [id] is the request id
  /// A wager added on this phone and not sent yet: the clientRef of its POST /timekeeper/wagers
  /// (sent as `requestRef`; the server resolves it).
  final String? requestRef;
  const TkPerson(this.id, this.name, this.code, {this.pending = false, this.requestRef});
  factory TkPerson.of(Map m) => TkPerson('${m['id']}', '${m['full_name'] ?? ''}', '${m['code'] ?? ''}',
      pending: m['pending'] == true, requestRef: m['_requestRef']?.toString());
}

/// One mark before it is sent.
class TkMark {
  final TkPerson person;
  final String kind;   // in | out
  final String clientRef;
  final DateTime recordedAt;
  final FoPhoto? photo;   // its own photo (null: none, or the batch photo)
  const TkMark(this.person, this.kind, this.clientRef, this.recordedAt, {this.photo});
}

/// The answer for one mark (§27.3).
class TkResult {
  final String clientRef;
  final bool ok, duplicate, queued;
  final List<String> flags;
  final String? code, message;
  /// Round 4: saved (ok) but `status: 'not_counted'`, with why in `refused_code` — a warning.
  final bool notCounted;
  final String? refusedCode;
  /// Round 6: the server's geofence verdict {allowed, reason, distanceM, versionNo, locationId}.
  final Map? geo;
  /// Audit 2 (overtime): a mark-in after the shift that the server took as an overtime session;
  /// [overtimeEndsAt] is when it ends (null = no limit).
  final bool overtime;
  final String? overtimeEndsAt;
  const TkResult(this.clientRef, {this.ok = false, this.duplicate = false, this.queued = false, this.flags = const [], this.code, this.message,
      this.notCounted = false, this.refusedCode, this.geo, this.overtime = false, this.overtimeEndsAt});
}

class WfTimekeeper {
  WfTimekeeper._();

  static const String _kHome = 'wf_tk_home', _kCrew = 'wf_tk_crew', _kNames = 'wf_tk_mark_names';
  static const int maxBatch = 200;

  static const String _kOff = 'wf_tk_off';

  /// /config.features.timekeeper, and not answered 403 NOT_TIMEKEEPER since (§27: the role ended;
  /// what is waiting on the phone is still sent for 7 days).
  static Future<bool> enabled() async {
    if (!await WfFeatures.on('timekeeper')) return false;
    return !((await SharedPreferences.getInstance()).getBool(_kOff) ?? false);
  }

  static Future<void>? _recheck;

  /// 26 Oct (stale-data audit): wf_tk_off was sticky — set by one 403 NOT_TIMEKEEPER, cleared only
  /// by a later successful read, which the hidden screens never made. When it is set (and
  /// /config still says timekeeper), one home() read: [_read] clears it on success and keeps it on
  /// another NOT_TIMEKEEPER. Safe offline; never throws; one at a time.
  static Future<void> recheckRole() => _recheck ??= () async {
        try {
          final prefs = await SharedPreferences.getInstance();
          if (!(prefs.getBool(_kOff) ?? false)) return;
          if (!await WfFeatures.on('timekeeper')) return;
          await home();
        } catch (_) {
        } finally {
          _recheck = null;
        }
      }();

  /// 26 Oct (stale-data audit): forgets the photos kept in memory and the ones that failed (sign-out
  /// / another account: WfWipe; a person's new photo after a pull-to-refresh).
  static void resetMemory() {
    _photoCache.clear();
    failedPhotos.clear();
  }

  /// §27.6: tk_role (I became a timekeeper) → reload /config and show the screens; tk_role_ended →
  /// hide them (the queue is kept). [events] newest first; the newest role event wins.
  static Future<void> applyRoleEvents(Iterable<String> events) async {
    final ev = events.firstWhere((e) => e == 'tk_role' || e == 'tk_role_ended', orElse: () => '');
    if (ev.isEmpty) return;
    final prefs = await SharedPreferences.getInstance();
    if (ev == 'tk_role_ended') {
      await prefs.setBool(_kOff, true);
    } else {
      await prefs.remove(_kOff);
      try { await WfConfig.load(force: true); } catch (_) {}
    }
    await WfModules.refresh();   // Contract (15 Oct): bottom bar + side menu follow at once
  }

  /// §27.2: a person's / request's photo (`photo_url`, a path under /api/v1, or null) on the API
  /// host, loaded with the bearer token. v10.10 (run 1, WF #13): `photo_url: null` means "no photo"
  /// — no address is built then (the photo route answered 404 on every rebuild). Only a row without
  /// the key at all (an older server) falls back to the photo route by id. An address that failed
  /// once is not tried again in this run of the app.
  static String? photoUrl(Map row, {bool request = false, String? apiBase}) {
    final base = apiBase ?? WfApi.base;
    final url = photoUrlOf(row, base, request: request);
    return url == null || failedPhotos.contains(url) ? null : url;
  }

  /// Pure: the photo address of [row] on [apiBase] (see [photoUrl]).
  static String? photoUrlOf(Map row, String apiBase, {bool request = false}) {
    final u = row['photo_url']?.toString();
    if (u != null && u.trim().isNotEmpty) return absoluteUrl(u.trim(), apiBase);
    if (row.containsKey('photo_url')) return null;   // the server says: no photo
    if (row['_unsentWager'] == true || row['id'] == null) return null;
    return request ? '$apiBase/timekeeper/wagers/requests/${row['id']}/photo'
        : row['pending'] == true ? '$apiBase/timekeeper/wagers/requests/${row['id']}/photo'
        : '$apiBase/timekeeper/people/${row['id']}/photo';
  }

  // Contract (15 Oct): a person's (GET /timekeeper/people/:id/photo) or wager request's
  // (GET /timekeeper/wagers/requests/:id/photo) face, loaded with the bearer token. Small memory
  // cache kept 300 s (the wager photo's max-age). 404 / 409 PENDING_WAGER throw WfApiError.
  static final Map<String, (Uint8List, DateTime)> _photoCache = {};
  static Future<Uint8List> photoBytes(String url) async {
    final hit = _photoCache[url];
    if (hit != null && DateTime.now().isBefore(hit.$2)) return hit.$1;
    final base = WfApi.base;
    if (!url.startsWith(base)) throw const WfApiError(404, 'NOT_FOUND', 'Photo is not on this server.');
    final (bytes, _) = await WfSelf.download(url.substring(base.length));
    _photoCache.removeWhere((_, v) => DateTime.now().isAfter(v.$2));
    if (_photoCache.length >= 80) _photoCache.remove(_photoCache.keys.first);
    _photoCache[url] = (bytes, DateTime.now().add(const Duration(seconds: 300)));
    return bytes;
  }

  /// Photo addresses that failed to load (404 …) — shown as the initial from then on.
  static final Set<String> failedPhotos = <String>{};

  /// Pure: [url] on the API host ("/api/v1/…" is not prefixed twice; full urls kept).
  static String absoluteUrl(String url, String apiBase) {
    if (url.startsWith('http://') || url.startsWith('https://')) return url;
    final b = Uri.parse(apiBase);
    if (!url.startsWith('/')) return '${apiBase.endsWith('/') ? apiBase : '$apiBase/'}$url';
    if (url.startsWith('/api/')) return '${b.scheme}://${b.authority}$url';
    // v10.10 (phone test): a path "under /api/v1" such as "/mobile/…" lost the /api/v1 part (404,
    // so My requests showed the initial instead of the photo)
    final root = RegExp(r'^/api/v\d+').firstMatch(b.path)?.group(0) ?? '';
    return '${b.scheme}://${b.authority}$root$url';
  }

  /// Pure: leave words for a crew row's `leave` {type, half, part}.
  static String leaveWords(dynamic leave) {
    if (leave is! Map) return '';
    final half = '${leave['half'] ?? leave['part'] ?? ''}';
    final part = half == 'first' ? ' (first half)' : half == 'second' ? ' (second half)' : '';
    return '${leave['type'] ?? 'Leave'}$part';
  }

  /// A GET answered 403 NOT_TIMEKEEPER: the screens are hidden (the queue is kept).
  static bool isRoleEnded(Object e) => e is WfApiError && e.code == 'NOT_TIMEKEEPER';

  /// [today] false (an earlier day of the crew list): a 403 NOT_TIMEKEEPER only means "not a
  /// timekeeper on that day" (v10.10 run 1, T1 / WF #15) — the screens stay; the day is remembered
  /// so the day chips start from the role's first day.
  static Future<T> _read<T>(Future<T> Function() f, {bool today = true}) async {
    final prefs = await SharedPreferences.getInstance();
    try {
      final v = await f();
      if (today && (prefs.getBool(_kOff) ?? false)) { await prefs.remove(_kOff); await WfModules.refresh(); }
      return v;
    } on WfApiError catch (e) {
      if (isRoleEnded(e) && today) { await prefs.setBool(_kOff, true); await WfModules.refresh(); }
      rethrow;
    }
  }

  // ── v10.10 (run 1, T1 / WF #15): day chips only from the role's first day ──

  static const String _kFirstDay = 'wf_tk_first_day';

  /// The first day I am a timekeeper: home.timekeeper.since (when the server sends it), else the day
  /// after the latest earlier day the server refused with NOT_TIMEKEEPER (remembered on the phone).
  static Future<DateTime?> firstDay([Map? home]) async {
    final tk = home?['timekeeper'];
    final since = tk is Map ? DateTime.tryParse('${tk['since'] ?? tk['from'] ?? ''}') : null;
    if (since != null) return DateTime(since.year, since.month, since.day);
    final raw = (await SharedPreferences.getInstance()).getString(_kFirstDay);
    final d = raw == null ? null : DateTime.tryParse(raw);
    return d == null ? null : DateTime(d.year, d.month, d.day);
  }

  /// The server said I was not a timekeeper on [d]: the chips start the day after.
  static Future<DateTime> notTimekeeperOn(DateTime d) async {
    final prefs = await SharedPreferences.getInstance();
    final next = DateTime(d.year, d.month, d.day + 1);
    final cur = DateTime.tryParse(prefs.getString(_kFirstDay) ?? '');
    if (cur == null || next.isAfter(cur)) {
      await prefs.setString(_kFirstDay, day(next));
      return next;
    }
    return cur;
  }

  /// Pure: the days shown as chips — today back to [maxBack] days, never before [first].
  static List<DateTime> dayChips(DateTime today, DateTime? first, {int maxBack = 7}) {
    final t = DateTime(today.year, today.month, today.day);
    final f = first == null ? null : DateTime(first.year, first.month, first.day);
    return [
      for (var i = 0; i <= maxBack; i++)
        if (i == 0 || f == null || !DateTime(t.year, t.month, t.day - i).isBefore(f)) DateTime(t.year, t.month, t.day - i),
    ];
  }

  static String day(DateTime d) => DateFormat('yyyy-MM-dd').format(d);

  /// Pure (Audit 23 Oct, F10-03): a served-from-cache crew is from a day other than [today]
  /// (its "day", else the day it was kept; neither known = treated as another day).
  static bool cachedFromAnotherDay(Map j, String today) {
    if (j['day'] != null) return '${j['day']}' != today;
    final at = DateTime.tryParse('${j['_cachedAt']}');
    return at == null || day(at.toLocal()) != today;
  }

  /// Pure (v10.11 (run 1 T1)): home.timekeeper.crewDays — the last 7 days I was a timekeeper,
  /// newest first, as dates. null when the server does not send the field (older server).
  static List<DateTime>? crewDays(Map? home) {
    final tk = home?['timekeeper'];
    final raw = tk is Map ? tk['crewDays'] : null;
    if (raw is! List) return null;
    final out = <DateTime>[];
    for (final e in raw) {
      final d = DateTime.tryParse('$e');
      if (d == null) continue;
      final dd = DateTime(d.year, d.month, d.day);
      if (!out.contains(dd)) out.add(dd);
    }
    out.sort((a, b) => b.compareTo(a));
    return out;
  }

  /// Pure (v10.11 (run 1 T1)): the day chips — only the server's crewDays when it sends them
  /// (none after [today]), else [dayChips] from the role's first day.
  static List<DateTime> crewDayChips(DateTime today, DateTime? first, List<DateTime>? crewDays) {
    final t = DateTime(today.year, today.month, today.day);
    if (crewDays == null || crewDays.isEmpty) return dayChips(today, first);
    final l = crewDays.where((d) => !d.isAfter(t)).toList();
    return l.isEmpty ? dayChips(today, first) : l;
  }

  // ── reads ────────────────────────────────────────────────────────────────

  static Future<Map<String, dynamic>> home() async {
    final prefs = await SharedPreferences.getInstance();
    try {
      final j = await _read(() async => WfFieldOps.decode(await WfApi.get('/timekeeper/home'), module: 'Timekeeper'));
      await prefs.setString(_kHome, jsonEncode(j));
      final lists = j['lists'];
      if (lists is Map) await WfIdentity.apply(lists['identity']);
      return j;
    } on Object catch (e) {
      if (!WfFieldOps.isOffline(e)) rethrow;   // audit 16 Oct: timeouts too
      final raw = prefs.getString(_kHome);
      if (raw != null) return Map<String, dynamic>.from(jsonDecode(raw) as Map)..['_cached'] = true;
      rethrow;
    }
  }

  static Future<Map<String, dynamic>?> cachedHome() async {
    final raw = (await SharedPreferences.getInstance()).getString(_kHome);
    return raw == null ? null : Map<String, dynamic>.from(jsonDecode(raw) as Map);
  }

  static TkRules rulesOf(Map? home) => TkRules.fromJson(home?['rules']);

  /// The crew for [d] (today by default, at most 7 days back). Today's full list is saved for
  /// offline use; marks still waiting on the phone are shown on top of it ("waiting to send").
  static Future<Map<String, dynamic>> crew({DateTime? d, String q = ''}) async {
    final prefs = await SharedPreferences.getInstance();
    final dd = d == null ? null : day(d);
    final isToday = dd == null || dd == day(DateTime.now());
    Map<String, dynamic> j;
    try {
      final qs = [if (q.isNotEmpty) 'q=${Uri.encodeQueryComponent(q)}', if (dd != null) 'day=$dd'];
      j = await _read(() async => WfFieldOps.decode(await WfApi.get('/timekeeper/crew${qs.isEmpty ? '' : '?${qs.join('&')}'}'), module: 'Timekeeper'),
          today: isToday);
      // Audit 23 Oct (F10-03): an old kept copy (offline) is never saved as today's crew, and one
      // from another day is not shown as today's — the saved copy is tried instead
      if (j['_cached'] == true) {
        if (isToday && cachedFromAnotherDay(j, day(DateTime.now()))) {
          throw const SocketException('kept crew copy is from another day');
        }
      } else if (isToday && q.isEmpty) {
        await prefs.setString(_kCrew, jsonEncode(j));
      }
    } on Object catch (e) {
      if (!WfFieldOps.isOffline(e)) rethrow;   // audit 16 Oct: timeouts too
      final raw = prefs.getString(_kCrew);
      if (raw == null || !isToday) rethrow;
      j = Map<String, dynamic>.from(jsonDecode(raw) as Map)..['_cached'] = true;
      if (j['day'] != null && j['day'] != day(DateTime.now())) rethrow;   // yesterday's copy is not today's crew
      if (q.isNotEmpty) j['items'] = filter(items(j), q);
    }
    if (isToday) {
      final local = filter(unsentWagers(await WfFieldOps.queuedItems()), q);
      j['items'] = withWaiting([...items(j), ...local], await waitingMarks());
    }
    return j;
  }

  /// Pure: wagers added on this phone and not sent yet, as crew rows that can be marked
  /// (`_requestRef` = the request's clientRef). Oldest first.
  static List<Map<String, dynamic>> unsentWagers(List<Map<String, dynamic>> queued) => [
        for (final i in queued.reversed)
          if (i['kind'] == 'tk_wager' && i['body'] is Map)
            {
              'id': '${(i['body'] as Map)['clientRef']}',
              'full_name': '${(i['body'] as Map)['fullName'] ?? ''}',
              'code': '',
              'state': 'not_marked',
              'pending': true,
              '_requestRef': '${(i['body'] as Map)['clientRef']}',
              '_unsentWager': true,
            }
      ];

  static List<Map<String, dynamic>> items(Map j) =>
      [for (final e in (j['items'] as List? ?? const [])) if (e is Map) Map<String, dynamic>.from(e)];

  /// Pure: offline search by name / code / department.
  static List<Map<String, dynamic>> filter(List<Map<String, dynamic>> rows, String q) {
    final s = q.trim().toLowerCase();
    if (s.isEmpty) return rows;
    return rows.where((r) => '${r['full_name']} ${r['code']} ${r['department'] ?? ''}'.toLowerCase().contains(s)).toList();
  }

  /// Marks kept on the phone: personId/requestId → the latest kind ('in' | 'out').
  static Future<Map<String, String>> waitingMarks() async {
    final out = <String, String>{};
    for (final item in await WfFieldOps.queuedItems()) {
      if (item['kind'] != 'tk_marks') continue;
      final body = item['body'];
      if (body is! Map) continue;
      for (final m in (body['marks'] as List? ?? const [])) {
        if (m is! Map) continue;
        final id = '${m['personId'] ?? m['requestId'] ?? m['requestRef']}';
        out.putIfAbsent(id, () => '${m['kind']}');   // queuedItems is newest first
      }
    }
    return out;
  }

  /// Pure: the crew with marks still on the phone shown as their new state, marked `_waiting`.
  static List<Map<String, dynamic>> withWaiting(List<Map<String, dynamic>> rows, Map<String, String> waiting) => [
        for (final r in rows)
          if (waiting.containsKey('${r['id']}'))
            {...r, 'state': waiting['${r['id']}'] == 'out' ? 'out' : 'in', '_waiting': true}
          else
            r,
      ];

  /// Pure: who "Mark all present" marks in — people not marked yet (pending wagers too).
  static List<Map<String, dynamic>> notMarked(List<Map<String, dynamic>> rows) =>
      rows.where((r) => r['state'] == 'not_marked' && r['_waiting'] != true).toList();

  /// Pure (v10.10 run 1, T4): the state shown for a row — on an earlier day a person marked in and
  /// never marked out is "out_missing", not a green "In".
  static String shownState(Map row, {required bool isToday}) {
    final s = '${row['state'] ?? ''}';
    if (!isToday && s == 'in' && row['out_at'] == null) return 'out_missing';
    return s;
  }

  /// Pure (T3): time between in and out ("7h 30m"), '' when either is missing.
  static String hoursText(dynamic inAt, dynamic outAt) {
    final a = DateTime.tryParse('${inAt ?? ''}'), b = DateTime.tryParse('${outAt ?? ''}');
    if (a == null || b == null || b.isBefore(a)) return '';
    final m = b.difference(a).inMinutes;
    if (m < 1) return 'under 1m';
    final h = m ~/ 60, min = m % 60;
    return h == 0 ? '${min}m' : min == 0 ? '${h}h' : '${h}h ${min}m';
  }

  /// Pure (T6): the crew as it looks right after marks the server accepted (or kept on the phone),
  /// before the list is read again — no stale "Not marked" for 2–4 s.
  static List<Map<String, dynamic>> applyMarks(List<Map<String, dynamic>> rows, List<TkMark> marks, List<TkResult> results) {
    final ok = {for (final r in results) if (r.ok) r.clientRef: r};
    final byId = <String, TkMark>{for (final m in marks) if (ok.containsKey(m.clientRef)) m.person.id: m};
    return [
      for (final r in rows)
        if (byId['${r['id']}'] case final m?)
          {
            ...r,
            'state': m.kind == 'out' ? 'out' : 'in',
            if (m.kind == 'in') 'in_at': WfApi.utcIso(m.recordedAt),
            if (m.kind == 'in') 'out_at': null,
            if (m.kind == 'in') 'session_in_at': WfApi.utcIso(m.recordedAt),
            if (m.kind == 'in' && ok[m.clientRef]!.overtime) 'overtime': true,
            if (m.kind == 'in' && ok[m.clientRef]!.overtime) 'overtimeEndsAt': ok[m.clientRef]!.overtimeEndsAt,
            if (m.kind == 'out') 'overtime': false,
            if (m.kind == 'out') 'out_at': WfApi.utcIso(m.recordedAt),
            if (ok[m.clientRef]!.queued) '_waiting': true,
          }
        else
          r,
    ];
  }

  /// Pure: the actions allowed for a person in [state].
  static bool canMarkIn(String state) => state == 'not_marked' || state == 'out';
  static bool canMarkOut(String state) => state == 'in';

  // ── marks ────────────────────────────────────────────────────────────────

  /// Pure: [list] cut into pieces of at most [size].
  static List<List<T>> batches<T>(List<T> list, [int size = maxBatch]) =>
      [for (var i = 0; i < list.length; i += size) list.sublist(i, i + size > list.length ? list.length : i + size)];

  /// Pure: the request body and photo slots of one batch. With [groupPhoto] every mark carries the
  /// same photo (`photoFileId@*`); otherwise each mark gets its own (`photoFileId@i`).
  static (Map<String, dynamic>, List<(String, String, FoPhoto)>) batchBody(List<TkMark> marks,
      {FoPhoto? groupPhoto, double? lat, double? lng, double? accuracyM, bool mock = false, String? siteId,
      Map<String, dynamic>? evidence}) {
    final rows = <Map<String, dynamic>>[];
    final photos = <(String, String, FoPhoto)>[];
    for (var i = 0; i < marks.length; i++) {
      final m = marks[i];
      rows.add({
        'clientRef': m.clientRef,
        'recordedAt': WfApi.utcIso(m.recordedAt),
        if (m.person.requestRef != null) 'requestRef': m.person.requestRef
        else if (m.person.pending) 'requestId': m.person.id
        else 'personId': m.person.id,
        'kind': m.kind,
        if (lat != null && lng != null) 'lat': lat,
        if (lat != null && lng != null) 'lng': lng,
        // 16 Oct (TECNO): the server stores whole metres — "16.65999984741211" was refused
        if (accuracyM != null) 'accuracyM': accuracyM.round(),
        'mock': mock,
        if (siteId != null) 'siteId': siteId,
        if (evidence != null) 'evidence': evidence,   // v10.10 (week 2): trusted time of the tap
      });
      if (m.photo != null) photos.add(('tk_photo', 'photoFileId@$i', m.photo!));
    }
    if (groupPhoto != null) photos.add(('tk_photo', 'photoFileId@*', groupPhoto));
    return ({'clientRef': marks.first.clientRef, 'marks': rows, if (evidence != null) 'evidence': evidence}, photos);
  }

  /// Pure: the server's `results[]` mapped by clientRef.
  static Map<String, TkResult> mapResults(Map<String, dynamic>? answer) {
    final out = <String, TkResult>{};
    for (final r in (answer?['results'] as List? ?? const [])) {
      if (r is! Map) continue;
      final e = r['error'] is Map ? r['error'] as Map : null;
      out['${r['clientRef']}'] = TkResult('${r['clientRef']}',
          ok: r['ok'] == true, duplicate: r['duplicate'] == true,
          flags: [for (final f in (r['flags'] as List? ?? const [])) '$f'],
          code: e?['code']?.toString(), message: WfErrors.safeText(e?['message']?.toString()) ? e!['message'].toString() : null,   // owner (19 Oct, errors): plain only
          notCounted: r['status'] == 'not_counted', refusedCode: r['refused_code']?.toString(),
          geo: r['geo'] is Map ? r['geo'] as Map : e?['geo'] is Map ? e!['geo'] as Map : null,
          overtime: r['overtime'] == true, overtimeEndsAt: r['overtimeEndsAt']?.toString());
    }
    return out;
  }

  /// Plain words for the per-mark errors (§27.3).
  static String errorWords(String? code, String? raw) {
    final message = WfErrors.safeText(raw) ? raw : null;   // owner (19 Oct, errors): plain words only
    return switch (code) {
        'PHOTO_REQUIRED' => 'A photo is required',
        'NOT_YOUR_CREW' => 'Not in your crew on that day',
        'SELF' => 'You cannot mark yourself',
        'NOT_FOUND' => 'Person not found',
        'ALREADY_IN' => 'Already marked in',
        'NOT_IN' => 'Not marked in yet',
        'ON_LEAVE' => 'On leave today — not clocked in',   // round 5
        // Contract (15 Oct): about the crew member, never about you — the app keeps running
        'PERSON_INACTIVE' || 'EMPLOYEE_INACTIVE' => message ?? 'This person is not active',
        'PENDING_WAGER' => message ?? 'This person is still waiting for approval',
        'OUTSIDE_SITE' => 'You are outside the site',   // round 4
        'TIMEKEEPER_NOT_CLOCKED_IN' => kTkClockInFirst,   // round 7
        // audit 2 (overtime): after the shift / no shift today, and overtime is not allowed
        'OVERTIME_NOT_ALLOWED' => kTkOvertimeNotAllowed,
        'NO_SHIFT' => 'No shift today — overtime not allowed',
        'NOT_EMPLOYED' => 'Before this person’s joining date',   // prod 31 Oct
        'SITE_NOT_ASSIGNED' => 'Not one of your sites',   // server v1.13.2 (§27)
        // Work-Force (28 Oct, server 1.15.0): marks follow the clock-in window
        'CLOCKIN_NOT_OPEN' => 'Too early — the shift is not open for marking yet',
        'CLOCKIN_CLOSED' => 'Too late — marking in closed after the shift started',

        _ => message ?? 'Not accepted',
      };
  }

  /// Round 4: a mark kept but not counted (`status: 'not_counted'`, `refused_code`).
  static String notCountedWords(String? refusedCode) => refusedCode == 'ON_LEAVE' || refusedCode == 'TIMEKEEPER_NOT_CLOCKED_IN' ||
          refusedCode == 'OVERTIME_NOT_ALLOWED' || refusedCode == 'NO_SHIFT' || refusedCode == 'NOT_EMPLOYED' ||
          refusedCode == 'CLOCKIN_NOT_OPEN' || refusedCode == 'CLOCKIN_CLOSED'
      ? errorWords(refusedCode, null)   // round 5: "On leave today — not clocked in"
      : 'Saved but not counted: ${errorWords(refusedCode, refusedCode?.toLowerCase().replaceAll('_', ' '))}';

  /// Plain words for the stored flags.
  static String flagWords(String f) => switch (f) {
        'outside_site' => 'Outside the site',
        'out_outside_fence' => 'Clocked out outside the allowed location',   // round 6
        'mock' => 'Fake GPS',
        'offline' => 'Made offline',
        'photo_reused' => 'Photo used before',
        'backdated' => 'Backdated',
        'future_time' => 'Time in the future',
        'state_conflict' => 'HR to check',
        _ => f,
      };

  /// Sends [marks] (in batches ≤ 200) or keeps them on the phone. One result per mark.
  static Future<List<TkResult>> mark(List<TkMark> marks,
      {FoPhoto? groupPhoto, double? lat, double? lng, double? accuracyM, bool mock = false, String? siteId}) async {
    if (marks.isEmpty) return const [];
    await _rememberNames(marks);
    final evidence = await WfEvidence.capture();   // v10.10 (week 2): when the marks were made
    final out = <TkResult>[];
    for (final b in batches(marks)) {
      final (body, photos) = batchBody(b, groupPhoto: groupPhoto, lat: lat, lng: lng, accuracyM: accuracyM, mock: mock, siteId: siteId,
          evidence: evidence);
      // a mark of a wager still on the phone waits behind its request (§27.3 requestRef)
      final label = b.length == 1 ? 'Mark ${b.first.kind} for ${b.first.person.name}' : '${b.length} marks';
      final FoResult r;
      try {
        r = await WfFieldOps.submitQueued('tk_marks', '/timekeeper/marks', body, photos,
            label: label, afterQueued: b.any((m) => m.person.requestRef != null));
      } on WfApiError catch (e) {
        if (const {'GEOFENCE_REFUSED', 'TIMEKEEPER_NOT_CLOCKED_IN', 'OVERTIME_NOT_ALLOWED', 'NO_SHIFT', 'NOT_EMPLOYED'}.contains(e.code)) {   // whole request refused (409)
          final geo = e.data?['geo'] is Map ? e.data!['geo'] as Map : null;
          out.addAll([for (final m in b) TkResult(m.clientRef, code: e.code, message: errorWords(e.code, null), geo: geo)]);
          continue;
        }
        if (!isServerError(e.code, e.status)) rethrow;
        // round 6: the server could not save — kept on the phone and sent again (not dropped)
        await WfFieldOps.submitQueued('tk_marks', '/timekeeper/marks', body, photos, label: label, afterQueued: true);
        out.addAll([for (final m in b) TkResult(m.clientRef, ok: true, queued: true, code: 'SERVER_ERROR', message: WfErrors.text(e))]);   // owner (19 Oct, errors): mapper words
        continue;
      }
      if (r.queued) {
        out.addAll([for (final m in b) TkResult(m.clientRef, ok: true, queued: true)]);
      } else {
        final res = mapResults(r.answer);
        // round 6: marks the server could not save (SERVER_ERROR) go back in the queue, same clientRefs
        final retry = [for (final m in b) if (isServerError(res[m.clientRef]?.code, 0)) m];
        if (retry.isNotEmpty) {
          final (rb, rp) = batchBody(retry, groupPhoto: groupPhoto, lat: lat, lng: lng, accuracyM: accuracyM, mock: mock, siteId: siteId,
              evidence: evidence);
          await WfFieldOps.submitQueued('tk_marks', '/timekeeper/marks', rb, rp, label: label, afterQueued: true);
        }
        out.addAll([
          for (final m in b)
            if (retry.contains(m))
              TkResult(m.clientRef, ok: true, queued: true, code: 'SERVER_ERROR', message: res[m.clientRef]?.message)
            else
              res[m.clientRef] ?? TkResult(m.clientRef, message: 'No answer for this mark'),
        ]);
      }
    }
    return out;
  }

  static Future<void> _rememberNames(List<TkMark> marks) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final m = Map<String, dynamic>.from(jsonDecode(prefs.getString(_kNames) ?? '{}') as Map);
      for (final x in marks) { m[x.clientRef] = x.person.name; }
      while (m.length > 1000) { m.remove(m.keys.first); }
      await prefs.setString(_kNames, jsonEncode(m));
    } catch (_) {}
  }

  // ── wagers, leave, termination ───────────────────────────────────────────

  /// §27.4: a new wager, pending until HR approves. Online refusals (409 DUPLICATE_ID with
  /// `existing`, 409 SEAT_LIMIT (was WAGER_LIMIT), 400 with a field) are thrown as WfApiError.
  static Future<FoResult> addWager(Map<String, dynamic> body, {required FoPhoto photo, FoPhoto? idFront, FoPhoto? idBack}) =>
      WfFieldOps.submitQueued('tk_wager', '/timekeeper/wagers', body, [
        ('tk_photo', 'photoFileId', photo),
        if (idFront != null) ('tk_photo', 'cnicFrontFileId', idFront),
        if (idBack != null) ('tk_photo', 'cnicBackFileId', idBack),
      ], label: 'New wager ${body['fullName']}');

  /// §27.4: {counts{pending, approved, rejected}, items[{id, code, client_ref, full_name, cnic, phone,
  /// pay_basis, rate, status, employee_code, reason, decided_at, decided_by_label, recorded_at,
  /// created_at, photo_url}]} — newest first, last 90 days.
  static Future<Map<String, dynamic>> requests({String? status}) async => _read(() async =>
      WfFieldOps.decode(await WfApi.get('/timekeeper/wagers/requests${status == null ? '' : '?status=$status'}'), module: 'Timekeeper'));

  /// Pure: local unsent requests not already on the server (matched by client_ref).
  static List<Map<String, dynamic>> unsentRequests(List<Map<String, dynamic>> local, List<Map<String, dynamic>> server) {
    final onServer = {for (final s in server) '${s['client_ref']}'};
    return local.where((l) => !onServer.contains('${l['clientRef']}')).toList();
  }

  /// {types[{id, name, balance, halfDayAllowed}], items[…]} for one person; the last answer is
  /// kept per person so the leave form works offline.
  static Future<Map<String, dynamic>> leaveInfo(String personId) async {
    final prefs = await SharedPreferences.getInstance();
    final k = 'wf_tk_leave_$personId';
    try {
      final j = await _read(() async =>
          WfFieldOps.decode(await WfApi.get('/timekeeper/leave?personId=${Uri.encodeQueryComponent(personId)}'), module: 'Timekeeper'));
      await prefs.setString(k, jsonEncode(j));
      return j;
    } on Object catch (e) {
      if (!WfFieldOps.isOffline(e)) rethrow;   // audit 16 Oct: timeouts too
      final raw = prefs.getString(k);
      if (raw == null) rethrow;
      return Map<String, dynamic>.from(jsonDecode(raw) as Map)..['_cached'] = true;
    }
  }

  static Future<FoResult> leave(Map<String, dynamic> body, String personName) async {
    final r = await WfFieldOps.submitQueued('tk_leave', '/timekeeper/leave', body, const [], label: 'Leave for $personName');
    await _rememberRequest(sentRequest('leave', body, personName, r));
    return r;
  }

  static Future<FoResult> terminate(Map<String, dynamic> body, String personName) async {
    final r = await WfFieldOps.submitQueued('tk_term', '/timekeeper/terminations', body, const [], label: 'Termination of $personName');
    await _rememberRequest(sentRequest('termination', body, personName, r));
    await _addTermPending('${body['personId']}', '${body['clientRef']}');   // Timekeeper review (16 Oct)
    return r;
  }

  // ── v10.11 (run 1 T5/T8): the server's list of the leave / termination requests I raised ──

  /// GET /timekeeper/requests?kind=leave|termination&status= → {kind, counts, items}. Leave items:
  /// id, code, client_ref, person_id/code/name, type, from, to, day_part, days, reason, status
  /// pending|approved|rejected|cancelled, decided_at, decided_by_label, decision_note, cancelled_at,
  /// cancel_reason, created_at. Termination items: the person fields, last_working_day, reason,
  /// status pending|confirmed|rejected, the decision fields, recorded_at, created_at.
  /// Round 4: [from] / [to] narrow the list on the server (older servers ignore them).
  static Future<Map<String, dynamic>> crewRequests(String kind, {String? status, DateTime? from, DateTime? to}) async => _read(() async =>
      WfFieldOps.decode(await WfApi.get('/timekeeper/requests?kind=$kind${status == null ? '' : '&status=$status'}'
          '${from == null ? '' : '&from=${day(from)}'}${to == null ? '' : '&to=${day(to)}'}'), module: 'Timekeeper'));

  /// Pure (audit 2): a request status as the app's word — the server answers a new leave request
  /// with 'submitted' and a new termination with 'requested'; both are still waiting ('pending').
  static String requestStatus(dynamic s) {
    final v = '${s ?? 'pending'}';
    return v == 'submitted' || v == 'requested' ? 'pending' : v;
  }

  /// Pure (v10.11 (run 1 T5)): the status chips of [kind] — (status, label).
  static List<(String, String)> requestStatuses(String kind) => kind == 'termination'
      ? const [('pending', 'Pending'), ('confirmed', 'Confirmed'), ('rejected', 'Rejected')]
      : const [('pending', 'Pending'), ('approved', 'Approved'), ('rejected', 'Rejected'), ('cancelled', 'Cancelled')];

  /// Pure (v10.11 (run 1 T5)): requests of [kind] still in the phone's queue ("waiting") and not in
  /// [server] yet (matched by client_ref / code).
  static List<Map<String, dynamic>> unlistedSent(List<Map<String, dynamic>> sent, List<Map<String, dynamic>> server, String kind) {
    final refs = {for (final s in server) '${s['client_ref']}'};
    final codes = {for (final s in server) if (s['code'] != null) '${s['code']}'};
    return [
      for (final e in sent)
        if (e['kind'] == kind && e['status'] == 'waiting' && !refs.contains('${e['clientRef']}') && !(e['code'] != null && codes.contains('${e['code']}'))) e
    ];
  }

  // ── v10.10 (run 1, T5 / T8): leave and termination requests made for my crew ──
  // GET /timekeeper/requests now lists them; the phone also keeps what it sent (90 days) so a request
  // not yet on the server (queued) still shows — merged with unlistedSent.
  // so My requests and the crew rows can show them. Leave statuses are refreshed from
  // GET /timekeeper/leave?personId= (its items carry code + status).

  static const String _kSent = 'wf_tk_sent_requests';

  /// Pure: the record kept for a request just sent (or kept on the phone).
  static Map<String, dynamic> sentRequest(String kind, Map<String, dynamic> body, String personName, FoResult r, {DateTime? now}) => {
        'kind': kind,
        'clientRef': '${body['clientRef']}',
        'personId': '${body['personId']}',
        'personName': personName,
        if (body['from'] != null) 'from': body['from'],
        if (body['to'] != null) 'to': body['to'],
        if (body['halfDay'] != null) 'halfDay': body['halfDay'],
        if (body['lastWorkingDay'] != null) 'lastWorkingDay': body['lastWorkingDay'],
        if (r.answer?['code'] != null) 'code': '${r.answer!['code']}',
        if (r.answer?['id'] != null) 'id': '${r.answer!['id']}',
        'status': r.queued ? 'waiting' : requestStatus(r.answer?['status']),
        'at': WfApi.utcIso(now ?? DateTime.now()),
      };

  static Future<void> _rememberRequest(Map<String, dynamic> rec) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final l = _decodeList(prefs.getString(_kSent));
      l.removeWhere((e) => e['clientRef'] == rec['clientRef']);
      l.insert(0, rec);
      await prefs.setString(_kSent, jsonEncode(keepRecent(l, DateTime.now())));
    } catch (_) {}
  }

  static List<Map<String, dynamic>> _decodeList(String? raw) {
    if (raw == null) return [];
    try {
      return [for (final e in jsonDecode(raw) as List) if (e is Map) Map<String, dynamic>.from(e)];
    } catch (_) {
      return [];
    }
  }

  /// Pure: at most 200 records of the last 90 days, newest first.
  static List<Map<String, dynamic>> keepRecent(List<Map<String, dynamic>> l, DateTime now) {
    final cut = now.subtract(const Duration(days: 90));
    final out = [for (final e in l) if ((DateTime.tryParse('${e['at']}') ?? now).isAfter(cut)) e];
    out.sort((a, b) => '${b['at']}'.compareTo('${a['at']}'));
    return out.take(200).toList();
  }

  /// The leave / termination requests sent from this phone, newest first; ones still in the queue
  /// say "waiting"; sent ones keep the last status seen.
  static Future<List<Map<String, dynamic>>> sentRequests() async {
    final l = _decodeList((await SharedPreferences.getInstance()).getString(_kSent));
    final queued = {
      for (final q in await WfFieldOps.queuedItems())
        if ((q['kind'] == 'tk_leave' || q['kind'] == 'tk_term') && q['body'] is Map) '${(q['body'] as Map)['clientRef']}',
    };
    return [for (final e in l) {...e, if (queued.contains(e['clientRef'])) 'status': 'waiting' else if (e['status'] == 'waiting') 'status': 'pending'}];
  }

  /// Reads the leave statuses of the people in [sent] (online; errors are skipped) and keeps them.
  static Future<List<Map<String, dynamic>>> refreshLeaveStatuses(List<Map<String, dynamic>> sent) async {
    var out = sent;
    final people = {for (final e in sent) if (e['kind'] == 'leave' && e['status'] != 'waiting') '${e['personId']}'}.take(20);
    for (final id in people) {
      try {
        final info = await leaveInfo(id);
        if (info['_cached'] == true) continue;
        out = mergeLeaveStatus(out, id, [for (final i in (info['items'] as List? ?? const [])) if (i is Map) i]);
      } catch (_) {}
    }
    try {
      await (await SharedPreferences.getInstance()).setString(_kSent, jsonEncode(out));
    } catch (_) {}
    return out;
  }

  /// Pure: [sent] with the status of person [personId]'s leave requests taken from the server's
  /// [items] (matched by code, else client_ref, else the same dates).
  static List<Map<String, dynamic>> mergeLeaveStatus(List<Map<String, dynamic>> sent, String personId, List<Map> items) => [
        for (final e in sent)
          if (e['kind'] == 'leave' && '${e['personId']}' == personId && e['status'] != 'waiting')
            () {
              final hit = items.cast<Map?>().firstWhere(
                  (i) => (e['code'] != null && '${i!['code']}' == '${e['code']}') ||
                      (i!['client_ref'] != null && '${i['client_ref']}' == '${e['clientRef']}') ||
                      (e['code'] == null && '${i['from']}'.startsWith('${e['from']}') && '${i['to']}'.startsWith('${e['to']}')),
                  orElse: () => null);
              return hit == null ? e : {...e, 'status': requestStatus(hit['status'] ?? e['status']), if (hit['code'] != null) 'code': '${hit['code']}',
                if ('${hit['decision_note'] ?? ''}'.isNotEmpty) 'note': '${hit['decision_note']}'};
            }()
          else
            e,
      ];

  // v10.12 (P1 timekeeper): the crew-row markers come from the server's pending requests
  // (GET /timekeeper/requests?status=pending), plus the phone's requests still waiting to send.
  // Offline / on error, the phone's own copy is used as before.

  /// Pure: the server's pending [leave] / [term] items as crew-row records (the shape
  /// [openRequestFor] reads), plus the [sent] ones still waiting in the queue and not listed yet.
  static List<Map<String, dynamic>> crewRowRequests(List<Map<String, dynamic>> leave, List<Map<String, dynamic>> term,
      List<Map<String, dynamic>> sent) {
    Map<String, dynamic> row(String kind, Map<String, dynamic> i) => {
          'kind': kind,
          'personId': '${i['person_id'] ?? ''}',
          'status': 'pending',
          if (i['from'] != null) 'from': '${i['from']}'.length >= 10 ? '${i['from']}'.substring(0, 10) : '${i['from']}',
          if (i['to'] != null) 'to': '${i['to']}'.length >= 10 ? '${i['to']}'.substring(0, 10) : '${i['to']}',
          if (i['code'] != null) 'code': '${i['code']}',
          if (i['client_ref'] != null) 'clientRef': '${i['client_ref']}',
        };
    bool pending(Map i) => requestStatus(i['status']) == 'pending';
    return [
      for (final i in leave) if (pending(i)) row('leave', i),
      for (final i in term) if (pending(i)) row('termination', i),
      ...unlistedSent(sent, leave, 'leave'),
      ...unlistedSent(sent, term, 'termination'),
    ];
  }

  /// The open requests for the crew rows: from the server, else (offline / error) the phone's copy.
  static Future<List<Map<String, dynamic>>> crewOpenRequests() async {
    final sent = await sentRequests();
    try {
      List<Map<String, dynamic>> items(Map m) => [for (final i in (m['items'] as List? ?? const [])) if (i is Map) Map<String, dynamic>.from(i)];
      final r = await Future.wait([crewRequests('leave', status: 'pending'), crewRequests('termination', status: 'pending')]);
      return crewRowRequests(items(r[0]), items(r[1]), sent);
    } catch (_) {
      return sent;
    }
  }

  /// Pure (T8): the open request shown on a crew row: 'leave' (a pending leave that has not ended
  /// before [today]), 'termination' (pending), or null.
  static String? openRequestFor(List<Map<String, dynamic>> sent, String personId, DateTime today) {
    final t = day(today);
    bool open(Map e) => requestStatus(e['status']) == 'pending' || e['status'] == 'waiting';
    for (final e in sent) {
      if ('${e['personId']}' != personId || !open(e)) continue;
      if (e['kind'] == 'termination') return 'termination';
      if (e['kind'] == 'leave' && '${e['to'] ?? e['from'] ?? t}'.compareTo(t) >= 0) return 'leave';
    }
    return null;
  }

  // ── Timekeeper review (16 Oct): crew sections, attendance actions, terminations pending ──

  /// Pure: approved people only — no wager request still waiting for HR, none added on this phone
  /// and not sent yet.
  static List<Map<String, dynamic>> approved(List<Map<String, dynamic>> rows) =>
      rows.where((r) => r['pending'] != true && r['_unsentWager'] != true).toList();

  /// Pure: a wager, not an employee — `person_type` ('employee' | 'wager'), else the older
  /// `is_wager` boolean.
  static bool isWager(Map r) {
    final t = '${r['person_type'] ?? ''}';
    if (t == 'wager' || t == 'employee') return t == 'wager';
    return r['is_wager'] == true;
  }

  /// Pure: the action Attendance offers a row now — 'in' (not in yet, or out again), 'out' (in), or
  /// null (on leave, a mark still waiting to send). Same rules as [canMarkIn] / [canMarkOut].
  static String? attendanceAction(Map r) {
    if (r['_waiting'] == true) return null;
    final s = '${r['state'] ?? ''}';
    if (canMarkOut(s)) return 'out';
    if (canMarkIn(s)) return 'in';
    return null;
  }

  static const String _kTermPending = 'wf_tk_term_pending';   // personId → clientRef

  static Future<Map<String, String>> _termPending() async {
    try {
      final raw = (await SharedPreferences.getInstance()).getString(_kTermPending);
      return raw == null ? {} : {for (final e in (jsonDecode(raw) as Map).entries) '${e.key}': '${e.value}'};
    } catch (_) {
      return {};
    }
  }

  static Future<void> _saveTermPending(Map<String, String> m) async {
    try { await (await SharedPreferences.getInstance()).setString(_kTermPending, jsonEncode(m)); } catch (_) {}
  }

  static Future<void> _addTermPending(String personId, String clientRef) async {
    if (personId.isEmpty || personId == 'null') return;
    await _saveTermPending({...await _termPending(), personId: clientRef});
  }

  /// Pure: [local] without the people whose termination HR rejected. The server item is matched by
  /// client_ref, else the newest item for the same person (items come newest first).
  static Map<String, String> pruneTermPending(Map<String, String> local, List<Map> items) => {
        for (final e in local.entries)
          if ((items.where((i) => '${i['client_ref']}' == e.value).firstOrNull ??
                      items.where((i) => '${i['person_id']}' == e.key).firstOrNull)?['status'] != 'rejected')
            e.key: e.value,
      };

  /// Pure: the people Attendance leaves out — a termination asked on this phone, or pending /
  /// confirmed on the server.
  static Set<String> terminatedIds(Map<String, String> local, List<Map> items) => {
        ...local.keys,
        for (final i in items)
          if (requestStatus(i['status']) == 'pending' || i['status'] == 'confirmed') '${i['person_id']}',
      };

  /// Pure (part 2): is [row] left out of Attendance / Terminate? The crew row's `termination`
  /// ('pending' | null) wins once the server sends it; a request still in the phone's queue
  /// ([queuedRefs]) is not on the server yet, so the phone's mark counts until it is sent.
  /// [serverIds] are the pending / confirmed ones from the requests list ([terminatedIds]).
  static bool terminationHidden(Map row, Map<String, String> local, Set<String> queuedRefs, Set<String> serverIds) {
    final id = '${row['id']}';
    if (requestStatus(row['termination'] ?? 'none') == 'pending' || serverIds.contains(id)) return true;
    final ref = local[id];
    if (ref == null) return false;
    return !row.containsKey('termination') || queuedRefs.contains(ref);
  }

  /// The termination requests I raised (server list, [] when it cannot be read), and a test for
  /// the crew rows to leave out of Attendance / Terminate. A rejection clears the phone's mark.
  static Future<(List<Map<String, dynamic>>, bool Function(Map))> terminations() async {
    var local = await _termPending();
    List<Map<String, dynamic>> items = const [];
    try {
      final r = await crewRequests('termination');
      items = [for (final i in (r['items'] as List? ?? const [])) if (i is Map) Map<String, dynamic>.from(i)];
      final kept = pruneTermPending(local, items);
      if (kept.length != local.length) await _saveTermPending(kept);
      local = kept;
    } catch (_) {}
    final queued = {
      for (final q in await WfFieldOps.queuedItems())
        if (q['kind'] == 'tk_term' && q['body'] is Map) '${(q['body'] as Map)['clientRef']}',
    };
    final server = terminatedIds(const {}, items);
    return (items, (Map row) => terminationHidden(row, local, queued, server));
  }

  // ── Timekeeper review part 2 (16 Oct): attendance report and wager pay ──

  /// Pure: the report's default range — the 1st of this month to today.
  static (DateTime, DateTime) reportDefaultRange(DateTime now) =>
      (DateTime(now.year, now.month, 1), DateTime(now.year, now.month, now.day));

  /// Pure (26 Oct, stale-data audit): a default range set on [setOn] that the user did not change
  /// ([picked] false) moves on with the day — the new default for [now]; null = keep the range.
  static (DateTime, DateTime)? reportRangeRoll(DateTime setOn, DateTime now, {required bool picked}) =>
      picked || day(setOn) == day(now) ? null : reportDefaultRange(now);

  static const int reportMaxDays = 62;

  /// Pure: why [from]–[to] cannot be asked for (null = fine): order, and at most 62 days.
  static String? reportRangeError(DateTime from, DateTime to) {
    final a = DateTime(from.year, from.month, from.day), b = DateTime(to.year, to.month, to.day);
    if (b.isBefore(a)) return 'The last day cannot be before the first day.';
    if (b.difference(a).inDays + 1 > reportMaxDays) return 'Choose at most $reportMaxDays days.';
    return null;
  }

  /// GET /timekeeper/attendance?from&to → {from, to, people[{id, code, full_name, is_wager,
  /// department, days[{date, status, leave, holiday, sessions[{in, out, inLocal, outLocal, minutes,
  /// offlineIn, offlineOut}], sessionCount, totalMinutes, missingIn, missingOut}], totals{days,
  /// present, leave, minutes, sessions, missing}}]}.
  static Future<Map<String, dynamic>> attendance(DateTime from, DateTime to) async => _read(() async =>
      WfFieldOps.decode(await WfApi.get('/timekeeper/attendance?from=${day(from)}&to=${day(to)}'), module: 'Timekeeper'));

  static List<Map<String, dynamic>> _maps(dynamic l) => [for (final e in (l as List? ?? const [])) if (e is Map) Map<String, dynamic>.from(e)];

  /// Pure: the report's people, and a person's days / a day's sessions.
  static List<Map<String, dynamic>> reportPeople(Map j) => _maps(j['people']);
  static List<Map<String, dynamic>> reportDays(Map person) => _maps(person['days']);
  static List<Map<String, dynamic>> reportSessions(Map d) => _maps(d['sessions']);

  /// Pure: a day with an in or an out missing (shown in red).
  static bool dayMissing(Map d) => d['missingIn'] == true || d['missingOut'] == true ||
      reportSessions(d).any((s) => s['in'] == null || s['out'] == null);

  /// Pure: a session made offline (either end).
  static bool sessionOffline(Map s) => s['offlineIn'] == true || s['offlineOut'] == true;

  /// Pure: minutes as "7h 30m" ('0m' for none).
  static String minutesText(dynamic m) {
    final n = (m is num ? m : num.tryParse('${m ?? ''}') ?? 0).toInt();
    final h = n ~/ 60, min = n % 60;
    return h == 0 ? '${min}m' : min == 0 ? '${h}h' : '${h}h ${min}m';
  }

  /// GET /timekeeper/pay → the pay lines of my wagers [{line_id, run_id, run_code, period_from,
  /// period_to, run_status, person_id, code, full_name, net, currency, paid_on, method, source, paid_by}].
  static Future<List<Map<String, dynamic>>> pay() async => _read(() async {
        final j = WfFieldOps.decode(await WfApi.get('/timekeeper/pay'), module: 'Timekeeper');
        return payLines(j);
      });

  /// Pure (audit 2): the pay lines — the server sends a bare array (decode wraps it as `items`);
  /// older `{lines}` is still read. Lines without a `line_id` cannot be handed over and are dropped.
  static List<Map<String, dynamic>> payLines(Map j) =>
      [for (final l in _maps(j['items'] ?? j['lines'])) if ('${l['line_id'] ?? ''}'.isNotEmpty) l];

  /// Pure: the lines grouped by pay run, in the order the runs first appear.
  static List<(Map<String, dynamic>, List<Map<String, dynamic>>)> payByRun(List<Map<String, dynamic>> lines) {
    final runs = <String, (Map<String, dynamic>, List<Map<String, dynamic>>)>{};
    for (final l in lines) {
      runs.putIfAbsent('${l['run_id']}', () => (l, <Map<String, dynamic>>[])).$2.add(l);
    }
    return runs.values.toList();
  }

  /// Pure: a line not paid yet (offers "Cash handed over").
  static bool payUnpaid(Map l) => l['paid_on'] == null || '${l['paid_on']}'.isEmpty;

  /// POST /timekeeper/pay/:lineId/handed-over {paidOn, photoFileId?} → {ok, runPaid, left}. Online
  /// only (money); the receipt photo is optional and goes up first as a tk_photo file.
  static Future<Map<String, dynamic>> handedOver(String lineId, DateTime paidOn, {FoPhoto? photo}) async {
    String? fileId;
    if (photo != null) {
      fileId = await WfApi.uploadFile(photo.bytes, kind: 'tk_photo', seed: 'pay|$lineId|${photo.at.microsecondsSinceEpoch}',
          at: photo.at, lat: photo.lat, lng: photo.lng);
      if (fileId == null) throw const WfApiError(409, 'STORAGE_FULL', 'Your company’s storage is full. Please tell your HR.');
    }
    // Phase 1 (17 Oct audit): one clientRef per pay line, the same on every try (the server
    // ignores unknown keys today; a second POST of the same hand-over can then be told apart).
    return WfFieldOps.decode(await WfApi.post('/timekeeper/pay/${Uri.encodeComponent(lineId)}/handed-over',
        {'paidOn': day(paidOn), 'clientRef': WfApi.ref('tk_pay|$lineId'), if (fileId != null) 'photoFileId': fileId}), module: 'Timekeeper');
  }

  /// Plain words for the pay refusals (409).
  static String payErrorWords(String? code, String? message) => switch (code) {   // owner (19 Oct, errors): pass mapper text
        'ALREADY_PAID' => 'This pay was already handed over.',
        'NOT_APPROVED' => 'This pay run is not approved yet.',
        'NOTHING_TO_PAY' => 'There is nothing to pay on this line.',
        _ => message ?? 'Not accepted',
      };

  // ── Timekeeper UI round 3 (16 Oct): tabs, search, live timer, reasons, leave report ──

  /// Pure: the rows of a tab — 'all', 'wager' or 'employee' ([isWager]).
  static List<Map<String, dynamic>> byTab(List<Map<String, dynamic>> rows, String tab) => tab == 'all'
      ? rows
      : rows.where((r) => isWager(r) == (tab == 'wager')).toList();

  /// Pure: search by name, ID (code) or father name.
  static List<Map<String, dynamic>> search(List<Map<String, dynamic>> rows, String q) {
    final s = q.trim().toLowerCase();
    if (s.isEmpty) return rows;
    return rows.where((r) => '${r['full_name'] ?? ''} ${r['code'] ?? ''} ${r['father_name'] ?? ''} ${r['phone'] ?? ''} ${r['designation'] ?? ''}'
        .toLowerCase().contains(s)).toList();
  }

  /// Pure: the live badge since [inAt] — "HH:MM:SS" ('' when not parseable; never negative).
  static String timerText(dynamic inAt, DateTime now) {
    final a = DateTime.tryParse('${inAt ?? ''}');
    if (a == null) return '';
    var d = now.difference(a);
    if (d.isNegative) d = Duration.zero;
    String two(int n) => n.toString().padLeft(2, '0');
    return '${two(d.inHours)}:${two(d.inMinutes % 60)}:${two(d.inSeconds % 60)}';
  }

  /// The termination reasons (label, reasonCode) — round 4: the server's codes (HEALTH).
  /// MOBILE_API §27.8 (Work-Force 28 Oct): the fixed list, kept in the app (no /config key).
  static const List<(String, String)> termReasons = [
    ('Misconduct', 'MISCONDUCT'),
    ('Poor performance', 'POOR_PERFORMANCE'),
    ('Contract ended', 'CONTRACT_ENDED'),
    ('Redundancy', 'REDUNDANCY'),
    ('Resignation', 'RESIGNATION'),
    ('Health issues', 'HEALTH'),
    ('Absconding', 'ABSCONDING'),
    ('Other', 'OTHER'),
  ];

  /// Pure (26 Oct, stale-data audit): the company's termination reasons from home
  /// `lists.terminationReasons` (or `lists.termReasons`) — items {code|reasonCode|value,
  /// label|name} or plain labels — else [termReasons]. 'Other' is always offered (its remarks rule).
  static List<(String, String)> termReasonsOf(Map? home) {
    final lists = home?['lists'];
    final raw = lists is Map ? (lists['terminationReasons'] ?? lists['termReasons']) : null;
    if (raw is! List) return termReasons;
    final out = <(String, String)>[];
    for (final e in raw) {
      String label, code;
      if (e is Map) {
        label = '${e['label'] ?? e['name'] ?? ''}'.trim();
        code = '${e['code'] ?? e['reasonCode'] ?? e['value'] ?? ''}'.trim();
      } else {
        label = '${e ?? ''}'.trim();
        code = '';
      }
      if (code.isEmpty) code = label.toUpperCase().replaceAll(RegExp(r'[^A-Z0-9]+'), '_').replaceAll(RegExp(r'^_+|_+$'), '');
      if (label.isEmpty) label = termReasons.where((r) => r.$2 == code).firstOrNull?.$1 ?? '';
      if (label.isEmpty || code.isEmpty || out.any((r) => r.$1 == label)) continue;
      out.add((label, code));
    }
    if (out.isEmpty) return termReasons;
    if (!out.any((r) => r.$2 == 'OTHER')) out.add(('Other', 'OTHER'));
    return out;
  }

  /// Pure: the reasonCode of a reason label ('OTHER' when unknown). [reasons]: [termReasonsOf].
  static String reasonCode(String label, [List<(String, String)> reasons = termReasons]) =>
      reasons.firstWhere((r) => r.$1 == label, orElse: () => ('Other', 'OTHER')).$2;

  /// Pure: the label of a server `reason_code` (null when none / unknown).
  static String? reasonLabel(dynamic code, [List<(String, String)> reasons = termReasons]) {
    final c = '${code ?? ''}';
    return reasons.where((r) => r.$2 == c).firstOrNull?.$1 ?? termReasons.where((r) => r.$2 == c).firstOrNull?.$1;
  }

  /// Pure (round 4): the `reason` text sent — the remarks only; the label when they are empty
  /// (older servers still get text).
  static String reasonText(String label, String remarks) => remarks.trim().isEmpty ? label : remarks.trim();

  /// Pure (round 4): remarks are required only for Other (at least 3 characters).
  static String? remarksError(String code, String remarks) =>
      code == 'OTHER' && remarks.trim().length < 3 ? 'Write the remarks (at least 3 characters).' : null;

  // ── round 4: per-person photo rules, site fence, the person's profile ──

  /// Pure: does [row]'s mark of [kind] need a photo? `photo_required_in` / `photo_required_out` on
  /// the crew row override [rules] for that person.
  static bool photoNeeded(TkRules rules, Map row, String kind) {
    if (rules.photoExempt) return false;   // Work-Force (28 Oct): photo optional for every mark
    final v = row[kind == 'in' ? 'photo_required_in' : 'photo_required_out'];
    return v is bool ? v : rules.photoFor(kind);
  }

  /// Pure: [row] (the crew row) with the profile [p] from GET /timekeeper/people/:id on top —
  /// identity fields, shift {name, summary} as `shift_name` / `shift_summary`, and (when [today])
  /// today's state / in / out ('leave' is the crew list's 'on_leave'). Absent fields are kept.
  static Map<String, dynamic> profileRow(Map<String, dynamic> row, Map<String, dynamic>? p, {bool today = true}) {
    if (p == null) return row;
    final out = {...row};
    for (final k in ['code', 'full_name', 'father_name', 'phone', 'person_type', 'department', 'designation', 'photo_url']) {
      if (p[k] != null && '${p[k]}'.trim().isNotEmpty) out[k] = p[k];
    }
    final sh = p['shift'];
    if (sh is Map) {
      if (sh['name'] != null) out['shift_name'] = sh['name'];
      if (sh['summary'] != null) out['shift_summary'] = sh['summary'];
    }
    final t = p['today'];
    if (today && t is Map) {
      final st = '${t['state'] ?? ''}';
      if (st.isNotEmpty) out['state'] = st == 'leave' ? 'on_leave' : st;
      out['in_at'] = t['in_at'];
      out['out_at'] = t['out_at'];
      if (t.containsKey('session_in_at')) out['session_in_at'] = t['session_in_at'];   // round 5
      if (t['sessions'] is List) out['sessions_today'] = t['sessions'];
    }
    return out;
  }

  /// Pure: the profile's `recent` [{date, status, minutes}] as report days, newest first.
  static List<Map<String, dynamic>> recentDays(Map<String, dynamic>? p) {
    final l = [for (final e in _maps(p?['recent'])) {'date': e['date'], 'status': e['status'], 'totalMinutes': e['minutes'] ?? 0}];
    l.sort((a, b) => '${b['date']}'.compareTo('${a['date']}'));
    return l;
  }

  /// GET /timekeeper/people/:id → {id, code, full_name, father_name, phone, person_type, department,
  /// designation, shift{name, summary}|null, photo_url, today{state, in_at, out_at}, recent[{date,
  /// status, minutes}]}. null on 404 / an older server (the caller falls back to the crew row).
  static Future<Map<String, dynamic>?> person(String id) async {
    try {
      return await _read(() async =>
          WfFieldOps.decode(await WfApi.get('/timekeeper/people/${Uri.encodeComponent(id)}'), module: 'Timekeeper'));
    } on WfApiError catch (e) {
      if (e.status == 404 || e.status == 405 || e.status == 501) return null;
      rethrow;
    }
  }

  /// Pure: leave requests that overlap [from]–[to] (by `from` / `to`, dates only), on a tab
  /// ('all' | 'wager' | 'employee'; [wagerIds] are the crew's wagers by person id).
  static List<Map<String, dynamic>> leaveReport(List<Map<String, dynamic>> items, DateTime from, DateTime to,
      {String tab = 'all', Set<String> wagerIds = const {}}) {
    final f = day(from), t = day(to);
    String d10(dynamic v) { final x = '${v ?? ''}'; return x.length >= 10 ? x.substring(0, 10) : x; }
    return items.where((i) {
      final a = d10(i['from']), b = d10(i['to'] ?? i['from']);
      if (a.isEmpty || a.compareTo(t) > 0 || b.compareTo(f) < 0) return false;
      if (tab == 'all') return true;
      final w = i.containsKey('is_wager') || i.containsKey('person_type') ? isWager(i) : wagerIds.contains('${i['person_id']}');
      return w == (tab == 'wager');
    }).toList();
  }

  // ── Timekeeper round 5 (16 Oct): sessions of the day ──
  // Each clock-in → clock-out is its own session; a new clock-in's timer starts at 00:00.

  /// Pure: when the open session started — `session_in_at`, else `in_at` (older server).
  static dynamic sessionStart(Map r) => r['session_in_at'] ?? r['in_at'];

  /// Phase 1 (17 Oct audit): the clientRef of a crew mark — the same for the same person, kind
  /// and day in the same session state, so a retry or a second tap never makes a second mark.
  /// A clock-out is tied to the open session's start, a clock-in to the sessions finished so far
  /// today (a new session later the same day gets its own ref).
  static String markRef(Map r, String kind, DateTime at) {
    final anchor = kind == 'out'
        ? '${sessionStart(r) ?? ''}'
        : '${sessionsToday(r).length}|${r['out_at'] ?? ''}';
    return WfApi.ref('tk_mark|${r['id']}|$kind|${day(at)}|$anchor');
  }

  /// Pure: worked time today from the finished sessions (sessions_today minutes); older server:
  /// in_at → out_at as before.
  static String workedToday(Map r) {
    final s = r['sessions_today'];
    if (s is List) {
      var m = 0;
      for (final x in s) {
        if (x is Map && x['minutes'] is num) m += (x['minutes'] as num).round();
      }
      return m > 0 ? minutesText(m) : '';
    }
    return hoursText(r['in_at'], r['out_at']);
  }

  /// Pure: "In … · Out …" of the LAST finished session today (sessions_today), else the row's
  /// in_at / out_at (older server).
  static String lastSessionLine(Map r, {String Function(dynamic)? fmt}) {
    final f = fmt ?? (dynamic v) => '$v';
    final s = r['sessions_today'];
    if (s is List && s.isNotEmpty && s.last is Map) {
      final l = s.last as Map;
      return [if (l['in'] != null) 'In ${f(l['in'])}', if (l['out'] != null) 'Out ${f(l['out'])}'].join(' · ');
    }
    return [if (r['in_at'] != null) 'In ${f(r['in_at'])}', if (r['out_at'] != null) 'Out ${f(r['out_at'])}'].join(' · ');
  }

  /// Pure: today's completed sessions (`sessions_today[{in, out, minutes}]` with an out), oldest
  /// first; [] when absent.
  static List<Map<String, dynamic>> sessionsToday(Map r) =>
      [for (final s in _maps(r['sessions_today'])) if (s['in'] != null && s['out'] != null) s];

  /// Pure: one session row — "In 5:02 PM → Out 5:04 PM · 2 min" ([time] formats a local time).
  static String sessionText(Map s, String Function(DateTime) time) {
    final a = DateTime.tryParse('${s['in'] ?? ''}'), b = DateTime.tryParse('${s['out'] ?? ''}');
    final m = (s['minutes'] as num?)?.toInt() ?? (a != null && b != null ? b.difference(a).inMinutes : null);
    return [
      'In ${a == null ? '?' : time(a)} → Out ${b == null ? '?' : time(b)}',
      if (m != null) m < 60 ? '$m min' : minutesText(m),
      if (s['overtime'] == true) 'Overtime',
    ].join(' · ');
  }

  /// Pure: the line under a person's name on Attendance — "In since …" (the open session),
  /// "Not in yet", "Today on leave · <type>", or the state.
  static String attendanceLine(Map r, String Function(DateTime) time) {
    final s = '${r['state'] ?? ''}';
    final start = DateTime.tryParse('${sessionStart(r) ?? ''}');
    if (s == 'in' && start != null) return 'In since ${time(start)}';
    if (s == 'not_marked') return 'Not in yet';
    if (s == 'out') return 'Out';
    if (s == 'on_leave') {
      final w = r['leave'] is Map ? leaveWords(r['leave']) : '';
      return w.isEmpty ? 'Today on leave' : 'Today on leave · $w';
    }
    return s;
  }

  // ── Audit 2 (16 Oct): overtime — crew items carry shift {start, end}|null, overtimeAllowed,
  // overtimeRemainingMinutes and sessions_today[].overtime. After shift.end (or on a no-shift day)
  // Clock In is an overtime session when allowed, else it is off.

  /// Pure: minutes of the day from "HH:mm[:ss]" or an ISO time (local), else null.
  static int? _dayMinutes(dynamic v) {
    final t = '${v ?? ''}'.trim();
    final m = RegExp(r'^(\d{1,2}):(\d{2})').firstMatch(t);
    if (m != null) return int.parse(m.group(1)!) * 60 + int.parse(m.group(2)!);
    final d = DateTime.tryParse(t)?.toLocal();
    return d == null ? null : d.hour * 60 + d.minute;
  }

  /// Pure: is [now] past the person's shift end today? A row with `shift: null` (sent by the server)
  /// is a no-shift day (true); no `shift` key at all (older server) → false. A night shift (end
  /// before start) is over between its end and the next start.
  static bool afterShift(Map r, DateTime now) {
    if (!r.containsKey('shift')) return false;
    final sh = r['shift'];
    if (sh is! Map) return true;
    final s = _dayMinutes(sh['start']), e = _dayMinutes(sh['end']);
    if (e == null) return false;
    final n = now.hour * 60 + now.minute;
    if (s != null && e < s) return n >= e && n < s;
    return n >= e;
  }

  /// Pure: the overtime state of a crew row now — null (inside the shift, or an older server),
  /// 'allowed' or 'blocked'.
  static String? overtimeState(Map r, DateTime now) {
    if (!r.containsKey('overtimeAllowed') || !afterShift(r, now)) return null;
    return r['overtimeAllowed'] == true ? 'allowed' : 'blocked';
  }

  /// Pure: the words on the card — "Overtime · 45 min left" / "Overtime" (no limit) when allowed,
  /// "Shift ended — overtime not allowed" (or the no-shift words) when not; null otherwise.
  static String? overtimeLabel(Map r, DateTime now) {
    final st = overtimeState(r, now);
    if (st == null) return null;
    if (st == 'blocked') return r['shift'] is Map ? kTkOvertimeNotAllowed : 'No shift today — overtime not allowed';
    final left = r['overtimeRemainingMinutes'];
    return left is num ? 'Overtime · ${minutesLeft(left.toInt())} left' : 'Overtime';
  }

  /// Pure: "45 min" / "2h 10m".
  static String minutesLeft(int m) => m < 60 ? '${m < 0 ? 0 : m} min' : minutesText(m);

  /// Pure: Clock In is off — after the shift and overtime is not allowed.
  static bool clockInBlockedByShift(Map r, DateTime now) => overtimeState(r, now) == 'blocked';

  /// Pure: is the open session an overtime one? The row's own `overtime`, or the open (no out)
  /// session in sessions_today.
  static bool inOvertime(Map r) {
    if ('${r['state'] ?? ''}' != 'in') return false;
    if (r['overtime'] == true) return true;
    final open = _maps(r['sessions_today']).where((s) => s['out'] == null).toList();
    return open.isNotEmpty && open.last['overtime'] == true;
  }

  /// Pure: while in an overtime session — "Overtime · ends 7:30 PM" (from `overtimeEndsAt`, else
  /// now + overtimeRemainingMinutes) or "Overtime · no time limit"; null when not in overtime.
  static String? overtimeEndLine(Map r, DateTime now, String Function(DateTime) time) {
    if (!inOvertime(r)) return null;
    var end = DateTime.tryParse('${r['overtimeEndsAt'] ?? ''}')?.toLocal();
    final left = r['overtimeRemainingMinutes'];
    if (end == null && left is num) end = now.add(Duration(minutes: left.toInt()));
    return end == null ? 'Overtime · no time limit' : 'Overtime · ends ${time(end)}';
  }

  /// Pure: a session's overtime tag for list rows ("" when not overtime).
  static String overtimeTag(Map s) => s['overtime'] == true ? ' · Overtime' : '';

  /// Pure: a report day's overtime line — "Overtime 1h 30m · approved"; null when none.
  static String? dayOvertimeLine(Map d) {
    final m = d['overtimeMinutes'];
    final n = m is num ? m.toInt() : int.tryParse('${m ?? ''}') ?? 0;
    final st = '${d['overtimeStatus'] ?? ''}'.trim();
    if (n <= 0 && st.isEmpty) return null;
    return [if (n > 0) 'Overtime ${minutesText(n)}' else 'Overtime', if (st.isNotEmpty) st.replaceAll('_', ' ')].join(' · ');
  }

  // ── Timekeeper round 6 (16 Oct): geofenced people, geo verdicts, toast tone, server errors ──

  /// Pure: a reply the server could not save (SERVER_ERROR or a 5xx) — kept and sent again.
  static bool isServerError(String? code, int status) => code == 'SERVER_ERROR' || status >= 500;

  /// Pure: the server's geo verdict in plain words (null when there is no reason).
  static String? geoWords(Map? geo) {
    // round 7: the server's own words first (e.g. "Fake GPS detected"); ours are the fallback
    final msg = '${geo?['message'] ?? ''}'.trim();
    if (msg.isNotEmpty) return msg;
    final d = WfGeoFence.number(geo?['distanceM']);
    return switch ('${geo?['reason'] ?? ''}') {
      'OUTSIDE' => d == null ? 'Outside the allowed location' : 'Outside the allowed location (${d.round()} m away)',
      'NOT_ALLOCATED_HERE' => 'Not allocated to this location',
      'NO_ALLOCATION' => 'No location allocated — ask HR',
      'WEAK_GPS' => 'GPS too weak — move to open sky and try again',
      'LOCATION_REQUIRED' => 'Your location was not found — turn on location and try again',   // Work-Force 17 Oct
      'LOCATION_INACTIVE' => 'This site is no longer active — ask HR',
      'MOCK_LOCATION' => 'Fake location detected',
      _ => null,
    };
  }

  /// Pure: the words for a mark that was not accepted or not counted.
  static String resultWords(TkResult r) {
    final geo = (r.code == 'GEOFENCE_REFUSED' || r.refusedCode == 'GEOFENCE_REFUSED') ? geoWords(r.geo) : null;
    if (r.ok && r.notCounted) {
      return geo == null ? notCountedWords(r.refusedCode) : 'Saved but not counted: $geo';
    }
    // audit 2: never the server's own text here (it can be database words)
    if (r.code == 'SERVER_ERROR') return 'The server could not save this mark; it will be sent again';
    return geo ?? errorWords(r.code, r.message);
  }

  /// Pure: the toast tone for a mark — 'success' (accepted, nothing flagged), 'warning' (flags,
  /// not counted, or kept for a retry after a server error), 'info' (waiting on the phone),
  /// 'error' (refused).
  static String markTone(TkResult r) {
    if (r.code == 'SERVER_ERROR') return 'warning';
    if (r.queued) return 'info';
    if (!r.ok) return 'error';
    return r.notCounted || r.flags.isNotEmpty ? 'warning' : 'success';
  }

  /// Pure: the pre-mark hint for a geofenced person (`geofencing: true`, `fences[{locationId, name,
  /// versionNo, shape}]`): inside ANY fence is inside. Returns (outside, the nearest fence's name);
  /// outside null when no fence can be read. Others: the site hint ([WfGeoFence.outsideSiteFence]).
  static (bool?, String?) fenceHint(Map row, double? lat, double? lng) {
    if (row['geofencing'] != true) return (WfGeoFence.outsideSiteFence(row, lat, lng), null);
    if (lat == null || lng == null) return (null, null);
    String? nearest;
    double? best;
    var known = false;
    for (final f in (row['fences'] as List? ?? const [])) {
      if (f is! Map || f['shape'] is! Map) continue;
      final shape = f['shape'] as Map;
      final inside = WfGeoFence.inside(shape, lat, lng, orderCorners: false);
      if (inside == null) continue;
      if (inside) return (false, null);
      known = true;
      final c = _centre(WfGeoFence.normalise(shape));
      final d = c == null ? null : WfGeoFence.metres(lat, lng, c.$1, c.$2);
      if (d != null && (best == null || d < best)) { best = d; nearest = f['name']?.toString(); }
      nearest ??= f['name']?.toString();
    }
    return known ? (true, nearest) : (null, null);
  }

  /// A shape's centre (circle centre, else the average of its corners / points).
  static (double, double)? _centre(Map<String, dynamic>? s) {
    if (s == null) return null;
    if (s['type'] == 'circle') { final c = WfGeoFence.point(s['center']); return c == null ? null : (c.lat, c.lng); }
    final pts = s['type'] == 'polygon' ? WfGeoFence.points(s['coordinates'])
        : [WfGeoFence.point(s['ne']), WfGeoFence.point(s['sw'])].whereType<GeoPt>().toList();
    if (pts == null || pts.isEmpty) return null;
    return (pts.map((p) => p.lat).reduce((a, b) => a + b) / pts.length, pts.map((p) => p.lng).reduce((a, b) => a + b) / pts.length);
  }

  /// Pure: the Mark all summary — "N of M marked" counts only marks the server accepted and
  /// counted; marks on the phone (offline, or back in the queue after a server error) are
  /// "waiting to send".
  static String markSummary(List<TkResult> res, int total) {
    final marked = res.where((r) => r.ok && !r.queued && !r.notCounted && r.code != 'SERVER_ERROR').length;
    final waiting = res.where((r) => r.queued || r.code == 'SERVER_ERROR').length;
    return '$marked of $total marked${waiting == 0 ? '' : ' · $waiting waiting to send'}';
  }

  // ── Timekeeper round 7 (16 Oct): rules.requireOwnClockIn ──

  /// Pure: marks (Clock In / Clock Out / Mark all) are held back — the rule asks for my own
  /// clock-in and I am not clocked in. Leave stays open.
  static bool markingBlocked(TkRules rules, bool selfClockedIn) => rules.requireOwnClockIn && !selfClockedIn;

  /// Am I (the timekeeper) clocked in? The app's own state ('isClockedIn', as the home timer card).
  static Future<bool> selfClockedIn() async {
    try { return (await SharedPreferences.getInstance()).getBool('isClockedIn') ?? false; } catch (_) { return false; }
  }
}

const String kTkClockInFirst = 'Clock in yourself first to mark your crew';
const String kTkOvertimeNotAllowed = 'Shift ended — overtime not allowed';
