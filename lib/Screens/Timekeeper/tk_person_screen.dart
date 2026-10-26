// ═══════════════════════════════════════════════════════════════════════════
// tk_person_screen.dart — leave for a person in my crew, and the Terminate page (v10.10, D-117, §27.5)
//   Both are requests: HR decides in the portal, the decision comes to my inbox.
// ═══════════════════════════════════════════════════════════════════════════
import 'package:flutter/material.dart';
// UI (15 Oct): dialog TextButtons → AppButton (same actions).

import '../../AppColors.dart';
import '../../Services/wf_api.dart';
import '../../Services/wf_timekeeper.dart';
import '../../ui/app_toast.dart';
import '../../ui/app_ui.dart';
import '../FieldOps/fo_widgets.dart';
import '../SelfService/self_service_ui.dart';
import 'tk_crew_screen.dart' show TkAvatar, tkPickPerson;
import 'tk_wager_screen.dart' show tkRequestCard, tkSentCard;

class TkLeaveScreen extends StatefulWidget {
  final TkPerson person;
  const TkLeaveScreen({super.key, required this.person});
  @override
  State<TkLeaveScreen> createState() => _TkLeaveScreenState();
}

class _TkLeaveScreenState extends State<TkLeaveScreen> {
  Map<String, dynamic>? _info;
  Object? _error;
  String? _typeId;
  DateTime? _from, _to;
  String? _half;   // null | first | second
  final _reason = TextEditingController();
  final _ref = WfApi.newRef();
  bool _sending = false;
  bool _sent = false;
  String? _fieldError;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _reason.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final i = await WfTimekeeper.leaveInfo(widget.person.id);
      if (mounted) setState(() { _info = i; _error = null; });
    } catch (e) {
      if (mounted) setState(() => _error = e);
    }
  }

  List<Map> get _types => [for (final t in (_info?['types'] as List? ?? const [])) if (t is Map) t];
  Map? get _type => _types.where((t) => '${t['id']}' == _typeId).firstOrNull;
  bool get _oneDay => _from != null && _to != null && WfTimekeeper.day(_from!) == WfTimekeeper.day(_to!);

  Future<void> _pick(bool from) async {
    // v10.10 (run 1, T7): the keyboard stays closed after the date picker (it hid the errors), and
    // the last day cannot be picked before the first day at all
    FocusManager.instance.primaryFocus?.unfocus();
    final now = DateTime.now();
    final first = from || _from == null ? DateTime(now.year - 1) : _from!;
    var initial = (from ? _from : _to) ?? _from ?? now;
    if (initial.isBefore(first)) initial = first;
    final d = await showDatePicker(context: context,
        initialDate: initial, firstDate: first, lastDate: DateTime(now.year + 1, 12, 31));
    FocusManager.instance.primaryFocus?.unfocus();
    if (d == null) return;
    setState(() {
      if (from) { _from = d; if (_to == null || _to!.isBefore(d)) _to = d; } else { _to = d; }
      if (!_oneDay) _half = null;
      _fieldError = null;
    });
  }

  Future<void> _send() async {
    if (_sending) return;
    FocusManager.instance.primaryFocus?.unfocus();   // T7: the error is never behind the keyboard
    if (_typeId == null || _from == null || _to == null || _reason.text.trim().isEmpty) {
      setState(() => _fieldError = 'Choose the leave type and dates, and write the reason.');
      return;
    }
    if (_to!.isBefore(_from!)) {
      setState(() => _fieldError = 'The last day cannot be before the first day.');
      return;
    }
    setState(() { _sending = true; _fieldError = null; });
    try {
      final r = await WfTimekeeper.leave({
        'clientRef': _ref,
        'recordedAt': WfApi.utcIso(DateTime.now()),
        'personId': widget.person.id,
        'leaveTypeId': _typeId,
        'from': WfTimekeeper.day(_from!),
        'to': WfTimekeeper.day(_to!),
        if (_half != null) 'halfDay': _half,
        'reason': _reason.text.trim(),
      }, widget.person.name);
      if (!mounted) return;
      _sent = true;
      Navigator.of(context).pop(true);
      AppToast.show(r.queued ? 'Saved on the phone, sends when online' : 'Leave for ${widget.person.name} sent to HR (${r.answer?['code'] ?? ''})', tone: ToastTone.success);
    } catch (e) {
      if (mounted) setState(() => _fieldError = errorText(e));
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final items = [for (final i in (_info?['items'] as List? ?? const [])) if (i is Map) i];
    return tkDiscardGuard(context, filled: () => !_sent && (_reason.text.trim().isNotEmpty || _typeId != null || _from != null), child: BannerScaffold(
      banner: selfBanner(context, eyebrow: 'TIMEKEEPER', title: 'Leave', subtitle: widget.person.name),
      onRefresh: _load,
      bottomBar: _info == null ? null : AppBottomBar(child: AppButton(label: 'Send to HR', icon: Icons.send_rounded, loading: _sending, onPressed: _sending ? null : _send)),
      children: [
        tkPersonHeader(widget.person),
        if (_info == null && _error == null) const Padding(padding: EdgeInsets.all(40), child: Center(child: CircularProgressIndicator())),
        // Owner (17 Oct): never an error — nothing saved yet: AppNoDataYet
        if (_info == null && _error != null)
          AppNoDataYet(what: 'the leave types and balances', onRefresh: _load),
        if (_info != null) ...[
          if (_fieldError != null) AppInfoBanner(icon: Icons.error_outline_rounded, tone: InfoTone.danger, message: _fieldError!),
          if (_info!['_cached'] == true)
            const AppInfoBanner(icon: Icons.cloud_off_rounded, message: 'Saved copy — you are offline. Balances may have changed; the request is sent when you are online.', tone: InfoTone.warning),
          SectionCard(number: 1, title: 'Leave', children: [
            DropdownButtonFormField<String>(
              value: _typeId,
              isExpanded: true,
              decoration: fieldDecoration('Leave type *'),
              items: [
                for (final t in _types)
                  DropdownMenuItem(value: '${t['id']}', child: Text('${t['name']}${t['balance'] == null ? '' : ' · ${t['balance']} left'}')),
              ],
              onChanged: (v) => setState(() { _typeId = v; if (_type?['halfDayAllowed'] != true) _half = null; }),
            ),
            Row(children: [
              Expanded(child: OutlinedButton.icon(onPressed: () => _pick(true), icon: const Icon(Icons.event_rounded),
                  label: Text(_from == null ? 'From *' : foDay(_from!)))),
              const SizedBox(width: 10),
              Expanded(child: OutlinedButton.icon(onPressed: () => _pick(false), icon: const Icon(Icons.event_rounded),
                  label: Text(_to == null ? 'To *' : foDay(_to!)))),
            ]),
            if (_oneDay && _type?['halfDayAllowed'] == true)
              Wrap(spacing: 8, children: [
                for (final h in const [(null, 'Full day'), ('first', 'First half'), ('second', 'Second half')])
                  ChoiceChip(label: Text(h.$2), selected: _half == h.$1, onSelected: (_) => setState(() => _half = h.$1)),
              ]),
            TextField(controller: _reason, maxLines: 3, maxLength: 500, decoration: fieldDecoration('Reason *'),
                onChanged: (_) { if (_fieldError != null) setState(() => _fieldError = null); }),
            if (_fieldError != null) Text(_fieldError!, style: TextStyle(color: AppColors.error)),
          ]),
          if (items.isNotEmpty)
            SectionCard(title: 'Earlier requests', children: [
              for (final i in items)
                Padding(padding: const EdgeInsets.symmetric(vertical: 6), child: Row(children: [
                  Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text('${i['code'] ?? ''} · ${niceDate(i['from'])} – ${niceDate(i['to'])}', style: AppUi.body),
                    if ('${i['reason'] ?? ''}'.isNotEmpty) Text('${i['reason']}', style: AppUi.caption),
                    if ('${i['decision_note'] ?? ''}'.isNotEmpty) Text('HR: ${i['decision_note']}', style: AppUi.caption),
                  ])),
                  stateChip('${i['status']}'),
                ])),
            ]),
        ],
        const SizedBox(height: 48),
      ],
    ));
  }
}

// Timekeeper review (16 Oct): one Terminate page — choose the person from the crew (employees and
// wagers), reason required; the same POST /timekeeper/terminations, HR still confirms. The person
// leaves Attendance at once; below, the terminations I raised with their status and reasons.
// Round 3: tabs Wagers / Employees, a searchable picker, the person's card, a reason list (sent as
// "<Reason>: <remarks>" plus reasonCode), remarks required. Round 4: reasonCode plus the remarks
// alone as reason (the label when empty); remarks required only for Other.
class TkTerminateScreen extends StatefulWidget {
  const TkTerminateScreen({super.key});
  @override
  State<TkTerminateScreen> createState() => _TkTerminateScreenState();
}

class _TkTerminateScreenState extends State<TkTerminateScreen> {
  List<Map<String, dynamic>>? _crew;
  List<Map<String, dynamic>> _items = const [], _waiting = const [];
  bool Function(Map) _hidden = _none;   // termination pending / confirmed: not offered
  static bool _none(Map _) => false;
  Object? _error;
  bool _wagers = true;
  Map<String, dynamic>? _person;
  String? _reason;                      // a label of _reasons
  // 26 Oct (stale-data audit): the company's reasons from /timekeeper/home when it sends them
  List<(String, String)> _reasons = WfTimekeeper.termReasons;
  DateTime _last = DateTime.now();
  final _remarks = TextEditingController();
  String _ref = WfApi.newRef();
  bool _sending = false;
  String? _err;

  @override
  void initState() {
    super.initState();
    WfTimekeeper.cachedHome().then((h) { if (h != null && !_homeFresh) _setReasons(h); });
    _loadHome();
    _load();
  }

  bool _homeFresh = false;   // 26 Oct (stale-data audit): the kept copy never overwrites the fresh one

  Future<void> _loadHome() async {
    try {
      final h = await WfTimekeeper.home();
      _homeFresh = true;
      _setReasons(h);
    } catch (_) {}
  }

  void _setReasons(Map h) {
    if (!mounted) return;
    final l = WfTimekeeper.termReasonsOf(h);
    setState(() {
      _reasons = l;
      if (_reason != null && !l.any((r) => r.$1 == _reason)) _reason = null;   // a reason HR removed
    });
  }

  @override
  void dispose() {
    _remarks.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final (items, hidden) = await WfTimekeeper.terminations();
    final sent = await WfTimekeeper.sentRequests();
    if (mounted) setState(() { _items = items; _hidden = hidden; _waiting = WfTimekeeper.unlistedSent(sent, items, 'termination'); });
    try {
      final c = await WfTimekeeper.crew();
      if (mounted) setState(() { _crew = WfTimekeeper.approved(WfTimekeeper.items(c)); _error = null; });
    } catch (e) {
      if (mounted) setState(() => _error = e);
    }
  }

  List<Map<String, dynamic>> get _people =>
      WfTimekeeper.byTab([for (final r in _crew ?? const <Map<String, dynamic>>[]) if (!_hidden(r)) r], _wagers ? 'wager' : 'employee');

  Future<void> _pick() async {
    FocusManager.instance.primaryFocus?.unfocus();
    final r = await tkPickPerson(context, _people, title: _wagers ? 'Choose a wager' : 'Choose an employee');
    if (r != null && mounted) setState(() { _person = r; _err = null; });
  }

  void _reset() => setState(() { _person = null; _reason = null; _remarks.clear(); _ref = WfApi.newRef(); _last = DateTime.now(); });

  Future<void> _send() async {
    if (_sending) return;
    FocusManager.instance.primaryFocus?.unfocus();   // T7: the keyboard does not come back after the dialog
    final row = _person;
    if (row == null || _reason == null) {
      setState(() => _err = 'Choose the person and the reason.');
      return;
    }
    // round 4: remarks are required only for Other
    final remarksErr = WfTimekeeper.remarksError(WfTimekeeper.reasonCode(_reason!, _reasons), _remarks.text);
    if (remarksErr != null) {
      setState(() => _err = remarksErr);
      return;
    }
    final person = TkPerson.of(row);
    final ok = await showDialog<bool>(context: context, builder: (ctx) => AlertDialog(
      title: const Text('Request termination?'),
      content: Text('${person.name}, last working day ${foDay(_last)}. HR confirms or rejects it.'),
      actions: [
        AppButton(label: 'Cancel', kind: AppButtonKind.secondary, height: 44, onPressed: () => Navigator.pop(ctx, false)),
        AppButton(label: 'Send request', kind: AppButtonKind.danger, height: 44, onPressed: () => Navigator.pop(ctx, true)),
      ],
    ));
    FocusManager.instance.primaryFocus?.unfocus();
    if (ok != true || !mounted) return;
    setState(() { _sending = true; _err = null; });
    try {
      final r = await WfTimekeeper.terminate({
        'clientRef': _ref,
        'recordedAt': WfApi.utcIso(DateTime.now()),
        'personId': person.id,
        'lastWorkingDay': WfTimekeeper.day(_last),
        'reason': WfTimekeeper.reasonText(_reason!, _remarks.text),
        'reasonCode': WfTimekeeper.reasonCode(_reason!, _reasons),
      }, person.name);
      if (!mounted) return;
      AppToast.show(r.queued ? 'Saved on the phone, sends when online' : 'Termination request ${r.answer?['code'] ?? ''} sent to HR', tone: ToastTone.success);
      _reset();
      await _load();
    } catch (e) {
      if (mounted) setState(() => _err = errorText(e));
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = _person;
    String s(dynamic v) => v == null ? '' : '$v'.trim();
    return tkDiscardGuard(context, filled: () => _remarks.text.trim().isNotEmpty, child: BannerScaffold(
      banner: selfBanner(context, eyebrow: 'TIMEKEEPER', title: 'Terminate', subtitle: 'HR confirms or rejects'),
      onRefresh: () => Future.wait([_load(), _loadHome()]),   // 26 Oct (stale-data audit): the reasons too
      bottomBar: AppBottomBar(child: AppButton(label: 'Request termination', icon: Icons.person_off_rounded, kind: AppButtonKind.danger,
          loading: _sending, onPressed: _sending || _crew == null ? null : _send)),
      children: [
        const AppInfoBanner(icon: Icons.info_outline_rounded, message: 'Nothing changes until HR confirms. The person leaves Attendance at once; if HR rejects, they come back.'),
        AppTabs(labels: const ['Wagers', 'Employees'], index: _wagers ? 0 : 1,
            onChanged: (i) => setState(() { _wagers = i == 0; _person = null; })),
        if (_crew == null && _error == null) const Padding(padding: EdgeInsets.all(40), child: Center(child: CircularProgressIndicator())),
        // Owner (17 Oct): never an error — nothing saved yet: AppNoDataYet
        if (_crew == null && _error != null)
          AppNoDataYet(what: 'your crew', onRefresh: _load),
        if (_crew != null)
          SectionCard(number: 1, title: 'Request', children: [
            OutlinedButton.icon(
              icon: const Icon(Icons.person_search_rounded),
              label: Text(p == null ? (_wagers ? 'Choose a wager *' : 'Choose an employee *') : 'Change person'),
              onPressed: _pick,
            ),
            if (p != null)
              AppCard(child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                TkAvatar(row: p, headers: null),
                const SizedBox(width: 12),
                Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(s(p['full_name']), style: AppUi.title.copyWith(fontSize: 15), maxLines: 1, overflow: TextOverflow.ellipsis),
                  if (s(p['code']).isNotEmpty) Text('ID: ${s(p['code'])}', style: AppUi.caption),
                  if (s(p['phone']).isNotEmpty) Text('Contact: ${s(p['phone'])}', style: AppUi.caption),
                  if (s(p['father_name']).isNotEmpty) Text('Father: ${s(p['father_name'])}', style: AppUi.caption),
                  if (s(p['designation']).isNotEmpty) Text(s(p['designation']), style: AppUi.caption),
                ])),
              ])),
            DropdownButtonFormField<String>(
              value: _reason,
              isExpanded: true,
              decoration: fieldDecoration('Reason *'),
              items: [for (final (label, _) in _reasons) DropdownMenuItem(value: label, child: Text(label))],
              onChanged: (v) => setState(() { _reason = v; _err = null; }),
            ),
            TextField(controller: _remarks, maxLines: 4, minLines: 3, maxLength: 500, decoration: fieldDecoration(_reason != null && WfTimekeeper.reasonCode(_reason!, _reasons) == 'OTHER' ? 'Remarks *' : 'Remarks (optional)'),
                onChanged: (_) { if (_err != null) setState(() => _err = null); }),
            OutlinedButton.icon(
              icon: const Icon(Icons.event_rounded),
              label: Text('Last working day: ${foDay(_last)}'),
              onPressed: () async {
                FocusManager.instance.primaryFocus?.unfocus();
                final now = DateTime.now();
                final d = await showDatePicker(context: context, initialDate: _last, firstDate: now.subtract(const Duration(days: 60)), lastDate: now.add(const Duration(days: 60)));
                FocusManager.instance.primaryFocus?.unfocus();
                if (d != null) setState(() => _last = d);
              },
            ),
            if (_err != null) Text(_err!, style: TextStyle(color: AppColors.error)),
          ]),
        Padding(padding: const EdgeInsets.fromLTRB(4, 12, 4, 0), child: Text('Terminations', style: AppUi.title.copyWith(fontSize: 15))),
        for (final w in _waiting) tkSentCard(w),
        if (_items.isEmpty && _waiting.isEmpty)
          const AppEmptyState(icon: Icons.assignment_rounded, title: 'No requests', message: 'Terminations you send for your crew show here.'),
        for (final r in _items) tkRequestCard(r, 'termination'),
        const SizedBox(height: 48),
      ],
    ));
  }
}

/// v10.10 (run 1, DCODE): leaving a form with something typed asks first (the reason was lost
/// silently on Back).
Widget tkDiscardGuard(BuildContext context, {required bool Function() filled, required Widget child}) => PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop) return;
        final nav = Navigator.of(context);
        if (!filled()) {
          nav.pop();
          return;
        }
        final go = await showDialog<bool>(context: context, builder: (c) => AlertDialog(
          title: const Text('Leave this form?'),
          content: const Text('What you typed is not sent and will be lost.'),
          actions: [
            AppButton(label: 'Stay', kind: AppButtonKind.secondary, height: 44, onPressed: () => Navigator.pop(c, false)),
            AppButton(label: 'Discard', kind: AppButtonKind.danger, height: 44, onPressed: () => Navigator.pop(c, true)),
          ],
        ));
        if (go == true && nav.mounted) nav.pop();
      },
      child: child,
    );

// Contract (15 Oct): the person's face (crew photo, or the wager request's while pending).
Widget tkPersonHeader(TkPerson p) => AppCard(child: Row(children: [
      TkAvatar(row: {'id': p.id, 'full_name': p.name, 'pending': p.pending, if (p.requestRef != null) '_unsentWager': true},
          headers: null, request: p.pending),
      const SizedBox(width: 12),
      Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(p.name, style: AppUi.title),
        if (p.code.isNotEmpty) Text(p.code, style: AppUi.caption),
      ])),
    ]));
