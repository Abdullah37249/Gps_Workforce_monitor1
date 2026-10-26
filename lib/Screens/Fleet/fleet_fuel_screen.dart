// ═══════════════════════════════════════════════════════════════════════════
// fleet_fuel_screen.dart — fuel fill (Fleet §29)
//   POST /fleet/fuel {vehicleId?, litres ≤5000, amount, paidBy card|cash|account, fullTank,
//   odometerKm?, station?, fuelCardId? (card), receiptFileId? (kind fleet_fuel_receipt), note?}
//   → {id, code, duplicate, flags, lPer100km}. Works offline.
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

class FleetFuelScreen extends StatefulWidget {
  final Map<String, dynamic> home;
  const FleetFuelScreen({super.key, required this.home});
  @override
  State<FleetFuelScreen> createState() => _FleetFuelScreenState();
}

class _FleetFuelScreenState extends State<FleetFuelScreen> {
  final String _clientRef = WfApi.newRef();
  final _litres = TextEditingController(), _amount = TextEditingController(), _odometer = TextEditingController(),
      _station = TextEditingController(), _note = TextEditingController();
  final List<FoPhoto> _receipt = [];
  final Map<String, String> _errors = {};
  Map? _vehicle, _card;
  String _paidBy = 'cash';
  bool _fullTank = true, _saving = false;
  String? _warning;

  late Map<String, dynamic> _h = widget.home;   // 26 Oct (stale-data audit): replaced by a fresh copy
  List<Map<String, dynamic>> get _cards => WfFleet.list(_h['fuelCards']);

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
    for (final c in [_litres, _amount, _odometer, _station, _note]) { c.dispose(); }
    super.dispose();
  }

  // Contract (15 Oct): home.vehicle → vehicle_id (its `id` is the driver-period row, never send it);
  // a pool vehicle has no vehicle_id and its `id` IS the vehicle id
  String? _vehicleId(Map? v) => (v?['vehicle_id'] ?? v?['id'])?.toString();   // never the text 'null'

  Future<Map?> _sheet(String title, List<Map> rows, String Function(Map) label) => showModalBottomSheet<Map>(
        context: context, backgroundColor: AppColors.cardBg, isScrollControlled: true,
        builder: (ctx) => SafeArea(child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: MediaQuery.of(ctx).size.height * 0.7),
          child: ListView(shrinkWrap: true, padding: const EdgeInsets.all(12), children: [
            Text(title, style: AppUi.title),
            if (rows.isEmpty) Padding(padding: const EdgeInsets.all(12), child: Text('Nothing to choose.', style: AppUi.caption)),
            for (final r in rows) ListTile(title: Text(label(r)), onTap: () => Navigator.pop(ctx, r)),
          ]),
        )),
      );

  Future<void> _pickVehicle() async {
    final rows = <Map>[if (_h['vehicle'] is Map) _h['vehicle'] as Map, ...WfFleet.list(_h['poolVehicles'])];
    final r = await _sheet('Vehicle', rows, fleetVehicleLabel);
    if (r != null && mounted) setState(() { _vehicle = r; _errors.remove('vehicleId'); });
  }

  Future<void> _pickCard() async {
    final r = await _sheet('Fuel card', _cards, (c) => [c['code'], c['provider'], if (c['last4'] != null) '•••• ${c['last4']}']
        .where((e) => '${e ?? ''}'.isNotEmpty).join(' · '));
    if (r != null && mounted) setState(() { _card = r; _errors.remove('fuelCardId'); });
  }

  Future<void> _save() async {
    if (_saving) return;
    _errors.clear();
    final l = WfFleet.litres(_litres.text), a = WfFleet.amount(_amount.text);
    final o = WfFleet.odometer(_odometer.text, currentKm: WfFleet.toNum(_vehicle?['currentKm']), required: false);
    if (!l.ok) _errors['litres'] = l.error!;
    if (!a.ok) _errors['amount'] = a.error!;
    if (!o.ok) _errors['odometerKm'] = o.error!;
    if (_vehicle == null) _errors['vehicleId'] = 'Choose the vehicle';
    if (_paidBy == 'card' && _card == null) _errors['fuelCardId'] = 'Choose the fuel card';
    setState(() => _warning = o.warning);
    if (_errors.isNotEmpty) return;
    final body = <String, dynamic>{
      'vehicleId': _vehicleId(_vehicle),
      'litres': WfFleet.number(_litres.text),
      'amount': WfFleet.number(_amount.text),
      'paidBy': _paidBy,
      'fullTank': _fullTank,
      if (_odometer.text.trim().isNotEmpty) 'odometerKm': WfFleet.number(_odometer.text),
      if (_station.text.trim().isNotEmpty) 'station': _station.text.trim(),
      if (_paidBy == 'card') 'fuelCardId': '${_card!['id']}',
      if (_note.text.trim().isNotEmpty) 'note': _note.text.trim(),
    };
    setState(() => _saving = true);
    try {
      final f = await fleetFix();
      final r = await WfFleet.fuel(body, clientRef: _clientRef, receipt: _receipt.isEmpty ? null : _receipt.first, lat: f?.lat, lng: f?.lng);
      if (!mounted) return;
      if (r.queued) {
        showDone(context, fleetQueuedText);
      } else {
        final ans = r.answer ?? const {};
        var msg = WfFleet.savedMessage('Fuel saved', ans['flags']);
        final lp = WfFleet.toNum(ans['lPer100km']);
        if (lp != null) msg = '$msg. ${lp.toStringAsFixed(1)} L/100 km';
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
      : Text(_errors[k]!, style: AppUi.caption.copyWith(color: AppColors.error));

  @override
  Widget build(BuildContext context) {
    const num_ = TextInputType.numberWithOptions(decimal: true);
    return BannerScaffold(
      banner: selfBanner(context, eyebrow: 'FLEET', title: 'Fuel', subtitle: 'Works offline too'),
      bottomBar: AppBottomBar(child: AppButton(label: 'Save fuel', icon: Icons.check_rounded, loading: _saving, onPressed: _save)),
      children: [
        if (_errors['server'] != null) AppInfoBanner(icon: Icons.error_outline_rounded, tone: InfoTone.danger, message: _errors['server']!),
        SectionCard(number: 1, title: 'Fill', children: [
          CrmPickField(label: 'Vehicle *', value: fleetVehicleLabel(_vehicle), onTap: _pickVehicle),
          _err('vehicleId'),
          TextField(controller: _litres, keyboardType: num_, decoration: fieldDecoration('Litres *').copyWith(errorText: _errors['litres'])),
          TextField(controller: _amount, keyboardType: num_, decoration: fieldDecoration('Amount *').copyWith(errorText: _errors['amount'])),
          SwitchListTile(contentPadding: EdgeInsets.zero, value: _fullTank, onChanged: (v) => setState(() => _fullTank = v), title: const Text('Full tank')),
          TextField(controller: _odometer, keyboardType: num_, decoration: fieldDecoration('Odometer (km)').copyWith(errorText: _errors['odometerKm'])),
          if (_warning != null) Text(_warning!, style: AppUi.caption.copyWith(color: AppColors.warning)),
          TextField(controller: _station, maxLength: 200, decoration: fieldDecoration('Station')),
        ]),
        SectionCard(number: 2, title: 'Payment', children: [
          Wrap(spacing: 8, children: [
            for (final (k, label) in const [('card', 'Card'), ('cash', 'Cash'), ('account', 'Account')])
              ChoiceChip(label: Text(label), selected: _paidBy == k, onSelected: (_) => setState(() => _paidBy = k)),
          ]),
          if (_paidBy == 'card') ...[
            CrmPickField(label: 'Fuel card *', value: _card == null ? '' : '${_card!['code'] ?? ''} ${_card!['last4'] == null ? '' : '•••• ${_card!['last4']}'}'.trim(), onTap: _pickCard),
            _err('fuelCardId'),
          ],
          Text('Receipt photo', style: AppUi.caption),
          FleetPhotoStrip(photos: _receipt, max: 1, label: 'Receipt', maxBytes: WfFleet.receiptMaxBytes, onChanged: () => setState(() {})),
          TextField(controller: _note, maxLength: 1000, minLines: 1, maxLines: 4, decoration: fieldDecoration('Note')),
        ]),
      ],
    );
  }
}
