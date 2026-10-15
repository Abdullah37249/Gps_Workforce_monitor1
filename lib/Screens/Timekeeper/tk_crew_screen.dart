// ═══════════════════════════════════════════════════════════════════════════
// tk_crew_screen.dart — My crew (v10.10, D-117, MOBILE_API §27.2–27.3, 27.5)
//   The people assigned to me (pending wagers too), their state for the day (≤ 7 days back),
//   search, and per person: Mark in / Mark out (camera photo when the rules ask, my phone's GPS),
//   Leave, Termination. "Mark all present" marks every not-marked person in (each with a photo,
//   or one group photo when rules.groupPhoto). One result per mark; offline marks wait on the phone.
// ═══════════════════════════════════════════════════════════════════════════
import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
// UI (15 Oct): dialog TextButtons → AppButton (same actions).
import 'package:get/get.dart';
import 'package:image_picker/image_picker.dart';

import '../../AppColors.dart';
import '../../Services/wf_api.dart';
import '../../Services/wf_auth.dart';
import '../../Services/wf_field_ops.dart';
import '../../Services/wf_timekeeper.dart';
import '../../ui/app_ui.dart';
import '../FieldOps/fo_widgets.dart';
import '../SelfService/self_service_ui.dart';
import 'tk_person_screen.dart';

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
  bool _busy = false;
  String? _siteId;
  bool _bulk = false;                 // "Mark all present" running (only then its button spins)
  DateTime? _first;                   // v10.10 (run 1, T1): the first day I am a timekeeper
  List<Map<String, dynamic>> _sent = const [];   // T8: leave / termination sent for my crew
  Timer? _debounce;

  bool get _isToday => WfTimekeeper.day(_day) == WfTimekeeper.day(DateTime.now());
  TkRules get _rules => WfTimekeeper.rulesOf(_home);
  List<Map> get _sites => _home?['timekeeper'] is Map ? [for (final s in ((_home!['timekeeper'] as Map)['sites'] as List? ?? const [])) if (s is Map) s] : const [];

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
        content: Text('${e is FoFixError ? e.message : 'Your position could not be read.'}\n\nSend the mark without your location? It will be flagged.'),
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
    if (kind == 'out') {
      // v10.10 (run 1, T2): marking out is not undone by a tap — ask first
      final go = await showDialog<bool>(context: context, builder: (ctx) => AlertDialog(
        title: const Text('Mark out?'),
        content: Text('${row['full_name'] ?? ''} is marked out now${row['in_at'] == null ? '' : ' (in since ${foWhen(row['in_at'])})'}.'),
        actions: [
          AppButton(label: 'Cancel', kind: AppButtonKind.secondary, height: 44, onPressed: () => Navigator.pop(ctx, false)),
          AppButton(label: 'Mark out', kind: AppButtonKind.primary, height: 44, onPressed: () => Navigator.pop(ctx, true)),
        ],
      ));
      if (go != true || !mounted) return;
    }
    setState(() => _busy = true);
    try {
      final site = await _pickSite();
      if (_sites.length > 1 && site == null) return;
      final (fix, go) = await _fix();
      if (!go) return;
      final person = TkPerson.of(row);
      FoPhoto? photo;
      if (_rules.photoFor(kind)) {
        photo = await _photo(fix);
        if (photo == null) return;   // the rule needs a photo: nothing is sent without one
      }
      final m = TkMark(person, kind, WfApi.newRef(), DateTime.now(), photo: photo);
      final res = await WfTimekeeper.mark([m], lat: fix?.lat, lng: fix?.lng, accuracyM: fix?.accuracy, mock: fix?.mock ?? false, siteId: site);
      final r = res.first;
      if (!mounted) return;
      _showMarked([m], res);
      if (r.queued) {
        showDone(context, 'Saved on the phone, sends when online');
      } else if (r.ok) {
        showDone(context, '${person.name} marked ${kind == 'in' ? 'in' : 'out'}${r.flags.isEmpty ? '' : ' · ${r.flags.map(WfTimekeeper.flagWords).join(', ')}'}');
      } else {
        showError(context, WfApiError(400, r.code ?? '', '${person.name}: ${WfTimekeeper.errorWords(r.code, r.message)}'));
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
    final rows = WfTimekeeper.notMarked(WfTimekeeper.items(_crew ?? const {}));
    if (rows.isEmpty) return;
    final rules = _rules;
    final ok = await showDialog<bool>(context: context, builder: (ctx) => AlertDialog(
      title: const Text('Mark all present'),
      content: Text('Mark ${rows.length} ${rows.length == 1 ? 'person' : 'people'} in now?'
          '${rules.photoAtIn ? rules.groupPhoto ? '\n\nTake one group photo of everyone.' : '\n\nYou take a photo of each person.' : ''}'),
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
      FoPhoto? group;
      final marks = <TkMark>[];
      if (rules.photoAtIn && rules.groupPhoto) {
        group = await _photo(fix);
        if (group == null) return;
        for (final r in rows) {
          marks.add(TkMark(TkPerson.of(r), 'in', WfApi.newRef(), group.at));
        }
      } else {
        for (var i = 0; i < rows.length; i++) {
          final p = TkPerson.of(rows[i]);
          FoPhoto? ph;
          if (rules.photoAtIn) {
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
          marks.add(TkMark(p, 'in', WfApi.newRef(), ph?.at ?? DateTime.now(), photo: ph));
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

  /// T6: the rows show the new state at once; the list is read again right after.
  void _showMarked(List<TkMark> marks, List<TkResult> res) {
    final c = _crew;
    if (c == null) return;
    setState(() => _crew = {...c, 'items': WfTimekeeper.applyMarks(WfTimekeeper.items(c), marks, res)});
  }

  Future<void> _showResults(List<TkMark> marks, List<TkResult> res) async {
    final byRef = {for (final r in res) r.clientRef: r};
    final done = res.where((r) => r.ok).length;
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (ctx) => SafeArea(child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: MediaQuery.of(ctx).size.height * 0.75),
        child: ListView(shrinkWrap: true, padding: const EdgeInsets.fromLTRB(16, 0, 16, 16), children: [
          Text('$done of ${marks.length} marked', style: AppUi.title),
          const SizedBox(height: 8),
          for (final m in marks)
            _resultRow(m, byRef[m.clientRef]),
        ]),
      )),
    );
  }

  Widget _resultRow(TkMark m, TkResult? r) {
    final ok = r?.ok == true;
    final text = r == null ? 'No answer' : r.queued ? 'Waiting to send' : ok
        ? (r.flags.isEmpty ? 'Marked ${m.kind}' : 'Marked ${m.kind} · ${r.flags.map(WfTimekeeper.flagWords).join(', ')}')
        : WfTimekeeper.errorWords(r.code, r.message);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(children: [
        Icon(ok ? (r!.queued ? Icons.schedule_send_rounded : Icons.check_circle_rounded) : Icons.error_rounded,
            color: ok ? (r!.queued ? AppColors.info : AppColors.success) : AppColors.error, size: 20),
        const SizedBox(width: 10),
        Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(m.person.name, style: AppUi.body.copyWith(fontWeight: FontWeight.w700)),
          Text(text, style: AppUi.caption),
        ])),
      ]),
    );
  }

  // ── the screen ───────────────────────────────────────────────────────────

  Future<void> _actions(Map<String, dynamic> row) async {
    FocusScope.of(context).unfocus();
    final state = '${row['state']}';
    final pending = row['pending'] == true;
    final waiting = row['_waiting'] == true;
    final shown = WfTimekeeper.shownState(row, isToday: _isToday);
    final hours = WfTimekeeper.hoursText(row['in_at'], row['out_at']);
    final flags = [for (final f in (row['flags'] as List? ?? const [])) WfTimekeeper.flagWords('$f')];
    final open = WfTimekeeper.openRequestFor(_sent, '${row['id']}', DateTime.now());
    // v10.10 (run 1, T3): the person's day — in / out, hours, site, flags, leave — above the actions
    final facts = <(IconData, String)>[
      if (row['in_at'] != null) (Icons.login_rounded, 'In ${foWhen(row['in_at'])}'),
      if (row['out_at'] != null) (Icons.logout_rounded, 'Out ${foWhen(row['out_at'])}'),
      if (shown == 'out_missing') (Icons.warning_amber_rounded, 'No mark-out was recorded for this day'),
      if (hours.isNotEmpty) (Icons.timer_outlined, 'Worked $hours'),
      if ('${row['site_name'] ?? ''}'.isNotEmpty) (Icons.location_on_rounded, '${row['site_name']}'),
      if (row['leave'] is Map) (Icons.beach_access_rounded, WfTimekeeper.leaveWords(row['leave'])),
      if (open == 'leave') (Icons.hourglass_top_rounded, 'Leave request waiting for HR'),
      if (open == 'termination') (Icons.hourglass_top_rounded, 'Termination request waiting for HR'),
      if (flags.isNotEmpty) (Icons.flag_rounded, flags.join(', ')),
    ];
    final choice = await showModalBottomSheet<String>(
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
        if (facts.isNotEmpty) const Divider(height: 20),
        if (_isToday && !waiting && WfTimekeeper.canMarkIn(state))
          ListTile(leading: const Icon(Icons.login_rounded), title: Text(state == 'out' ? 'Mark in again' : 'Mark in'),
              subtitle: state == 'out' ? const Text('Starts a new in and out for today') : null, onTap: () => Navigator.pop(ctx, 'in')),
        if (_isToday && !waiting && WfTimekeeper.canMarkOut(state))
          ListTile(leading: const Icon(Icons.logout_rounded), title: const Text('Mark out'), onTap: () => Navigator.pop(ctx, 'out')),
        if (waiting)
          const ListTile(leading: Icon(Icons.schedule_send_rounded), title: Text('A mark is waiting to send'), subtitle: Text('Next mark once it is sent')),
        if (!pending) ...[
          ListTile(leading: const Icon(Icons.beach_access_rounded), title: const Text('Leave'), onTap: () => Navigator.pop(ctx, 'leave')),
          ListTile(leading: Icon(Icons.person_off_rounded, color: AppColors.error), title: const Text('Request termination'), onTap: () => Navigator.pop(ctx, 'term')),
        ] else
          const ListTile(leading: Icon(Icons.hourglass_top_rounded), title: Text('Waiting for HR approval'), subtitle: Text('Marks count once HR approves')),
      ]))),
    );
    if (!mounted || choice == null) return;
    switch (choice) {
      case 'in':
      case 'out':
        await _markOne(row, choice);
      case 'leave':
        await Get.to(() => TkLeaveScreen(person: TkPerson.of(row)), preventDuplicates: true);
        _load();
      case 'term':
        await Get.to(() => TkTerminationScreen(person: TkPerson.of(row)), preventDuplicates: true);
        _load();
    }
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
    final rows = WfTimekeeper.items(_crew ?? const {});
    final notMarked = WfTimekeeper.notMarked(rows).length;
    final today = DateTime.now();
    // v10.11 (run 1 T1): only the days I was a timekeeper (home.timekeeper.crewDays) when sent
    final chips = WfTimekeeper.crewDayChips(today, _first, WfTimekeeper.crewDays(_home));
    final searching = _search.text.trim().isNotEmpty;
    final beforeRole = _crew == null && _error != null && WfTimekeeper.isRoleEnded(_error!) && !_isToday;
    return BannerScaffold(
      banner: selfBanner(context, eyebrow: 'TIMEKEEPER', title: 'My crew', subtitle: foDay(_day)),
      onRefresh: () async { await WfFieldOps.syncQueue(); await _load(); },
      bottomBar: _isToday && _rules.markAllPresent && notMarked > 0 && _crew != null
          ? AppBottomBar(child: AppButton(label: 'Mark all present ($notMarked)', icon: Icons.how_to_reg_rounded,
              loading: _bulk, onPressed: _busy ? null : _markAll))
          : null,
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
      onTap: _busy ? null : () => _actions(r),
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
          if (r['_unsentWager'] == true)
            const Padding(padding: EdgeInsets.only(top: 4), child: StatusChip(label: 'Request not sent yet', tone: ChipTone.info, icon: Icons.schedule_send_rounded))
          else if (r['pending'] == true) const Padding(padding: EdgeInsets.only(top: 4), child: StatusChip(label: 'Pending HR', tone: ChipTone.info)),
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
