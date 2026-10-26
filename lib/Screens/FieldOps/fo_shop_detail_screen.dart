// ═══════════════════════════════════════════════════════════════════════════
// fo_shop_detail_screen.dart — one shop (v10.0, D-98, MOBILE_API.md §20.2, §20.4)
// Details, photo, my visits there (with flags), "Log visit here" and "Fix shop location"
// (a correction that waits for a manager; the point moves only when approved).
// ═══════════════════════════════════════════════════════════════════════════
import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../AppColors.dart';
import '../../Services/wf_api.dart';
import '../../Services/wf_field_ops.dart';
import '../../Services/wf_fo_stock.dart';
import '../../Services/wf_identity.dart';
import '../../ui/wf_identity_fields.dart';
import '../../ui/app_ui.dart';
import '../../ui/online_gate.dart';
import '../../ui/owned_dialog.dart';
import '../SelfService/self_service_ui.dart';
import 'fo_my_visits_screen.dart';
import 'fo_orders_screen.dart';
import 'fo_visit_form_screen.dart';
import 'fo_widgets.dart';

/// v10.11 (run 1 F15): which of the shop's saved numbers fail the add-shop format check
/// (the same [phoneCheck]); empty numbers are fine.
List<String> foInvalidShopPhones(Map shop) => [
      for (final (k, label) in const [('phone', 'Phone'), ('whatsapp', 'WhatsApp')])
        if ((shop[k]?.toString() ?? '').trim().isNotEmpty && phoneCheck('${shop[k]}', WfIdentity.rules).$1 != null) label,
    ];

// Phase 1 (17 Oct audit): one "Fix shop location" at a time (it is reached from three buttons),
// and one clientRef per shop until Work-Force answers — a retry after a lost answer reuses it.
final WfBusyGuard _fixGuard = WfBusyGuard();
final Map<String, WfDraft> _fixDrafts = <String, WfDraft>{};
const WfWaitText _fixWait = WfWaitText('Taking your position and sending it…', 'Waiting for a GPS fix and for Work-Force to answer…');

/// "Fix shop location": asks, takes a fresh GPS fix, sends the correction (or keeps it offline).
Future<void> foFixLocation(BuildContext context, Map shop) async {
  // Phase 1 (17 Oct audit): taken before the first dialog; a double tap does nothing.
  if (!_fixGuard.enter()) return;
  try {
    await _fixLocation(context, shop);
  } finally {
    _fixGuard.exit();
  }
}

Future<void> _fixLocation(BuildContext context, Map shop) async {
  final note = TextEditingController();
  // Phase 1 (17 Oct audit): the buttons close this dialog by its own route, not the top one.
  final go = await showDialog<bool>(context: context, builder: (d) => AlertDialog(
    title: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [_popIcon(Icons.edit_location_alt_rounded, AppColors.tealLight), const Text('Fix shop location')]),
    content: Column(mainAxisSize: MainAxisSize.min, children: [
      Text('Stand at the shop entrance. Your current position is sent to your office; the shop moves only when they approve it.',
          style: AppUi.caption),
      const SizedBox(height: 10),
      TextField(controller: note, maxLength: 500, decoration: fieldDecoration('Note (optional)', hint: 'e.g. the shop is across the road')),
    ]),
    actions: [
      TextButton(style: _popCancel, onPressed: () => closeOwnRoute(d, false), child: const Text('Cancel')),
      FilledButton(style: _popPrimary, onPressed: () => closeOwnRoute(d, true), child: const Text('Send')),
    ],
  ));
  // v10.10 (audit M15): read the note, then dispose the per-call controller once
  // the dialog has closed (delayed past its exit animation).
  final noteText = note.text.trim();
  Future.delayed(const Duration(milliseconds: 500), note.dispose);
  if (go != true || !context.mounted) return;
  final shopId = '${shop['id']}';
  final clientRef = _fixDrafts.putIfAbsent(shopId, WfDraft.new).refFor([noteText]);
  try {
    // Phase 1 (17 Oct audit): the GPS fix (up to 20 s) and the send behind a visible wait.
    final r = await WfWait.run(context, () async {
      final fix = await FoFix.take();
      return WfFieldOps.fixLocation(shopId, {
        'clientRef': clientRef, 'lat': fix.lat, 'lng': fix.lng, 'accuracy': fix.accuracy, 'note': noteText.isEmpty ? null : noteText,
      });
    }, what: _fixWait);
    _fixDrafts.remove(shopId);   // answered: the next correction is a new one
    if (context.mounted) {
      showDone(context, WfFieldOps.locationReplyWords(r));
    }
  } on WfApiError catch (e) {
    if (e.status >= 400 && !WfApi.isHold(e.status, e.code)) _fixDrafts.remove(shopId);   // Phase 1 (17 Oct audit): answered for good
    if (context.mounted) showError(context, e.code == 'LOCATION_REQUEST_OPEN' ? const WfApiError(409, 'LOCATION_REQUEST_OPEN', 'A location correction for this shop is already waiting for approval.') : e);
  } on FoFixError catch (e) {
    if (context.mounted) showError(context, WfApiError(0, 'GPS', fixErrorText(e)));   // owner (19 Oct, errors): plain GPS words
  } catch (e) {
    if (context.mounted) showError(context, e);
  }
}

class FoShopDetailScreen extends StatefulWidget {
  final String shopId;
  const FoShopDetailScreen({super.key, required this.shopId});
  @override
  State<FoShopDetailScreen> createState() => _FoShopDetailScreenState();
}

class _FoShopDetailScreenState extends State<FoShopDetailScreen> {
  Map<String, dynamic>? _r;
  Uint8List? _photo;
  Object? _error;
  // F8: the shop's open orders (check / withdraw), with the orders feature
  bool _ordersOn = false;
  List<Map<String, dynamic>>? _orders;
  bool _ordersFailed = false;   // Audit (15 Oct): a failed load is not "no orders"
  double? _tolerance;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _loadOrders() async {
    final on = await WfFoStock.ordersOn();
    if (!on) return;
    if (mounted) setState(() { _ordersOn = true; _ordersFailed = false; });
    try {
      final o = await WfFoStock.shopOrders(widget.shopId);
      if (mounted) setState(() => _orders = o);
    } catch (_) {
      if (mounted) setState(() => _ordersFailed = true);
    }
  }

  // 26 Oct (stale-data audit): the saved rule at once, then the server's; a failure keeps the saved one
  Future<void> _loadTolerance() async {
    double? tol(Map? h) => num.tryParse('${(h?['rules'] as Map?)?['toleranceM'] ?? ''}')?.toDouble();
    final c = tol(await WfFieldOps.cachedHome());
    if (mounted && c != null) setState(() => _tolerance = c);
    try {
      final t = tol(await WfFieldOps.home());
      if (mounted && t != null) setState(() => _tolerance = t);
    } catch (_) {}
  }

  Future<void> _load() async {
    unawaited(_loadOrders());
    unawaited(_loadTolerance());
    try {
      final r = await WfFieldOps.shop(widget.shopId);
      if (mounted) setState(() { _r = r; _error = null; });
      // 26 Oct (stale-data audit): the photo is asked again on every refresh; a failure keeps the old one
      if ((r['shop'] as Map?)?['has_photo'] == true) {
        try {
          final (bytes, _) = await WfFieldOps.shopPhoto(widget.shopId);
          if (mounted) setState(() => _photo = bytes);
        } catch (_) {}
      } else if (_photo != null && mounted) {
        setState(() => _photo = null);
      }
    } catch (e) {
      if (mounted) setState(() => _error = e);
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = (_r?['shop'] as Map?)?.cast<String, dynamic>();
    final visits = (_r?['myVisits'] as List?) ?? const [];
    return BannerScaffold(
      banner: selfBanner(context, eyebrow: 'SHOP', title: s == null ? 'Shop' : foName(s), subtitle: s?['code']?.toString()),
      onRefresh: _load,
      bottomBar: s == null || s['status'] != 'active' && s['status'] != 'pending'
          ? null
          : AppBottomBar(child: AppButton(label: 'Log visit here', icon: Icons.add_location_alt_rounded, onPressed: () async {
              final done = await Get.to(() => FoVisitFormScreen(shop: s), preventDuplicates: false);
              if (done == true) _load();
            })),
      children: [
        // Owner (17 Oct): never an error — saved copy or AppNoDataYet
        if (_error != null && s == null)
          FoNoData(error: _error, what: 'this shop', onRefresh: _load)
        else if (s == null)
          const AppLoadingList(count: 3)
        else ...[
          if (_photo != null)
            ClipRRect(borderRadius: BorderRadius.circular(AppUi.rCard), child: Image.memory(_photo!, height: 180, fit: BoxFit.cover)),
          AppCard(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            // The shop name is already in the banner: this card shows only the details + status.
            Row(children: [
              Expanded(child: Text('SHOP DETAILS', style: AppUi.overline)),
              s['status'] == 'active'
                  ? const StatusChip(label: 'Active', tone: ChipTone.success, icon: Icons.check_rounded)
                  : StatusChip.auto(s['status'] == 'pending' ? 'Waiting for approval' : '${s['status']}'.capitalizeFirst ?? ''),
            ]),
            const SizedBox(height: 10),
            for (final row in [
              ('Type', s['type_name']), ('Owner', s['owner_name']), ('Phone', s['phone']), ('WhatsApp', s['whatsapp']),
              ('Area', [s['area_name'], s['city_name']].where((e) => e != null).join(', ')), ('Address', s['address']),
              // F10: the same wording as the visit form (radius + GPS allowance)
              ('Radius', s['radius_m'] == null ? null
                  : '${foDistance(s['radius_m'])}${_tolerance == null ? '' : ' + up to ${foDistance(_tolerance)} for GPS accuracy'}'),
            ])
              if (row.$2 != null && '${row.$2}'.isNotEmpty)
                Padding(padding: const EdgeInsets.only(top: 6), child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  SizedBox(width: 84, child: Text(row.$1, style: AppUi.caption)),
                  Expanded(child: Text('${row.$2}', maxLines: 3, overflow: TextOverflow.ellipsis,
                      style: AppUi.body.copyWith(fontSize: 13.5, fontWeight: FontWeight.w600))),
                ])),
            // v10.11 (run 1 F15): a number saved before the format check (e.g. 20 digits) is still
            // shown as saved, with a note to have it corrected — never hidden or blocking the page.
            if (foInvalidShopPhones(s).isNotEmpty)
              Padding(padding: const EdgeInsets.only(top: 8), child: Text(
                  '${foInvalidShopPhones(s).join(' and ')}: not a valid number. Ask your office to correct it.',
                  style: AppUi.caption.copyWith(color: AppColors.warning))),
          ])),
          if (_r?['pendingLocationFix'] == true)
            const AppInfoBanner(icon: Icons.hourglass_top_rounded, tone: InfoTone.info, message: 'A location correction for this shop is waiting for approval.')
          else
            AppButton(label: 'Fix shop location', icon: Icons.edit_location_alt_rounded, kind: AppButtonKind.secondary,
                onPressed: () async { await foFixLocation(context, s); _load(); }),
          if (_ordersOn) ...[
            Text('OPEN ORDERS OF THIS SHOP', style: AppUi.overline),
            // Owner (17 Oct): never an error — orders already on screen stay; none yet → AppNoDataYet
            if (_ordersFailed && _orders == null)
              AppNoDataYet(what: 'the open orders', onRefresh: _loadOrders)
            else if (_orders == null)
              const AppLoadingList(count: 1)
            else if (_orders!.isEmpty)
              Text('No open orders.', style: AppUi.caption)
            else
              for (final o in _orders!)
                AppCard(
                  onTap: () async {
                    // 26 Oct (stale-data audit): always asked again (the office may have changed it meanwhile)
                    await Get.to(() => FoOrderScreen(id: '${o['id']}'), preventDuplicates: false);
                    if (mounted) _loadOrders();
                  },
                  child: Row(children: [
                    const IconTile(icon: Icons.receipt_long_rounded, size: 36),
                    const SizedBox(width: 10),
                    Expanded(child: Text('${o['code'] ?? ''} · ${niceDate(o['local_date'])}', style: AppUi.body)),
                    StatusChip(label: foOrderStatus('${o['status'] ?? ''}'), tone: foOrderTone('${o['status'] ?? ''}')),
                  ]),
                ),
          ],
          Text('MY VISITS HERE', style: AppUi.overline),
          if (visits.isEmpty)
            Text('You have not visited this shop yet.', style: AppUi.caption)
          else
            for (final v in visits.cast<Map>())
              AppCard(
                  // F7: a visit opens the visit
                  onTap: () => Get.to(() => FoVisitDetailScreen(visit: {...Map<String, dynamic>.from(v), 'shop_name': foName(s)}),
                      preventDuplicates: false),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Row(children: [
                  Expanded(child: Text('${v['code']} · ${foWhen(v['visited_at'])}', style: AppUi.title.copyWith(fontSize: 13.5))),
                  if (v['status'] == 'cancelled') const StatusChip(label: 'Cancelled', tone: ChipTone.danger),
                ]),
                Text('${foDistance(v['distance_m'])} from the shop${v['purpose'] != null ? ' · ${v['purpose']}' : ''}', style: AppUi.caption),
                if (v['remarks'] != null) Text('${v['remarks']}', style: AppUi.body.copyWith(fontSize: 13)),
                if ((v['flagLabels'] as List?)?.isNotEmpty == true) ...[const SizedBox(height: 6), FoFlagChips(v['flagLabels'] as List)],
              ])),
        ],
      ],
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
