// ═══════════════════════════════════════════════════════════════════════════
// fleet_vehicle_form_screen.dart — vehicle check-out / check-in (Fleet §29)
//   POST /fleet/checkout {vehicleId, odometerKm, fuelPct?, photoFileId?, answers?, defects?,
//                         damageFileIds?, purpose?}
//   POST /fleet/checkin  {checkoutId?, odometerKm, fuelPct?, photoFileId?, answers?, defects?,
//                         damageFileIds?, reportDefect?} → workOrderId
// Odometer below the last reading is a warning, not a block (server flag odometer_below).
// Works offline (one clientRef per draft).
// ═══════════════════════════════════════════════════════════════════════════
import 'package:flutter/material.dart';

import '../../AppColors.dart';
import '../../Services/wf_api.dart';
import '../../Services/wf_field_ops.dart';
import '../../Services/wf_fleet.dart';
import '../../ui/app_ui.dart';
import '../Crm/crm_widgets.dart' show CrmPickField;
import '../SelfService/self_service_ui.dart';
import 'fleet_widgets.dart';
import '../../Services/wf_errors.dart';

class FleetVehicleFormScreen extends StatefulWidget {
  final bool checkin;
  final Map<String, dynamic> home;
  const FleetVehicleFormScreen({super.key, required this.checkin, required this.home});
  @override
  State<FleetVehicleFormScreen> createState() => _FleetVehicleFormScreenState();
}

class _FleetVehicleFormScreenState extends State<FleetVehicleFormScreen> {
  final String _clientRef = WfApi.newRef();
  final _odometer = TextEditingController(), _defects = TextEditingController(), _purpose = TextEditingController();
  final Map<String, bool?> _answers = {};
  final Map<String, TextEditingController> _notes = {};
  final List<FoPhoto> _odoPhoto = [], _damage = [];
  final Map<String, String> _errors = {};
  Set<String> _missing = {};
  Map? _vehicle;
  double? _fuelPct;
  bool _reportDefect = true, _saving = false;
  String? _warning;

  late Map<String, dynamic> _h = widget.home;   // 26 Oct (stale-data audit): replaced by a fresh copy
  Map get _rules => _h['rules'] is Map ? _h['rules'] as Map : const {};
  bool get _photoRequired => _rules['photoRequired'] == true;
  bool get _pool => _rules['poolCheckout'] == true;
  List<Map<String, dynamic>> get _items =>
      WfFleet.list((_h['checklist'] as Map?)?[widget.checkin ? 'checkin' : 'checkout']);

  @override
  void initState() {
    super.initState();
    _vehicle = _h['vehicle'] is Map ? _h['vehicle'] as Map : null;
    _freshHome();
  }

  /// 26 Oct (stale-data audit): the hub's copy may be old — checklist, rules, pool vehicles and fuel
  /// cards from a fresh /fleet/home (offline: the hub's copy stays). A vehicle the user picked stays.
  Future<void> _freshHome() async {
    try {
      final h = await WfFleet.home();
      if (!mounted || h['_cached'] == true) return;
      final oldVehicle = _h['vehicle'];
      setState(() {
        _h = h;
        if (identical(_vehicle, oldVehicle)) _vehicle = h['vehicle'] is Map ? h['vehicle'] as Map : null;
      });
    } catch (_) {}
  }

  @override
  void dispose() {
    for (final c in [_odometer, _defects, _purpose, ..._notes.values]) { c.dispose(); }
    super.dispose();
  }

  num? get _currentKm => WfFleet.toNum(_vehicle?['currentKm']);

  void _odoChanged(String v) {
    final c = WfFleet.odometer(v, currentKm: _currentKm);
    setState(() { _warning = c.warning; if (c.ok) _errors.remove('odometerKm'); });
  }

  Future<void> _pickVehicle() async {
    final pool = WfFleet.list(_h['poolVehicles']);
    final assigned = _h['vehicle'] is Map ? _h['vehicle'] as Map : null;
    final r = await showModalBottomSheet<Map>(
      context: context, backgroundColor: AppColors.cardBg, isScrollControlled: true,
      builder: (ctx) => SafeArea(child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: MediaQuery.of(ctx).size.height * 0.7),
        child: ListView(shrinkWrap: true, padding: const EdgeInsets.all(12), children: [
          Text('Vehicle', style: AppUi.title),
          if (assigned != null)
            ListTile(leading: const Icon(Icons.local_shipping_rounded), title: Text(fleetVehicleLabel(assigned)),
                subtitle: const Text('Assigned to you'), onTap: () => Navigator.pop(ctx, assigned)),
          if (pool.isEmpty) Padding(padding: const EdgeInsets.all(12), child: Text('No pool vehicles free.', style: AppUi.caption)),
          for (final v in pool)
            ListTile(leading: const Icon(Icons.directions_car_rounded), title: Text(fleetVehicleLabel(v)),
                subtitle: Text([v['type_name'], v['fuel_type']].where((e) => '${e ?? ''}'.isNotEmpty).join(' · ')),
                onTap: () => Navigator.pop(ctx, v)),
        ]),
      )),
    );
    if (r != null && mounted) {
      setState(() { _vehicle = r; _errors.remove('vehicleId'); });
      _odoChanged(_odometer.text);
    }
  }

  // Contract (15 Oct): home.vehicle → vehicle_id (its `id` is the driver-period row, never send it);
  // a pool vehicle has no vehicle_id and its `id` IS the vehicle id
  String? _vehicleId(Map? v) => (v?['vehicle_id'] ?? v?['id'])?.toString();   // never the text 'null'

  Future<void> _save() async {
    if (_saving) return;
    _errors.clear();
    final odo = WfFleet.odometer(_odometer.text, currentKm: _currentKm);
    if (!odo.ok) _errors['odometerKm'] = odo.error!;
    if (!widget.checkin && _vehicle == null) _errors['vehicleId'] = 'Choose the vehicle';
    if (_photoRequired && _odoPhoto.isEmpty) _errors['photoFileId'] = 'Take a photo of the odometer';
    _missing = WfFleet.missingRequired(_items, _answers).toSet();
    if (_missing.isNotEmpty) _errors['answers'] = 'Answer every required check';
    setState(() => _warning = odo.warning);
    if (_errors.isNotEmpty) return;
    final answers = fleetAnswers(_answers, _notes);
    final body = <String, dynamic>{
      if (!widget.checkin) 'vehicleId': _vehicleId(_vehicle),
      if (widget.checkin && (_h['checkout'] as Map?)?['id'] != null) 'checkoutId': '${(_h['checkout'] as Map)['id']}',
      'odometerKm': WfFleet.number(_odometer.text),
      if (_fuelPct != null) 'fuelPct': _fuelPct!.round(),
      if (answers.isNotEmpty) 'answers': answers,
      if (_defects.text.trim().isNotEmpty) 'defects': _defects.text.trim(),
      if (!widget.checkin && _purpose.text.trim().isNotEmpty) 'purpose': _purpose.text.trim(),
      if (widget.checkin) 'reportDefect': _reportDefect,
    };
    setState(() => _saving = true);
    try {
      final f = await fleetFix();
      final photo = _odoPhoto.isEmpty ? null : _odoPhoto.first;
      final r = widget.checkin
          ? await WfFleet.checkin(body, clientRef: _clientRef, odometerPhoto: photo, damage: _damage, lat: f?.lat, lng: f?.lng)
          : await WfFleet.checkout(body, clientRef: _clientRef, odometerPhoto: photo, damage: _damage, lat: f?.lat, lng: f?.lng);
      if (!mounted) return;
      if (r.queued) {
        showDone(context, fleetQueuedText);
      } else {
        final a = r.answer ?? const {};
        var msg = WfFleet.savedMessage(widget.checkin ? 'Checked in' : 'Checked out', a['flags']);
        if (a['workOrderId'] != null) msg = '$msg. Work order ${a['workOrderId']} opened';
        showDone(context, msg);
      }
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

  Widget _err(String k) => _errors[k] == null
      ? const SizedBox.shrink()
      : Padding(padding: const EdgeInsets.only(top: 4), child: Text(_errors[k]!, style: AppUi.caption.copyWith(color: AppColors.error)));

  @override
  Widget build(BuildContext context) {
    final title = widget.checkin ? 'Check in' : 'Check out';
    var n = 0;
    return BannerScaffold(
      banner: selfBanner(context, eyebrow: 'FLEET', title: title, subtitle: 'Works offline too'),
      bottomBar: AppBottomBar(child: AppButton(label: title, icon: Icons.check_rounded, loading: _saving, onPressed: _save)),
      children: [
        if (_errors['server'] != null) AppInfoBanner(icon: Icons.error_outline_rounded, tone: InfoTone.danger, message: _errors['server']!),
        SectionCard(number: ++n, title: 'Vehicle', children: [
          if (!widget.checkin && _pool)
            CrmPickField(label: 'Vehicle *', value: fleetVehicleLabel(_vehicle), onTap: _pickVehicle)
          else
            Text(_vehicle == null ? 'No vehicle' : fleetVehicleLabel(_vehicle), style: AppUi.title),
          _err('vehicleId'),
          TextField(controller: _odometer, keyboardType: const TextInputType.numberWithOptions(decimal: true),
              onChanged: _odoChanged,
              decoration: fieldDecoration('Odometer (km) *', helper: _currentKm == null ? null : 'Last reading: $_currentKm km')
                  .copyWith(errorText: _errors['odometerKm'])),
          if (_warning != null) Text(_warning!, style: AppUi.caption.copyWith(color: AppColors.warning)),
          FleetFuelSlider(value: _fuelPct, onChanged: (v) => setState(() => _fuelPct = v)),
          Text(_photoRequired ? 'Odometer photo *' : 'Odometer photo', style: AppUi.caption),
          FleetPhotoStrip(photos: _odoPhoto, max: 1, label: 'Odometer', onChanged: () => setState(() => _errors.remove('photoFileId'))),
          _err('photoFileId'),
        ]),
        SectionCard(number: ++n, title: 'Checklist', children: [
          FleetChecklist(items: _items, answers: _answers, notes: _notes, missing: _missing, onChanged: () => setState(() {
            _missing = _missing.where((id) => _answers[id] == null).toSet();
          })),
          _err('answers'),
        ]),
        SectionCard(number: ++n, title: 'Damage and defects', children: [
          TextField(controller: _defects, maxLength: 2000, minLines: 2, maxLines: 5, textCapitalization: TextCapitalization.sentences,
              decoration: fieldDecoration('Defects', helper: 'Anything wrong with the vehicle')),
          Text('Damage photos (up to ${WfFleet.maxDamagePhotos})', style: AppUi.caption),
          FleetPhotoStrip(photos: _damage, max: WfFleet.maxDamagePhotos, label: 'Damage', onChanged: () => setState(() {})),
          if (widget.checkin)
            SwitchListTile(contentPadding: EdgeInsets.zero, value: _reportDefect, onChanged: (v) => setState(() => _reportDefect = v),
                title: const Text('Report defect'), subtitle: const Text('Opens a work order for the defects above')),
          if (!widget.checkin)
            TextField(controller: _purpose, maxLength: 200, textCapitalization: TextCapitalization.sentences,
                decoration: fieldDecoration('Purpose')),
        ]),
      ],
    );
  }
}
