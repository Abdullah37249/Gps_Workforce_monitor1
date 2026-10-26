// ═══════════════════════════════════════════════════════════════════════════
// crm_visit_screen.dart — Visit a customer (v10.8, D-104, MOBILE_API.md §25.5)
//
// Check-in: the customer (a contact or one of my leads, or the planned visit opened from Today),
// GPS fix, camera-only photos (≤ maxPhotos), then the check-in — never refused, flagged instead
// (outside the customer radius, no map point, mock GPS, photo used before, sent later).
// Check-out: GPS fix + outcome + next step. The visit in progress is kept on the phone, so it can
// be checked out after the app was closed. Offline: photos, check-in and check-out are queued in
// that order (the check-out names the check-in until its id is known).
// ═══════════════════════════════════════════════════════════════════════════
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../AppColors.dart';
import '../../Services/wf_api.dart';
import '../../Services/wf_crm.dart';
import '../../Services/wf_field_ops.dart';
import '../../ui/app_ui.dart';
import '../../ui/unsaved_guard.dart';
import '../SelfService/self_service_ui.dart';
import 'crm_widgets.dart';

class CrmVisitScreen extends StatefulWidget {
  /// The visit in progress kept on this phone (WfCrm.openVisit), if any.
  final Map<String, dynamic>? resume;
  /// A planned (or in-progress) visit from the activities list.
  final Map? activity;
  /// The customer, when opened from a contact ({kind: contact, id, name}).
  final Map? customer;
  const CrmVisitScreen({super.key, this.resume, this.activity, this.customer});
  @override
  State<CrmVisitScreen> createState() => _CrmVisitScreenState();
}

class _CrmVisitScreenState extends State<CrmVisitScreen> {
  Map<String, dynamic>? _home;
  Map<String, dynamic>? _open;   // the visit in progress: {ref, id?, subject, customer, at, flags}
  Map? _customer;                 // {kind: contact|lead, id, name}
  final String _ref = WfApi.newRef();   // the check-in's clientRef (one per screen)
  final List<FoPhoto> _photos = [];
  final _subject = TextEditingController(text: 'Visit');
  FoFix? _fix;
  String? _fixError;
  bool _locating = false, _saving = false;
  Map<String, dynamic>? _result;  // the check-in answer (distance, flags)
  bool _clockedIn = true;          // v10.10 (run 1, CR8): told when a visit starts outside working time

  @override
  void initState() {
    super.initState();
    // 26 Oct (stale-data audit): the kept rules at once, then the fresh /crm/home (radius, max photos)
    crmHomeLive((h) { if (mounted && h != null) setState(() => _home = h); });
    SharedPreferences.getInstance().then((p) { if (mounted) setState(() => _clockedIn = p.getBool('isClockedIn') ?? false); });
    final a = widget.activity;
    _customer = widget.customer;
    if (widget.resume != null) {
      _open = widget.resume;
    } else if (a != null && a['check_in_at'] != null) {
      _open = {'id': a['id'], 'subject': a['subject'], 'customer': a['contact_name'] ?? a['lead_name'] ?? a['company_name'] ?? a['deal_title'], 'at': a['check_in_at']};
    } else if (a != null) {
      _customer = {'kind': 'activity', 'id': a['id'], 'name': a['contact_name'] ?? a['lead_name'] ?? a['company_name'] ?? a['deal_title'] ?? a['subject']};
      _subject.text = '${a['subject'] ?? 'Visit'}';
    }
    _locate();
  }

  @override
  void dispose() {
    _subject.dispose();
    super.dispose();
  }

  int get _maxPhotos => int.tryParse('${(_home?['rules'] as Map?)?['maxPhotos'] ?? 5}') ?? 5;

  Future<void> _locate() async {
    setState(() { _locating = true; _fixError = null; });
    try {
      final f = await FoFix.take();
      if (mounted) setState(() => _fix = f);
    } catch (e) {
      if (mounted) setState(() => _fixError = WfCrm.locationError);
    } finally {
      if (mounted) setState(() => _locating = false);
    }
  }

  Future<void> _pickCustomer() async {
    final picked = await showModalBottomSheet<Map>(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(AppUi.rSheet))),
      builder: (_) => const _CustomerPicker(),
    );
    if (picked != null) setState(() => _customer = picked);
  }

  Future<void> _checkIn() async {
    if (_saving) return;
    if (_customer == null) { showError(context, const WfApiError(400, 'VALIDATION', 'Choose the customer you are visiting')); return; }
    if (_fix == null) { showError(context, const WfApiError(400, 'VALIDATION', 'Capture your location first')); return; }
    if (_photos.isEmpty) { showError(context, const WfApiError(400, 'VALIDATION', 'Take at least one photo')); return; }
    // v10.10 (run 1, CR8): not clocked in — the visit is still recorded, but the user decides knowingly
    if (!_clockedIn) {
      final go = await showDialog<bool>(context: context, barrierDismissible: false, builder: (c) => AlertDialog(
        title: const Text('You are not clocked in'),
        content: Text('This visit will be outside your working time. Clock in first if you are at work.', style: AppUi.caption),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Go back')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Check in anyway')),
        ],
      ));
      if (go != true || !mounted) return;
    }
    setState(() => _saving = true);
    try {
      // v10.10 (run 1, CR6): the visit time is the tap time — a fix taken when the form opened is taken again
      if (WfCrm.fixTooOld(_fix!.at, DateTime.now())) {
        final old = _fix;
        await _locate();
        if (!mounted) return;
        _fix ??= old;   // no new fix: the earlier one is still the best place we have
      }
      final c = _customer!;
      final body = <String, dynamic>{
        'clientRef': _ref, 'subject': _subject.text.trim().isEmpty ? 'Visit' : _subject.text.trim(), 'customer': c['name'],
        if (c['kind'] == 'activity') 'activityId': c['id'], if (c['kind'] == 'contact') 'contactId': c['id'], if (c['kind'] == 'lead') 'leadId': c['id'],
        'at': WfApi.utcIso(_fix!.at), 'lat': _fix!.lat, 'lng': _fix!.lng, 'accuracy': _fix!.accuracy, 'mock': _fix!.mock,
      };
      final r = await WfCrm.checkIn(body, _photos);
      if (!mounted) return;
      final open = await WfCrm.openVisit();
      if (!mounted) return;
      setState(() { _result = r.answer; _open = open; _photos.clear(); });
      showDone(context, r.queued ? 'Checked in on this phone — sent when you are online' : 'Checked in');
    } catch (e) {
      if (mounted) showError(context, e);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  bool _checkingOut = false;   // a second tap while the location / sheet is open is ignored

  Future<void> _checkOut() async {
    if (_checkingOut) return;
    setState(() => _checkingOut = true);
    try {
      await _checkOutFlow();
    } finally {
      if (mounted) setState(() => _checkingOut = false);
    }
  }

  Future<void> _checkOutFlow() async {
    // Audit (15 Oct): check-out needs a fresh fix — the old one (check-in time/place) is never reused
    setState(() => _fix = null);
    await _locate();
    if (!mounted) return;
    if (_fix == null) {
      showError(context, WfApiError(400, 'VALIDATION', '${WfCrm.locationError}. Tap Check out to try again.'));
      return;
    }
    final o = _open!;
    // Audit (15 Oct): no server id and no check-in ref — nothing to check out against (never send 'null')
    if (o['id'] == null && o['ref'] == null) {
      showError(context, const WfApiError(400, 'VALIDATION', 'This visit cannot be found on the phone. Pull to refresh the list and try again.'));
      return;
    }
    // v10.10 (CRM rules): check-out not before check-in (the fix time is never in the future)
    final inAt = DateTime.tryParse('${o['at'] ?? ''}');
    if (inAt != null && _fix!.at.isBefore(inAt)) {
      showError(context, const WfApiError(400, 'VALIDATION', 'Check-out cannot be before check-in — check the phone clock'));
      return;
    }
    final done = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      isDismissible: false,   // v10.10 (run 1, G4): the 2nd tap of a double tap must not close it
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(AppUi.rSheet))),
      builder: (_) => CrmOutcomeSheet(title: 'Check out', subtitle: '${o['customer'] ?? o['subject'] ?? ''}', name: '${o['customer'] ?? ''}', doneAt: _fix!.at.toLocal(),
          onSave: (outcome, result, next) => WfCrm.checkOut(visitId: o['id']?.toString(), checkInRef: '${o['ref'] ?? o['id']}', body: {
                'at': WfApi.utcIso(_fix!.at), 'lat': _fix!.lat, 'lng': _fix!.lng, 'accuracy': _fix!.accuracy, 'outcome': outcome, 'result': result, 'next': next,
              })),
    );
    if (done == true && mounted) Navigator.pop(context, true);
  }

  Widget _gpsCard() => AppCard(
        color: _fix == null ? AppColors.warningBg : AppColors.successBg,
        borderColor: Colors.transparent,
        onTap: _locating ? null : _locate,
        child: Row(children: [
          Icon(_fix == null ? Icons.gps_not_fixed_rounded : Icons.gps_fixed_rounded, color: _fix == null ? AppColors.warning : AppColors.success),
          const SizedBox(width: 10),
          Expanded(child: Text(
            _locating ? 'Getting your location…'
                : _fix != null ? 'Accuracy ${_fix!.accuracy.round()} m${_fix!.mock ? ' · mock GPS' : ''}'
                : (_fixError ?? 'Capture your location'),
            style: AppUi.body.copyWith(fontSize: 13))),
          Text(_locating ? '' : 'Refresh', style: TextStyle(fontWeight: FontWeight.w700, color: AppColors.tealLight)),
        ]),
      );

  @override
  Widget build(BuildContext context) {
    final o = _open;
    if (o != null) {
      final flags = [for (final f in ((_result?['flags'] ?? o['flags']) as List? ?? const [])) WfCrm.flagLabel('$f')];
      final code = '${_result?['code'] ?? o['code'] ?? ''}';
      return BannerScaffold(
        // v10.10 (run 1, CR8): the visit code is shown (VIS-…) once the server gave it
        banner: selfBanner(context, eyebrow: code.isEmpty || code == 'null' ? 'CRM · VISIT' : 'CRM · VISIT $code',
            title: '${o['customer'] ?? o['subject'] ?? 'Visit'}', subtitle: 'Checked in ${foWhen(o['at'])}'),
        bottomBar: AppBottomBar(child: AppButton(label: 'Check out', icon: Icons.logout_rounded, loading: _checkingOut, onPressed: _checkOut)),
        children: [
          AppInfoBanner(icon: Icons.timelapse_rounded, tone: InfoTone.info,
              message: o['id'] == null ? 'Visit in progress (saved on this phone, sent when you are online).' : 'Visit in progress. Check out when you leave.'),
          if (_result?['distanceM'] != null)
            InfoRow('Distance to customer', '${_result!['distanceM']} m (allowed ${_result!['allowedM'] ?? '–'} m)'),
          if (flags.isNotEmpty) FoFlagChips(flags),
          const SizedBox(height: 10),
          _gpsCard(),
        ],
      );
    }
    final rules = (_home?['rules'] as Map?) ?? const {};
    // v10.10 (run 1, G3): Back with photos taken or a customer picked asks first
    return UnsavedGuard(
      isDirty: () => _photos.isNotEmpty || (widget.activity == null && widget.customer == null && _customer != null),
      child: BannerScaffold(
      banner: selfBanner(context, eyebrow: 'CRM · VISIT', title: 'Check in', subtitle: 'At the customer, with a photo'),
      bottomBar: AppBottomBar(child: AppButton(label: 'Check in', icon: Icons.login_rounded, loading: _saving, onPressed: _checkIn)),
      children: [
        if (!_clockedIn)
          const AppInfoBanner(icon: Icons.schedule_rounded, tone: InfoTone.warning,
              message: 'You are not clocked in. A visit now is outside your working time.'),
        SectionCard(number: 1, title: 'Customer', children: [
          CrmPickField(label: 'Who are you visiting? *', value: '${_customer?['name'] ?? ''}',
              onTap: widget.activity != null || widget.customer != null ? null : _pickCustomer),   // Audit (15 Oct): fixed → read-only
          TextField(controller: _subject, maxLength: 200, decoration: fieldDecoration('Purpose')),
        ]),
        SectionCard(number: 2, title: 'Location & photos', children: [
          _gpsCard(),
          if (rules['visitRadiusM'] != null)
            Text('Stand at the customer: visits further than ${rules['visitRadiusM']} m from their map point are flagged.', style: AppUi.caption),
          // Audit (15 Oct): the camera-only wording follows rules.cameraOnly from /crm/home (shown when unknown)
          Text('Photos * (${rules['cameraOnly'] == false ? '' : 'camera only, '}up to $_maxPhotos)', style: AppUi.caption),
          FoPhotoStrip(photos: _photos, max: _maxPhotos, onChanged: () => setState(() {}), fix: () => _fix),
        ]),
      ],
      ),
    );
  }
}

/// Contacts and my open leads (from the server, or the last copy when offline).
class _CustomerPicker extends StatefulWidget {
  const _CustomerPicker();
  @override
  State<_CustomerPicker> createState() => _CustomerPickerState();
}

class _CustomerPickerState extends State<_CustomerPicker> {
  List<Map> _all = const [];
  String _q = '';
  bool _loading = true;
  bool _failed = false;   // Audit (15 Oct): a list could not be loaded (offline, no copy) — not "nothing found"

  @override
  void initState() {
    super.initState();
    () async {
      final out = <Map>[];
      var failed = false;
      try {
        for (final c in WfCrm.items(await WfCrm.contacts())) {
          out.add({'kind': 'contact', 'id': c['id'], 'name': c['full_name'], 'sub': [c['code'], c['company_name'], c['phone']].where((x) => x != null).join(' · ')});
        }
      } catch (_) { failed = true; }
      try {
        for (final l in WfCrm.items(await WfCrm.leads())) {
          out.add({'kind': 'lead', 'id': l['id'], 'name': l['full_name'], 'sub': ['Lead ${l['code']}', l['company_name'], l['phone']].where((x) => x != null).join(' · ')});
        }
      } catch (_) { failed = true; }
      if (mounted) setState(() { _all = out; _failed = failed; _loading = false; });
    }();
  }

  @override
  Widget build(BuildContext context) {
    final rows = _all.where((e) => '${e['name']} ${e['sub']}'.toLowerCase().contains(_q.toLowerCase())).toList();
    return SafeArea(
      child: Padding(
        padding: EdgeInsets.only(bottom: MediaQuery.of(context).viewInsets.bottom),
        child: SizedBox(
          height: MediaQuery.of(context).size.height * 0.7,
          child: Column(children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
              child: TextField(autofocus: true, onChanged: (v) => setState(() => _q = v),
                  decoration: fieldDecoration('Search contacts and leads…', suffix: const Icon(Icons.search_rounded))),
            ),
            Expanded(
              child: _loading
                  ? const Center(child: CircularProgressIndicator())
                  : rows.isEmpty
                      ? Center(child: Text(_failed
                          // Owner (17 Oct): never an error — nothing saved on this phone yet
                          ? 'Nothing to show yet. We’ll show your customers here as soon as the phone is connected.'
                          : 'Nothing found. Add the contact first.', style: AppUi.caption, textAlign: TextAlign.center))
                      : ListView.builder(
                          itemCount: rows.length,
                          itemBuilder: (_, i) => ListTile(
                            leading: Icon(rows[i]['kind'] == 'lead' ? Icons.person_search_rounded : Icons.contacts_rounded, color: AppColors.tealLight),
                            title: Text('${rows[i]['name']}'),
                            subtitle: Text('${rows[i]['sub']}'),
                            onTap: () => Navigator.pop(context, rows[i]),
                          ),
                        ),
            ),
          ]),
        ),
      ),
    );
  }
}
