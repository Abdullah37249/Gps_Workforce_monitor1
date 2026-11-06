// ═══════════════════════════════════════════════════════════════════════════
// leave_screen.dart — apply for leave (full days or half day)
//
// Mobile API stage 2 (D-87). Replaces the old ORDS leave form
// (leavetable/post, local leave_application queue, LeaveViewModel):
//   • leave types + balances come from GET /leave/types (managed by HR),
//   • half day only for types that allow it (first or second half),
//   • POST /leave/preview shows the days that count before sending,
//   • a document is asked when the type needs one (always / above N days),
//   • POST /leave with one clientRef per draft (safe to send again).
// The request goes to HR in the company portal; the decision comes back to
// the Leave history screen and the inbox.
// ═══════════════════════════════════════════════════════════════════════════
import '../Services/wf_refresh.dart';
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../AppColors.dart';
import '../Services/wf_api.dart';
import '../ui/app_ui.dart';
import '../ui/online_gate.dart';
import '../ui/unsaved_guard.dart';
import 'SelfService/self_service_ui.dart';
import 'requests_common.dart';
import '../Services/wf_errors.dart';
import '../Services/wf_net_monitor.dart' show netOnline;

/// Owner (17 Oct): a load that fails with nothing on screen is never an error — a passing problem
/// (offline, timeout, server down) shows [AppNoDataYet]; a refusal (not in the plan, not found) is said neutrally.
Widget _loadProblem(Object e, String what, VoidCallback retry) => e is WfApiError && !isPassingProblem(e)
    ? AppEmptyState(icon: Icons.info_outline_rounded, title: 'Not available', message: errorText(e), actionLabel: 'Refresh', actionIcon: Icons.refresh_rounded, onAction: retry)
    // Infinix offline test (30 Oct): a leave request is sent online only — offline say so plainly
    : !netOnline(true)
        ? AppEmptyState(icon: Icons.wifi_off_rounded, title: 'Leave needs internet',
            message: 'Applying for leave is done online. Connect to the internet, then tap Refresh.',
            actionLabel: 'Refresh', actionIcon: Icons.refresh_rounded, onAction: retry)
        : AppNoDataYet(what: what, onRefresh: retry);

/// Contract (16 Oct): plain text for the leave refusals the server sends, or null for any other
/// error. LEAVE_BALANCE (old name OVER_BALANCE) adds the balance left when the message lacks it.
String? leaveRefusalText(WfApiError e) {
  final raw = e.message.trim();
  final msg = WfErrors.safeText(raw) ? raw : '';   // owner (19 Oct, errors): plain words only
  if (e.code == 'LEAVE_BALANCE' || e.code == 'OVER_BALANCE') {
    final base = msg.isEmpty ? 'Not enough leave balance for these dates.' : msg;
    final note = leaveBalanceNote(e.data, msg);   // 16 Oct: balance {available, requested}
    return note == null ? base : '$base ($note)';
  }
  if (e.code == 'NO_HALF_DAY_TYPE') {   // 6 Nov (§17.1)
    return msg.isEmpty ? 'The approver must choose how this half day is settled before approving it.' : msg;
  }
  if (e.code == 'DOCUMENT_REQUIRED') {
    return msg.isEmpty ? 'This leave needs a supporting document. Attach it and send again.' : msg;
  }
  return null;
}

/// 6 Nov (§17.1): the hours of a half day from the preview's halfTimes {start, mid, end}, or null.
String? halfDayHours(Map? halfTimes, String dayPart) {
  if (halfTimes == null) return null;
  String t(Object? v) => '${v ?? ''}'.trim();
  final start = t(halfTimes['start']), mid = t(halfTimes['mid']);
  if (dayPart == 'first_half' && start.isNotEmpty && mid.isNotEmpty) return 'Off $start–$mid; arrives at $mid';
  if (dayPart == 'second_half' && start.isNotEmpty && mid.isNotEmpty) return 'Works $start–$mid; leaves at $mid and does not return';
  return null;
}

class LeaveScreen extends StatefulWidget {
  /// Opened from the "Half Day" card: half-day types only, one date.
  final bool isHalfDayMode;
  const LeaveScreen({super.key, this.isHalfDayMode = false});

  @override
  State<LeaveScreen> createState() => _LeaveScreenState();
}

class _LeaveScreenState extends State<LeaveScreen> with WfRefreshOnChange<LeaveScreen> {
  // Owner (17 Oct): reloads by itself when HR changes this (push / heartbeat / refresh)
  @override
  Set<String> get refreshTopics => const {'leave', 'config'};   // 20 Oct: a leave-POLICY change arrives as {shift, config}
  @override
  void onServerChange() => _load();

  final _reason = TextEditingController();
  final WfDraft _draft = WfDraft();   // v10.5: a new ref when the request changed after a failure

  bool _loading = true;
  Object? _loadError;
  List<Map<String, dynamic>> _types = [];
  /// v7.1: types the employee cannot use now, with the reason (GET /leave/types → unavailable)
  List<Map<String, dynamic>> _unavailable = [];
  /// v7.1: the server's explanation for an empty list (GET /leave/types → message)
  String? _emptyMessage;
  Map<String, dynamic>? _type;

  DateTime? _from;
  DateTime? _to;
  late bool _half = widget.isHalfDayMode;
  String _halfPart = 'first_half';

  Map<String, dynamic>? _preview;
  Object? _previewError;
  bool _previewing = false;
  int _previewSeq = 0;
  Timer? _debounce;

  PickedDoc? _doc;
  String? _docFileId;
  bool _sending = false;
  bool _serverWantsDoc = false;   // Contract (16 Oct): the server answered 409/400 DOCUMENT_REQUIRED

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _reason.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _loading = _types.isEmpty;   // owner (17 Oct): a refresh by HR keeps the form on screen
      _loadError = null;
    });
    try {
      final j = await WfSelf.leaveTypes();
      final all = (j['types'] as List? ?? const []).map((e) => Map<String, dynamic>.from(e as Map)).toList();
      final un = (j['unavailable'] as List? ?? const []).map((e) => Map<String, dynamic>.from(e as Map)).toList();
      if (!mounted) return;   // v10.5: the screen may be closed by now
      setState(() {
        _types = widget.isHalfDayMode ? all.where((t) => t['allowHalfDay'] == true).toList() : all;
        // the picked type follows the new balance (or is dropped when it is no longer offered)
        if (_type != null) {
          final again = _types.where((t) => '${t['id']}' == '${_type!['id']}');
          _type = again.isEmpty ? null : again.first;
        }
        _unavailable = un;
        _emptyMessage = (j['message'] is String && (j['message'] as String).trim().isNotEmpty) ? j['message'] as String : null;
        _loading = false;
      });
      // 26 Oct (stale-data audit): the days / balance preview follows the new policy or balance
      // (a type no longer offered also clears the old preview)
      if ((_type != null && _from != null) || _preview != null) _schedulePreview();
    } catch (e) {
      if (!mounted) return;   // v10.5: the screen may be closed by now
      setState(() {
        if (_types.isEmpty) _loadError = e;   // a failed refresh keeps what is shown
        _loading = false;
      });
    }
  }

  /// 6 Nov (§17.1): on the Half Day screen the type is optional — the approver settles it
  /// (from a balance, a pay deduction, or no deduction).
  /// A server before 1.32 still needs the type: after its refusal the type is asked for again.
  bool _serverNeedsType = false;
  bool get _typeOptional => widget.isHalfDayMode && !_serverNeedsType;
  bool get _allowHalf => widget.isHalfDayMode || _type?['allowHalfDay'] == true;
  String get _dayPart => _half && _allowHalf ? _halfPart : 'full';
  DateTime? get _end => _half ? _from : _to;

  Map<String, dynamic> get _docRule => Map<String, dynamic>.from((_type?['document'] as Map?) ?? const {'required': 'never'});
  bool get _docNeeded => _serverWantsDoc || _preview?['documentRequired'] == true || _docRule['required'] == 'always';

  void _schedulePreview() {
    _debounce?.cancel();
    setState(() {
      _preview = null;
      _previewError = null;
    });
    if ((_type == null && !_typeOptional) || _from == null || _end == null) return;
    _debounce = Timer(const Duration(milliseconds: 350), _runPreview);
  }

  Future<void> _runPreview() async {
    final type = _type, from = _from, to = _end;
    if ((type == null && !_typeOptional) || from == null || to == null) return;
    // v10.5 (audit MEDIUM): only the answer to the LATEST choice is shown (a slow earlier answer
    // used to overwrite it)
    final seq = ++_previewSeq;
    setState(() => _previewing = true);
    try {
      final p = await WfSelf.leavePreview(leaveTypeId: type == null ? null : '${type['id']}', from: from, to: to, dayPart: _dayPart);
      if (mounted && seq == _previewSeq) setState(() { _preview = p; _previewError = null; });
    } catch (e) {
      // Server before 1.32 refuses a half-day preview without a type: ask for the type instead
      if (mounted && seq == _previewSeq && type == null && e is WfApiError && (e.status == 400 || e.status == 422)
          && leaveRefusalText(e) == null) {
        setState(() { _serverNeedsType = true; _previewError = null; });
        return;
      }
      if (mounted && seq == _previewSeq) setState(() => _previewError = e);
    } finally {
      if (mounted && seq == _previewSeq) setState(() => _previewing = false);
    }
  }

  Future<void> _pickDate({required bool start}) async {
    final now = DateTime.now();
    final first = DateTime(now.year - 1, 1, 1);
    final initial = (start ? _from : (_to ?? _from)) ?? now;
    final d = await showDatePicker(
      context: context,
      initialDate: initial.isBefore(first) ? now : initial,
      firstDate: start ? first : (_from ?? first),
      lastDate: DateTime(now.year + 1, 12, 31),
    );
    if (d == null) return;
    setState(() {
      if (start) {
        _from = d;
        if (_to == null || _to!.isBefore(d)) _to = d;
      } else {
        _to = d;
      }
    });
    _schedulePreview();
  }

  Future<void> _submit() async {
    if ((_type == null && !_typeOptional) || _from == null || _end == null) {
      showError(context, WfApiError(400, 'MISSING', _typeOptional ? 'Choose the date.' : 'Choose the leave type and the dates.'));
      return;
    }
    if (_reason.text.trim().length < 3) {
      showError(context, const WfApiError(400, 'MISSING', 'Enter the reason for the leave.'));
      return;
    }
    if (_docNeeded && _doc == null) {
      showError(context, const WfApiError(400, 'DOCUMENT_REQUIRED', 'This leave needs a supporting document. Attach it first.'));
      return;
    }
    // v10.12 (P1 feedback): busy guard before any await + online-only gate.
    if (!await OnlineGate.begin(context, _sending, (v) => setState(() => _sending = v))) return;
    try {
      if (_doc != null && _docFileId == null) {
        _docFileId = await WfSelf.uploadDocument(_doc!.bytes, kind: 'leave_document', fileName: _doc!.name);
      }
      if (!mounted) return;
      final r = await WfWait.run(context, () => WfSelf.leaveCreate(
        clientRef: _draft.refFor([_type?['id'], _from, _end, _dayPart, _reason.text.trim(), _docFileId]),
        leaveTypeId: _type == null ? null : '${_type!['id']}',
        from: _from!,
        to: _end!,
        dayPart: _dayPart,
        reason: _reason.text.trim(),
        documentFileId: _docFileId,
      ), what: WfWait.saving);
      if (!mounted) return;
      await showDialog<void>(
        context: context,
        builder: (c) => AppDialog(
          icon: Icons.check_circle_rounded,
          title: 'Leave request sent',
          message: WfSelf.sentText(r, 'Request ${r['code'] ?? ''} was sent to HR for approval. You will get a notification when it is decided.'),
          actions: [AppButton(label: 'OK', onPressed: () => Navigator.pop(c))],
        ),
      );
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (!mounted) return;
      // Contract (16 Oct): 409 LEAVE_BALANCE (balance left) and DOCUMENT_REQUIRED in plain words
      final refusal = e is WfApiError ? leaveRefusalText(e) : null;
      if (e is WfApiError && e.code == 'DOCUMENT_REQUIRED') setState(() => _serverWantsDoc = true);
      // Server before 1.32: a half day without a type is refused as a bad request
      if (e is WfApiError && _type == null && _typeOptional && refusal == null && (e.status == 400 || e.status == 422)) {
        setState(() => _serverNeedsType = true);
        showError(context, WfApiError(e.status, 'MISSING', 'Choose the leave type for this half day, then send again.'));
        return;
      }
      showError(context, refusal == null ? e : WfApiError((e as WfApiError).status, e.code, refusal));
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  /// v10.10 (run 1, G3): Back asks before throwing away a filled form.
  bool get _dirty => _type != null || _from != null || _reason.text.trim().isNotEmpty || _doc != null;

  @override
  Widget build(BuildContext context) {
    final ready = !_loading && (_types.isNotEmpty || (_typeOptional && _loadError == null));   // Owner (17 Oct): loaded leave types stay usable on a failed refresh
    return UnsavedGuard(
      isDirty: () => !_sending && _dirty,
      child: BannerScaffold(
      banner: selfBanner(context,
          eyebrow: 'Requests',
          title: widget.isHalfDayMode ? 'Apply for half day' : 'Apply for leave',
          subtitle: 'HR approves it in the company portal'),
      bottomBar: !ready
          ? null
          : AppBottomBar(
              summary: _preview == null
                  ? null
                  : Text(
                      _preview!['isPaid'] == null
                          ? sentenceStart('${_fmtDays(_preview!['total'])} · settled at approval')
                          : sentenceStart('${_fmtDays(_preview!['total'])} ${(_preview!['isPaid'] == true) ? 'paid' : 'unpaid'} leave'),
                      style: AppUi.title.copyWith(fontSize: 13.5),
                    ),
              child: AppButton(
                label: 'Send for approval',
                icon: Icons.send_rounded,
                loading: _sending,
                onPressed: _sending || _previewError != null ? null : _submit,
              ),
            ),
      // v10.10 (run 1, R12): the form slides under a rounded edge instead of into the banner's
      // curved corners
      body: RequestFormList(onRefresh: _load, keepKeyboardRoom: ready, children: _body()),
      ),
    );
  }

  /// v7.1: leave types the employee cannot use now, greyed, each with the server's reason.
  // Compact, muted note (was a full card above Dates).
  Widget _unavailableCard() => Container(
        padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
        decoration: BoxDecoration(
          color: AppColors.neutralBg,
          borderRadius: BorderRadius.circular(18),
        ),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Icon(Icons.block_rounded, size: 14, color: AppColors.textSecondary),
            const SizedBox(width: 6),
            Text('Not available to you', style: AppUi.caption.copyWith(fontWeight: FontWeight.w700)),
          ]),
          const SizedBox(height: 6),
          for (final u in _unavailable)
            Padding(
              padding: const EdgeInsets.only(top: 2, left: 20),
              child: Text.rich(
                TextSpan(children: [
                  TextSpan(text: '${u['name'] ?? ''}', style: const TextStyle(fontWeight: FontWeight.w700)),
                  if ('${u['reason'] ?? ''}'.isNotEmpty) TextSpan(text: ' · ${u['reason']}'),
                ]),
                style: AppUi.caption.copyWith(fontSize: 12),
              ),
            ),
        ]),
      );

  List<Widget> _body() {
    if (_loading) return const [AppLoadingList(message: 'Loading leave types…')];
    // Owner (17 Oct): never an error — saved copy or AppNoDataYet
    if (_loadError != null && _types.isEmpty) {
      return [_loadProblem(_loadError!, 'your leave types', _load)];
    }
    if (_types.isEmpty && !_typeOptional) {
      return [
        AppEmptyState(
          icon: Icons.event_busy_rounded,
          title: 'No leave types',
          message: widget.isHalfDayMode && _emptyMessage == null
              ? 'None of your leave types can be taken as a half day. Please ask HR.'
              : _emptyMessage ?? 'No leave types are available to you. Please ask HR.',
        ),
        if (_unavailable.isNotEmpty) _unavailableCard(),
      ];
    }
    return [
      SectionCard(number: 1, title: 'Leave type', children: [
        FittedDropdown(child: DropdownButtonFormField<String>(
          key: ValueKey('type-$_typeOptional'),   // rebuilt when "Approver chooses" is withdrawn
          initialValue: _type?['id']?.toString() ?? (_typeOptional ? '' : null),
          isExpanded: true,
          decoration: fieldDecoration(_typeOptional ? 'Leave type (optional)' : 'Leave type'),
          items: [
            if (_typeOptional)
              const DropdownMenuItem(value: '', child: Text('Approver chooses', overflow: TextOverflow.ellipsis)),
            for (final t in _types)
              DropdownMenuItem(
                value: '${t['id']}',
                child: Text('${t['name']}${_balanceText(t)}', overflow: TextOverflow.ellipsis),
              ),
          ],
          onChanged: (v) {
            setState(() {
              _type = (v == null || v.isEmpty) ? null : _types.firstWhere((t) => '${t['id']}' == v);
              if (!_allowHalf && !widget.isHalfDayMode) _half = false;
            });
            _schedulePreview();
          },
        )),
        if (_type != null) _typeInfo(_type!)
        else if (_typeOptional)
          Text('The approver decides how this half day is settled: from a leave balance, as half a day\'s pay, or with no deduction.', style: AppUi.caption),
      ]),
      SectionCard(number: 2, title: 'Dates', children: [
        if (!widget.isHalfDayMode && _allowHalf)
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Half day'),
            subtitle: const Text('Only part of one day'),
            value: _half,
            onChanged: (v) {
              setState(() => _half = v);
              _schedulePreview();
            },
          ),
        Row(children: [
          Expanded(child: _dateBox(_half ? 'Date' : 'From', _from, () => _pickDate(start: true))),
          if (!_half) ...[
            const SizedBox(width: 10),
            Expanded(child: _dateBox('To', _to, () => _pickDate(start: false))),
          ],
        ]),
        if (_half)
          SegmentedButton<String>(
            segments: const [
              ButtonSegment(value: 'first_half', label: Text('First half'), icon: Icon(Icons.wb_sunny_outlined)),
              ButtonSegment(value: 'second_half', label: Text('Second half'), icon: Icon(Icons.nights_stay_outlined)),
            ],
            selected: {_halfPart},
            onSelectionChanged: (s) {
              setState(() => _halfPart = s.first);
              _schedulePreview();
            },
          ),
        _previewBox(),
      ]),
      SectionCard(number: 3, title: 'Reason', children: [
        TextField(
          controller: _reason,
          maxLines: 3,
          maxLength: 500,
          decoration: fieldDecoration('Reason', hint: 'e.g. Family function'),
        ),
      ]),
      if (_docNeeded || _docRule['required'] != 'never')
        SectionCard(
          number: 4,
          title: _docNeeded ? 'Supporting document (required)' : 'Supporting document',
          children: [
            if (_docRule['required'] == 'above_days' && !_docNeeded)
              Text('Needed when the leave is more than ${_fmtDays(_docRule['aboveDays'])}.', style: AppUi.caption),
            if (_doc == null)
              OutlinedButton.icon(
                onPressed: () async {
                  final d = await pickDocument(context);
                  if (d != null) {
                    if (!mounted) return;   // v10.5: the screen may be closed by now
                    setState(() {
                      _doc = d;
                      _docFileId = null;
                    });
                  }
                },
                icon: const Icon(Icons.attach_file_rounded),
                label: const Text('Attach document'),
              )
            else
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: Icon(_doc!.isPdf ? Icons.picture_as_pdf_rounded : Icons.image_rounded, color: AppColors.tealLight),
                title: Text(_doc!.name, overflow: TextOverflow.ellipsis),
                subtitle: Text(_doc!.sizeText),
                trailing: IconButton(
                  icon: const Icon(Icons.close_rounded),
                  onPressed: () => setState(() {
                    _doc = null;
                    _docFileId = null;
                  }),
                ),
              ),
          ],
        ),
      if (_unavailable.isNotEmpty) _unavailableCard(),
    ];
  }

  String _balanceText(Map<String, dynamic> t) {
    final b = t['balance'];
    if (b is Map && b['available'] != null) return ' · ${_fmtDays(b['available'])} left';
    return t['isPaid'] == true ? '' : ' · unpaid';
  }

  Widget _typeInfo(Map<String, dynamic> t) {
    final b = t['balance'];
    final chips = <Widget>[
      StatusChip(label: t['isPaid'] == true ? 'Paid' : 'Unpaid', tone: t['isPaid'] == true ? ChipTone.success : ChipTone.neutral),
      if (t['allowHalfDay'] == true) const StatusChip(label: 'Half day allowed', tone: ChipTone.info),
    ];
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Wrap(spacing: 6, runSpacing: 6, children: chips),
      if (b is Map) ...[
        const SizedBox(height: 10),
        StatStrip(items: [
          StatItem(_fmtNum(b['entitled']), 'Entitled'),
          StatItem(_fmtNum(b['taken']), 'Taken'),
          StatItem(_fmtNum(b['pending']), 'Pending', color: AppColors.warning),
          StatItem(_fmtNum(b['available']), 'Available', color: AppColors.success),
        ]),
      ],
      if ('${t['description'] ?? ''}'.isNotEmpty) ...[
        const SizedBox(height: 8),
        Text('${t['description']}', style: AppUi.caption),
      ],
    ]);
  }

  Widget _dateBox(String label, DateTime? d, VoidCallback onTap) => InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(AppUi.rInput),
        child: InputDecorator(
          decoration: fieldDecoration(label, suffix: const Icon(Icons.calendar_month_rounded)),
          // owner (17 Oct): one line that shrinks — never "Choo / se" on a narrow phone
          child: FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: Text(d == null ? 'Choose' : DateFormat('EEE, dd MMM yyyy').format(d), maxLines: 1),
          ),
        ),
      );

  Widget _previewBox() {
    if (_previewing) return const LinearProgressIndicator(minHeight: 2);
    // Owner (17 Oct): no internet / server down is not an error — a quiet note with Refresh; a refusal
    // (e.g. not enough balance) is still shown as before
    if (_previewError != null && isPassingProblem(_previewError!)) {
      return AppInfoBanner(icon: Icons.cloud_sync_outlined, message: 'The day count shows here as soon as the phone is connected.', actionLabel: 'Refresh', onAction: _runPreview);
    }
    if (_previewError != null) {
      return AppInfoBanner(icon: Icons.error_outline_rounded, tone: InfoTone.danger, message: errorText(_previewError!));
    }
    final p = _preview;
    if (p == null) return const SizedBox.shrink();
    final days = (p['days'] as List? ?? const []).map((e) => Map<String, dynamic>.from(e as Map)).toList();
    final off = days.where((d) => (d['fraction'] ?? 0) == 0).length;
    final warnings = (p['warnings'] as List? ?? const []).map((e) => '$e').toList();
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      AppInfoBanner(
        icon: Icons.event_available_rounded,
        tone: InfoTone.success,
        // v10.10 (run 1, R11): "Half a day will be counted." (it began in lower case)
        message: sentenceStart('${_fmtDays(p['total'])} will be counted'
            '${off > 0 ? ' ($off weekly off / holiday day(s) not counted)' : ''}.'),
      ),
      if (halfDayHours(p['halfTimes'] is Map ? p['halfTimes'] as Map : null, _dayPart) case final hours?) ...[
        const SizedBox(height: 8),
        AppInfoBanner(icon: Icons.schedule_rounded, message: '$hours.'),
      ],
      if (warnings.contains('backdated')) ...[
        const SizedBox(height: 8),
        const AppInfoBanner(icon: Icons.history_rounded, tone: InfoTone.warning, message: 'This leave is more than a month in the past.'),
      ],
    ]);
  }

  static String _fmtNum(dynamic v) {
    final n = double.tryParse('${v ?? ''}');
    if (n == null) return '–';
    return n == n.roundToDouble() ? n.toInt().toString() : n.toString();
  }

  static String _fmtDays(dynamic v) {
    final n = double.tryParse('${v ?? ''}') ?? 0;
    if (n == 0.5) return 'half a day';
    return '${_fmtNum(n)} day${n == 1 ? '' : 's'}';
  }
}
