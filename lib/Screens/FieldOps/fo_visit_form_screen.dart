// ═══════════════════════════════════════════════════════════════════════════
// fo_visit_form_screen.dart — Log visit, step 2 (v10.0, D-98, MOBILE_API.md §20.3)
//
// GPS (accuracy, mock), the distance to the shop vs the allowed distance (shown; the server
// decides), purpose, remarks and the company's min…max CAMERA photos (no gallery).
// Online refusal 409 OUTSIDE_SHOP_RADIUS → "Move closer" / "Fix shop location".
// Offline → kept on the phone, sent later as offline (never refused, only flagged).
// v10.10 (§20.7–20.9, D-115): "Only visit" or "Stock delivery" (only with the stock feature).
// A delivery first fills the shop's confirmed open orders (orderLineId, at most what is open),
// then extras. Online above the stock held → 409 OVER_BALANCE (the whole visit is not stored);
// offline above the phone's ledger → a reason is required. After the visit: Book order (orders).
// ═══════════════════════════════════════════════════════════════════════════
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../AppColors.dart';
import '../../Services/wf_api.dart';
import '../../Services/wf_field_ops.dart';
import '../../Services/wf_fo_stock.dart';
import '../../ui/app_ui.dart';
import '../SelfService/self_service_ui.dart';
import 'fo_add_shop_screen.dart';
import 'fo_orders_screen.dart';
import 'fo_stock_widgets.dart';
import 'fo_shop_detail_screen.dart';
import 'fo_widgets.dart';
import '../../Services/wf_errors.dart';
import '../../Services/wf_outbox.dart' show WfNet;
import 'package:connectivity_plus/connectivity_plus.dart' show ConnectivityResult;

class FoVisitFormScreen extends StatefulWidget {
  final Map<String, dynamic> shop;
  const FoVisitFormScreen({super.key, required this.shop});
  @override
  State<FoVisitFormScreen> createState() => _FoVisitFormScreenState();
}

class _FoVisitFormScreenState extends State<FoVisitFormScreen> with FoSheetGuard {
  final _remarks = TextEditingController();
  final _errorKey = GlobalKey(), _gpsKey = GlobalKey(), _reasonKey = GlobalKey();
  /// Test run 1 #9: the trusted-time evidence of the GPS fix (the visit's `at`), not of the Save tap.
  Map<String, dynamic>? _evidence;
  bool _done = false;
  final List<FoPhoto> _photos = [];
  String _clientRef = WfApi.newRef();   // one per draft
  Map<String, dynamic>? _home;
  String? _purposeId;
  FoFix? _fix;
  bool _locating = false, _saving = false;
  String? _error;
  // v10.10 stock delivery / orders
  bool _stockOn = false, _ordersOn = false, _delivery = false;
  List<Map<String, dynamic>> _openOrders = const [];
  final List<FoLine> _lines = [];
  bool _showPrices = false;
  final _receiver = TextEditingController();
  final _dNote = TextEditingController();
  final _overReason = TextEditingController();
  Map<String, double> _short = const {};
  Map<String, List<FoUnit>> _units = const {};
  /// §20.7: 400 lines.N.* from the server, by line index (cleared when the lines change).
  Map<int, String> _lineErr = const {};
  String? _currency;

  @override
  void initState() {
    super.initState();
    _loadPrices();
    _loadHome();
    _locate();
    _loadStock();
  }

  // 26 Oct (stale-data audit): the saved lists at once, then the server's (purposes, rules); a failure keeps the saved ones
  Future<void> _loadHome() async {
    final c = await WfFieldOps.cachedHome();
    if (mounted && c != null) setState(() => _home = c);
    try {
      final h = await WfFieldOps.home();
      if (mounted) setState(() => _home = h);
    } catch (_) {
      if (mounted && _home == null) setState(() => _home = <String, dynamic>{});
    }
  }

  Future<void> _loadStock() async {
    final st = await WfFoStock.stockOn();
    final or = await WfFoStock.ordersOn();
    if (mounted) setState(() { _stockOn = st; _ordersOn = or; });
    // 26 Oct (stale-data audit): fresh catalogue with stock OR orders, then prices / currency read again
    if (st || or) {
      try { await WfFoStock.catalog(); } catch (_) {}
      await _loadPrices();
    }
    if (!st) return;
    try { await WfFoStock.stock(); } catch (_) {}      // a fresh snapshot for the over-balance check
    final u = await WfFoStock.savedUnitsAll();
    List<Map<String, dynamic>> open = const [];
    if (or) {
      try { open = await WfFoStock.openOrderLines('${widget.shop['id']}'); } catch (_) {}
    }
    if (mounted) setState(() { _units = u; _openOrders = open; });
  }

  Future<void> _recheck() async {
    if (_lineErr.isNotEmpty && mounted) setState(() => _lineErr = const {});
    final s = _delivery ? FoLedger.shortfall(await WfFoStock.offlineBalance(), _lines) : const <String, double>{};
    if (mounted) setState(() => _short = s);
  }

  Future<void> _loadPrices() async {
    final v = await WfFoStock.savedShowPrices();
    final c = await WfFoStock.savedCurrency();
    if (mounted) setState(() { _showPrices = v; if (c != null) _currency = c; });
  }

  @override
  void dispose() {
    _receiver.dispose();
    _dNote.dispose();
    _overReason.dispose();
    _remarks.dispose();
    super.dispose();
  }

  Map get _rules => (_home?['rules'] as Map?) ?? const {};
  int get _min => int.tryParse('${_rules['minPhotos'] ?? 1}') ?? 1;
  int get _max => int.tryParse('${_rules['maxPhotos'] ?? 3}') ?? 3;
  // Audit 23 Oct (SC-01): a shop without (or with string) coordinates — no distance, no crash
  double? get _shopLat => WfFieldOps.coord(widget.shop['latitude']);
  double? get _shopLng => WfFieldOps.coord(widget.shop['longitude']);
  double get _radius => (widget.shop['radius_m'] as num?)?.toDouble() ?? 100;
  double get _tolerance => (num.tryParse('${_rules['toleranceM'] ?? 30}') ?? 30).toDouble();
  /// Same rule as the server: radius + least(tolerance, accuracy).
  double get _allowed => _radius + (_fix == null ? _tolerance : (_fix!.accuracy < _tolerance ? _fix!.accuracy : _tolerance));
  double? get _distance {
    final la = _shopLat, ln = _shopLng;
    return _fix == null || la == null || ln == null ? null : WfFieldOps.distanceM(_fix!.lat, _fix!.lng, la, ln);
  }

  Future<void> _locate() async {
    setState(() { _locating = true; _error = null; });
    try {
      final f = await FoFix.take();
      final ev = await WfFieldOps.evidenceForFix(f.at);
      if (mounted) setState(() { _fix = f; _evidence = ev; });
    } catch (e) {
      if (mounted) setState(() => _error = fixErrorText(e));
    } finally {
      if (mounted) setState(() => _locating = false);
    }
  }

  /// F9: the message is shown where the problem is, and scrolled into view.
  void _fail(String msg, {GlobalKey? at}) {
    setState(() => _error = msg);
    foScrollTo(at ?? _errorKey, anchor: _gpsKey, atEnd: at != _gpsKey);
  }

  Future<void> _save() async {
    if (_saving || sheetBusy) return;
    FocusScope.of(context).unfocus();
    if (_fix == null) { _fail('Capture your location first', at: _gpsKey); return; }
    if (_photos.length < _min) { _fail(_min == 1 ? 'Take a photo of the visit' : 'Take at least $_min photos'); return; }
    if (_delivery && _lines.isEmpty) { _fail('Add the products you delivered'); return; }
    // Phase 1 (17 Oct audit): busy BEFORE the stock re-check — it awaits, and a second tap in that
    // time sent the visit twice. Cleared in the finally below.
    setState(() { _saving = true; _error = null; });
    try {
      // Build 97 (A16 23 Nov, with the Production Server): refuse mode and this fix outside the
      // allowed distance — online the server refuses it (409 OUTSIDE_SHOP_RADIUS) after the photos
      // went up, and they stayed there with no visit. Stopped here; offline it is kept as before
      // and the server decides when it is sent.
      final dist = _distance;
      if (_rules['outsideAction'] == 'refuse' && dist != null && dist > _allowed && await _onlineNow()) {
        if (mounted) setState(() => _saving = false);
        await _outside(foOutsideText(dist, _allowed));
        return;
      }
      if (_delivery) {
        await _recheck();
        if (!mounted) return;
        if (_short.isNotEmpty && _overReason.text.trim().isEmpty) {
          _fail('You are delivering more than the stock on record. Write the reason.', at: _reasonKey);
          return;
        }
      }
      final ref = _clientRef;
      final r = await WfFieldOps.logVisit({
        'clientRef': ref, 'shopId': widget.shop['id'], 'at': WfApi.utcIso(_fix!.at),
        if (_evidence != null) 'evidence': _evidence,
        'lat': _fix!.lat, 'lng': _fix!.lng, 'accuracy': _fix!.accuracy, 'mock': _fix!.mock,
        'purposeId': _purposeId, 'remarks': _remarks.text.trim().isEmpty ? null : _remarks.text.trim(),
        // never a `kind` without the stock feature (403 FEATURE_NOT_ENTITLED)
        if (_stockOn) ...WfFoStock.deliveryFields(delivery: _delivery, receiverName: _receiver.text, note: _dNote.text,
            overBalanceReason: _short.isEmpty ? null : _overReason.text, lines: _lines),
      }, _photos);
      if (!mounted) return;
      if (r.queued && _delivery) await WfFoStock.rememberQueuedDelivery(ref, _lines);
      // Pixel offline test (21 Oct): the filled order lines go down on this phone (online: asked again)
      if (_delivery) unawaited(WfFoStock.rememberFilled('${widget.shop['id']}', ref, List.of(_lines), queued: r.queued));
      // §20.7: "My stock" goes down at once (may go negative, red), then is asked again
      if (!r.queued && _delivery) unawaited(WfFoStock.deliverySent(List.of(_lines)));
      _clientRef = WfApi.newRef();
      _done = true;
      final book = await _result(r, ref);
      if (!mounted) return;
      if (book) {
        final visitId = r.queued ? WfFieldOps.refPath(ref) : r.answer?['id']?.toString();
        await Get.to(() => FoOrderFormScreen(shop: widget.shop, visitId: visitId), preventDuplicates: false);
      }
      if (mounted) Navigator.pop(context, true);
    } on WfApiError catch (e) {
      if (e.code == 'OVER_BALANCE') {
        // §20.7: online above the stock held — nothing was stored (the visit neither); edit and save again
        final (pid, bal) = WfFoStock.overBalanceOf(e);
        final name = _lines.where((l) => l.productId == pid).map((l) => l.productName).firstOrNull ?? '';
        final units = pid == null ? const <FoUnit>[] : (_units[pid] ?? const <FoUnit>[]);
        final baseName = units.where((u) => u.id == null).map((u) => u.name).firstOrNull
            ?? _lines.where((l) => l.productId == pid && l.unit.id == null).map((l) => l.unit.name).firstOrNull ?? '';
        if (mounted) {
          setState(() => _lineErr = {
                for (var i = 0; i < _lines.length; i++) if (_lines[i].productId == pid) i: 'More than you hold. Lower the quantity.'});
          _fail(WfFoStock.overBalanceText(name, bal, baseName));
        }
      } else if (WfFoStock.notEntitled(e) && _stockOn) {
        // §20.7: no stock deliveries for this company — hide the choice, refresh the switches
        if (mounted) {
          setState(() { _stockOn = false; _delivery = false; _lines.clear(); _short = const {}; _lineErr = const {}; });
          _fail('Stock delivery is not available for your company. Save it as a visit.');
        }
        unawaited(WfConfig.load(force: true).then((_) {}, onError: (_) {}));
      } else if (e.status == 400 && WfFoStock.lineErrorOf(e.field) != null && _delivery) {
        final (i, f) = WfFoStock.lineErrorOf(e.field)!;
        final maxD = await WfFoStock.savedMaxDiscount();
        if (mounted) {
          setState(() => _lineErr = {if (i < _lines.length) i: WfFoStock.lineErrorText(f, maxDiscount: maxD)});
          _fail(i < _lines.length ? '${_lines[i].productName}: ${WfFoStock.lineErrorText(f, maxDiscount: maxD)}'
              : 'A delivered product needs a change. Please check the lines.');
        }
      } else if (e.status == 400 && e.field?.endsWith('overBalanceReason') == true) {
        if (mounted) _fail('You are delivering more than the stock on record. Write the reason.', at: _reasonKey);
      } else if (e.code == 'OUTSIDE_SHOP_RADIUS') {
        // Build 97 (A16 23 Nov): the distance words, not the generic "it may have changed" of a 409
        final dist = _distance;
        await _outside(dist != null ? foOutsideText(dist, _allowed) : WfErrors.fieldText(e));
      } else {
        if (!mounted) return;   // v10.5: the screen may be closed by now
        _fail(WfErrors.fieldText(e));
      }
    } catch (e) {
      if (mounted) showError(context, e);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  /// The result sheet; true = the employee wants to book an order now.
  Future<bool> _result(FoResult r, String ref) async {
    final a = r.answer ?? const {};
    final flags = (a['flagLabels'] as List?) ?? const [];
    final dl = a['delivery'] is Map ? a['delivery'] as Map : null;
    final filled = [for (final o in (dl?['orders'] as List? ?? const [])) if (o is Map) o];
    final book = await showModalBottomSheet<bool>(
      context: context,
      isDismissible: false,   // F5: the code stays until Done / Book an order
      enableDrag: false,
      builder: (_) => SafeArea(child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Row(children: [
            IconTile(icon: r.queued ? Icons.schedule_send_rounded : flags.isEmpty ? Icons.check_circle_rounded : Icons.flag_rounded,
                color: r.queued ? AppColors.tealLight : flags.isEmpty ? AppColors.success : AppColors.warning,
                background: r.queued ? AppColors.tealDarkLt : flags.isEmpty ? AppColors.successBg : AppColors.warningBg),
            const SizedBox(width: 12),
            Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(r.queued ? 'Saved on this phone' : 'Visit saved', style: AppUi.title.copyWith(fontSize: 18, fontWeight: FontWeight.w800, letterSpacing: -0.2)),
              Text(r.queued ? 'It is saved and will be sent automatically.' : '${a['code'] ?? ''} · ${foName(widget.shop)}', style: AppUi.caption),
            ])),
          ]),
          if (!r.queued) ...[
            const SizedBox(height: 12),
            // prod v1.9.0 (Work-Force 21 Oct): replay:true = already stored by an earlier send (no allowed_m)
            if (WfFoStock.isReplay(a))
              Text('Already sent earlier — nothing was saved twice.', style: AppUi.body)
            else
              Text('${foDistance(a['distance_m'])} from the shop · allowed ${foDistance(a['allowed_m'])}', style: AppUi.body),
            if (flags.isNotEmpty) ...[const SizedBox(height: 10), FoFlagChips(flags)],
            if (dl != null) ...[
              const SizedBox(height: 10),
              Text('Delivery ${dl['code'] ?? ''}${dl['total'] != null ? ' · total ${money(dl['total'], dl['currency'] ?? _currency)}' : ''}',
                  style: AppUi.body.copyWith(fontWeight: FontWeight.w700)),
              if (dl['overBalance'] == true)
                Text('Delivered more than the stock held — flagged for the office.', style: AppUi.caption.copyWith(color: AppColors.warning)),
              for (final o in filled) Text('${o['code'] ?? ''}: ${foOrderStatus('${o['status'] ?? ''}')}', style: AppUi.caption),
            ],
          ],
          const SizedBox(height: 16),
          if (_ordersOn) ...[
            AppButton(label: 'Book an order', icon: Icons.receipt_long_rounded, kind: AppButtonKind.secondary,
                onPressed: () => Navigator.pop(context, true)),
            const SizedBox(height: 8),
          ],
          AppButton(label: 'Done', onPressed: () => Navigator.pop(context, false)),
        ]),
      )),
    );
    return book == true;
  }

  /// Build 97: the phone has any network now (a failed check = unknown → the server decides).
  Future<bool> _onlineNow() async {
    try {
      final r = await WfNet.check().timeout(const Duration(seconds: 2));
      return r.isNotEmpty && r.any((x) => x != ConnectivityResult.none);
    } catch (_) {
      return false;
    }
  }

  Future<void> _outside(String message) async {
    final choice = await showDialog<String>(context: context, builder: (_) => AlertDialog(
      title: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [_popIcon(Icons.wrong_location_rounded, AppColors.warning), const Text('Too far from the shop')]),
      content: Text('$message\n\nMove closer to the shop and try again. If the shop is marked in the wrong place, ask to fix its location.'),
      actions: [
        TextButton(style: _popCancel, onPressed: () => Navigator.pop(context, 'fix'), child: const Text('Fix shop location')),
        FilledButton(style: _popPrimary, onPressed: () => Navigator.pop(context, 'closer'), child: const Text('Move closer')),
      ],
    ));
    if (choice == 'fix' && mounted) {
      await foFixLocation(context, widget.shop);
    } else if (choice == 'closer') {
      _locate();
    }
  }

  @override
  Widget build(BuildContext context) {
    final d = _distance;
    final inside = d != null && d <= _allowed;
    final purposes = [for (final e in ((_home?['lists'] as Map?)?['purposes'] as List? ?? const [])) e as Map];
    final purpose = purposes.cast<Map?>().firstWhere((e) => e?['id'] == _purposeId, orElse: () => null);
    return FoLeaveGuard(
      isDirty: () => !_done && (_photos.isNotEmpty || _remarks.text.trim().isNotEmpty || _lines.isNotEmpty),
      fields: [_remarks],
      child: BannerScaffold(
      banner: selfBanner(context, eyebrow: 'LOG VISIT', title: foName(widget.shop),
          subtitle: [widget.shop['code'], widget.shop['area_name']].where((e) => e != null).join(' · ')),
      bottomBar: AppBottomBar(child: AppButton(label: 'Save visit', icon: Icons.check_rounded, loading: _saving,
          onPressed: sheetBusy ? null : _save)),
      children: [
        AppCard(
          key: _gpsKey,
          lifted: true,
          color: d == null ? AppColors.cardBg : inside ? AppColors.successBg : AppColors.warningBg,
          onTap: _locating ? null : _locate,
          child: Row(children: [
            Icon(d == null ? Icons.gps_not_fixed_rounded : inside ? Icons.where_to_vote_rounded : Icons.wrong_location_rounded,
                color: d == null ? AppColors.textMuted : inside ? AppColors.success : AppColors.warning, size: 30),
            const SizedBox(width: 12),
            Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(_locating ? 'Getting your location…' : d == null ? (_error ?? 'Tap to capture your location') : '${foDistance(d)} from the shop',
                  style: AppUi.title),
              // F10: one wording everywhere — the shop's radius plus the GPS allowance
              Text(d == null ? 'Allowed: ${foAllowedText(_radius, _tolerance, null)}'
                  : inside ? 'Inside the allowed ${foAllowedText(_radius, _tolerance, _fix!.accuracy)}'
                  : (_rules['outsideAction'] == 'refuse' ? 'Outside the allowed ${foAllowedText(_radius, _tolerance, _fix!.accuracy)} — the visit will be refused online'
                      : 'Outside the allowed ${foAllowedText(_radius, _tolerance, _fix!.accuracy)} — the visit will be flagged'),
                  style: AppUi.caption),
              if (_fix != null) Text('GPS accuracy ${_fix!.accuracy.round()} m${_fix!.mock ? ' · mock GPS detected' : ''}', style: AppUi.caption.copyWith(fontSize: 11.5)),
            ])),
            Icon(Icons.refresh_rounded, color: AppColors.tealLight),
          ]),
        ),
        if (d != null && !inside)
          AppInfoBanner(icon: Icons.edit_location_alt_rounded, tone: InfoTone.warning,
              message: 'Is the shop marked in the wrong place?', actionLabel: 'Fix shop location',
              onAction: () => foFixLocation(context, widget.shop)),
        SectionCard(number: 1, title: 'Photos (camera)', trailing: Text('${_photos.length}/$_max', style: AppUi.caption), children: [
          FoPhotoStrip(photos: _photos, max: _max, label: 'Take photo', onChanged: () => setState(() => _error = null), fix: () => _fix),
          Text(_min == 1 ? 'At least 1 photo is required.' : 'At least $_min photos are required.', style: AppUi.caption),
        ]),
        SectionCard(number: 2, title: 'Visit', children: [
          if (purposes.isNotEmpty)
            InkWell(
              onTap: () async {
                final v = await guardSheet(() => foPickFromList(context, 'Purpose', purposes, _purposeId));
                if (v != null && mounted) setState(() => _purposeId = v.isEmpty ? null : v);
              },
              child: InputDecorator(decoration: fieldDecoration('Purpose', suffix: const Icon(Icons.expand_more_rounded)),
                  child: Text(purpose == null ? 'Choose' : foName(purpose), style: purpose == null ? AppUi.caption : AppUi.body)),
            ),
          TextField(controller: _remarks, maxLength: 2000, minLines: 2, maxLines: 5,
              decoration: fieldDecoration('Remarks (optional)', hint: 'e.g. stock checked, display arranged')),
        ]),
        if (_stockOn) ..._deliveryUi(),
        if (_error != null && _fix != null) AppInfoBanner(key: _errorKey, icon: Icons.error_outline_rounded, tone: InfoTone.danger, message: _error!),
      ],
    ));
  }

  List<Widget> _deliveryUi() {
    final orderLines = [
      for (final o in _openOrders)
        for (final l in (o['lines'] as List? ?? const [])) if (l is Map) (o, l),
    ];
    return [
      AppTabs(labels: const ['Only visit', 'Stock delivery'], index: _delivery ? 1 : 0,
          onChanged: (i) { setState(() => _delivery = i == 1); _recheck(); }),
      if (_delivery) ...[
        if (orderLines.isNotEmpty)
          SectionCard(title: 'Open orders of this shop', trailing: Text('${_openOrders.length}', style: AppUi.caption), children: [
            Text('Fill these first. The order price is used.', style: AppUi.caption),
            for (final (o, l) in orderLines) _orderLineRow(o, l),
          ]),
        SectionCard(title: 'Products delivered', trailing: TextButton.icon(
            onPressed: () async {
              final l = await guardSheet(() => foPickLine(context));
              if (l != null && mounted) { setState(() => _lines.add(l)); _recheck(); }
            },
            icon: const Icon(Icons.add_rounded), label: const Text('Add')), children: [
          FoLineList(
            lines: _lines,
            showPrices: _showPrices,
            currency: _currency,
            errors: _lineErr,
            shortfall: _short,
            onEdit: (i) async {
              final l = _lines[i];
              final units = _units[l.productId] ?? await WfFoStock.savedUnits(l.productId);
              final maxD = await WfFoStock.savedMaxDiscount();
              if (!mounted) return;
              final n = await guardSheet(() => foEditLine(context, productId: l.productId, productName: l.productName,
                  units: units.isEmpty ? [l.unit] : units, current: l, maxDiscount: maxD,
                  orderLineId: l.orderLineId, openBase: l.openBase));
              if (n != null && mounted) { setState(() => _lines[i] = n); _recheck(); }
            },
            onRemove: (i) { setState(() => _lines.removeAt(i)); _recheck(); },
          ),
          if (_showPrices && _estimate(orderLines) != null)
            Padding(padding: const EdgeInsets.only(bottom: 8), child: Text(
                'Estimated total ≈ ${money(_estimate(orderLines), _currency)} — the office’s total is final.',
                style: AppUi.caption.copyWith(fontWeight: FontWeight.w600))),
          TextField(controller: _receiver, maxLength: 120, decoration: fieldDecoration('Received by (optional)')),
          TextField(controller: _dNote, maxLength: 500, minLines: 1, maxLines: 3, decoration: fieldDecoration('Delivery note (optional)')),
          if (_short.isNotEmpty) ...[
            const AppInfoBanner(icon: Icons.warning_amber_rounded, tone: InfoTone.warning,
                message: 'This is more than the stock on record for you. It will be flagged for the office.'),
            const SizedBox(height: 8),
            TextField(key: _reasonKey, controller: _overReason, maxLength: 300, minLines: 1, maxLines: 3,
                decoration: fieldDecoration('Reason (required)', hint: 'e.g. stock received today, not yet on the phone')),
          ],
        ]),
      ],
    ];
  }

  /// §20.7: the phone's estimate only (prices shown); the server's total is the truth.
  double? _estimate(List<(Map, Map)> orderLines) => WfFoStock.estimateTotal(_lines, {
        for (final (_, l) in orderLines)
          if (WfFoStock.orderLinePrice(l) != null) '${l['orderLineId']}': WfFoStock.orderLinePrice(l)!,
      });

  Widget _orderLineRow(Map o, Map l) {
    final olId = '${l['orderLineId']}';
    final pid = '${l['productId']}';
    final units = _units[pid] ?? [FoUnit(null, '${l['baseUnit'] ?? ''}', 1),
      if (l['unitId'] != null) FoUnit('${l['unitId']}', '${l['unitName'] ?? ''}', FoQty.parse(l['unitSize']) ?? 1)];
    final open = FoQty.parse(l['openBase']) ?? 0;
    final picked = _lines.where((x) => x.orderLineId == olId).firstOrNull;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(children: [
        Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('${l['productName'] ?? ''}', style: AppUi.body.copyWith(fontWeight: FontWeight.w600)),
          Text('${o['code'] ?? ''} · open ${foQty(open, '${l['baseUnit'] ?? ''}', units)}'
              '${picked == null ? '' : ' · filling ${FoQty.text(picked.qty)} ${picked.unit.name}'}', style: AppUi.caption),
        ])),
        TextButton(
          onPressed: () async {
            final n = await guardSheet(() => foEditLine(context, productId: pid, productName: '${l['productName'] ?? ''}', units: units,
                current: picked ?? WfFoStock.openOrderLine(l, units), orderLineId: olId, openBase: open));
            if (n == null || !mounted) return;
            setState(() { _lines.removeWhere((x) => x.orderLineId == olId); _lines.add(n); });
            _recheck();
          },
          child: Text(picked == null ? 'Deliver' : 'Change'),
        ),
      ]),
    );
  }
}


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
Widget _popIcon(IconData icon, Color color) => Container(
      width: 56,
      height: 56,
      margin: const EdgeInsets.only(bottom: 14),
      decoration: BoxDecoration(color: color.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(18)),
      child: Icon(icon, size: 28, color: color),
    );
