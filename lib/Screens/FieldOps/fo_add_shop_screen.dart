// ═══════════════════════════════════════════════════════════════════════════
// fo_add_shop_screen.dart — Add shop (v10.0, D-98, MOBILE_API.md §20.2)
//
// Shop name, type, owner, CNIC, date of birth, phones, city → area (company lists),
// address, notes, GPS with accuracy and camera-only photos (shop photo required when the
// company says so). Before saving, possible duplicates are shown (same name nearby, same
// phone / CNIC); the employee may still save — the shop then waits for approval.
// Offline: kept on the phone and sent later with the same clientRef.
// ═══════════════════════════════════════════════════════════════════════════
import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';

import '../../AppColors.dart';
import '../../Services/wf_api.dart';
import '../../Services/wf_field_ops.dart';
import '../../Services/wf_identity.dart';
import '../../ui/wf_identity_fields.dart';
import '../../ui/app_ui.dart';
import '../SelfService/self_service_ui.dart';
import 'fo_widgets.dart';
import '../../Services/wf_errors.dart';

const _reasonText = {
  'similar_name_nearby': 'similar name nearby',
  'same_point': 'same place',
  'same_phone': 'same phone',
  'same_cnic': 'same CNIC',
};

class FoAddShopScreen extends StatefulWidget {
  const FoAddShopScreen({super.key});
  @override
  State<FoAddShopScreen> createState() => _FoAddShopScreenState();
}

class _FoAddShopScreenState extends State<FoAddShopScreen> {
  final _name = TextEditingController(), _owner = TextEditingController(), _cnic = TextEditingController();
  final _phone = TextEditingController(), _whatsapp = TextEditingController(), _address = TextEditingController(), _notes = TextEditingController();
  String _clientRef = WfApi.newRef();   // one per draft (re-sends never make a second shop)
  Map<String, dynamic>? _home;
  String? _typeId, _cityId, _areaId;
  DateTime? _dob;
  FoFix? _fix;
  bool _locating = false, _saving = false;
  String? _fixError;
  final List<FoPhoto> _shopPhoto = [], _ownerPhoto = [];
  final Map<String, String> _errors = {};
  // F9: the first error is scrolled into view
  final _nameKey = GlobalKey(), _ownerKey = GlobalKey(), _gpsKey = GlobalKey(), _photoKey = GlobalKey(), _topKey = GlobalKey();
  bool _done = false;
  /// v10.4 (§23.1): the company's ID / phone formats (cached; Pakistan until the first config).
  IdentityRules _id = WfIdentity.rules;

  @override
  void initState() {
    super.initState();
    WfIdentity.load().then((r) { if (mounted) setState(() => _id = r); });
    _loadHome();
    _locate();
  }

  // 26 Oct (stale-data audit): the saved lists at once, then the server's (types, cities, areas, rules);
  // a failure keeps the saved ones. A pick the office removed is cleared.
  Future<void> _loadHome() async {
    final c = await WfFieldOps.cachedHome();
    if (mounted && c != null) setState(() => _home = c);
    try {
      final h = await WfFieldOps.home();
      if (!mounted) return;
      setState(() {
        _home = h;
        bool gone(String k, String? id) => id != null && !_list(k).any((e) => '${e['id']}' == id);
        if (gone('types', _typeId)) _typeId = null;
        if (gone('cities', _cityId)) _cityId = null;
        if (gone('areas', _areaId)) _areaId = null;
      });
    } catch (_) {
      if (mounted && _home == null) setState(() => _home = <String, dynamic>{});
    }
  }

  @override
  void dispose() {
    for (final c in [_name, _owner, _cnic, _phone, _whatsapp, _address, _notes]) {
      c.dispose();
    }
    super.dispose();
  }

  Map get _rules => (_home?['rules'] as Map?) ?? const {};
  List<Map> _list(String k) => [for (final e in ((_home?['lists'] as Map?)?[k] as List? ?? const [])) e as Map];

  Future<void> _locate() async {
    setState(() { _locating = true; _fixError = null; });
    try {
      final f = await FoFix.take();
      if (mounted) setState(() => _fix = f);
    } catch (e) {
      if (mounted) setState(() => _fixError = fixErrorText(e));
    } finally {
      if (mounted) setState(() => _locating = false);
    }
  }

  Future<void> _pickFromList(String title, List<Map> items, String? current, ValueChanged<String?> onPick) async {
    final picked = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      builder: (_) => _SearchList(title: title, items: items, current: current),
    );
    if (picked != null) onPick(picked.isEmpty ? null : picked);
  }

  bool _validate() {
    _errors.clear();
    if (_name.text.trim().length < 2) _errors['name'] = 'Enter the shop name';
    if (_fix == null) _errors['gps'] = 'Capture the shop location';
    if (_rules['shopPhotoRequired'] != false && _shopPhoto.isEmpty) _errors['photo'] = 'Take a photo of the shop';
    // v10.4: the country's formats (the server checks the same rules)
    final (cnicErr, cnic) = idCheck(_cnic.text, _id);
    if (cnicErr != null) { _errors['ownerCnic'] = cnicErr; } else { _cnic.text = cnic; }
    for (final (key, c) in [('phone', _phone), ('whatsapp', _whatsapp)]) {
      final (err, v) = phoneCheck(c.text, _id);
      if (err != null) { _errors[key] = err; } else { c.text = v; }
    }
    setState(() {});
    final first = _errors.containsKey('name') ? _nameKey
        : _errors.containsKey('ownerCnic') || _errors.containsKey('phone') || _errors.containsKey('whatsapp') ? _ownerKey
        : _errors.containsKey('gps') ? _gpsKey
        : _errors.containsKey('photo') ? _photoKey : null;
    if (first != null) foScrollTo(first, anchor: _topKey, atEnd: first == _gpsKey || first == _photoKey);
    return _errors.isEmpty;
  }

  String? _t(TextEditingController c) => c.text.trim().isEmpty ? null : c.text.trim();

  Future<void> _save() async {
    FocusScope.of(context).unfocus();
    if (_saving || !_validate()) return;
    setState(() => _saving = true);
    try {
      // possible duplicates first (only when online; the server checks again when saving)
      try {
        // build 96 (LABLI1): at most 6 s — on a weak network the server checks again when it gets the shop
        final dups = await WfFieldOps.duplicates(name: _name.text.trim(), phone: _t(_phone), whatsapp: _t(_whatsapp), ownerCnic: _t(_cnic), lat: _fix!.lat, lng: _fix!.lng)
            .timeout(const Duration(seconds: 6));
        if (dups.isNotEmpty && mounted) {
          final go = await showDialog<bool>(context: context, barrierDismissible: false, builder: (_) => AlertDialog(
            title: const Text('This shop may already exist'),
            content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              for (final d in dups.take(5))
                ListTile(
                  dense: true, contentPadding: EdgeInsets.zero,
                  leading: Icon(Icons.storefront_rounded, color: AppColors.warning),
                  title: Text('${d['code']} · ${d['name']}'),
                  subtitle: Text('${foDistance(d['distance_m'])} away · ${[for (final r in (d['reasons'] as List? ?? const [])) _reasonText[r] ?? r].join(', ')}'),
                ),
              const SizedBox(height: 6),
              Text('If you save, the shop waits for approval by your office.', style: AppUi.caption),
            ]),
            actions: [
              TextButton(style: _popCancel, onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
              FilledButton(style: _popPrimary, onPressed: () => Navigator.pop(context, true), child: const Text('Save anyway')),
            ],
          ));
          if (go != true) return;
        }
      } on SocketException {
        // offline: saved on the phone, checked by the server when it is sent
      } on TimeoutException {
        // build 96: too slow — the same (the server checks when it gets the shop)
      }
      final body = {
        'clientRef': _clientRef, 'name': _name.text.trim(), 'typeId': _typeId, 'ownerName': _t(_owner), 'ownerCnic': _t(_cnic),
        'ownerDob': _dob == null ? null : WfFieldOps.day(_dob!), 'phone': _t(_phone), 'whatsapp': _t(_whatsapp), 'cityId': _cityId, 'areaId': _areaId,
        'address': _t(_address), 'notes': _t(_notes), 'lat': _fix!.lat, 'lng': _fix!.lng, 'accuracy': _fix!.accuracy,
      };
      final r = await WfFieldOps.createShop(body, shopPhoto: _shopPhoto.isEmpty ? null : _shopPhoto.first,
          ownerPhoto: _ownerPhoto.isEmpty ? null : _ownerPhoto.first);
      if (!mounted) return;
      final pending = r.answer?['status'] == 'pending';
      await showDialog<void>(context: context, builder: (_) => AppDialog(
        icon: r.queued ? Icons.schedule_send_rounded : pending ? Icons.hourglass_top_rounded : Icons.check_circle_rounded,
        tone: r.queued ? ChipTone.info : pending ? ChipTone.warning : ChipTone.success,
        title: r.queued ? 'Saved on this phone' : pending ? 'Waiting for approval' : 'Shop added',
        message: r.queued
            ? 'The shop is saved and will be sent automatically. You can see it under My shops.'
            : '${r.answer?['code'] ?? ''} · ${r.answer?['message'] ?? ''}',
        actions: [AppButton(label: 'OK', onPressed: () => Navigator.pop(context))],
      ));
      _clientRef = WfApi.newRef();
      _done = true;
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (e is WfApiError && e.status == 400) {
        // v10.4: the server names the field (fields[0].path) — the message goes under it
        const shown = {'name', 'ownerCnic', 'phone', 'whatsapp'};
        final f = e.field != null && shown.contains(e.field) ? e.field! : 'server';
        setState(() => _errors[f] = WfErrors.fieldText(e));
        foScrollTo(f == 'name' ? _nameKey : f == 'server' ? _topKey : _ownerKey, anchor: _topKey, atEnd: false);
      }
      if (mounted) showError(context, e);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final types = _list('types'), cities = _list('cities');
    final areas = [for (final a in _list('areas')) if (_cityId == null || a['cityId'] == _cityId) a];
    String nameOf(List<Map> l, String? id) => foName(l.cast<Map?>().firstWhere((e) => e?['id'] == id, orElse: () => null));
    // G3: Back with something typed or photographed asks first
    return FoLeaveGuard(
      isDirty: () => !_done && ([_name, _owner, _cnic, _phone, _whatsapp, _address, _notes].any((c) => c.text.trim().isNotEmpty)
          || _shopPhoto.isNotEmpty || _ownerPhoto.isNotEmpty || _typeId != null || _cityId != null || _areaId != null || _dob != null),
      fields: [_name, _owner, _cnic, _phone, _whatsapp, _address, _notes],
      child: BannerScaffold(
      banner: selfBanner(context, eyebrow: 'FIELD OPERATIONS', title: 'Add shop', subtitle: 'Register a new shop at your location'),
      bottomBar: AppBottomBar(child: AppButton(label: 'Save shop', icon: Icons.check_rounded, loading: _saving, onPressed: _save)),
      children: [
        if (_errors['server'] != null) AppInfoBanner(icon: Icons.error_outline_rounded, tone: InfoTone.danger, message: _errors['server']!),
        SectionCard(key: _topKey, number: 1, title: 'Shop', children: [
          // v10.10 (run 1, G6): the error clears as soon as the field changes (as the other fields)
          TextField(key: _nameKey, controller: _name, maxLength: 160, textCapitalization: TextCapitalization.words,
              onChanged: (_) { if (_errors.remove('name') != null) setState(() {}); },
              decoration: fieldDecoration('Shop name *').copyWith(errorText: _errors['name'])),
          _PickField(label: 'Shop type', value: nameOf(types, _typeId), onTap: () => _pickFromList('Shop type', types, _typeId, (v) => setState(() => _typeId = v))),
        ]),
        SectionCard(key: _ownerKey, number: 2, title: 'Owner', children: [
          TextField(controller: _owner, maxLength: 120, textCapitalization: TextCapitalization.words, decoration: fieldDecoration('Owner name')),
          // v10.4: the company's national ID (CNIC, Emirates ID, Saudi ID / Iqama …), typed into its mask
          TextField(controller: _cnic,
              maxLength: _id.nationalIds.map((t) => t.mask?.length ?? 30).reduce((a, b) => a > b ? a : b),
              keyboardType: _id.nationalIds.every((t) => t.mask != null) ? TextInputType.number : TextInputType.text,
              inputFormatters: [IdMaskFormatter(_id.nationalIds)],
              onChanged: (_) { if (_errors.remove('ownerCnic') != null) setState(() {}); },
              decoration: fieldDecoration(idLabel(_id), hint: idHint(_id)).copyWith(errorText: _errors['ownerCnic'])),
          _PickField(label: 'Date of birth', value: _dob == null ? '' : foDay(_dob!), onTap: () async {
            final d = await showDatePicker(context: context, initialDate: _dob ?? DateTime(1985), firstDate: DateTime(1920), lastDate: foToday());
            if (d != null) setState(() => _dob = d);
          }),
          // v10.4: phones in the country's format (Pakistan 03XX-XXXXXXX, the dash inserted by itself)
          TextField(controller: _phone, maxLength: 20, keyboardType: TextInputType.phone, inputFormatters: [PhoneFormatter(_id.country)],
              onChanged: (_) { if (_errors.remove('phone') != null) setState(() {}); },
              decoration: fieldDecoration('Contact number', hint: phoneHint(_id)).copyWith(errorText: _errors['phone'])),
          TextField(controller: _whatsapp, maxLength: 20, keyboardType: TextInputType.phone, inputFormatters: [PhoneFormatter(_id.country)],
              onChanged: (_) { if (_errors.remove('whatsapp') != null) setState(() {}); },
              decoration: fieldDecoration('WhatsApp number', hint: phoneHint(_id)).copyWith(errorText: _errors['whatsapp'])),
          Text('Owner photo (optional)', style: AppUi.caption),
          FoPhotoStrip(photos: _ownerPhoto, max: 1, label: 'Owner', onChanged: () => setState(() {}), fix: () => _fix),
        ]),
        SectionCard(number: 3, title: 'Address', children: [
          _PickField(label: 'City', value: nameOf(cities, _cityId), onTap: () => _pickFromList('City', cities, _cityId, (v) => setState(() {
            _cityId = v;
            if (_areaId != null && !_list('areas').any((a) => a['id'] == _areaId && a['cityId'] == v)) _areaId = null;
          }))),
          _PickField(label: 'Area', value: nameOf(_list('areas'), _areaId), onTap: () => _pickFromList('Area', areas, _areaId, (v) => setState(() {
            _areaId = v;
            final a = _list('areas').cast<Map?>().firstWhere((e) => e?['id'] == v, orElse: () => null);
            if (a != null) _cityId = a['cityId']?.toString();
          }))),
          TextField(controller: _address, maxLength: 500, minLines: 1, maxLines: 3, decoration: fieldDecoration('Address')),
          TextField(controller: _notes, maxLength: 2000, minLines: 1, maxLines: 4, decoration: fieldDecoration('Notes (optional)')),
        ]),
        SectionCard(number: 4, title: 'Location & photo', children: [
          AppCard(
            key: _gpsKey,
            color: _fix == null ? AppColors.warningBg : AppColors.successBg,
            borderColor: Colors.transparent,
            onTap: _locating ? null : _locate,
            child: Row(children: [
              Icon(_fix == null ? Icons.gps_not_fixed_rounded : Icons.gps_fixed_rounded, color: _fix == null ? AppColors.warning : AppColors.success),
              const SizedBox(width: 10),
              Expanded(child: Text(
                _locating ? 'Getting your location…'
                    : _fix != null ? '${_fix!.lat.toStringAsFixed(6)}, ${_fix!.lng.toStringAsFixed(6)} · accuracy ${_fix!.accuracy.round()} m${_fix!.mock ? ' · mock GPS' : ''}'
                    : (_fixError ?? _errors['gps'] ?? 'Capture the shop location'),
                style: AppUi.body.copyWith(fontSize: 13))),
              // F18: a gap and an icon so the text never runs into "Refresh"
              const SizedBox(width: 10),
              if (!_locating)
                Row(mainAxisSize: MainAxisSize.min, children: [
                  Icon(Icons.refresh_rounded, size: 16, color: AppColors.tealLight),
                  const SizedBox(width: 3),
                  Text('Refresh', style: TextStyle(fontWeight: FontWeight.w700, color: AppColors.tealLight)),
                ]),
            ]),
          ),
          Text('Stand at the shop when you capture the location.', style: AppUi.caption),
          Text(_rules['shopPhotoRequired'] == false ? 'Shop photo (optional)' : 'Shop photo *', style: AppUi.caption),
          FoPhotoStrip(key: _photoKey, photos: _shopPhoto, max: 1, label: 'Shop', onChanged: () => setState(() => _errors.remove('photo')), fix: () => _fix),
          if (_errors['photo'] != null) Text(_errors['photo']!, style: TextStyle(color: AppColors.error, fontSize: 12)),
        ]),
      ],
    ));
  }
}

class _PickField extends StatelessWidget {
  final String label, value;
  final VoidCallback onTap;
  const _PickField({required this.label, required this.value, required this.onTap});
  @override
  Widget build(BuildContext context) => InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(AppUi.rInput),
        child: InputDecorator(
          decoration: fieldDecoration(label, suffix: const Icon(Icons.expand_more_rounded)),
          child: Text(value.isEmpty ? 'Choose' : value, style: value.isEmpty ? AppUi.caption : AppUi.body),
        ),
      );
}

/// Search list sheet (city / area / type / purpose). Returns the id, or '' to clear.
class _SearchList extends StatefulWidget {
  final String title;
  final List<Map> items;
  final String? current;
  const _SearchList({required this.title, required this.items, this.current});
  @override
  State<_SearchList> createState() => _SearchListState();
}

class _SearchListState extends State<_SearchList> {
  String _q = '';
  @override
  Widget build(BuildContext context) {
    final rows = widget.items.where((e) => foName(e).toLowerCase().contains(_q.toLowerCase())).toList();
    return SafeArea(
      child: Padding(
        padding: EdgeInsets.only(bottom: MediaQuery.of(context).viewInsets.bottom),
        child: SizedBox(
          height: MediaQuery.of(context).size.height * 0.65,
          child: Column(children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 10),
              child: Align(alignment: Alignment.centerLeft, child: Text(widget.title, style: AppUi.title.copyWith(fontSize: 18, fontWeight: FontWeight.w800, letterSpacing: -0.2))),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
              // F17: the keyboard opens by itself only for a long list (it covered half of a short one)
              child: TextField(autofocus: widget.items.length > 12, onChanged: (v) => setState(() => _q = v),
                  decoration: fieldDecoration('Search ${widget.title.toLowerCase()}…', suffix: const Icon(Icons.search_rounded))),
            ),
            if (widget.current != null)
              ListTile(contentPadding: const EdgeInsets.symmetric(horizontal: 20), leading: const Icon(Icons.clear_rounded), title: const Text('Clear'), onTap: () => Navigator.pop(context, '')),
            Expanded(
              child: rows.isEmpty
                  ? Center(child: Text('Nothing found', style: AppUi.caption))
                  : ListView.builder(
                      itemCount: rows.length,
                      padding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
                      itemBuilder: (_, i) => ListTile(
                        contentPadding: const EdgeInsets.symmetric(horizontal: 12),
                        selected: rows[i]['id'] == widget.current,
                        selectedTileColor: AppColors.tealDarkLt,
                        selectedColor: AppColors.mintText,
                        title: Text(foName(rows[i])),
                        trailing: rows[i]['id'] == widget.current ? Icon(Icons.check_rounded, color: AppColors.tealLight) : null,
                        onTap: () => Navigator.pop(context, '${rows[i]['id']}'),
                      ),
                    ),
            ),
          ]),
        ),
      ),
    );
  }
}

/// Re-used by the visit form (purpose picker).
Future<String?> foPickFromList(BuildContext context, String title, List<Map> items, String? current) => showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      builder: (_) => _SearchList(title: title, items: items, current: current),
    );


// ── Pop-up style (shared look for every dialog in the app) ──────────────────
final ButtonStyle _popCancel = TextButton.styleFrom(
  foregroundColor: AppColors.textPrimary,
  minimumSize: const Size(96, 48),
  padding: const EdgeInsets.symmetric(horizontal: 20),
  shape: StadiumBorder(side: BorderSide(color: AppColors.border)),
  textStyle: const TextStyle(fontSize: 14.5, fontWeight: FontWeight.w700),
);
final ButtonStyle _popPrimary = FilledButton.styleFrom(
  backgroundColor: AppColors.tealLight,
  foregroundColor: Colors.white,
  minimumSize: const Size(110, 48),
  padding: const EdgeInsets.symmetric(horizontal: 22),
  shape: const StadiumBorder(),
  textStyle: const TextStyle(fontSize: 14.5, fontWeight: FontWeight.w700),
);
