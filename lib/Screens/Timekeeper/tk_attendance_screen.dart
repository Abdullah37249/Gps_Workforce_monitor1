// ═══════════════════════════════════════════════════════════════════════════
// tk_attendance_screen.dart — Attendance (Timekeeper review, 16 Oct; MOBILE_API §27.3, 27.5)
//   Every approved employee and wager of my crew today, tabs Wagers / Employees and a search
//   (round 3), with Clock In / Clock Out / Leave and a live timer while in. The marks are the
//   ones My crew made before (moved here): camera photo when the rules ask, my phone's GPS, one clientRef per mark,
//   kept on the phone when offline. "Mark all present" as before. People with a termination
//   pending or confirmed are not listed.
// ═══════════════════════════════════════════════════════════════════════════
import 'dart:async';

import '../../Services/wf_location_settings.dart';
import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:image_picker/image_picker.dart';

import '../../AppColors.dart';
import '../../Services/wf_api.dart';
import '../../Services/wf_auth.dart';
import '../../Services/wf_field_ops.dart';
import '../../Services/wf_refresh.dart';
import '../../Services/wf_timekeeper.dart';
import '../../ui/app_date_fmt.dart';
import '../../ui/app_toast.dart';
import '../../ui/app_ui.dart';
import '../../ui/owned_dialog.dart';
import '../FieldOps/fo_widgets.dart';
import '../SelfService/self_service_ui.dart';
import 'tk_crew_screen.dart' show TkAvatar, tkStateLabel, tkStateTone;
import 'tk_person_screen.dart';
import 'package:geolocator/geolocator.dart';
import '../../Services/wf_sites.dart';
import '../../ui/nav_guard.dart';
import '../site_map_screen.dart';

class TkAttendanceScreen extends StatefulWidget {
  final bool wagers;   // the tab it opens on; round 5: Employees first
  const TkAttendanceScreen({super.key, this.wagers = false});
  @override
  State<TkAttendanceScreen> createState() => _TkAttendanceScreenState();
}

class _TkAttendanceScreenState extends State<TkAttendanceScreen> with WidgetsBindingObserver, WfRefreshOnChange<TkAttendanceScreen> {
  // 26 Oct (stale-data audit): a crew / rules / sites change HR made shows up on the open screen
  @override
  Set<String> get refreshTopics => const {'timekeeper'};
  @override
  void onServerChange() { _load(); _loadHome(); }

  Map<String, dynamic>? _crew, _home;
  Object? _error;
  bool _busy = false;
  String? _siteId;
  bool _bulk = false;                 // "Mark all present" running (only then its button spins)
  bool Function(Map) _hidden = _none;  // termination pending / confirmed: not listed
  static bool _none(Map _) => false;
  Map<String, String>? _headers;
  late bool _wagers = widget.wagers;  // round 5: tabs Employees / Wagers
  final _search = TextEditingController();
  Timer? _tick;                       // round 3: one timer for every live badge
  bool _selfIn = true;                // round 7: am I clocked in myself (rules.requireOwnClockIn)
  // Owner (17 Oct): my position — each geofenced person shows how far I am from their site
  Position? _me;
  Timer? _geo;
  bool _locating = false;

  TkRules get _rules => WfTimekeeper.rulesOf(_home);
  List<Map> get _sites => _home?['timekeeper'] is Map ? [for (final s in ((_home!['timekeeper'] as Map)['sites'] as List? ?? const [])) if (s is Map) s] : const [];

  @override
  void initState() {
    super.initState();
    WfAuth.headers().then((h) { if (mounted) setState(() => _headers = h); });
    // 26 Oct (stale-data audit): the kept rules / sites at once, then the fresh /timekeeper/home
    WfTimekeeper.cachedHome().then((h) { if (mounted && h != null && !_homeFresh) setState(() => _home = h); });
    _loadHome();
    WidgetsBinding.instance.addObserver(this);
    _checkSelf();
    _load();
    _tick = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted && _shown.any((r) => r['state'] == 'in')) setState(() {});
    });
    _locate();
    _geo = Timer.periodic(const Duration(seconds: 15), (_) => _locate());
  }

  /// My position every 15 s while this screen is in front (never in the background).
  Future<void> _locate() async {
    if (_locating || WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) return;
    _locating = true;
    try {
      final p = await Geolocator.getCurrentPosition(
          locationSettings: await WfLocationSettings.get(accuracy: LocationAccuracy.high, timeLimit: const Duration(seconds: 12)));
      if (mounted) setState(() => _me = p);
    } catch (_) {
    } finally {
      _locating = false;
    }
  }

  SiteCheck? _siteOf(Map r) => WfSites.personCheck(r, _me?.latitude, _me?.longitude, accuracyM: _me?.accuracy);

  /// The sites of the people on screen, once each (the crew map).
  List<Site> get _crewSites {
    final seen = <String>{};
    return [
      for (final r in _shown)
        for (final s in WfSites.personSites(r))
          if (seen.add(s.id.isEmpty ? s.name : s.id)) s,
    ];
  }

  bool _homeFresh = false;   // 26 Oct (stale-data audit): the kept copy never overwrites the fresh one

  /// 26 Oct (stale-data audit): rules and sites from the server (home() serves the kept copy offline).
  Future<void> _loadHome() async {
    try {
      final h = await WfTimekeeper.home();
      _homeFresh = true;
      if (mounted) setState(() => _home = h);
    } catch (_) {}
  }

  // round 7: re-read my own clock-in when the app comes back (e.g. after clocking in on Home)
  // 26 Oct (stale-data audit): and the crew (_load re-reads my clock-in too)
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _load();
  }

  Future<void> _checkSelf() async {
    final v = await WfTimekeeper.selfClockedIn();
    if (mounted && v != _selfIn) setState(() => _selfIn = v);
  }

  bool get _blocked => WfTimekeeper.markingBlocked(_rules, _selfIn);

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _tick?.cancel();
    _geo?.cancel();
    _search.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    _checkSelf();
    WfTimekeeper.terminations().then((t) { if (mounted) setState(() => _hidden = t.$2); });
    try {
      final c = await WfTimekeeper.crew();
      if (mounted) setState(() { _crew = c; _error = null; });
    } catch (e) {
      if (mounted) setState(() => _error = e);
    }
  }

  /// Approved people of today's crew, without the ones being terminated.
  List<Map<String, dynamic>> get _rows =>
      [for (final r in WfTimekeeper.approved(WfTimekeeper.items(_crew ?? const {}))) if (!_hidden(r)) r];

  /// The rows of the tab, searched (round 3).
  List<Map<String, dynamic>> get _shown => WfTimekeeper.search(WfTimekeeper.byTab(_rows, _wagers ? 'wager' : 'employee'), _search.text);

  // ── marking ──────────────────────────────────────────────────────────────

  Future<String?> _pickSite() async {
    if (_sites.length <= 1) return _sites.isEmpty ? null : '${_sites.first['id']}';
    if (_siteId != null) return _siteId;
    final id = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(child: ListView(shrinkWrap: true, children: [
        Padding(padding: const EdgeInsets.fromLTRB(16, 0, 16, 8), child: Text('Which site are you at?', style: AppUi.title)),
        for (final s in _sites)
          ListTile(leading: const Icon(Icons.location_on_rounded), title: Text('${s['name'] ?? ''}'), onTap: () => Navigator.pop(ctx, '${s['id']}')),
      ])),
    );
    if (id != null) setState(() => _siteId = id);
    return id;
  }

  /// My position for the mark; never blocks (the server flags, §27.3) — without a fix the
  /// timekeeper confirms sending without a location.
  Future<(FoFix?, bool)> _fix() async {
    try {
      return (await FoFix.take(), true);
    } catch (e) {
      if (!mounted) return (null, false);
      final go = await showDialog<bool>(context: context, builder: (ctx) => AlertDialog(
        title: const Text('No location'),
        content: Text('${fixErrorText(e)}\n\nSend the mark without your location? It will be flagged.'),
        actions: [
          AppButton(label: 'Cancel', kind: AppButtonKind.secondary, height: 44, onPressed: () => Navigator.pop(ctx, false)),
          AppButton(label: 'Send without location', kind: AppButtonKind.primary, height: 44, onPressed: () => Navigator.pop(ctx, true)),
        ],
      ));
      return (null, go == true);
    }
  }

  Future<FoPhoto?> _photo(FoFix? f) async {
    final x = await ImagePicker().pickImage(source: ImageSource.camera, imageQuality: 60, maxWidth: 1280, maxHeight: 1280);
    if (x == null) return null;
    return FoPhoto(await x.readAsBytes(), DateTime.now(), lat: f?.lat, lng: f?.lng);
  }

  Future<void> _markOne(Map<String, dynamic> row, String kind) async {
    if (_busy) return;
    // Phase 1 (17 Oct audit): busy BEFORE the confirm — a second tap neither opens a second one
    // nor lands on "Clock out"; released in the finally below.
    setState(() => _busy = true);
    try {
      if (kind == 'out') {
        // v10.10 (run 1, T2): marking out is not undone by a tap — ask first
        // Phase 1 (17 Oct audit): not closed by an outside tap; each button closes its OWN route.
        final go = await showDialog<bool>(context: context, barrierDismissible: false, builder: (ctx) => AlertDialog(
          title: const Text('Clock out?'),
          // round 5: the open session's start, not the day's first in
          content: Text('${row['full_name'] ?? ''} is clocked out now${WfTimekeeper.sessionStart(row) == null ? '' : ' (in since ${foWhen(WfTimekeeper.sessionStart(row))})'}.'),
          actions: [
            AppButton(label: 'Cancel', kind: AppButtonKind.secondary, height: 44, onPressed: () => closeOwnRoute(ctx, false)),
            AppButton(label: 'Clock out', kind: AppButtonKind.primary, height: 44, onPressed: () => closeOwnRoute(ctx, true)),
          ],
        ));
        if (go != true || !mounted) return;
      }
      final site = await _pickSite();
      if (_sites.length > 1 && site == null) return;
      final (fix, go) = await _fix();
      if (!go) return;
      if (!await _fenceOk([row], fix)) return;
      final person = TkPerson.of(row);
      FoPhoto? photo;
      if (WfTimekeeper.photoNeeded(_rules, row, kind)) {   // round 4: the person's own rule first
        photo = await _photo(fix);
        if (photo == null) return;   // the rule needs a photo: nothing is sent without one
      }
      final now = DateTime.now();
      // Phase 1 (17 Oct audit): clientRef from the record (person + kind + day + session), not new per tap
      final m = TkMark(person, kind, WfTimekeeper.markRef(row, kind, now), now, photo: photo);
      final res = await WfTimekeeper.mark([m], lat: fix?.lat, lng: fix?.lng, accuracyM: fix?.accuracy, mock: fix?.mock ?? false, siteId: site);
      final r = res.first;
      if (!mounted) return;
      _showMarked([m], res);
      // round 6: one tone rule (markTone) — flags or not counted are amber, never the green tick
      final tone = WfTimekeeper.markTone(r);
      if (tone == 'error') {
        showError(context, WfApiError(400, r.code ?? '', '${person.name}: ${WfTimekeeper.resultWords(r)}'));
      } else {
        final text = r.code == 'SERVER_ERROR' ? '${person.name}: ${WfTimekeeper.resultWords(r)}'
            : r.queued ? 'Saved on the phone, sends when online'
            : r.notCounted ? '${person.name}: ${WfTimekeeper.resultWords(r)}'
            : '${person.name} clocked ${kind == 'in' ? 'in' : 'out'}${r.flags.isEmpty ? '' : ' · ${r.flags.map(WfTimekeeper.flagWords).join(', ')}'}';
        AppToast.show(text, tone: switch (tone) { 'warning' => ToastTone.warning, 'info' => ToastTone.info, _ => ToastTone.success });
      }
      await _load();
    } catch (e) {
      if (mounted) showError(context, e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _markAll() async {
    if (_busy) return;
    // the people on screen only; audit 2: not those whose shift ended without overtime allowed
    final now = DateTime.now();
    final rows = WfTimekeeper.notMarked(_shown).where((r) => !WfTimekeeper.clockInBlockedByShift(r, now)).toList();
    if (rows.isEmpty) return;
    final rules = _rules;
    // Owner (17 Oct): before sending — who can be marked from where I stand
    final checks = [for (final r in rows) _siteOf(r)];
    final here = checks.where((c) => c != null && WfSites.allowed(c)).length;
    final away = checks.where((c) => c != null && c.state == SiteState.outside).length;
    final ok = await showDialog<bool>(context: context, builder: (ctx) => AlertDialog(
      title: const Text('Mark all present'),
      content: Text('Mark ${rows.length} ${rows.length == 1 ? 'person' : 'people'} in now?'
          '${away > 0 ? '\n\n$here can be marked here · $away ${away == 1 ? 'is' : 'are'} outside their site — those may not be counted.' : ''}'
          '${rules.photoFor('in') ? rules.groupPhoto ? '\n\nTake one group photo of everyone.' : '\n\nYou take a photo of each person.' : ''}'),
      actions: [
        AppButton(label: 'Cancel', kind: AppButtonKind.secondary, height: 44, onPressed: () => Navigator.pop(ctx, false)),
        AppButton(label: 'Mark all', kind: AppButtonKind.primary, height: 44, onPressed: () => Navigator.pop(ctx, true)),
      ],
    ));
    if (ok != true || !mounted) return;
    setState(() { _busy = true; _bulk = true; });
    try {
      final site = await _pickSite();
      if (_sites.length > 1 && site == null) return;
      final (fix, go) = await _fix();
      if (!go) return;
      if (!await _fenceOk(rows, fix)) return;
      FoPhoto? group;
      final marks = <TkMark>[];
      // round 4: photo_required_in on a person overrides the rules for that person
      final needs = [for (final r in rows) WfTimekeeper.photoNeeded(rules, r, 'in')];
      if (rules.groupPhoto && needs.any((n) => n)) {
        group = await _photo(fix);
        if (group == null) return;
        for (final r in rows) {
          marks.add(TkMark(TkPerson.of(r), 'in', WfTimekeeper.markRef(r, 'in', group.at), group.at));   // Phase 1 (17 Oct audit): stable ref
        }
      } else {
        for (var i = 0; i < rows.length; i++) {
          final p = TkPerson.of(rows[i]);
          FoPhoto? ph;
          if (needs[i]) {
            if (!mounted) return;
            final next = await showDialog<String>(context: context, barrierDismissible: false, builder: (ctx) => AlertDialog(
              title: Text('Photo ${i + 1} of ${rows.length}'),
              content: Text('${p.name}${p.code.isEmpty ? '' : ' · ${p.code}'}'),
              actions: [
                AppButton(label: 'Stop here', kind: AppButtonKind.secondary, height: 44, onPressed: () => Navigator.pop(ctx, 'stop')),
                AppButton(label: 'Skip', kind: AppButtonKind.secondary, height: 44, onPressed: () => Navigator.pop(ctx, 'skip')),
                AppButton(label: 'Take photo', kind: AppButtonKind.primary, height: 44, onPressed: () => Navigator.pop(ctx, 'take')),
              ],
            ));
            if (next == 'stop') break;
            if (next != 'take') continue;
            ph = await _photo(fix);
            if (ph == null) continue;
          }
          final at = ph?.at ?? DateTime.now();
          marks.add(TkMark(p, 'in', WfTimekeeper.markRef(rows[i], 'in', at), at, photo: ph));   // Phase 1 (17 Oct audit): stable ref
        }
      }
      if (marks.isEmpty) return;
      final res = await WfTimekeeper.mark(marks, groupPhoto: group, lat: fix?.lat, lng: fix?.lng,
          accuracyM: fix?.accuracy, mock: fix?.mock ?? false, siteId: site);
      if (mounted) _showMarked(marks, res);
      if (mounted) await _showResults(marks, res);
      await _load();
    } catch (e) {
      if (mounted) showError(context, e);
    } finally {
      if (mounted) setState(() { _busy = false; _bulk = false; });
    }
  }

  /// Round 4: a person with site_check (round 6: or geofencing) whose fence the phone knows, and
  /// I am outside it — ask
  /// first (the server still decides). true = go on.
  Future<bool> _fenceOk(List<Map<String, dynamic>> rows, FoFix? fix) async {
    // round 6: a geofenced person is checked against their fences (inside any = inside)
    final hints = [for (final r in rows) (r, WfTimekeeper.fenceHint(r, fix?.lat, fix?.lng))];
    final out = [for (final h in hints) if (h.$2.$1 == true) h];
    if (out.isEmpty || !mounted) return true;
    final name = out.length == 1 ? out.first.$2.$2 : null;
    // Work-Force (28 Oct, §27): siteCheck 'refuse' — the server refuses these marks; not sent
    if (_rules.siteCheck == 'refuse') {
      await showDialog<void>(context: context, builder: (ctx) => AlertDialog(
        title: Text(name == null ? 'Outside the site' : 'Outside $name'),
        content: Text('You are outside the allowed location of ${out.length == 1 ? '${out.first.$1['full_name'] ?? ''}' : '${out.length} people'}. '
            'Marks away from the site are not accepted. Go to the site and mark again.'),
        actions: [AppButton(label: 'OK', height: 44, onPressed: () => Navigator.pop(ctx))],
      ));
      return false;
    }
    final go = await showDialog<bool>(context: context, builder: (ctx) => AlertDialog(
      title: Text(name == null ? 'Outside the site?' : 'Outside $name?'),
      content: Text('You seem to be outside the allowed location of ${out.length == 1 ? '${out.first.$1['full_name'] ?? ''}' : '${out.length} people'}. '
          'The mark may not be counted. Send anyway?'),
      actions: [
        AppButton(label: 'Cancel', kind: AppButtonKind.secondary, height: 44, onPressed: () => Navigator.pop(ctx, false)),
        AppButton(label: 'Send anyway', kind: AppButtonKind.primary, height: 44, onPressed: () => Navigator.pop(ctx, true)),
      ],
    ));
    return go == true;
  }

  /// T6: the rows show the new state at once; the list is read again right after.
  void _showMarked(List<TkMark> marks, List<TkResult> res) {
    final c = _crew;
    if (c == null) return;
    setState(() => _crew = {...c, 'items': WfTimekeeper.applyMarks(WfTimekeeper.items(c), marks, res)});
  }

  Future<void> _showResults(List<TkMark> marks, List<TkResult> res) async {
    final byRef = {for (final r in res) r.clientRef: r};
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (ctx) => SafeArea(child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: MediaQuery.of(ctx).size.height * 0.75),
        child: ListView(shrinkWrap: true, padding: const EdgeInsets.fromLTRB(16, 0, 16, 16), children: [
          Text(WfTimekeeper.markSummary(res, marks.length), style: AppUi.title),   // honest: queued marks are not "marked"
          const SizedBox(height: 8),
          for (final m in marks)
            _resultRow(m, byRef[m.clientRef]),
        ]),
      )),
    );
  }

  Widget _resultRow(TkMark m, TkResult? r) {
    // round 6: the same tone rule as the single mark (markTone)
    final tone = r == null ? 'error' : WfTimekeeper.markTone(r);
    final text = r == null ? 'No answer'
        : r.code == 'SERVER_ERROR' || r.notCounted || !r.ok ? WfTimekeeper.resultWords(r)
        : r.queued ? 'Waiting to send'
        : r.flags.isEmpty ? 'Marked ${m.kind}' : 'Marked ${m.kind} · ${r.flags.map(WfTimekeeper.flagWords).join(', ')}';
    final (icon, color) = switch (tone) {
      'success' => (Icons.check_circle_rounded, AppColors.success),
      'warning' => (Icons.warning_amber_rounded, AppColors.warning),
      'info' => (Icons.schedule_send_rounded, AppColors.info),
      _ => (Icons.error_rounded, AppColors.error),
    };
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(children: [
        Icon(icon, color: color, size: 20),
        const SizedBox(width: 10),
        Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(m.person.name, style: AppUi.body.copyWith(fontWeight: FontWeight.w700), maxLines: 1, overflow: TextOverflow.ellipsis),
          Text(text, style: AppUi.caption.copyWith(color: tone == 'warning' ? AppColors.warning : null)),
        ])),
      ]),
    );
  }

  // ── the screen ───────────────────────────────────────────────────────────

  Future<void> _leave(Map<String, dynamic> row) async {
    await Get.to(() => TkLeaveScreen(person: TkPerson.of(row)), preventDuplicates: true);
    _load();
  }

  @override
  Widget build(BuildContext context) {
    final rows = _shown;
    final notMarked = WfTimekeeper.notMarked(rows).length;
    final searching = _search.text.trim().isNotEmpty;
    return BannerScaffold(
      banner: selfBanner(context, eyebrow: 'TIMEKEEPER', title: 'Attendance', subtitle: foDay(DateTime.now()),
          // Owner (17 Oct): the crew's sites on a map, with my position
          action: _crewSites.isEmpty ? null : BannerIconButton(icon: Icons.map_outlined, tooltip: 'Crew sites on map',
              onTap: () => NavGuard.to(() => SiteMapScreen(sites: _crewSites, title: 'Crew sites', personName: 'your crew')))),
      onRefresh: () async { await WfFieldOps.syncQueue(); await Future.wait([_load(), _loadHome()]); },   // 26 Oct (stale-data audit): home too
      bottomBar: _rules.markAllPresent && notMarked > 0 && _crew != null
          ? AppBottomBar(child: AppButton(label: 'Mark all present ($notMarked)', icon: Icons.how_to_reg_rounded,
              loading: _bulk, onPressed: _busy || _blocked ? null : _markAll))
          : null,
      children: [
        if (_blocked)
          // round 7: rules.requireOwnClockIn — marks wait until I clock in myself
          AppInfoBanner(icon: Icons.lock_clock_rounded, tone: InfoTone.warning, message: kTkClockInFirst,
              actionLabel: 'Go to Home', onAction: () => Navigator.of(context).popUntil((r) => r.isFirst)),
        AppTabs(labels: const ['Employees', 'Wagers'], index: _wagers ? 1 : 0, onChanged: (i) => setState(() => _wagers = i == 1)),
        TextField(
          controller: _search,
          textInputAction: TextInputAction.search,
          onChanged: (_) => setState(() {}),
          decoration: fieldDecoration('Search name or ID', suffix: searching
              ? IconButton(tooltip: 'Clear', icon: const Icon(Icons.close_rounded), onPressed: () => setState(_search.clear))
              : const Icon(Icons.search_rounded)),
        ),
        if (_crew?['_cached'] == true)
          const AppInfoBanner(icon: Icons.cloud_off_rounded, message: 'Saved copy — you are offline. Marks are kept on this phone and sent when you are online.', tone: InfoTone.warning),
        if (_crew == null && _error == null) const Padding(padding: EdgeInsets.all(40), child: Center(child: CircularProgressIndicator())),
        if (_crew == null && _error != null && WfTimekeeper.isRoleEnded(_error!))
          const AppEmptyState(icon: Icons.group_off_rounded, title: 'No longer a timekeeper', message: 'Your company ended your timekeeper role. Marks already on this phone are still sent.'),
        // Owner (17 Oct): never an error — nothing saved yet: AppNoDataYet
        if (_crew == null && _error != null && !WfTimekeeper.isRoleEnded(_error!))
          AppNoDataYet(what: 'your crew', onRefresh: _load),
        if (_crew != null && rows.isEmpty && searching)
          AppEmptyState(icon: Icons.search_off_rounded, title: 'No match', message: 'Nobody here matches "${_search.text.trim()}".',
              actionLabel: 'Clear search', onAction: () => setState(_search.clear)),
        if (_crew != null && rows.isEmpty && !searching)
          AppEmptyState(icon: Icons.groups_rounded, title: 'Nobody here',
              message: 'No approved ${_wagers ? 'wager' : 'employee'} is assigned to you today.'),
        for (final r in rows) _row(r),
        const SizedBox(height: 80),
      ],
    );
  }

  /// Owner (17 Oct, "keep it simple"): one short line, only for people with a location rule —
  /// "At Afzaal Awais Farooq & Co." (green) or "428 m away · MetaXperts" (amber), measured from MY
  /// position (they are marked from where I stand). Tap → their sites on the map.
  Widget _siteLine(Map<String, dynamic> r) {
    final c = _siteOf(r);
    if (c == null) return const SizedBox.shrink();
    final name = '${r['full_name'] ?? ''}'.trim();
    final (IconData icon, Color tone, String text) = switch (c.state) {
      SiteState.inside || SiteState.atEdge => (Icons.check_circle_rounded, AppColors.success, 'At ${c.site.name}'),
      SiteState.outside => (Icons.near_me_rounded, AppColors.warning, '${distanceText(c.outsideM ?? 0)} away · ${c.site.name}'),
      SiteState.notPrecise => (Icons.gps_not_fixed_rounded, AppColors.textMuted, 'Waiting for better GPS'),
      SiteState.unknown => (Icons.gps_not_fixed_rounded, AppColors.textMuted, 'Finding your location…'),
    };
    return InkWell(
      onTap: () => NavGuard.to(() => SiteMapScreen(sites: WfSites.personSites(r),
          title: name.isEmpty ? 'Sites' : '$name’s sites', personName: name.isEmpty ? null : name)),
      child: Padding(
        padding: const EdgeInsets.only(top: 6),
        child: Row(children: [
          Icon(icon, size: 15, color: tone),
          const SizedBox(width: 5),
          Expanded(child: Text(text, maxLines: 1, overflow: TextOverflow.ellipsis,
              style: AppUi.caption.copyWith(color: tone, fontWeight: FontWeight.w700))),
          const SizedBox(width: 6),
          Icon(Icons.map_outlined, size: 17, color: AppColors.tealLight),
        ]),
      ),
    );
  }

  Widget _row(Map<String, dynamic> r) {
    final state = '${r['state'] ?? ''}';
    final action = WfTimekeeper.attendanceAction(r);
    // round 5: the timer and "In since" count from the open session (session_in_at ?? in_at)
    final timer = state == 'in' && r['_waiting'] != true ? WfTimekeeper.timerText(WfTimekeeper.sessionStart(r), DateTime.now()) : '';
    final line = WfTimekeeper.attendanceLine(r, AppDateFmt.time);
    final sessions = WfTimekeeper.sessionsToday(r);
    // audit 2 (overtime): after the shift — "Overtime · N min left" or Clock In off
    final now = DateTime.now();
    final otLabel = state == 'in' ? null : WfTimekeeper.overtimeLabel(r, now);
    final otBlocked = WfTimekeeper.clockInBlockedByShift(r, now);
    final otEnd = WfTimekeeper.overtimeEndLine(r, now, AppDateFmt.time);
    return AppCard(
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          TkAvatar(row: r, headers: _headers),
          const SizedBox(width: 12),
          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('${r['full_name'] ?? ''}', style: AppUi.title.copyWith(fontSize: 15), maxLines: 1, overflow: TextOverflow.ellipsis),
            if ('${r['code'] ?? ''}'.isNotEmpty) Text('ID: ${r['code']}', style: AppUi.caption, maxLines: 1, overflow: TextOverflow.ellipsis),
            if ('${r['father_name'] ?? ''}'.trim().isNotEmpty) Text('Father: ${r['father_name']}', style: AppUi.caption, maxLines: 1, overflow: TextOverflow.ellipsis),
            if ('${r['designation'] ?? ''}'.trim().isNotEmpty || '${r['shift_name'] ?? ''}'.trim().isNotEmpty)
              Text([r['designation'], r['shift_name']].where((e) => e != null && '$e'.trim().isNotEmpty).join(' · '), style: AppUi.caption,
                  maxLines: 1, overflow: TextOverflow.ellipsis),
            Text(line, style: AppUi.caption.copyWith(color: state == 'on_leave' ? AppColors.info : null,
                fontWeight: state == 'on_leave' ? FontWeight.w700 : null), maxLines: 2, overflow: TextOverflow.ellipsis),
            if (otEnd != null) Text(otEnd, style: AppUi.caption.copyWith(color: AppColors.warning, fontWeight: FontWeight.w700),
                maxLines: 1, overflow: TextOverflow.ellipsis),
            if (otLabel != null && action == 'in')
              Text(otLabel, style: AppUi.caption.copyWith(color: otBlocked ? AppColors.error : AppColors.warning, fontWeight: FontWeight.w700),
                  maxLines: 2, overflow: TextOverflow.ellipsis),
            _siteLine(r),
          ])),
          const SizedBox(width: 8),
          if (r['_waiting'] == true)
            const StatusChip(label: 'Waiting to send', tone: ChipTone.info, icon: Icons.schedule_send_rounded)
          else if (timer.isNotEmpty)
            // round 3: live time since the clock-in, HH:MM:SS
            StatusChip(label: timer, tone: ChipTone.success, icon: Icons.timer_outlined)
          else
            StatusChip(label: tkStateLabel(state), tone: tkStateTone(state)),
        ]),
        const SizedBox(height: 10),
        // round 3: three equal buttons — the same mark logic as before ([attendanceAction]);
        // on leave, Clock In stays off (attendanceAction is null)
        TkActionButtons(
          onIn: _busy || _blocked || action != 'in' || otBlocked ? null : () => _markOne(r, 'in'),
          inLabel: action == 'in' && otLabel != null && !otBlocked ? 'Overtime' : 'Clock In',
          onOut: _busy || _blocked || action != 'out' ? null : () => _markOne(r, 'out'),
          onLeave: _busy ? null : () => _leave(r),
        ),
        // round 5: today's finished sessions (sessions_today; hidden when the server sends none)
        if (sessions.isNotEmpty) ...[
          const SizedBox(height: 8),
          for (final x in sessions)
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Row(children: [
                Icon(Icons.history_rounded, size: 14, color: AppColors.textMuted),
                const SizedBox(width: 6),
                Expanded(child: Text(WfTimekeeper.sessionText(x, AppDateFmt.time), style: AppUi.caption, maxLines: 1, overflow: TextOverflow.ellipsis)),
              ]),
            ),
        ],
      ]),
    );
  }
}

/// Round 3: Clock In (teal) · Clock Out (red) · Leave (amber), equal widths. Round 5: below
/// ~340 px of screen width the icons are dropped so the labels fit.
class TkActionButtons extends StatelessWidget {
  final VoidCallback? onIn, onOut, onLeave;
  /// Audit 2: "Overtime" after the shift when overtime is allowed.
  final String inLabel;
  const TkActionButtons({super.key, this.onIn, this.onOut, this.onLeave, this.inLabel = 'Clock In'});

  @override
  Widget build(BuildContext context) {
    final icons = MediaQuery.sizeOf(context).width >= 340;
    return Row(children: [
      Expanded(child: _ActionButton(label: inLabel, icon: icons ? Icons.login_rounded : null, color: AppColors.tealLight, onPressed: onIn)),
      const SizedBox(width: 8),
      Expanded(child: _ActionButton(label: 'Clock Out', icon: icons ? Icons.logout_rounded : null, color: AppColors.error, onPressed: onOut)),
      const SizedBox(width: 8),
      Expanded(child: _ActionButton(label: 'Leave', icon: icons ? Icons.beach_access_rounded : null, color: AppColors.warning, onPressed: onLeave)),
    ]);
  }
}

/// A filled button in one colour, the same height for all three.
class _ActionButton extends StatelessWidget {
  final String label;
  final IconData? icon;
  final Color color;
  final VoidCallback? onPressed;
  const _ActionButton({required this.label, required this.icon, required this.color, this.onPressed});

  @override
  Widget build(BuildContext context) {
    final style = FilledButton.styleFrom(
      backgroundColor: color,
      foregroundColor: Colors.white,
      padding: const EdgeInsets.symmetric(horizontal: 6),
      minimumSize: const Size(0, 44),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
    );
    final text = FittedBox(fit: BoxFit.scaleDown, child: Text(label, maxLines: 1));
    return SizedBox(
      height: 44,
      child: icon == null
          ? FilledButton(onPressed: onPressed, style: style, child: text)
          : FilledButton.icon(onPressed: onPressed, icon: Icon(icon, size: 18), label: text, style: style),
    );
  }
}
