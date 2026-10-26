// ═══════════════════════════════════════════════════════════════════════════
// fleet_defect_screen.dart — report a defect / breakdown (Fleet §29)
//   POST /fleet/defects {vehicleId?, kind defect|breakdown, title 3..200, description?,
//   odometerKm?, photoFileIds?[≤10] (kind fleet_damage)} → {id, code, duplicate}. Works offline.
// ═══════════════════════════════════════════════════════════════════════════
import 'package:flutter/material.dart';

import '../../AppColors.dart';
import '../../Services/wf_api.dart';
import '../../Services/wf_field_ops.dart';
import '../../Services/wf_fleet.dart';
import '../../ui/app_ui.dart';
import '../SelfService/self_service_ui.dart';
import 'fleet_widgets.dart';
import '../../Services/wf_errors.dart';

class FleetDefectScreen extends StatefulWidget {
  final Map<String, dynamic> home;
  const FleetDefectScreen({super.key, required this.home});
  @override
  State<FleetDefectScreen> createState() => _FleetDefectScreenState();
}

class _FleetDefectScreenState extends State<FleetDefectScreen> {
  final String _clientRef = WfApi.newRef();
  final _title = TextEditingController(), _description = TextEditingController(), _odometer = TextEditingController();
  final List<FoPhoto> _photos = [];
  final Map<String, String> _errors = {};
  String _kind = 'defect';
  bool _saving = false;

  late Map<String, dynamic> _h = widget.home;   // 26 Oct (stale-data audit): replaced by a fresh copy
  Map? get _vehicle => _h['vehicle'] is Map ? _h['vehicle'] as Map : null;

  @override
  void initState() {
    super.initState();
    _freshHome();
  }

  /// 26 Oct (stale-data audit): the vehicle from a fresh /fleet/home (offline: the hub's copy stays).
  Future<void> _freshHome() async {
    try {
      final h = await WfFleet.home();
      if (mounted && h['_cached'] != true) setState(() => _h = h);
    } catch (_) {}
  }

  @override
  void dispose() {
    for (final c in [_title, _description, _odometer]) { c.dispose(); }
    super.dispose();
  }

  Future<void> _save() async {
    if (_saving) return;
    _errors.clear();
    final t = WfFleet.title(_title.text);
    final o = WfFleet.odometer(_odometer.text, required: false);
    if (!t.ok) _errors['title'] = t.error!;
    if (!o.ok) _errors['odometerKm'] = o.error!;
    setState(() {});
    if (_errors.isNotEmpty) return;
    final v = _vehicle;
    final body = <String, dynamic>{
      if ((v?['vehicle_id'] ?? v?['id']) != null) 'vehicleId': '${v!['vehicle_id'] ?? v['id']}',
      'kind': _kind,
      'title': _title.text.trim(),
      if (_description.text.trim().isNotEmpty) 'description': _description.text.trim(),
      if (_odometer.text.trim().isNotEmpty) 'odometerKm': WfFleet.number(_odometer.text),
    };
    setState(() => _saving = true);
    try {
      final f = await fleetFix();
      final r = await WfFleet.defect(body, clientRef: _clientRef, photos: _photos, lat: f?.lat, lng: f?.lng);
      if (!mounted) return;
      final code = r.answer?['code'];
      showDone(context, r.queued ? fleetQueuedText : 'Reported${code == null ? '' : ' — work order $code'}');
      Navigator.pop(context, true);
    } on WfApiError catch (e) {
      if (!mounted) return;
      setState(() {
        if (e.status == 400 && e.field != null) _errors[e.field!] = WfErrors.fieldText(e);
        _errors['server'] = errorText(e);
      });
    } catch (e) {
      if (mounted) showError(context, e);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return BannerScaffold(
      banner: selfBanner(context, eyebrow: 'FLEET', title: 'Report defect', subtitle: 'Works offline too'),
      bottomBar: AppBottomBar(child: AppButton(label: 'Send report', icon: Icons.check_rounded, loading: _saving, onPressed: _save)),
      children: [
        if (_errors['server'] != null) AppInfoBanner(icon: Icons.error_outline_rounded, tone: InfoTone.danger, message: _errors['server']!),
        SectionCard(number: 1, title: 'Problem', children: [
          Text(_vehicle == null ? 'No vehicle' : fleetVehicleLabel(_vehicle), style: AppUi.title),
          Wrap(spacing: 8, children: [
            ChoiceChip(label: const Text('Defect'), selected: _kind == 'defect', onSelected: (_) => setState(() => _kind = 'defect')),
            ChoiceChip(label: const Text('Breakdown'), selected: _kind == 'breakdown', onSelected: (_) => setState(() => _kind = 'breakdown')),
          ]),
          TextField(controller: _title, maxLength: 200, textCapitalization: TextCapitalization.sentences,
              decoration: fieldDecoration('Title *').copyWith(errorText: _errors['title'])),
          TextField(controller: _description, maxLength: 4000, minLines: 3, maxLines: 8, textCapitalization: TextCapitalization.sentences,
              decoration: fieldDecoration('Description').copyWith(errorText: _errors['description'])),
          TextField(controller: _odometer, keyboardType: const TextInputType.numberWithOptions(decimal: true),
              decoration: fieldDecoration('Odometer (km)').copyWith(errorText: _errors['odometerKm'])),
        ]),
        SectionCard(number: 2, title: 'Photos', children: [
          Text('Up to ${WfFleet.maxDamagePhotos} photos', style: AppUi.caption.copyWith(color: AppColors.textSecondary)),
          FleetPhotoStrip(photos: _photos, max: WfFleet.maxDamagePhotos, onChanged: () => setState(() {})),
        ]),
      ],
    );
  }
}
