// ═══════════════════════════════════════════════════════════════════════════
// tk_crew_screen.dart — My crew (v10.10, D-117, MOBILE_API §27.2–27.3, 27.5)
//   The approved people assigned to me, tabs All / Wagers / Employees, their state for the day
//   (≤ 7 days back), search, and a tap for the person's profile (tk_profile_screen.dart). View only (Timekeeper review, 16 Oct):
//   marks and leave are on Attendance (tk_attendance_screen.dart), termination on Terminate.
// ═══════════════════════════════════════════════════════════════════════════
import 'dart:async';
import 'dart:typed_data';

import 'package:GPS_Workforce_Monitor/ui/app_date_fmt.dart';
import 'package:flutter/material.dart';

import '../../AppColors.dart';
import '../../Services/wf_api.dart';
import '../../Services/wf_auth.dart';
import '../../Services/wf_field_ops.dart';
import '../../Services/wf_refresh.dart';
import '../../Services/wf_timekeeper.dart';
import '../../ui/app_ui.dart';
import '../FieldOps/fo_widgets.dart';
import '../SelfService/self_service_ui.dart';
import 'tk_profile_screen.dart';

class TkCrewScreen extends StatefulWidget {
  const TkCrewScreen({super.key});
  @override
  State<TkCrewScreen> createState() => _TkCrewScreenState();
}

class _TkCrewScreenState extends State<TkCrewScreen> with WfRefreshOnChange<TkCrewScreen> {
  // 26 Oct (stale-data audit): a crew change HR made shows up on the open screen
  @override
  Set<String> get refreshTopics => const {'timekeeper'};
  @override
  void onServerChange() { _load(); _loadHome(); }

  DateTime _day = DateTime.now();
  final _search = TextEditingController();
  Map<String, dynamic>? _crew, _home;
  Object? _error;
  DateTime? _first;                   // v10.10 (run 1, T1): the first day I am a timekeeper
  List<Map<String, dynamic>> _sent = const [];   // T8: leave / termination sent for my crew
  Timer? _debounce;
  int _tab = 0;                       // round 3: 0 All · 1 Wagers · 2 Employees

  bool get _isToday => WfTimekeeper.day(_day) == WfTimekeeper.day(DateTime.now());

  Map<String, String>? _headers;

  @override
  void initState() {
    super.initState();
    WfAuth.headers().then((h) { if (mounted) setState(() => _headers = h); });
    WfTimekeeper.cachedHome().then((h) async {
      final first = await WfTimekeeper.firstDay(h);
      if (mounted && !_homeFresh) setState(() { if (h != null) _home = h; _first = first; });
    });
    _loadHome();
    _load();
  }

  bool _homeFresh = false;   // 26 Oct (stale-data audit): the kept copy never overwrites the fresh one

  /// 26 Oct (stale-data audit): the fresh /timekeeper/home — the day chips (crewDays, since) follow.
  Future<void> _loadHome() async {
    try {
      final h = await WfTimekeeper.home();
      final first = await WfTimekeeper.firstDay(h);
      _homeFresh = true;
      if (mounted) setState(() { _home = h; _first = first; });
    } catch (_) {}
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _search.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final day = _day;
    // v10.12 (P1 timekeeper): markers from the server's pending requests (+ unsent local ones)
    WfTimekeeper.crewOpenRequests().then((l) { if (mounted) setState(() => _sent = l); });
    try {
      final c = await WfTimekeeper.crew(d: day, q: _search.text.trim());
      if (mounted && day == _day) setState(() { _crew = c; _error = null; });
    } catch (e) {
      // v10.10 (run 1, T1 / WF #15): an earlier day before my role started is not "role ended"
      if (WfTimekeeper.isRoleEnded(e) && WfTimekeeper.day(day) != WfTimekeeper.day(DateTime.now())) {
        final first = await WfTimekeeper.notTimekeeperOn(day);
        if (mounted) setState(() => _first = first);
      }
      if (mounted && day == _day) setState(() => _error = e);
    }
  }

  /// T9: the list filters while typing (a short pause first).
  void _onSearch(String _) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 350), _load);
    setState(() {});   // the clear (X) button
  }

  // ── the screen ───────────────────────────────────────────────────────────

  // Timekeeper UI round 3 (16 Oct): a tap opens the person's full profile (was a details sheet)
  Future<void> _open(Map<String, dynamic> row) async {
    FocusScope.of(context).unfocus();
    await Navigator.push(context, MaterialPageRoute(builder: (_) => TkProfileScreen(row: row, sent: _sent, isToday: _isToday)));
  }

  /// v10.11 (run 1 T1): crewDays can skip days, so the label is from the date, not the position.
  static String _chipLabel(DateTime d, DateTime today) {
    final ds = WfTimekeeper.day(d);
    if (ds == WfTimekeeper.day(today)) return 'Today';
    if (ds == WfTimekeeper.day(DateTime(today.year, today.month, today.day - 1))) return 'Yesterday';
    return foDay(d);
  }

  @override
  Widget build(BuildContext context) {
    // Timekeeper review (16 Oct): approved people only; round 3: tabs All / Wagers / Employees
    final rows = WfTimekeeper.byTab(WfTimekeeper.approved(WfTimekeeper.items(_crew ?? const {})), const ['all', 'wager', 'employee'][_tab]);
    final today = DateTime.now();
    // v10.11 (run 1 T1): only the days I was a timekeeper (home.timekeeper.crewDays) when sent
    final chips = WfTimekeeper.crewDayChips(today, _first, WfTimekeeper.crewDays(_home));
    final searching = _search.text.trim().isNotEmpty;
    final beforeRole = _crew == null && _error != null && WfTimekeeper.isRoleEnded(_error!) && !_isToday;
    return BannerScaffold(
      banner: selfBanner(context, eyebrow: 'TIMEKEEPER', title: 'My crew', subtitle: foDay(_day)),
      onRefresh: () async {
        // 26 Oct (stale-data audit): photos that failed before are tried again; home (day chips) too
        WfTimekeeper.failedPhotos.clear();
        await WfFieldOps.syncQueue();
        await Future.wait([_load(), _loadHome()]);
      },
      children: [
        SizedBox(
          height: 40,
          child: ListView(scrollDirection: Axis.horizontal, children: [
            for (final d in chips)
              Padding(
                padding: const EdgeInsets.only(right: 8),
                child: ChoiceChip(
                  label: Text(_chipLabel(d, today)),
                  selected: WfTimekeeper.day(_day) == WfTimekeeper.day(d),
                  onSelected: (_) { setState(() { _day = d; _crew = null; _error = null; }); _load(); },
                ),
              ),
          ]),
        ),
        AppTabs(labels: const ['All', 'Wagers', 'Employees'], index: _tab, onChanged: (i) => setState(() => _tab = i)),
        TextField(
          controller: _search,
          textInputAction: TextInputAction.search,
          onChanged: _onSearch,
          onSubmitted: (_) => _load(),
          decoration: fieldDecoration('Search name or code', suffix: searching
              ? IconButton(tooltip: 'Clear', icon: const Icon(Icons.close_rounded), onPressed: () { _search.clear(); _debounce?.cancel(); setState(() {}); _load(); })
              : const Icon(Icons.search_rounded)),
        ),
        if (_crew?['_cached'] == true)
          const AppInfoBanner(icon: Icons.cloud_off_rounded, message: 'Saved copy — you are offline. Marks are kept on this phone and sent when you are online.', tone: InfoTone.warning),
        if (!_isToday)
          const AppInfoBanner(icon: Icons.history_rounded, message: 'An earlier day — marks can only be made for today.'),
        if (_crew == null && _error == null) const Padding(padding: EdgeInsets.all(40), child: Center(child: CircularProgressIndicator())),
        if (beforeRole)
          AppEmptyState(icon: Icons.event_busy_rounded, title: 'Not a timekeeper on this day',
              message: 'You were not a timekeeper on ${foDay(_day)}, so there is no crew list for it.',
              actionLabel: 'Back to today', onAction: () { setState(() { _day = DateTime.now(); _crew = null; _error = null; }); _load(); }),
        if (_crew == null && _error != null && WfTimekeeper.isRoleEnded(_error!) && _isToday)
          const AppEmptyState(icon: Icons.group_off_rounded, title: 'No longer a timekeeper', message: 'Your company ended your timekeeper role. Marks already on this phone are still sent.'),
        // Owner (17 Oct): never an error — nothing saved yet: AppNoDataYet
        if (_crew == null && _error != null && !WfTimekeeper.isRoleEnded(_error!))
          AppNoDataYet(what: 'your crew', onRefresh: _load),
        if (_crew != null && rows.isEmpty && searching)
          AppEmptyState(icon: Icons.search_off_rounded, title: 'No match', message: 'Nobody in your crew matches "${_search.text.trim()}".',
              actionLabel: 'Clear search', onAction: () { _search.clear(); setState(() {}); _load(); }),
        if (_crew != null && rows.isEmpty && !searching)
          const AppEmptyState(icon: Icons.groups_rounded, title: 'Nobody here', message: 'No one is assigned to you for this day.'),
        for (final r in rows) _row(r),
        const SizedBox(height: 80),
      ],
    );
  }

  Widget _row(Map<String, dynamic> r) {
    final state = WfTimekeeper.shownState(r, isToday: _isToday);
    final open = WfTimekeeper.openRequestFor(_sent, '${r['id']}', DateTime.now());
    final shift = r['shift'] is Map ? r['shift'] as Map : null;
    final flags = [for (final f in (r['flags'] as List? ?? const [])) WfTimekeeper.flagWords('$f')];
    return AppCard(
      onTap: () => _open(r),
      child: Row(children: [
        TkAvatar(row: r, headers: _headers),
        const SizedBox(width: 12),
        Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('${r['full_name'] ?? ''}', style: AppUi.title.copyWith(fontSize: 15), maxLines: 1, overflow: TextOverflow.ellipsis),
          Text([
            if ('${r['code'] ?? ''}'.isNotEmpty) r['code'],
            if ('${r['department'] ?? ''}'.isNotEmpty) r['department'],
            if ('${r['designation'] ?? ''}'.isNotEmpty) r['designation'],   // round 4
            if ('${r['site_name'] ?? ''}'.isNotEmpty) r['site_name'],
            if (shift != null) AppDateFmt.clockRange(shift['start'], shift['end'], sep: '–'),
            if (shift == null && '${r['shift_name'] ?? ''}'.isNotEmpty) r['shift_name'],
          ].join(' · '), style: AppUi.caption, maxLines: 1, overflow: TextOverflow.ellipsis),
          if ('${r['wage_basis'] ?? ''}'.isNotEmpty || r['leave'] is Map)
            Text([
              if ('${r['wage_basis'] ?? ''}'.isNotEmpty) r['wage_basis'] == 'monthly' ? 'Monthly salary' : r['wage_basis'] == 'daily' ? 'Daily wage' : '${r['wage_basis']}',
              if (r['leave'] is Map) WfTimekeeper.leaveWords(r['leave']),
            ].join(' · '), style: AppUi.caption),
          // round 5: per session — in: "In since <this session>"; out: the last session's in → out
          if ('${r['state'] ?? ''}' == 'in' && WfTimekeeper.sessionStart(r) != null)
            Text('In since ${foWhen(WfTimekeeper.sessionStart(r))}', style: AppUi.caption)
          else if (r['in_at'] != null || r['out_at'] != null)
            Text(WfTimekeeper.lastSessionLine(r, fmt: foWhen), style: AppUi.caption),
          if (flags.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 4), child: FoFlagChips(flags)),
        ])),
        const SizedBox(width: 8),
        Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
          StatusChip(label: tkStateLabel(state), tone: tkStateTone(state)),
          if (r['_waiting'] == true) const Padding(padding: EdgeInsets.only(top: 4), child: StatusChip(label: 'Waiting to send', tone: ChipTone.info, icon: Icons.schedule_send_rounded)),
          if (open == 'leave') const Padding(padding: EdgeInsets.only(top: 4), child: StatusChip(label: 'Leave pending', tone: ChipTone.info, icon: Icons.beach_access_rounded)),
          if (open == 'termination') const Padding(padding: EdgeInsets.only(top: 4), child: StatusChip(label: 'Termination pending', tone: ChipTone.warning, icon: Icons.person_off_rounded)),
        ]),
      ]),
    );
  }
}

String tkStateLabel(String s) => switch (s) {
      'not_marked' => 'Not marked',
      'in' => 'In',
      'out' => 'Out',
      'on_leave' => 'On leave',
      'out_missing' => 'Out missing',
      _ => s,
    };

ChipTone tkStateTone(String s) => switch (s) {
      'not_marked' => ChipTone.warning,
      'in' => ChipTone.success,
      'on_leave' => ChipTone.info,
      'out_missing' => ChipTone.danger,
      _ => ChipTone.neutral,
    };

/// The person's photo (§27.2, loaded with the token) or the first letter of the name.
// Contract (15 Oct): bytes via WfTimekeeper.photoBytes (bearer, 300 s cache); 404 / 409
// PENDING_WAGER → the initial (and not asked again this run); other errors → initial, tap retries.
class TkAvatar extends StatefulWidget {
  final Map row;
  final Map<String, String>? headers;   // kept for callers; the photo is fetched with the token
  final bool request;
  final double radius;
  const TkAvatar({super.key, required this.row, required this.headers, this.request = false, this.radius = 22});
  @override
  State<TkAvatar> createState() => _TkAvatarState();
}

class _TkAvatarState extends State<TkAvatar> {
  Future<Uint8List>? _f;
  String? _url;

  void _start() {
    _url = WfTimekeeper.photoUrl(widget.row, request: widget.request);
    _f = _url == null ? null : WfTimekeeper.photoBytes(_url!).catchError((Object e) {
      if (e is WfApiError && (e.status == 404 || e.status == 409)) { WfTimekeeper.failedPhotos.add(_url!); }
      throw e;
    });
  }

  @override
  void initState() { super.initState(); _start(); }

  @override
  void didUpdateWidget(TkAvatar old) {
    super.didUpdateWidget(old);
    if (WfTimekeeper.photoUrl(widget.row, request: widget.request) != _url) _start();
  }

  @override
  Widget build(BuildContext context) {
    final name = '${widget.row['full_name'] ?? widget.row['fullName'] ?? ''}'.trim();
    final initials = name.split(RegExp(r'\s+')).where((w) => w.isNotEmpty).take(2).map((w) => w[0].toUpperCase()).join();
    final letter = Text(initials.isEmpty ? '?' : initials, style: TextStyle(color: AppColors.tealLight, fontWeight: FontWeight.w800));
    final d = widget.radius * 2;
    return CircleAvatar(
      radius: widget.radius,
      backgroundColor: AppColors.tealSurface,
      child: _f == null ? letter : FutureBuilder<Uint8List>(
        future: _f,
        builder: (_, s) {
          if (s.hasData) {
            return ClipOval(child: Image.memory(s.data!, width: d, height: d, fit: BoxFit.cover, gaplessPlayback: true,
                errorBuilder: (_, __, ___) => letter));
          }
          if (s.hasError) {
            final e = s.error;
            if (e is WfApiError && (e.status == 404 || e.status == 409)) return letter;
            return GestureDetector(onTap: () => setState(_start), child: letter);
          }
          return letter;
        },
      ),
    );
  }
}

/// Timekeeper UI round 3 (16 Oct): pick one person of [rows] — a bottom sheet with a search field
/// (name, ID, father name); each row shows the photo, the name and "ID: …".
Future<Map<String, dynamic>?> tkPickPerson(BuildContext context, List<Map<String, dynamic>> rows, {String title = 'Choose a person'}) =>
    showModalBottomSheet<Map<String, dynamic>>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (ctx) {
        var q = '';
        return StatefulBuilder(builder: (ctx, set) {
          final shown = WfTimekeeper.search(rows, q);
          return Padding(
            padding: EdgeInsets.only(bottom: MediaQuery.of(ctx).viewInsets.bottom),
            child: SafeArea(child: ConstrainedBox(
              constraints: BoxConstraints(maxHeight: MediaQuery.of(ctx).size.height * 0.8),
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                Padding(padding: const EdgeInsets.fromLTRB(16, 0, 16, 8), child: Text(title, style: AppUi.title)),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: TextField(autofocus: false, onChanged: (v) => set(() => q = v),
                      decoration: fieldDecoration('Search name or ID', suffix: const Icon(Icons.search_rounded))),
                ),
                if (shown.isEmpty) const Padding(padding: EdgeInsets.all(24), child: Text('No match')),
                Flexible(child: ListView(shrinkWrap: true, children: [
                  for (final r in shown)
                    ListTile(
                      leading: TkAvatar(row: r, headers: null),
                      title: Text('${r['full_name'] ?? ''}'),
                      subtitle: Text('ID: ${r['code'] ?? ''}'),
                      onTap: () => Navigator.pop(ctx, r),
                    ),
                ])),
              ]),
            )),
          );
        });
      },
    );
