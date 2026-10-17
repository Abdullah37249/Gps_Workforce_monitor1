// ═══════════════════════════════════════════════════════════════════════════
// hd_job_screen.dart — one Help Desk field job (v10.10, HD 3, MOBILE_API §26.8)
//
// Customer, asset, instructions, the job's ticket (opens read-only), and the steps the server
// allows (`can`): On my way → Check in (fresh GPS, never blocked: distance + flags shown) →
// work (camera photos, parts) → Check out (done with the customer's signature, or not done with
// a reason). Every step works offline: it is kept with its clientRef + recordedAt and the screen
// shows where the job stands until the server has it.
// ═══════════════════════════════════════════════════════════════════════════
import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_image_compress/flutter_image_compress.dart';
import 'package:get/get.dart';
import 'package:image_picker/image_picker.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../AppColors.dart';
import '../../Services/wf_auth.dart';
import '../../Services/wf_api.dart' show WfApi, WfApiError;
import '../../Services/wf_field_ops.dart';
import '../../Services/wf_helpdesk.dart';
import '../../ui/app_ui.dart';
import '../FieldOps/fo_widgets.dart' show FoFix, FoNoData, foToday, foWhen;
import '../SelfService/self_service_ui.dart';
import 'hd_customers_screen.dart' show HdContactButtons;
import 'hd_jobs_screen.dart' show hdJobStatusChip;
import 'hd_signature_pad.dart';
import 'hd_ticket_screen.dart';
import 'hd_tickets_screen.dart' show hdJoin;

/// The server's limit for a job photo / signature.
const int hdMaxUploadBytes = 2 * 1024 * 1024;

/// A camera JPEG made to fit [hdMaxUploadBytes] (smaller and lower quality until it does).
Future<Uint8List> hdFitJpeg(Uint8List bytes) async {
  var out = bytes;
  for (final (side, q) in const [(1600, 70), (1280, 55), (960, 45)]) {
    if (out.length <= hdMaxUploadBytes) break;
    out = await FlutterImageCompress.compressWithList(bytes, minWidth: side, minHeight: side, quality: q, format: CompressFormat.jpeg);
  }
  return out;
}

class HdJobScreen extends StatefulWidget {
  final String id;
  const HdJobScreen({super.key, required this.id});
  @override
  State<HdJobScreen> createState() => _HdJobScreenState();
}

class _HdJobScreenState extends State<HdJobScreen> {
  Map<String, dynamic>? _j;
  Object? _error;
  bool _busy = false;
  Map<String, String>? _headers;

  /// Phase 0 (17 Oct audit M2): a photo / signature link on another host never gets the token.
  Map<String, String> _headersFor(String url) =>
      WfAuth.headersForUrl(_headers ?? const {}, url, ownBases: [WfAuth.baseUrl, WfApi.base]);
  String? _checkInNote;          // what the server said at check-in (distance + flags)
  final List<String> _refused = [];   // steps the server refused for good (e.g. 400 recordedAt)
  List<String> _checkInFlags = const [];
  List<Uint8List> _waitingPhotos = const [];   // v10.10: photos still on the phone (thumbnails)
  Timer? _poll;
  bool _wasWaiting = false;
  bool _checkInQueued = false;            // run 1 H4: the check-in note is about a check-in kept on the phone
  List<String> _keptOnPhone = const [];   // run 1 H3: recordedAt of the steps this phone kept

  @override
  void initState() {
    super.initState();
    WfAuth.headers().then((h) { if (mounted) setState(() => _headers = h); });
    WfHelpDesk.warmProducts();   // run 1 H6: the product list is on the phone before it is needed offline
    _load();
    // v10.10 (phone test): steps saved offline are sent by the queue; while any waits, try every
    // 15 s and re-read the job once they have gone, so the screen shows the server's state by itself.
    _poll = Timer.periodic(const Duration(seconds: 15), (_) => _tick());
  }

  @override
  void dispose() {
    _poll?.cancel();
    super.dispose();
  }

  bool _ticking = false;
  Future<void> _tick() async {
    if (_ticking || _busy || !mounted) return;
    _ticking = true;
    try {
      final waiting = await WfHelpDesk.jobHasWaiting(widget.id);
      if (waiting || _wasWaiting) await _load();
    } finally {
      _ticking = false;
    }
  }

  Future<void> _load() async {
    await WfFieldOps.syncQueue();
    final refused = await WfHelpDesk.takeJobRefusals(widget.id);
    if (refused.isNotEmpty && mounted) setState(() => _refused.addAll(refused));
    _wasWaiting = await WfHelpDesk.jobHasWaiting(widget.id);
    final waitingPhotos = _wasWaiting ? await WfHelpDesk.waitingJobPhotos(widget.id) : const <Uint8List>[];
    final kept = await WfHelpDesk.offlineSteps(widget.id);
    try {
      final j = await WfHelpDesk.job(widget.id);
      if (mounted) {
        setState(() {
          _j = j; _error = null; _waitingPhotos = waitingPhotos; _keptOnPhone = kept;
          // run 1 H4: once the server has the check-in, its own distance replaces "measured when it is sent"
          if (_checkInQueued && !_wasWaiting && j['_cached'] != true) { _checkInNote = null; _checkInQueued = false; _checkInFlags = const []; }
        });
      }
    } catch (e) {
      if (mounted) setState(() { _error = e; _waitingPhotos = waitingPhotos; });
    }
  }

  bool _can(String k) => WfHelpDesk.can(_j ?? const {}, k);

  /// Runs a step; a step kept on the phone shows "Saved on this phone".
  Future<void> _step(Future<FoResult> Function() run, String done, {void Function(Map<String, dynamic>? answer)? after}) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final r = await run();
      if (!mounted) return;
      after?.call(r.answer);
      showDone(context, r.queued ? 'Saved on this phone — it will be sent by itself' : done);
      await _load();
    } catch (e) {
      if (mounted) showError(context, e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  // ── steps ────────────────────────────────────────────────────────────────

  Future<void> _onTheWay() => _step(() => WfHelpDesk.onTheWay(widget.id), 'The customer can see you are on your way');

  Future<void> _checkIn() async {
    if (_busy) return;
    setState(() => _busy = true);
    FoFix? fix;
    String? why;
    try {
      fix = await FoFix.take();
    } catch (e) {
      why = WfHelpDesk.noFixReason(e);
    }
    if (!mounted) return;
    setState(() => _busy = false);
    if (fix == null) {
      // never blocked (§26.8): without a position the server flags no_location
      final go = await _confirm(title: 'No GPS position',
          message: '${why ?? WfHelpDesk.noFixReason(null)}\n\nCheck in without your location? The office will see "No location".', confirmLabel: 'Check in anyway');
      if (go != true) return;
    }
    await _step(() => WfHelpDesk.checkIn(widget.id, lat: fix?.lat, lng: fix?.lng, accuracyM: fix?.accuracy, mock: fix?.mock),
        'Checked in', after: (a) {
      if (a == null) {
        _checkInNote = fix == null ? 'Saved without location' : 'Saved offline — distance is measured when it is sent';
        _checkInFlags = const [];
        _checkInQueued = true;
      } else {
        _checkInQueued = false;
        _checkInNote = WfHelpDesk.checkInSummary(a);
        _checkInFlags = [for (final f in (a['flags'] as List? ?? const [])) '$f'];
      }
    });
  }

  Future<void> _photo() async {
    final x = await ImagePicker().pickImage(source: ImageSource.camera, imageQuality: 70, maxWidth: 1600, maxHeight: 1600);
    if (x == null || !mounted) return;
    final bytes = await hdFitJpeg(await x.readAsBytes());
    if (bytes.length > hdMaxUploadBytes) {
      if (mounted) showError(context, 'The photo is too large. Please take it again.');
      return;
    }
    await _step(() => WfHelpDesk.addPhotos(widget.id, [FoPhoto(bytes, DateTime.now())]), 'Photo added', after: (a) {
      if (WfHelpDesk.photosReplyReused(a) && mounted) {
        showError(context, 'This photo was used before — the office will see it. Please take a new photo of the work.');
      }
    });
  }

  Future<void> _addPart() async {
    final products = await WfHelpDesk.productsOn();
    if (!mounted) return;
    final name = TextEditingController(), qty = TextEditingController(text: '1'), unit = TextEditingController();
    Map<String, dynamic>? product;   // chosen from the company's product list (crmProducts)
    String? err;
    final ok = await showModalBottomSheet<bool>(
      context: context, isScrollControlled: true, backgroundColor: AppColors.cardBg,
      builder: (ctx) => Padding(
        padding: EdgeInsets.fromLTRB(16, 16, 16, MediaQuery.of(ctx).viewInsets.bottom + 16),
        child: StatefulBuilder(builder: (ctx, setS) {
          return Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Text('Part used', style: AppUi.title),
            const SizedBox(height: 10),
            if (products) ...[
              AppCard(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
                onTap: () async {
                  final p = await showModalBottomSheet<Map<String, dynamic>>(context: ctx, isScrollControlled: true,
                      backgroundColor: AppColors.cardBg, builder: (_) => const _ProductPicker());
                  if (p != null) {
                    setS(() {
                      product = p;
                      name.text = '${p['name'] ?? ''}';
                      if ('${p['unit'] ?? ''}'.isNotEmpty) unit.text = '${p['unit']}';
                    });
                  }
                },
                child: Row(children: [
                  const Icon(Icons.inventory_2_rounded),
                  const SizedBox(width: 10),
                  Expanded(child: Text(product == null ? 'Choose from products' : hdJoin([product!['name'], product!['code'] ?? product!['sku']]),
                      style: AppUi.title.copyWith(fontSize: 14))),
                  if (product != null)
                    IconButton(icon: const Icon(Icons.close_rounded), onPressed: () => setS(() { product = null; name.clear(); })),
                ]),
              ),
              const SizedBox(height: 6),
              if (product == null) Text('Not in the list? Type it below.', style: AppUi.caption),
              const SizedBox(height: 6),
            ],
            if (product == null)
              TextField(controller: name, autofocus: !products, textCapitalization: TextCapitalization.sentences, decoration: fieldDecoration('Part *')),
            const SizedBox(height: 10),
            Row(children: [
              Expanded(child: TextField(controller: qty, keyboardType: const TextInputType.numberWithOptions(decimal: true),
                  decoration: fieldDecoration('Quantity *').copyWith(errorText: err))),
              const SizedBox(width: 10),
              Expanded(child: TextField(controller: unit, decoration: fieldDecoration('Unit', hint: 'pcs, m, …'))),
            ]),
            const SizedBox(height: 14),
            AppButton(label: 'Add part', icon: Icons.add_rounded, onPressed: () {
              final q = num.tryParse(qty.text.trim());
              if (name.text.trim().isEmpty || q == null || q <= 0) {
                setS(() => err = name.text.trim().isEmpty ? 'Choose or type the part' : 'Enter a quantity above 0');
                return;
              }
              Navigator.pop(ctx, true);
            }),
          ]);
        }),
      ),
    );
    if (ok != true) return;
    await _step(() => WfHelpDesk.addPart(widget.id, name: name.text.trim(), productId: product?['id']?.toString(),
        qty: num.parse(qty.text.trim()), unit: unit.text), 'Part added');
  }

  Future<void> _removePart(Map p) async {
    final go = await _confirm(title: 'Remove part', message: 'Remove "${p['name'] ?? ''}"?', confirmLabel: 'Remove');
    if (go != true) return;
    await _step(() => WfHelpDesk.removePart(widget.id, '${p['id']}'), 'Part removed');
  }

  Future<void> _checkOut() async {
    if (_busy) return;   // Audit (15 Oct): no second check-out while a step is running
    final j = _j!;
    final signatureNeeded = j['signature_required'] == true;   // §26.8: ask before "done" only when true
    final r = await Get.to<Map<String, dynamic>>(() => _CheckOutScreen(job: j, signatureNeeded: signatureNeeded));
    if (r == null || !mounted || _busy) return;
    setState(() => _busy = true);   // Audit (15 Oct): busy while the location is taken, so _step is not skipped by a 2nd tap
    FoFix? fix;
    try { fix = await FoFix.take(); } catch (_) {}
    if (!mounted) return;
    setState(() => _busy = false);
    await _step(() => WfHelpDesk.checkOut(widget.id, outcome: r['outcome'] as String, note: r['note'] as String?,
        reason: r['reason'] as String?, signerName: r['signerName'] as String?,
        signature: r['signature'] == null ? null : FoPhoto(r['signature'] as Uint8List, DateTime.now()),
        lat: fix?.lat, lng: fix?.lng),
        r['outcome'] == 'done' ? 'Job done' : 'Job closed as not done', after: (a) {
      final m = a?['minutesOnSite'];
      if (m is num && mounted) showDone(context, 'Time on site: ${WfHelpDesk.shortDuration(Duration(minutes: m.round()))}');
    });
  }

  Future<void> _navigate(Map j) async {
    final lat = j['lat'], lng = j['lng'];
    final uri = (lat is num && lng is num)
        ? Uri.parse('geo:$lat,$lng?q=$lat,$lng')
        : Uri.parse('geo:0,0?q=${Uri.encodeComponent('${j['address'] ?? ''}')}');
    if (!await launchUrl(uri, mode: LaunchMode.externalApplication) && mounted) {
      showError(context, 'No map app found on this phone');
    }
  }

  Future<bool?> _confirm({required String title, required String message, required String confirmLabel}) =>
      showDialog<bool>(context: context, builder: (ctx) => AlertDialog(
        title: Text(title),
        content: Text(message),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          TextButton(onPressed: () => Navigator.pop(ctx, true), child: Text(confirmLabel)),
        ],
      ));

  // ── view ─────────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    final j = _j;
    return BannerScaffold(
      banner: selfBanner(context, eyebrow: 'FIELD JOB', title: j == null ? 'Job' : '${j['code'] ?? 'Job'}',
          subtitle: j == null ? null : hdJoin([WfHelpDesk.jobWindow(j, foToday()), WfHelpDesk.jobStatusLabel('${j['status']}')])),
      onRefresh: _load,
      bottomBar: j == null ? null : _bottom(),
      children: [
        // Owner (17 Oct): never an error — saved copy or AppNoDataYet
        if (_error != null && j == null)
          FoNoData(error: _error, what: 'this job', onRefresh: _load)
        else if (j == null)
          const AppLoadingList(count: 3)
        else ..._body(j),
      ],
    );
  }

  Widget? _bottom() {
    if (_can('onTheWay') && !_can('checkIn')) {
      return AppBottomBar(child: AppButton(label: 'On my way', icon: Icons.directions_car_rounded, loading: _busy, onPressed: _onTheWay));
    }
    if (_can('checkIn')) {
      return AppBottomBar(child: Row(children: [
        if (_can('onTheWay')) ...[
          Expanded(child: AppButton(label: 'On my way', icon: Icons.directions_car_rounded, kind: AppButtonKind.secondary,
              onPressed: _busy ? null : _onTheWay)),
          const SizedBox(width: 10),
        ],
        Expanded(child: AppButton(label: 'Check in', icon: Icons.where_to_vote_rounded, loading: _busy, onPressed: _checkIn)),
      ]));
    }
    if (_can('checkOut')) {
      return AppBottomBar(child: AppButton(label: 'Check out', icon: Icons.logout_rounded, loading: _busy, onPressed: _checkOut));
    }
    return null;
  }

  List<Widget> _body(Map<String, dynamic> j) {
    final flags = [for (final f in (j['flags'] as List? ?? const [])) '$f'];
    final photos = [for (final p in (j['photos'] as List? ?? const [])) if (p is Map) p];
    final parts = [for (final p in (j['parts'] as List? ?? const [])) if (p is Map) p];
    final events = [for (final e in (j['events'] as List? ?? const [])) if (e is Map) e];
    final sigUrl = WfHelpDesk.jobImageUrl(widget.id, url: j['signature_url']?.toString(), fileId: j['signature_file_id']?.toString());
    final name = '${j['customer_name'] ?? j['contact_name'] ?? ''}';
    final phone = j['customer_phone']?.toString();
    final whatsapp = (j['customer_whatsapp'] ?? phone)?.toString();
    return [
      if (j['_cached'] == true)
        const AppInfoBanner(icon: Icons.cloud_off_rounded, tone: InfoTone.warning,
            message: 'Saved copy — you are offline. Steps you save now are sent when you are online.'),
      for (final m in _refused) AppInfoBanner(icon: Icons.error_outline_rounded, tone: InfoTone.danger, message: 'Not accepted: $m'),
      Wrap(spacing: 6, runSpacing: 6, children: [
        hdJobStatusChip(j),
        if (j['is_late'] == true) const StatusChip(label: 'Late', tone: ChipTone.danger, icon: Icons.alarm_rounded),
        for (final f in flags)
          StatusChip(label: WfHelpDesk.flagLabel(f), tone: WfHelpDesk.flagIsWarning(f) ? ChipTone.warning : ChipTone.neutral, icon: Icons.flag_rounded),
      ]),
      const SizedBox(height: 10),
      if (_checkInNote != null && _checkInNote!.isNotEmpty)
        AppInfoBanner(icon: Icons.where_to_vote_rounded,
            tone: _checkInFlags.any(WfHelpDesk.flagIsWarning) ? InfoTone.warning : InfoTone.success,
            message: 'Check-in: $_checkInNote'),
      SectionCard(title: 'Customer', children: [
        if (name.isNotEmpty) InfoRow('Name', name),
        if (phone != null) InfoRow('Phone', phone),
        if ('${j['address'] ?? ''}'.isNotEmpty) InfoRow('Address', '${j['address']}'),
        InfoRow('When', WfHelpDesk.jobWindow(j, foToday())),
        if (j['check_in_distance_m'] is num)
          InfoRow('Checked in', '${WfHelpDesk.distanceLabel(j['check_in_distance_m'] as num)} from the customer'),
        if (j['minutes_on_site'] is num) InfoRow('On site', WfHelpDesk.shortDuration(Duration(minutes: (j['minutes_on_site'] as num).round()))),
        const SizedBox(height: 8),
        HdContactButtons(phone: phone, whatsapp: whatsapp),
        if (j['lat'] is num || '${j['address'] ?? ''}'.isNotEmpty) ...[
          const SizedBox(height: 8),
          AppButton(label: 'Directions', icon: Icons.directions_rounded, kind: AppButtonKind.secondary, height: 44, onPressed: () => _navigate(j)),
        ],
      ]),
      if (j['asset_id'] != null || j['asset_name'] != null) _assetCard(j),
      if ('${j['instructions'] ?? ''}'.trim().isNotEmpty)
        SectionCard(title: 'Instructions', children: [Text('${j['instructions']}', style: AppUi.body)]),
      if (j['ticket_id'] != null)
        AppCard(
          onTap: () => Get.to(() => HdTicketScreen(id: '${j['ticket_id']}'), preventDuplicates: false),
          child: Row(children: [
            const Icon(Icons.support_agent_rounded),
            const SizedBox(width: 10),
            Expanded(child: Text(hdJoin([j['ticket_code'] ?? 'Ticket', j['ticket_subject'], j['ticket_status']]), maxLines: 2, overflow: TextOverflow.ellipsis, style: AppUi.title.copyWith(fontSize: 14))),
            const Icon(Icons.chevron_right_rounded),
          ]),
        ),
      const SizedBox(height: 10),
      SectionCard(
        title: 'Photos (${j['photo_count'] ?? photos.length})',
        trailing: _can('work') ? TextButton.icon(onPressed: _busy ? null : _photo, icon: const Icon(Icons.photo_camera_rounded, size: 18), label: const Text('Take')) : null,
        children: [
          if (photos.isEmpty && _waitingPhotos.isEmpty)
            Text(_can('work') ? 'Take photos of the work (camera only).' : 'No photos.', style: AppUi.caption)
          else
            Wrap(spacing: 8, runSpacing: 8, children: [
              for (final p in photos) _photoTile(p),
              for (final b in _waitingPhotos) _waitingTile(b),
            ]),
          if ((int.tryParse('${j['photo_count'] ?? 0}') ?? 0) > photos.length)
            Padding(padding: const EdgeInsets.only(top: 6),
                child: Text('Photos saved on this phone are sent when you are online.', style: AppUi.caption.copyWith(color: AppColors.warning))),
        ],
      ),
      SectionCard(
        title: 'Parts used (${j['part_count'] ?? parts.length})',
        trailing: _can('work') ? TextButton.icon(onPressed: _busy ? null : _addPart, icon: const Icon(Icons.add_rounded, size: 18), label: const Text('Add')) : null,
        children: [
          if (parts.isEmpty) Text('No parts.', style: AppUi.caption),
          for (final p in parts)
            ListTile(
              dense: true, contentPadding: EdgeInsets.zero,
              leading: Icon(p['_queued'] == true ? Icons.schedule_send_rounded : Icons.build_rounded,
                  color: p['_queued'] == true ? AppColors.warning : AppColors.tealLight),
              title: Text('${p['name'] ?? ''}'),
              subtitle: Text(hdJoin(['${WfHelpDesk.qtyText(p['qty'])} ${p['unit'] ?? ''}'.trim(), p['created_by_label'],
                if (p['_queued'] == true) 'saved on this phone'])),
              trailing: _can('work')
                  ? IconButton(icon: const Icon(Icons.delete_outline_rounded), onPressed: _busy ? null : () => _removePart(p))
                  : null,
            ),
        ],
      ),
      if (sigUrl != null || j['signer_name'] != null)
        SectionCard(title: 'Customer signature', children: [
          if (sigUrl != null && _headers != null)
            Container(
              height: 120, color: Colors.white,
              child: Image.network(sigUrl, headers: _headersFor(sigUrl), fit: BoxFit.contain,
                  errorBuilder: (_, __, ___) => const Center(child: Icon(Icons.draw_rounded, color: Colors.black38))),
            ),
          InfoRow('Signed by', hdJoin([j['signer_name'], foWhen(j['checked_out_at'])])),
        ]),
      if (events.isNotEmpty)
        SectionCard(title: 'History', children: [
          for (final e in events)
            ListTile(
              dense: true, contentPadding: EdgeInsets.zero,
              // run 1 H7: a step still on the phone shows as waiting; H3: every step kept offline says so
              leading: Icon(e['_queued'] == true ? Icons.schedule_send_rounded : Icons.history_rounded, size: 20,
                  color: e['_queued'] == true ? AppColors.warning : null),
              title: Text(WfHelpDesk.eventLabel(e)),
              subtitle: Text(hdJoin([
                foWhen(e['recorded_at'] ?? e['at']),
                e['by_label'],
                e['note'] == null ? null : hdTimes12('${e['note']}'),
                if (e['_queued'] == true) 'waiting to send'
                else if (WfHelpDesk.eventSavedOffline(e, _keptOnPhone)) 'saved offline',
              ])),
            ),
        ]),
    ];
  }

  Widget _assetCard(Map j) {
    final (w, tone) = WfHelpDesk.warrantyOf(j, prefix: 'asset_');   // run 1 H2: same reading as the ticket and the picker
    return SectionCard(title: 'Equipment', children: [
      InfoRow('Asset', WfHelpDesk.assetName(j, prefix: 'asset_')),
      if (j['asset_warranty_until'] != null) InfoRow('Warranty until', niceDate(j['asset_warranty_until'])),
      const SizedBox(height: 6),
      Align(alignment: Alignment.centerLeft, child: hdWarrantyChip(w, tone)),
    ]);
  }

  /// v10.10: a photo still on the phone, with a "waiting" badge.
  Widget _waitingTile(Uint8List bytes) => SizedBox(
        width: 72, height: 72,
        child: Stack(children: [
          Positioned.fill(child: ClipRRect(borderRadius: BorderRadius.circular(8), child: Image.memory(bytes, fit: BoxFit.cover, cacheWidth: 160))),
          Positioned(
            left: 4, bottom: 4,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
              decoration: BoxDecoration(color: AppColors.warning, borderRadius: BorderRadius.circular(6)),
              child: const Text('waiting', style: TextStyle(color: Colors.white, fontSize: 10, fontWeight: FontWeight.w600)),
            ),
          ),
        ]),
      );

  Widget _photoTile(Map p) {
    final url = WfHelpDesk.jobImageUrl(widget.id, url: p['url']?.toString(), fileId: p['file_id']?.toString());
    final reused = WfHelpDesk.photoReused(p);
    if (url == null || _headers == null) return const SizedBox(width: 76, height: 76);
    return GestureDetector(
      onTap: () => showDialog(context: context, builder: (_) => Dialog(
          child: InteractiveViewer(child: Image.network(url, headers: _headersFor(url), fit: BoxFit.contain)))),
      child: Stack(children: [
        ClipRRect(borderRadius: BorderRadius.circular(10),
            child: Image.network(url, headers: _headersFor(url), width: 76, height: 76, fit: BoxFit.cover,
                errorBuilder: (_, __, ___) => Container(width: 76, height: 76, color: AppColors.tealSurface, child: const Icon(Icons.broken_image_rounded)))),
        if (reused)
          Positioned(left: 2, bottom: 2, child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1),
            decoration: BoxDecoration(color: AppColors.warning, borderRadius: BorderRadius.circular(4)),
            child: Text(p['reused_from_code'] != null ? 'Used in ${p['reused_from_code']}' : 'Used before', style: const TextStyle(color: Colors.white, fontSize: 9, fontWeight: FontWeight.w800)),
          )),
      ]),
    );
  }
}

/// Pure (v10.10 run 1, H9): 24-hour times in a server text ("15:00–20:00") as the app writes
/// times ("3:00 PM–8:00 PM").
String hdTimes12(String text) => text.replaceAllMapped(RegExp(r'\b([01]?\d|2[0-3]):([0-5]\d)\b(?!\s?[AaPp][Mm])'), (m) {
      final h = int.parse(m.group(1)!);
      return '${h % 12 == 0 ? 12 : h % 12}:${m.group(2)} ${h < 12 ? 'AM' : 'PM'}';
    });

/// The warranty state as a chip.
Widget hdWarrantyChip(String label, String tone) => StatusChip(
      label: label, icon: Icons.verified_user_rounded,
      tone: switch (tone) { 'good' => ChipTone.success, 'warn' => ChipTone.warning, 'bad' => ChipTone.danger, _ => ChipTone.neutral },
    );

/// Check-out: done (customer signs) or not done (reason). Returns
/// { outcome, note?, reason?, signerName?, signature? (JPEG/PNG bytes) }.
class _CheckOutScreen extends StatefulWidget {
  final Map<String, dynamic> job;
  final bool signatureNeeded;
  const _CheckOutScreen({required this.job, required this.signatureNeeded});
  @override
  State<_CheckOutScreen> createState() => _CheckOutScreenState();
}

class _CheckOutScreenState extends State<_CheckOutScreen> {
  String _outcome = 'done';
  final _note = TextEditingController(), _reason = TextEditingController(), _signer = TextEditingController();
  final _sig = HdSignatureController();
  final _padKey = GlobalKey<HdSignaturePadState>();
  String? _error;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    final n = widget.job['customer_name'];
    if (n != null) _signer.text = '$n';
    _sig.addListener(_recheck);
    _signer.addListener(_recheck);
    _reason.addListener(_recheck);
  }

  /// v10.10 (phone test): a shown error ("Ask the customer to sign") goes as soon as it no longer applies.
  void _recheck() {
    if (_error == null || !mounted) return;
    final err = WfHelpDesk.checkOutError(outcome: _outcome, reason: _reason.text, signatureNeeded: widget.signatureNeeded,
        hasSignature: _sig.hasSignature(), signerName: _signer.text);
    if (err != _error) setState(() => _error = err);
  }

  @override
  void dispose() {
    _note.dispose();
    _reason.dispose();
    _signer.dispose();
    _sig.removeListener(_recheck);
    _sig.dispose();
    super.dispose();
  }

  Future<void> _done() async {
    final done = _outcome == 'done';
    final err = WfHelpDesk.checkOutError(outcome: _outcome, reason: _reason.text, signatureNeeded: widget.signatureNeeded,
        hasSignature: _sig.hasSignature(), signerName: _signer.text);
    setState(() => _error = err);
    if (err != null) return;
    if (_busy) return;   // v10.12 (P1 feedback): duplicate-tap guard
    setState(() => _busy = true);
    Uint8List? sig;
    if (done && _sig.hasSignature()) {
      // Phase 1 (17 Oct audit): a failed PNG render left "Finish job" spinning for ever — the busy
      // state now always resets and the person is told to sign again.
      try {
        final png = await hdSignaturePng(_sig.strokes, _padKey.currentState?.size ?? const Size(360, 200));
        // the server takes a PNG by its content (§26.8); a smaller one when the first is too big
        sig = (png != null && png.length > hdMaxUploadBytes)
            ? await hdSignaturePng(_sig.strokes, _padKey.currentState?.size ?? const Size(360, 200), maxSide: 600)
            : png;
      } catch (_) {
        if (mounted) setState(() { _busy = false; _error = 'The signature could not be saved — ask the customer to sign again'; });
        return;
      }
    }
    if (!mounted) return;
    if (done && widget.signatureNeeded && sig == null) {
      // Audit (15 Oct): never check out without the required signature
      setState(() { _busy = false; _error = 'The signature could not be saved — ask the customer to sign again'; });
      return;
    }
    Navigator.pop(context, <String, dynamic>{
      'outcome': _outcome,
      if (_note.text.trim().isNotEmpty) 'note': _note.text.trim(),
      if (!done) 'reason': _reason.text.trim(),
      if (done && sig != null) ...{'signature': sig, 'signerName': _signer.text.trim()},
    });
  }

  @override
  Widget build(BuildContext context) {
    final done = _outcome == 'done';
    return BannerScaffold(
      banner: selfBanner(context, eyebrow: 'CHECK OUT', title: '${widget.job['code'] ?? 'Job'}', subtitle: 'Works offline too'),
      bottomBar: AppBottomBar(child: AppButton(label: done ? 'Finish job' : 'Close as not done', icon: Icons.check_rounded,
          loading: _busy, kind: done ? AppButtonKind.primary : AppButtonKind.danger, onPressed: _done)),
      children: [
        if (_error != null) AppInfoBanner(icon: Icons.error_outline_rounded, tone: InfoTone.danger, message: _error!),
        AppTabs(labels: const ['Done', 'Not done'], index: done ? 0 : 1,
            onChanged: (i) => setState(() { _outcome = i == 0 ? 'done' : 'not_done'; _error = null; })),
        const SizedBox(height: 10),
        SectionCard(title: done ? 'What was done' : 'Why it could not be done', children: [
          if (!done)
            TextField(controller: _reason, minLines: 2, maxLines: 4, textCapitalization: TextCapitalization.sentences,
                decoration: fieldDecoration('Reason *', helper: 'Customer not home, part missing, …')),
          if (!done) const SizedBox(height: 10),
          TextField(controller: _note, minLines: 2, maxLines: 6, textCapitalization: TextCapitalization.sentences,
              decoration: fieldDecoration('Note')),
        ]),
        if (done)
          SectionCard(title: widget.signatureNeeded ? 'Customer signature *' : 'Customer signature', children: [
            HdSignaturePad(key: _padKey, controller: _sig),
            TextField(controller: _signer, textCapitalization: TextCapitalization.words,
                decoration: fieldDecoration(widget.signatureNeeded ? 'Name of the person signing *' : 'Name of the person signing')),
          ]),
      ],
    );
  }
}

/// The company's products (GET /crm/products?q=), searched as you type; works from a saved copy offline.
class _ProductPicker extends StatefulWidget {
  const _ProductPicker();
  @override
  State<_ProductPicker> createState() => _ProductPickerState();
}

class _ProductPickerState extends State<_ProductPicker> {
  List<Map<String, dynamic>>? _rows;
  Object? _error;
  String _q = '';

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final q = _q;
    try {
      final r = await WfHelpDesk.products(q.isEmpty ? null : q);
      if (mounted && q == _q) setState(() { _rows = r; _error = null; });
    } catch (e) {
      if (mounted && q == _q) setState(() => _error = e);
    }
  }

  @override
  Widget build(BuildContext context) {
    final rows = _rows ?? const <Map<String, dynamic>>[];
    return SafeArea(child: SizedBox(
      height: MediaQuery.of(context).size.height * 0.75,
      child: Column(children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 12, 12, 6),
          child: TextField(decoration: fieldDecoration('Search products', suffix: const Icon(Icons.search_rounded)),
              onChanged: (v) { _q = v.trim(); _load(); }),
        ),
        // Owner (17 Oct): never an error — products on screen stay; none yet → a plain note (a refusal in its words)
        Expanded(child: _error != null && _rows == null
            ? Center(child: Padding(padding: const EdgeInsets.all(16), child: Text(
                _error is WfApiError && !isPassingProblem(_error!) ? errorText(_error!)
                    : 'The product list is not on this phone yet (open it once online). Close this and type the part.',
                style: AppUi.caption, textAlign: TextAlign.center)))
            : _rows == null
                ? const Center(child: CircularProgressIndicator())
                : rows.isEmpty
                    ? Center(child: Text('No products found — close this and type the part.', style: AppUi.caption))
                    : ListView(children: [
                        for (final p in rows)
                          ListTile(
                            leading: const Icon(Icons.inventory_2_rounded),
                            title: Text('${p['name'] ?? ''}'),
                            subtitle: Text(hdJoin([p['code'] ?? p['sku'], p['unit'], p['category']])),
                            onTap: () => Navigator.pop(context, p),
                          ),
                      ])),
      ]),
    ));
  }
}
