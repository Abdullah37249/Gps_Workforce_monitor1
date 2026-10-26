// ═══════════════════════════════════════════════════════════════════════════
// tk_wager_screen.dart — Add wager and My requests (v10.10, D-117, MOBILE_API §27.4)
//   A new daily-wage worker: short form, ID in the country's format, camera photo (required),
//   ID card photos (optional), pay basis daily | monthly + rate. Waits for HR approval; works offline.
//   409 DUPLICATE_ID shows who already has that ID; 409 SEAT_LIMIT; field errors
//   under the field. Leaving a filled form asks first and can keep a draft (v10.10, phone test).
// ═══════════════════════════════════════════════════════════════════════════
import 'dart:convert';

import 'package:flutter/material.dart';
// UI (15 Oct): dialog TextButtons → AppButton (same actions).
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../AppColors.dart';
import '../../Services/wf_api.dart';
import '../../Services/wf_auth.dart';
import '../../Services/wf_field_ops.dart';
import '../../Services/wf_identity.dart';
import '../../Services/wf_refresh.dart';
import '../../Services/wf_timekeeper.dart';
import '../../ui/app_toast.dart';
import '../../ui/app_ui.dart';
import '../../ui/wf_identity_fields.dart';
import '../FieldOps/fo_widgets.dart';
import '../SelfService/self_service_ui.dart';
import 'tk_crew_screen.dart' show TkAvatar;
import '../../Services/wf_errors.dart';

class TkWagerFormScreen extends StatefulWidget {
  const TkWagerFormScreen({super.key});
  @override
  State<TkWagerFormScreen> createState() => _TkWagerFormScreenState();
}

class _TkWagerFormScreenState extends State<TkWagerFormScreen> {
  Map<String, dynamic>? _home;
  IdentityRules _id = WfIdentity.rules;
  final _name = TextEditingController(), _cnic = TextEditingController(), _phone = TextEditingController(),
      _rate = TextEditingController(), _note = TextEditingController();
  String? _gender, _deptId, _jobId, _siteId, _payBasis, _shiftId;
  DateTime? _dob;
  DateTime _joining = DateTime.now();
  final List<FoPhoto> _photo = [], _front = [], _back = [];
  final Map<String, String> _errors = {};
  String? _topError;
  bool _sending = false;
  String _ref = WfApi.newRef();
  String _refKey = '';
  bool _draftRestored = false;
  bool _sentOk = false;
  static const String kDraft = 'wf_tk_wager_draft';

  @override
  void initState() {
    super.initState();
    _restoreDraft();
    WfIdentity.load().then((r) { if (mounted) setState(() => _id = r); });
    // 26 Oct (stale-data audit): the kept copy never overwrites a fresh one that came back first
    WfTimekeeper.cachedHome().then((h) {
      if (mounted && h != null && !_homeFresh) setState(() { _home = h; _payBasis ??= '${(h['lists'] is Map ? (h['lists'] as Map)['defaultPayBasis'] : null) ?? 'daily'}'; });
    });
    WfTimekeeper.home().then((h) {
      _homeFresh = true;
      if (mounted) setState(() { _home = h; _payBasis ??= '${(h['lists'] is Map ? (h['lists'] as Map)['defaultPayBasis'] : null) ?? 'daily'}'; });
    }).catchError((_) {});
  }

  bool _homeFresh = false;

  @override
  void dispose() {
    for (final c in [_name, _cnic, _phone, _rate, _note]) { c.dispose(); }
    super.dispose();
  }

  /// The typed part of the form (photos are not kept in a draft).
  Map<String, dynamic> _draft() => tkWagerDraft(
        name: _name.text, cnic: _cnic.text, phone: _phone.text, rate: _rate.text, note: _note.text,
        gender: _gender, deptId: _deptId, jobId: _jobId, siteId: _siteId, shiftId: _shiftId, payBasis: _payBasis, dob: _dob, joining: _joining);

  bool get _filled => tkWagerFilled(_draft()) || _photo.isNotEmpty || _front.isNotEmpty || _back.isNotEmpty;

  Future<void> _restoreDraft() async {
    try {
      final raw = (await SharedPreferences.getInstance()).getString(kDraft);
      if (raw == null || !mounted) return;
      final d = Map<String, dynamic>.from(jsonDecode(raw) as Map);
      setState(() {
        _name.text = '${d['name'] ?? ''}';
        _cnic.text = '${d['cnic'] ?? ''}';
        _phone.text = '${d['phone'] ?? ''}';
        _rate.text = '${d['rate'] ?? ''}';
        _note.text = '${d['note'] ?? ''}';
        _gender = d['gender'] as String?;
        _deptId = d['deptId'] as String?;
        _jobId = d['jobId'] as String?;
        _siteId = d['siteId'] as String?;
        _shiftId = d['shiftId'] as String?;
        _payBasis = d['payBasis'] as String? ?? _payBasis;
        _dob = DateTime.tryParse('${d['dob'] ?? ''}');
        _joining = DateTime.tryParse('${d['joining'] ?? ''}') ?? _joining;
        _draftRestored = true;
      });
    } catch (_) {}
  }

  static Future<void> _clearDraft() async {
    try { await (await SharedPreferences.getInstance()).remove(kDraft); } catch (_) {}
  }

  /// Back on a filled form: keep a draft, discard it, or stay.
  Future<void> _confirmLeave() async {
    final choice = await showDialog<String>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Leave this form?'),
        content: const Text('What you typed can be kept as a draft. Photos are not kept.'),
        actions: [
          AppButton(label: 'Stay', kind: AppButtonKind.secondary, height: 44, onPressed: () => Navigator.pop(c, 'stay')),
          AppButton(label: 'Discard', kind: AppButtonKind.danger, height: 44, onPressed: () => Navigator.pop(c, 'discard')),
          AppButton(label: 'Keep draft', kind: AppButtonKind.primary, height: 44, onPressed: () => Navigator.pop(c, 'keep')),
        ],
      ),
    );
    if (!mounted || choice == null || choice == 'stay') return;
    if (choice == 'keep') {
      try { await (await SharedPreferences.getInstance()).setString(kDraft, jsonEncode(_draft())); } catch (_) {}
    } else {
      await _clearDraft();
    }
    if (mounted) Navigator.of(context).pop();
  }

  Map get _lists => _home?['lists'] is Map ? _home!['lists'] as Map : const {};
  List<Map> _l(String k) => [for (final e in (_lists[k] as List? ?? const [])) if (e is Map) e];
  List<Map> get _sites {
    final s = _l('sites');
    if (s.isNotEmpty) return s;
    final tk = _home?['timekeeper'];
    return tk is Map ? [for (final e in (tk['sites'] as List? ?? const [])) if (e is Map) e] : const [];
  }

  // Timekeeper review (16 Oct): the designations offered for the chosen department; all of them
  // while the server sends no department link on lists.jobs
  List<Map>? get _linkedJobs => tkJobsOfDept(_l('jobs'), _deptId);
  List<Map> get _jobs => _linkedJobs ?? _l('jobs');
  bool get _noJobs => _deptId != null && _linkedJobs != null && _linkedJobs!.isEmpty;

  Widget _drop(String label, List<Map> items, String? value, String Function(Map) text, void Function(String?) on, {String? error}) =>
      DropdownButtonFormField<String>(
        value: items.any((e) => '${e['id']}' == value) ? value : null,
        isExpanded: true,
        decoration: fieldDecoration(label).copyWith(errorText: error, errorMaxLines: 3),
        items: [for (final e in items) DropdownMenuItem(value: '${e['id']}', child: Text(text(e), overflow: TextOverflow.ellipsis))],
        onChanged: on,
      );

  Future<void> _send() async {
    if (_sending) return;
    _errors.clear();
    _topError = null;
    if (_name.text.trim().length < 2) _errors['fullName'] = 'Write the full name';
    if (_gender == null) _errors['gender'] = 'Choose';
    final (idErr, idNorm) = idCheck(_cnic.text, _id);
    if (_cnic.text.trim().isEmpty) {
      _errors['cnic'] = 'Required';
    } else if (idErr != null) {
      _errors['cnic'] = idErr;
    }
    final (phErr, phNorm) = phoneCheck(_phone.text, _id);
    if (phErr != null && _phone.text.trim().isNotEmpty) _errors['phone'] = phErr;
    final rateErr = tkRateError(_rate.text, _payBasis);   // v10.10 (run 1, T10)
    if (rateErr != null) _errors['rate'] = rateErr;
    if (_photo.isEmpty) _topError = 'Take a photo of the person.';
    if (_noJobs) _topError = kTkNoDesignations;   // Timekeeper review (16 Oct): blocks the request
    // Timekeeper review (16 Oct): the shift to apply is required when the server lists shifts
    final shifts = tkShifts(_lists);
    if (shifts != null && shifts.isEmpty) {
      _topError = kTkNoShifts;
    } else if (shifts != null && !shifts.any((x) => '${x['id']}' == _shiftId)) {
      _errors['shiftPolicyId'] = 'Choose the shift';
    }
    if (_errors.isNotEmpty || _topError != null) {
      setState(() {});
      return;
    }
    // a changed form is a new request (a retry of the same form keeps its clientRef)
    final key = [_name.text.trim(), idNorm, _rate.text.trim(), _payBasis].join('|');
    if (_refKey.isNotEmpty && _refKey != key) _ref = WfApi.newRef();
    _refKey = key;
    setState(() => _sending = true);
    try {
      final r = await WfTimekeeper.addWager({
        'clientRef': _ref,
        'recordedAt': WfApi.utcIso(DateTime.now()),
        'fullName': _name.text.trim(),
        'gender': _gender,
        'cnic': idNorm,
        if (phNorm.isNotEmpty) 'phone': phNorm,
        if (_dob != null) 'dateOfBirth': WfTimekeeper.day(_dob!),
        'joiningDate': WfTimekeeper.day(_joining),
        if (_deptId != null) 'departmentId': _deptId,
        if (_jobId != null && _jobs.any((j) => '${j['id']}' == _jobId)) 'jobId': _jobId,
        if (_siteId != null) 'siteId': _siteId,
        if (tkShifts(_lists) != null && _shiftId != null) 'shiftPolicyId': _shiftId,
        'payBasis': _payBasis ?? 'daily',
        'rate': _rate.text.trim(),
        if (_note.text.trim().isNotEmpty) 'note': _note.text.trim(),
      }, photo: _photo.first, idFront: _front.firstOrNull, idBack: _back.firstOrNull);
      await _clearDraft();
      if (!mounted) return;
      _sentOk = true;
      Navigator.of(context).pop(true);
      AppToast.show(r.queued ? 'Saved on the phone, sends when online' : 'Request ${r.answer?['code'] ?? ''} sent to HR', tone: ToastTone.success);
    } on WfApiError catch (e) {
      if (!mounted) return;
      if (e.code == 'DUPLICATE_ID') {
        final ex = e.data?['existing'] is Map ? e.data!['existing'] as Map : const {};
        setState(() => _errors['cnic'] = 'Already belongs to ${ex['name'] ?? 'someone'}${ex['code'] == null ? '' : ' (${ex['code']})'}${ex['status'] == null ? '' : ', ${ex['status']}'}');
      } else if (e.code == 'SEAT_LIMIT') {
        setState(() => _topError = e.message.isEmpty ? "No free employee seat in the company's package. Ask HR." : WfErrors.fieldText(e));
      } else if (e.field != null) {
        setState(() => _errors[e.field!] = WfErrors.fieldText(e));
      } else {
        setState(() => _topError = WfErrors.fieldText(e));
      }
    } catch (e) {
      if (mounted) setState(() => _topError = errorText(e));
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final pay = [for (final p in (_lists['payBasis'] as List? ?? const ['daily', 'monthly'])) '$p'];
    return PopScope(
      // canPop false: a typed field does not rebuild the screen, so the check runs at the moment of
      // leaving (Navigator.pop after sending is not held back by PopScope)
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        if (_sentOk || !_filled) {
          Navigator.of(context).pop();
        } else {
          _confirmLeave();
        }
      },
      child: BannerScaffold(
      banner: selfBanner(context, eyebrow: 'TIMEKEEPER', title: 'Add wager', subtitle: 'Waits for HR approval'),
      bottomBar: AppBottomBar(child: AppButton(label: 'Send to HR', icon: Icons.send_rounded, loading: _sending, onPressed: _sending ? null : _send)),
      children: [
        if (_draftRestored)
          AppInfoBanner(icon: Icons.restore_rounded, tone: InfoTone.info, message: 'Your draft is back. Take the photos again.',
              actionLabel: 'Start over', onAction: () async {
                await _clearDraft();
                if (!mounted) return;
                setState(() {
                  for (final c in [_name, _cnic, _phone, _rate, _note]) { c.clear(); }
                  _gender = _deptId = _jobId = _siteId = _shiftId = null;
                  _dob = null;
                  _joining = DateTime.now();
                  _draftRestored = false;
                });
              }),
        if (_topError != null) AppInfoBanner(icon: Icons.error_outline_rounded, message: _topError!, tone: InfoTone.danger),
        SectionCard(number: 1, title: 'Person', children: [
          TextField(controller: _name, maxLength: 120, textCapitalization: TextCapitalization.words,
              onChanged: (_) { if (_errors.remove('fullName') != null) setState(() {}); },
              decoration: fieldDecoration('Full name *').copyWith(errorText: _errors['fullName'])),
          Wrap(spacing: 8, children: [
            for (final g in const [('male', 'Male'), ('female', 'Female'), ('other', 'Other')])
              ChoiceChip(label: Text(g.$2), selected: _gender == g.$1, onSelected: (_) => setState(() { _gender = g.$1; _errors.remove('gender'); })),
          ]),
          if (_errors['gender'] != null) Text('Choose the gender', style: TextStyle(color: AppColors.error, fontSize: 12)),
          TextField(controller: _cnic,
              maxLength: _id.nationalIds.map((t) => t.mask?.length ?? 30).reduce((a, b) => a > b ? a : b),
              keyboardType: _id.nationalIds.every((t) => t.mask != null) ? TextInputType.number : TextInputType.text,
              inputFormatters: [IdMaskFormatter(_id.nationalIds)],
              onChanged: (_) { if (_errors.remove('cnic') != null) setState(() {}); },
              decoration: fieldDecoration('${idLabel(_id)} *', hint: idHint(_id)).copyWith(errorText: _errors['cnic'], errorMaxLines: 3)),
          TextField(controller: _phone, maxLength: 20, keyboardType: TextInputType.phone, inputFormatters: [PhoneFormatter(_id.country)],
              onChanged: (_) { if (_errors.remove('phone') != null) setState(() {}); },
              decoration: fieldDecoration('Phone', hint: phoneHint(_id)).copyWith(errorText: _errors['phone'])),
          OutlinedButton.icon(icon: const Icon(Icons.cake_rounded), label: Text(_dob == null ? 'Date of birth (optional)' : 'Born ${foDay(_dob!)}'),
              onPressed: () async {
                final d = await showDatePicker(context: context, initialDate: _dob ?? DateTime(1990), firstDate: DateTime(1940), lastDate: DateTime.now());
                if (d != null) setState(() => _dob = d);
              }),
          Text('Photo of the person *', style: AppUi.caption),
          FoPhotoStrip(photos: _photo, max: 1, label: 'Photo', onChanged: () => setState(() => _topError = null)),
        ]),
        SectionCard(number: 2, title: 'Work', children: [
          OutlinedButton.icon(icon: const Icon(Icons.event_available_rounded), label: Text('Joining date: ${foDay(_joining)}'),
              onPressed: () async {
                final now = DateTime.now();
                final d = await showDatePicker(context: context, initialDate: _joining, firstDate: now.subtract(const Duration(days: 60)), lastDate: now.add(const Duration(days: 60)));
                if (d != null) setState(() => _joining = d);
              }),
          if (_l('departments').isNotEmpty) _drop('Department', _l('departments'), _deptId, (e) => '${e['name']}', (v) => setState(() {
            _deptId = v;
            if (!_jobs.any((j) => '${j['id']}' == _jobId)) _jobId = null;   // a designation of the old department
            _errors.remove('jobId');
            if (_topError == kTkNoDesignations) _topError = null;
          })),
          // Timekeeper review (16 Oct): only the designations of the chosen department
          if (_noJobs)
            const AppInfoBanner(icon: Icons.info_outline_rounded, message: kTkNoDesignations, tone: InfoTone.warning)
          else if (_jobs.isNotEmpty)
            _drop('Designation', _jobs, _jobId, (e) => '${e['title'] ?? e['name']}', (v) => setState(() { _jobId = v; _errors.remove('jobId'); }),
                error: _errors['jobId']),   // 400 "This designation is not in the chosen department…"
          // Timekeeper review (16 Oct): shift to apply — hidden for an older server without lists.shifts
          if (tkShifts(_lists) case final shifts?)
            if (shifts.isEmpty)
              const AppInfoBanner(icon: Icons.info_outline_rounded, message: kTkNoShifts, tone: InfoTone.warning)
            else
              DropdownButtonFormField<String>(
                value: shifts.any((x) => '${x['id']}' == _shiftId) ? _shiftId : null,
                isExpanded: true,
                itemHeight: null,
                decoration: fieldDecoration('Shift *').copyWith(errorText: _errors['shiftPolicyId'], errorMaxLines: 3),
                selectedItemBuilder: (_) => [for (final x in shifts) Text('${x['name'] ?? x['code'] ?? ''}', overflow: TextOverflow.ellipsis)],
                items: [
                  for (final x in shifts)
                    DropdownMenuItem(value: '${x['id']}', child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                      Text('${x['name'] ?? x['code'] ?? ''}', overflow: TextOverflow.ellipsis),
                      if ('${x['summary'] ?? ''}'.isNotEmpty) Text('${x['summary']}', style: AppUi.caption, overflow: TextOverflow.ellipsis),
                    ])),
                ],
                onChanged: (v) => setState(() { _shiftId = v; _errors.remove('shiftPolicyId'); }),
              ),
          if (_sites.isNotEmpty) _drop('Site', _sites, _siteId, (e) => '${e['name']}', (v) => setState(() => _siteId = v)),
          Wrap(spacing: 8, children: [
            for (final p in pay)
              ChoiceChip(label: Text(p == 'monthly' ? 'Monthly salary' : p == 'daily' ? 'Daily wage' : p), selected: _payBasis == p,
                  onSelected: (_) => setState(() => _payBasis = p)),
          ]),
          TextField(controller: _rate, keyboardType: const TextInputType.numberWithOptions(decimal: true),
              // v10.10 (run 1, T10): digits and one decimal point only (a pasted "abc-1.5.5" is refused)
              inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[0-9.]')), tkRateFormatter],
              onChanged: (_) { if (_errors.remove('rate') != null) setState(() {}); },
              decoration: fieldDecoration(_payBasis == 'monthly' ? 'Monthly salary *' : 'Daily rate *').copyWith(errorText: _errors['rate'])),
        ]),
        SectionCard(number: 3, title: 'ID card (optional)', children: [
          Row(children: [
            Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('Front', style: AppUi.caption),
              FoPhotoStrip(photos: _front, max: 1, label: 'Front', onChanged: () => setState(() {})),
            ])),
            Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('Back', style: AppUi.caption),
              FoPhotoStrip(photos: _back, max: 1, label: 'Back', onChanged: () => setState(() {})),
            ])),
          ]),
          TextField(controller: _note, maxLines: 2, maxLength: 500, decoration: fieldDecoration('Note for HR')),
        ]),
        const SizedBox(height: 48),
      ],
    ),
    );
  }
}

class TkRequestsScreen extends StatefulWidget {
  const TkRequestsScreen({super.key});
  @override
  State<TkRequestsScreen> createState() => _TkRequestsScreenState();
}

class _TkRequestsScreenState extends State<TkRequestsScreen> with WfRefreshOnChange<TkRequestsScreen> {
  // 26 Oct (stale-data audit): a request HR approved / rejected changes on the open screen
  @override
  Set<String> get refreshTopics => const {'timekeeper'};
  @override
  void onServerChange() => _load();

  Map<String, dynamic>? _data;
  Object? _error;
  List<Map<String, dynamic>> _local = const [];
  String? _status;   // null = all
  Map<String, String>? _headers;
  int _kind = 0;     // v10.10 (run 1, T5): 0 new wagers · 1 leave and termination for my crew
  List<Map<String, dynamic>>? _sent;

  @override
  void initState() {
    super.initState();
    WfAuth.headers().then((h) { if (mounted) setState(() => _headers = h); });
    _load();
  }

  Future<void> _load() async {
    await WfFieldOps.syncQueue();
    // v10.11 (run 1 T5/T8): the server lists leave / termination now; the phone's copy only adds
    // what is still waiting to send (and stands in when the list cannot be read)
    WfTimekeeper.sentRequests().then((l) { if (mounted) setState(() => _sent = l); });
    _loadCrewRequests();
    final q = await WfFieldOps.queuedItems();
    final local = [for (final i in q) if (i['kind'] == 'tk_wager') Map<String, dynamic>.from(i['body'] as Map)];
    try {
      final r = await WfTimekeeper.requests();
      if (mounted) setState(() { _data = r; _local = local; _error = null; });
    } catch (e) {
      if (mounted) setState(() { _error = e; _local = local; });
    }
  }

  List<Map<String, dynamic>> get _items => [for (final e in (_data?['items'] as List? ?? const [])) if (e is Map) Map<String, dynamic>.from(e)];

  @override
  Widget build(BuildContext context) {
    final items = _items;
    final waiting = WfTimekeeper.unsentRequests(_local, items);
    final c = _data?['counts'] is Map ? _data!['counts'] as Map : const {};
    final shown = _status == null ? items : items.where((i) => i['status'] == _status).toList();
    return BannerScaffold(
      banner: selfBanner(context, eyebrow: 'TIMEKEEPER', title: 'My requests', subtitle: 'Last 90 days'),
      onRefresh: _load,
      children: [
        AppTabs(labels: const ['New wagers', 'Leave & termination'], index: _kind, onChanged: (i) => setState(() => _kind = i)),
        const SizedBox(height: 10),
        if (_kind == 1) ..._crewRequests()
        else ...[
        if (_data != null)
          // v10.10 (run 1, T11): one row that scrolls, never a chip wrapped onto a line of its own
          SizedBox(height: 40, child: ListView(scrollDirection: Axis.horizontal, children: [
            Padding(padding: const EdgeInsets.only(right: 8),
                child: ChoiceChip(label: Text('All ${items.length}'), selected: _status == null, onSelected: (_) => setState(() => _status = null))),
            for (final s in const [('pending', 'Pending'), ('approved', 'Approved'), ('rejected', 'Rejected')])
              Padding(padding: const EdgeInsets.only(right: 8),
                  child: ChoiceChip(label: Text('${s.$2} ${c[s.$1] ?? 0}'), selected: _status == s.$1, onSelected: (_) => setState(() => _status = s.$1))),
          ])),
        if (_status == null || _status == 'pending')
          for (final w in waiting)
            AppCard(child: Row(children: [
              Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('${w['fullName'] ?? ''}', style: AppUi.title.copyWith(fontSize: 15), maxLines: 1, overflow: TextOverflow.ellipsis),
                Text('${w['cnic'] ?? ''}', style: AppUi.caption),
              ])),
              const StatusChip(label: 'Waiting to send', tone: ChipTone.info, icon: Icons.schedule_send_rounded),
            ])),
        if (_data == null && _error == null) const Padding(padding: EdgeInsets.all(40), child: Center(child: CircularProgressIndicator())),
        // Owner (17 Oct): never an error — nothing saved yet: AppNoDataYet
        if (_data == null && _error != null)
          AppNoDataYet(what: 'your requests', onRefresh: _load),
        if (_data != null && shown.isEmpty && waiting.isEmpty)
          const AppEmptyState(icon: Icons.assignment_rounded, title: 'No requests', message: 'Wagers you add show here until HR decides.'),
        for (final r in shown)
          AppCard(child: Row(children: [
            TkAvatar(row: r, headers: _headers, request: true),
            const SizedBox(width: 12),
            Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('${r['full_name'] ?? ''}', style: AppUi.title.copyWith(fontSize: 15), maxLines: 1, overflow: TextOverflow.ellipsis),
              Text([
                r['code'],
                if (r['employee_code'] != null) 'Employee ${r['employee_code']}',
                if (r['pay_basis'] != null) '${r['pay_basis'] == 'monthly' ? 'Monthly' : 'Daily'} ${r['rate'] ?? ''}',
                niceDate(r['created_at']),
              ].where((e) => e != null && '$e'.trim().isNotEmpty).join(' · '), style: AppUi.caption),
              if (r['decided_at'] != null)
                Text('${r['status'] == 'approved' ? 'Approved' : 'Decided'} ${niceDate(r['decided_at'])}${r['decided_by_label'] == null ? '' : ' by ${r['decided_by_label']}'}', style: AppUi.caption),
              if (r['status'] == 'rejected' && '${r['reason'] ?? ''}'.isNotEmpty)
                Text('Reason: ${r['reason']}', style: AppUi.caption.copyWith(color: AppColors.error)),
            ])),
            stateChip('${r['status']}'),
          ])),
        ],
        const SizedBox(height: 48),
      ],
    );
  }

  // ── v10.11 (run 1 T5/T8): leave and termination from GET /timekeeper/requests ──

  String _reqKind = 'leave';            // leave | termination
  String? _reqStatus;                   // null = all
  final Map<String, Map<String, dynamic>> _reqData = {};
  final Map<String, Object> _reqError = {};

  Future<void> _loadCrewRequests() async {
    final kind = _reqKind;
    try {
      final r = await WfTimekeeper.crewRequests(kind);
      if (mounted) setState(() { _reqData[kind] = r; _reqError.remove(kind); });
    } catch (e) {
      if (mounted) setState(() => _reqError[kind] = e);
    }
  }

  /// T5: the leave and termination requests I raised for my crew — the server's list with counts
  /// and decisions; ones still on this phone are shown on top as "Waiting to send". Without the
  /// server's list (offline, older server) the copy kept on the phone is shown as before.
  List<Widget> _crewRequests() {
    final kind = _reqKind;
    final data = _reqData[kind], err = _reqError[kind];
    final items = [for (final e in (data?['items'] as List? ?? const [])) if (e is Map) Map<String, dynamic>.from(e)];
    final c = data?['counts'] is Map ? data!['counts'] as Map : const {};
    final shown = _reqStatus == null ? items : items.where((i) => i['status'] == _reqStatus).toList();
    final waiting = WfTimekeeper.unlistedSent(_sent ?? const [], items, kind);
    final total = c['total'] ?? c['all'] ?? items.length;
    return [
      AppTabs(labels: const ['Leave', 'Termination'], index: kind == 'leave' ? 0 : 1, onChanged: (i) {
        setState(() { _reqKind = i == 0 ? 'leave' : 'termination'; _reqStatus = null; });
        _loadCrewRequests();
      }),
      const SizedBox(height: 10),
      if (data != null)
        SizedBox(height: 40, child: ListView(scrollDirection: Axis.horizontal, children: [
          Padding(padding: const EdgeInsets.only(right: 8),
              child: ChoiceChip(label: Text('All $total'), selected: _reqStatus == null, onSelected: (_) => setState(() => _reqStatus = null))),
          for (final s in WfTimekeeper.requestStatuses(kind))
            Padding(padding: const EdgeInsets.only(right: 8),
                child: ChoiceChip(label: Text('${s.$2} ${c[s.$1] ?? 0}'), selected: _reqStatus == s.$1, onSelected: (_) => setState(() => _reqStatus = s.$1))),
        ])),
      if (_reqStatus == null || _reqStatus == 'pending')
        for (final w in waiting) tkSentCard(w),
      if (data == null && err == null) const Padding(padding: EdgeInsets.all(40), child: Center(child: CircularProgressIndicator())),
      if (data == null && err != null) ...[
        // Owner (17 Oct): never an error — what this phone sent is shown; nothing at all yet: AppNoDataYet
        if (waiting.isEmpty && !(_sent ?? const <Map<String, dynamic>>[]).any((r) => r['kind'] == kind && r['status'] != 'waiting'))
          AppNoDataYet(what: 'these requests', onRefresh: _loadCrewRequests),
        for (final r in (_sent ?? const <Map<String, dynamic>>[]))
          if (r['kind'] == kind && r['status'] != 'waiting') tkSentCard(r),
      ],
      if (data != null && shown.isEmpty && waiting.isEmpty)
        AppEmptyState(icon: Icons.assignment_rounded, title: 'No requests',
            message: kind == 'leave' ? 'Leave you ask for your crew shows here.' : 'Terminations you send for your crew show here.'),
      for (final r in shown) tkRequestCard(r, kind),
    ];
  }
}

// Timekeeper review (16 Oct): the request cards are shared with the Terminate page.

String tkPersonLine(Map r) => [r['person_name'] ?? r['personName'], r['person_code']]
    .where((e) => e != null && '$e'.trim().isNotEmpty).join(' · ');

Widget tkRequestCard(Map r, String kind) {
  final status = '${r['status'] ?? ''}';
  final part = '${r['day_part'] ?? ''}';
  final days = r['days'];
  return AppCard(child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
    Icon(kind == 'termination' ? Icons.person_off_rounded : Icons.beach_access_rounded, color: AppColors.tealLight),
    const SizedBox(width: 12),
    Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text(tkPersonLine(r), style: AppUi.title.copyWith(fontSize: 15), maxLines: 1, overflow: TextOverflow.ellipsis),
      Text([
        r['code'],
        if (kind == 'leave' && r['type'] != null) r['type'],
        if (kind == 'leave' && r['from'] != null)
          r['to'] == null || '${r['to']}'.startsWith('${r['from']}') ? niceDate(r['from']) : '${niceDate(r['from'])} – ${niceDate(r['to'])}',
        if (kind == 'leave' && (part == 'first' || part == 'second')) '$part half',
        if (kind == 'leave' && days != null) '$days ${days == 1 ? 'day' : 'days'}',
        if (kind == 'termination' && r['last_working_day'] != null) 'last day ${niceDate(r['last_working_day'])}',
        if (kind == 'termination') WfTimekeeper.reasonLabel(r['reason_code']),   // round 4
      ].where((e) => e != null && '$e'.trim().isNotEmpty).join(' · '), style: AppUi.caption),
      if ('${r['reason'] ?? ''}'.isNotEmpty) Text('Reason: ${r['reason']}', style: AppUi.caption),
      Text('Sent ${niceDate(r['recorded_at'] ?? r['created_at'], withTime: true)}', style: AppUi.caption),
      if (r['decided_at'] != null)
        Text('Decided ${niceDate(r['decided_at'], withTime: true)}${r['decided_by_label'] == null ? '' : ' by ${r['decided_by_label']}'}',
            style: AppUi.caption),
      if ('${r['decision_note'] ?? ''}'.isNotEmpty)
        Text('Note from the office: ${r['decision_note']}',
            style: AppUi.caption.copyWith(color: status == 'rejected' ? AppColors.error : null)),
      if (status == 'cancelled')
        Text('Cancelled${r['cancelled_at'] == null ? '' : ' ${niceDate(r['cancelled_at'], withTime: true)}'}'
            '${'${r['cancel_reason'] ?? ''}'.isEmpty ? '' : ': ${r['cancel_reason']}'}', style: AppUi.caption),
    ])),
    // a confirmed termination looks like an approval ("Confirmed", not the raw word)
    status == 'confirmed'
        ? StatusChip(label: 'Confirmed', tone: toneOfState('approved'), icon: iconOfState('approved'))
        : stateChip(status),
  ]));
}

/// A request kept on this phone (still waiting to send, or the offline copy).
Widget tkSentCard(Map r) => AppCard(child: Row(children: [
      Icon(r['kind'] == 'termination' ? Icons.person_off_rounded : Icons.beach_access_rounded, color: AppColors.tealLight),
      const SizedBox(width: 12),
      Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('${r['personName'] ?? ''}', style: AppUi.title.copyWith(fontSize: 15), maxLines: 1, overflow: TextOverflow.ellipsis),
        Text([
          r['kind'] == 'termination' ? 'Termination' : 'Leave',
          if (r['code'] != null) r['code'],
          if (r['kind'] == 'termination' && r['lastWorkingDay'] != null) 'last day ${niceDate(r['lastWorkingDay'])}',
          if (r['kind'] == 'leave' && r['from'] != null)
            r['to'] == null || r['to'] == r['from'] ? niceDate(r['from']) : '${niceDate(r['from'])} – ${niceDate(r['to'])}',
        ].join(' · '), style: AppUi.caption),
        Text('Sent ${niceDate(r['at'], withTime: true)}', style: AppUi.caption),
        if ('${r['note'] ?? ''}'.isNotEmpty) Text('Note from the office: ${r['note']}', style: AppUi.caption),
      ])),
      r['status'] == 'waiting'
          ? const StatusChip(label: 'Waiting to send', tone: ChipTone.info, icon: Icons.schedule_send_rounded)
          : stateChip('${r['status']}'),
    ]));

const String kTkNoShifts = 'No shifts available yet — ask HR';

/// Pure (Timekeeper review, 16 Oct): the shifts offered on the wager form (lists.shifts[{id, code,
/// name, summary}]). null when the server sends no `shifts` key (an older server: the field is
/// hidden); [] blocks the request.
List<Map>? tkShifts(Map lists) {
  final l = lists['shifts'];
  if (l is! List) return null;
  return [for (final e in l) if (e is Map) e];
}

const String kTkNoDesignations = 'No designations in this department yet — ask HR';

/// Pure (Timekeeper review, 16 Oct): the designations (lists.jobs) of department [deptId] —
/// `departmentId` (or the older `department_id`); null there is company-wide and fits every
/// department. Before a department is chosen only the company-wide ones. null when no job carries
/// the key at all (an older server): then every job is offered, as before.
List<Map>? tkJobsOfDept(List<Map> jobs, String? deptId) {
  if (!jobs.any((j) => j.containsKey('departmentId') || j.containsKey('department_id'))) return null;
  return jobs.where((j) {
    final d = j['departmentId'] ?? j['department_id'];
    return d == null || (deptId != null && '$d' == deptId);
  }).toList();
}

/// Pure (v10.10 run 1, T10): why the rate cannot be sent (null = fine). Empty → "Enter the …";
/// not a plain positive amount → "Enter a valid …".
String? tkRateError(String text, String? payBasis) {
  final what = payBasis == 'monthly' ? 'monthly salary' : 'daily rate';
  final t = text.trim();
  if (t.isEmpty) return 'Enter the $what';
  if (!RegExp(r'^\d+(\.\d{1,2})?$').hasMatch(t) || (double.tryParse(t) ?? 0) <= 0) return 'Enter a valid $what, e.g. 1500';
  return null;
}

/// Keeps at most one decimal point in the rate field.
final TextInputFormatter tkRateFormatter = TextInputFormatter.withFunction(
    (old, next) => '.'.allMatches(next.text).length > 1 ? old : next);

/// Pure: the typed part of the wager form as a draft.
Map<String, dynamic> tkWagerDraft({String name = '', String cnic = '', String phone = '', String rate = '', String note = '',
    String? gender, String? deptId, String? jobId, String? siteId, String? shiftId, String? payBasis, DateTime? dob, DateTime? joining}) => {
      'name': name.trim(), 'cnic': cnic.trim(), 'phone': phone.trim(), 'rate': rate.trim(), 'note': note.trim(),
      if (gender != null) 'gender': gender,
      if (deptId != null) 'deptId': deptId,
      if (jobId != null) 'jobId': jobId,
      if (siteId != null) 'siteId': siteId,
      if (shiftId != null) 'shiftId': shiftId,
      if (payBasis != null) 'payBasis': payBasis,
      if (dob != null) 'dob': dob.toIso8601String(),
      if (joining != null) 'joining': joining.toIso8601String(),
    };

/// Pure: true when the person typed or chose anything worth asking about (the pay basis and the
/// joining date are filled in by default, so they don't count).
bool tkWagerFilled(Map<String, dynamic> d) =>
    ['name', 'cnic', 'phone', 'rate', 'note'].any((k) => '${d[k] ?? ''}'.isNotEmpty) ||
    ['gender', 'deptId', 'jobId', 'siteId', 'shiftId', 'dob'].any((k) => d[k] != null);
