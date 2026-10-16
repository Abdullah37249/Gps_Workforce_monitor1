// ═══════════════════════════════════════════════════════════════════════════
// tk_crew_screen.dart — My crew (v10.10, D-117, MOBILE_API §27.2–27.3, 27.5)
//   The approved people assigned to me, as Employees and Wagers, their state for the day (≤ 7 days
//   back), search, and a tap for the person's details. View only (Timekeeper review, 16 Oct):
//   marks and leave are on Attendance (tk_attendance_screen.dart), termination on Terminate.
// ═══════════════════════════════════════════════════════════════════════════
import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../../AppColors.dart';
import '../../Services/wf_api.dart';
import '../../Services/wf_auth.dart';
import '../../Services/wf_field_ops.dart';
import '../../Services/wf_timekeeper.dart';
import '../../ui/app_ui.dart';
import '../FieldOps/fo_widgets.dart';
import '../SelfService/self_service_ui.dart';

class TkCrewScreen extends StatefulWidget {
  const TkCrewScreen({super.key});
  @override
  State<TkCrewScreen> createState() => _TkCrewScreenState();
}

class _TkCrewScreenState extends State<TkCrewScreen> {
  DateTime _day = DateTime.now();
  final _search = TextEditingController();
  Map<String, dynamic>? _crew, _home;
  Object? _error;
  DateTime? _first;                   // v10.10 (run 1, T1): the first day I am a timekeeper
  List<Map<String, dynamic>> _sent = const [];   // T8: leave / termination sent for my crew
  Timer? _debounce;

  bool get _isToday => WfTimekeeper.day(_day) == WfTimekeeper.day(DateTime.now());

  Map<String, String>? _headers;

  @override
  void initState() {
    super.initState();
    WfAuth.headers().then((h) { if (mounted) setState(() => _headers = h); });
    WfTimekeeper.cachedHome().then((h) async {
      final first = await WfTimekeeper.firstDay(h);
      if (mounted) setState(() { if (h != null) _home = h; _first = first; });
    });
    _load();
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

  // Timekeeper review (16 Oct): My crew is view only — clock in / out and leave are on Attendance,
  // termination on Terminate. A tap shows the person's details.
  Future<void> _details(Map<String, dynamic> row) async {
    FocusScope.of(context).unfocus();
    final shown = WfTimekeeper.shownState(row, isToday: _isToday);
    final hours = WfTimekeeper.hoursText(row['in_at'], row['out_at']);
    final flags = [for (final f in (row['flags'] as List? ?? const [])) WfTimekeeper.flagWords('$f')];
    final open = WfTimekeeper.openRequestFor(_sent, '${row['id']}', DateTime.now());
    final shift = row['shift'] is Map ? row['shift'] as Map : null;
    // v10.10 (run 1, T3): the person's day — in / out, hours, site, flags, leave
    final facts = <(IconData, String)>[
      (WfTimekeeper.isWager(row) ? Icons.engineering_rounded : Icons.badge_rounded, WfTimekeeper.isWager(row) ? 'Wager' : 'Employee'),
      if ('${row['wage_basis'] ?? ''}'.isNotEmpty) (Icons.payments_outlined, row['wage_basis'] == 'monthly' ? 'Monthly salary' : row['wage_basis'] == 'daily' ? 'Daily wage' : '${row['wage_basis']}'),
      if (shift != null) (Icons.schedule_rounded, 'Shift ${shift['start'] ?? ''}–${shift['end'] ?? ''}'),
      if (row['in_at'] != null) (Icons.login_rounded, 'In ${foWhen(row['in_at'])}'),
      if (row['out_at'] != null) (Icons.logout_rounded, 'Out ${foWhen(row['out_at'])}'),
      if (shown == 'out_missing') (Icons.warning_amber_rounded, 'No mark-out was recorded for this day'),
      if (hours.isNotEmpty) (Icons.timer_outlined, 'Worked $hours'),
      if ('${row['site_name'] ?? ''}'.isNotEmpty) (Icons.location_on_rounded, '${row['site_name']}'),
      if (row['leave'] is Map) (Icons.beach_access_rounded, WfTimekeeper.leaveWords(row['leave'])),
      if (open == 'leave') (Icons.hourglass_top_rounded, 'Leave request waiting for HR'),
      if (open == 'termination') (Icons.hourglass_top_rounded, 'Termination request waiting for HR'),
      if (row['_waiting'] == true) (Icons.schedule_send_rounded, 'A mark is waiting to send'),
      if (flags.isNotEmpty) (Icons.flag_rounded, flags.join(', ')),
    ];
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (ctx) => SafeArea(child: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, children: [
        ListTile(leading: TkAvatar(row: row, headers: _headers), title: Text('${row['full_name'] ?? ''}', style: AppUi.title),
            subtitle: Text([row['code'], row['department']].where((e) => e != null && '$e'.isNotEmpty).join(' · ')),
            trailing: StatusChip(label: tkStateLabel(shown), tone: tkStateTone(shown))),
        for (final (icon, text) in facts)
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 2, 20, 2),
            child: Row(children: [
              Icon(icon, size: 16, color: icon == Icons.warning_amber_rounded ? AppColors.warning : AppColors.textMuted),
              const SizedBox(width: 10),
              Expanded(child: Text(text, style: AppUi.caption)),
            ]),
          ),
        const SizedBox(height: 16),
      ]))),
    );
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
    // Timekeeper review (16 Oct): approved people only, in two sections
    final rows = WfTimekeeper.approved(WfTimekeeper.items(_crew ?? const {}));
    final wagers = rows.where(WfTimekeeper.isWager).toList();
    final employees = rows.where((r) => !WfTimekeeper.isWager(r)).toList();
    final today = DateTime.now();
    // v10.11 (run 1 T1): only the days I was a timekeeper (home.timekeeper.crewDays) when sent
    final chips = WfTimekeeper.crewDayChips(today, _first, WfTimekeeper.crewDays(_home));
    final searching = _search.text.trim().isNotEmpty;
    final beforeRole = _crew == null && _error != null && WfTimekeeper.isRoleEnded(_error!) && !_isToday;
    return BannerScaffold(
      banner: selfBanner(context, eyebrow: 'TIMEKEEPER', title: 'My crew', subtitle: foDay(_day)),
      onRefresh: () async { await WfFieldOps.syncQueue(); await _load(); },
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
        if (_crew == null && _error != null && !WfTimekeeper.isRoleEnded(_error!))
          AppEmptyState(icon: Icons.cloud_off_rounded, title: 'Could not load', message: errorText(_error!), actionLabel: 'Try again', onAction: _load),
        if (_crew != null && rows.isEmpty && searching)
          AppEmptyState(icon: Icons.search_off_rounded, title: 'No match', message: 'Nobody in your crew matches "${_search.text.trim()}".',
              actionLabel: 'Clear search', onAction: () { _search.clear(); setState(() {}); _load(); }),
        if (_crew != null && rows.isEmpty && !searching)
          const AppEmptyState(icon: Icons.groups_rounded, title: 'Nobody here', message: 'No one is assigned to you for this day.'),
        if (employees.isNotEmpty) _section('Employees', employees.length),
        for (final r in employees) _row(r),
        if (wagers.isNotEmpty) _section('Wagers', wagers.length),
        for (final r in wagers) _row(r),
        const SizedBox(height: 80),
      ],
    );
  }

  Widget _section(String title, int n) => Padding(
        padding: const EdgeInsets.fromLTRB(4, 12, 4, 0),
        child: Text('$title ($n)', style: AppUi.title.copyWith(fontSize: 15)),
      );

  Widget _row(Map<String, dynamic> r) {
    final state = WfTimekeeper.shownState(r, isToday: _isToday);
    final open = WfTimekeeper.openRequestFor(_sent, '${r['id']}', DateTime.now());
    final shift = r['shift'] is Map ? r['shift'] as Map : null;
    final flags = [for (final f in (r['flags'] as List? ?? const [])) WfTimekeeper.flagWords('$f')];
    return AppCard(
      onTap: () => _details(r),
      child: Row(children: [
        TkAvatar(row: r, headers: _headers),
        const SizedBox(width: 12),
        Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('${r['full_name'] ?? ''}', style: AppUi.title.copyWith(fontSize: 15), maxLines: 1, overflow: TextOverflow.ellipsis),
          Text([
            if ('${r['code'] ?? ''}'.isNotEmpty) r['code'],
            if ('${r['department'] ?? ''}'.isNotEmpty) r['department'],
            if ('${r['site_name'] ?? ''}'.isNotEmpty) r['site_name'],
            if (shift != null) '${shift['start'] ?? ''}–${shift['end'] ?? ''}',
          ].join(' · '), style: AppUi.caption, maxLines: 1, overflow: TextOverflow.ellipsis),
          if ('${r['wage_basis'] ?? ''}'.isNotEmpty || r['leave'] is Map)
            Text([
              if ('${r['wage_basis'] ?? ''}'.isNotEmpty) r['wage_basis'] == 'monthly' ? 'Monthly salary' : r['wage_basis'] == 'daily' ? 'Daily wage' : '${r['wage_basis']}',
              if (r['leave'] is Map) WfTimekeeper.leaveWords(r['leave']),
            ].join(' · '), style: AppUi.caption),
          if (r['in_at'] != null || r['out_at'] != null)
            Text([if (r['in_at'] != null) 'In ${foWhen(r['in_at'])}', if (r['out_at'] != null) 'Out ${foWhen(r['out_at'])}'].join(' · '), style: AppUi.caption),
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
