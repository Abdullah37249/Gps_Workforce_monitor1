// ═══════════════════════════════════════════════════════════════════════════
// wf_travel_card.dart — Start Travel / End Travel on the home screen (v10.2, D-100, §21.3)
//
// Shown while clocked in when the company requires it (/config.travel.required = the employee
// has geo-fencing). Not travelling: "Start Travel" (reason from /config.travel.reasons,
// optional destination typed or picked from today's locations). Travelling: a banner
// "Travelling since 14:05 · Client visit" with End Travel; after ending, "You are now at …"
// when the server answers an endLocation. Saved offline like attendance (WfTravel).
// Also shows the inbox message "You left your work location" (event geofence_exit) once,
// with a Start Travel button.
// Replaces the old TravelSessionCard (which clocked out and in again — not D-100).
// ═══════════════════════════════════════════════════════════════════════════
import '../../ui/app_date_fmt.dart';
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../AppColors.dart';
import 'package:geolocator/geolocator.dart';

import '../../Services/wf_api.dart';
import '../../Services/wf_sites.dart';
import '../../Services/wf_travel.dart';
import '../../Services/wf_refresh.dart';
import '../../ViewModels/attendance_view_model.dart';
import '../../ui/app_ui.dart';

import '../../ui/app_toast.dart';
import '../../Services/wf_errors.dart';
class WfTravelCard extends StatefulWidget {
  const WfTravelCard({super.key});

  /// Pure: show a geofence-exit message as a pop-up only while clocked in and only when it is
  /// recent (≤ 30 min, or its time unknown). Older ones stay in the inbox.
  static bool exitIsCurrent(DateTime? at, DateTime now, {required bool clockedIn}) {
    if (!clockedIn) return false;
    if (at == null) return true;
    return now.difference(at.toLocal()) <= const Duration(minutes: 30);
  }

  @override
  State<WfTravelCard> createState() => _WfTravelCardState();
}

class _WfTravelCardState extends State<WfTravelCard> {
  Map<String, dynamic> _cfg = const {};
  bool _busy = false;
  Timer? _tick;
  StreamSubscription<Set<String>>? _wfRefreshSub;   // 26 Oct (stale-data audit)
  int _lastUnread = 0;
  /// prod test (19 Oct): the headline follows the site check (WfSites.suggestLeaving), so it never
  /// says "Leaving…" while the map says "You're at …"; Start Travel stays available either way.
  bool _outside = false;

  Future<void> _checkSites() async {
    try {
      final sites = await WfSites.mine();
      final p = await Geolocator.getLastKnownPosition();
      final out = WfSites.suggestLeaving([for (final s in sites) WfSites.check(s, p?.latitude, p?.longitude, accuracyM: p?.accuracy)]);
      if (mounted && out != _outside) setState(() => _outside = out);
    } catch (_) {}
  }

  @override
  void initState() {
    super.initState();
    () async {
      await WfTravel.load();
      final c = await WfTravel.config();
      if (mounted) setState(() => _cfg = c);
      unawaited(WfTravel.syncQueue());
    }();
    unawaited(_checkSites());
    _tick = Timer.periodic(const Duration(seconds: 30), (_) { if (mounted) setState(() {}); unawaited(_checkSites()); });
    _lastUnread = WfInbox.unread.value;
    WfInbox.unread.addListener(_onInbox);
    // 26 Oct (stale-data audit): travel switched on / off or its rules changed by HR show at once
    _wfRefreshSub = WfRefresh.changes.listen((t) async {
      if (!mounted || !WfRefresh.matches(t, const {'config', 'features'})) return;
      try {
        final c = await WfTravel.config();
        if (mounted) setState(() => _cfg = c);
      } catch (_) {}
      unawaited(_checkSites());
    });
  }

  @override
  void dispose() {
    _tick?.cancel();
    _wfRefreshSub?.cancel();
    WfInbox.unread.removeListener(_onInbox);
    super.dispose();
  }

  /// A new inbox message: if it is "You left your work location", show it once.
  Future<void> _onInbox() async {
    final n = WfInbox.unread.value;
    final more = n > _lastUnread;
    _lastUnread = n;
    if (!more || !mounted) return;
    try {
      final j = await WfSelf.notifications(unreadOnly: true, limit: 5);
      final items = (j['items'] as List? ?? const []).whereType<Map>().toList();
      final exit = items.firstWhereOrNull((e) => e['event'] == 'geofence_exit');
      if (exit == null) return;
      // 13 Nov (Pixel, dev): "You left … at 06:41 PM" popped up the next day while clocked out.
      // Only a fresh exit during the current shift is shown; an old one stays in the inbox.
      final clockedIn = Get.isRegistered<AttendanceViewModel>() && Get.find<AttendanceViewModel>().isClockedIn.value;
      if (!WfTravelCard.exitIsCurrent(DateTime.tryParse('${exit['at'] ?? ''}'), DateTime.now(), clockedIn: clockedIn)) return;
      final prefs = await SharedPreferences.getInstance();
      if (prefs.getString('wf_travel_exit_seen') == '${exit['id']}') return;
      await prefs.setString('wf_travel_exit_seen', '${exit['id']}');
      if (!mounted) return;
      // Build 94 (prod SM-S916B): buttons pop with the dialog's own context; the card may be gone.
      final start = await showDialog<bool>(context: context, builder: (dc) => AlertDialog(
        title: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [_popIcon(Icons.wrong_location_rounded, AppColors.warning), Text(WfErrors.safeText('${exit['title'] ?? ''}') ? '${exit['title']}' : trT('You left your work location', 'غادرت موقع عملك'))]),
        // owner (19 Oct, errors): server free text only when plain
        content: Text(WfErrors.safeText('${exit['body'] ?? ''}') ? '${exit['body']}' : trT('You are outside your work location.', 'أنت خارج موقع عملك.')),
        actions: [
          TextButton(style: _popCancel, onPressed: () => Navigator.pop(dc, false), child: Text(trT('OK', 'حسناً'))),
          if (WfTravel.current.value == null)
            FilledButton(style: _popPrimary, onPressed: () => Navigator.pop(dc, true), child: Text(trT('Start Travel', 'بدء السفر'))),
        ],
      ));
      unawaited(WfSelf.markRead(['${exit['id']}']).catchError((_) {}));   // 27 Oct (prod ERR-DQ5SQ2): offline stays unread
      if (start == true && mounted) await _start();
    } catch (_) {}
  }

  Future<void> _start() async {
    // v10.12 (P1 feedback): busy set before any await or sheet (a 2nd tap does nothing).
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final reasons = [for (final r in (_cfg['reasons'] as List? ?? const [])) '$r'];
      final locs = await WfTravel.locations();
      if (!mounted) return;
      final picked = await showModalBottomSheet<Map<String, String?>>(
        context: context,
        isScrollControlled: true,
        builder: (_) => _StartSheet(reasons: reasons, locations: locs),
      );
      if (picked == null || !mounted) return;
      final r = await WfTravel.start(reason: picked['reason']!, destination: picked['destination'], destinationLocationId: picked['locationId']);
      if (mounted && r.queued) _snack(trT('Saved on this phone — it will be sent when you are online.', 'تم الحفظ على هذا الهاتف وسيُرسل عند الاتصال بالإنترنت.'));
    } on WfApiError catch (e) {
      if (e.code == 'TRAVEL_OPEN') await WfTravel.refresh();
      if (mounted) _snack(WfErrors.fieldText(e), error: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _end() async {
    if (_busy) return;   // v10.12 (P1 feedback): duplicate-tap guard
    setState(() => _busy = true);
    try {
      final r = await WfTravel.end();
      if (!mounted) return;
      if (r.queued) {
        _snack(trT('Travel ended. Saved on this phone — it will be sent when you are online.', 'انتهى السفر. تم الحفظ على هذا الهاتف وسيُرسل عند الاتصال.'));
      } else if (r.endLocation != null) {
        await showDialog<void>(context: context, builder: (_) => AlertDialog(
          title: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [_popIcon(Icons.where_to_vote_rounded, AppColors.success), Text(trT('Travel ended', 'انتهى السفر'))]),
          content: Text(trT('You are now at ${r.endLocation}. This is your work location from now on.', 'أنت الآن في ${r.endLocation}. هذا موقع عملك من الآن.')),
          actions: [FilledButton(style: _popPrimary, onPressed: () => Navigator.pop(context), child: Text(trT('OK', 'حسناً')))],
        ));
      } else {
        _snack(trT('Travel ended. Go back to your work location.', 'انتهى السفر. عُد إلى موقع عملك.'));
      }
    } on WfApiError catch (e) {
      if (mounted) _snack(WfErrors.fieldText(e), error: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _snack(String msg, {bool error = false}) =>
      AppToast.show(msg, tone: error ? ToastTone.error : null);

  @override
  Widget build(BuildContext context) {
    if (_cfg['required'] != true || !Get.isRegistered<AttendanceViewModel>()) return const SizedBox.shrink();
    final vm = Get.find<AttendanceViewModel>();
    return Obx(() {
      if (!vm.isClockedIn.value) return const SizedBox.shrink();
      return ValueListenableBuilder<Map<String, dynamic>?>(
        valueListenable: WfTravel.current,
        builder: (_, cur, __) => cur == null ? _startCard() : _travelBanner(cur),
      );
    });
  }

  Widget _startCard() => Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: AppColors.cardBg,
          borderRadius: BorderRadius.circular(24),
          border: Border.all(color: AppColors.divider),
          boxShadow: AppColors.cardShadow,
        ),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Row(children: [
            Container(
              width: 46, height: 46,
              decoration: BoxDecoration(
                // UI (15 Oct): brand banner colours from AppColors.
                gradient: const LinearGradient(
                  colors: [AppColors.bannerStart, AppColors.bannerEnd],
                  begin: Alignment.topLeft, end: Alignment.bottomRight,
                ),
                borderRadius: BorderRadius.circular(16),
              ),
              child: const Icon(Icons.directions_car_rounded, size: 22, color: AppColors.textOnDark),
            ),
            const SizedBox(width: 12),
            Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(_outside ? trT('Leaving your work location?', 'هل ستغادر موقع عملك؟') : trT('Going out for work?', 'هل ستخرج للعمل؟'), style: AppUi.title),
              Text(_outside
                      ? trT('Press Start Travel first, or it counts as leaving without permission.', 'اضغط «بدء السفر» أولاً، وإلا يُحسب خروجاً بدون إذن.')
                      : trT('Press Start Travel before you leave your work location.', 'اضغط «بدء السفر» قبل مغادرة موقع عملك.'),
                  style: AppUi.caption),
            ])),
          ]),
          const SizedBox(height: 12),
          // UI (15 Oct): shared AppButton instead of a custom FilledButton style.
          AppButton(
            label: trT('Start Travel', 'بدء السفر'),
            icon: Icons.play_arrow_rounded,
            loading: _busy,
            height: 46,
            onPressed: _busy ? null : _start,
          ),
        ]),
      );

  Widget _travelBanner(Map<String, dynamic> cur) {
    final since = DateTime.tryParse('${cur['startedAt'] ?? ''}')?.toLocal();
    final mins = since == null ? null : DateTime.now().difference(since).inMinutes;
    final dest = '${cur['destination'] ?? ''}';
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: AppColors.warningBg,
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: AppColors.warning.withValues(alpha: 0.35)), // UI (15 Oct): AppColors
        boxShadow: AppColors.cardShadow,
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          IconTile(icon: Icons.directions_car_filled_rounded, size: 42, color: AppColors.warning, background: AppColors.cardBg),
          const SizedBox(width: 12),
          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(trT('Travelling since ${since == null ? '' : AppDateFmt.time(since)} · ${cur['reason'] ?? ''}',
                'مسافر منذ ${since == null ? '' : AppDateFmt.time(since)} · ${cur['reason'] ?? ''}'), style: AppUi.title),
            if (dest.isNotEmpty) Text(trT('To: $dest', 'إلى: $dest'), style: AppUi.caption),
            Text([
              if (mins != null) trT('$mins min', '$mins دقيقة'),
              if (cur['pending'] == true) trT('waiting to be sent', 'بانتظار الإرسال'),
            ].join(' · '), style: AppUi.caption.copyWith(fontSize: 11.5)),
          ])),
        ]),
        const SizedBox(height: 10),
        // UI (15 Oct): shared AppButton instead of a custom FilledButton style.
        AppButton(
          label: trT('End Travel', 'إنهاء السفر'),
          icon: Icons.stop_rounded,
          kind: AppButtonKind.secondary,
          loading: _busy,
          height: 46,
          onPressed: _busy ? null : _end,
        ),
      ]),
    );
  }
}

class _StartSheet extends StatefulWidget {
  final List<String> reasons;
  final List<Map<String, dynamic>> locations;
  const _StartSheet({required this.reasons, required this.locations});
  @override
  State<_StartSheet> createState() => _StartSheetState();
}

class _StartSheetState extends State<_StartSheet> {
  String? _reason;
  String? _locationId;
  final _dest = TextEditingController();

  @override
  void dispose() {
    _dest.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return SafeArea(child: Padding(
      padding: EdgeInsets.fromLTRB(20, 0, 20, 16 + MediaQuery.of(context).viewInsets.bottom),
      child: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Text(trT('Start Travel', 'بدء السفر'), style: AppUi.title.copyWith(fontSize: 18, fontWeight: FontWeight.w800, letterSpacing: -0.2)),
        const SizedBox(height: 4),
        Text(trT('Why are you leaving your work location?', 'لماذا تغادر موقع عملك؟'), style: AppUi.caption),
        const SizedBox(height: 12),
        Wrap(spacing: 8, runSpacing: 8, children: [
          for (final r in widget.reasons)
            ChoiceChip(label: Text(r), selected: _reason == r, selectedColor: AppColors.tealDarkLt, labelStyle: TextStyle(fontWeight: FontWeight.w600, color: AppColors.mintText),
                onSelected: (_) => setState(() => _reason = r)),
        ]),
        const SizedBox(height: 14),
        TextField(controller: _dest, maxLength: 200, onChanged: (_) => setState(() => _locationId = null),
            decoration: InputDecoration(labelText: trT('Destination (optional)', 'الوجهة (اختياري)'), border: const OutlineInputBorder())),
        if (widget.locations.isNotEmpty) ...[
          Text(trT('Or one of your locations', 'أو أحد مواقعك'), style: AppUi.caption),
          const SizedBox(height: 6),
          Wrap(spacing: 8, runSpacing: 8, children: [
            for (final l in widget.locations)
              ChoiceChip(label: Text('${l['name'] ?? ''}'), selected: _locationId == '${l['id']}',
                  onSelected: (_) => setState(() { _locationId = '${l['id']}'; _dest.text = '${l['name'] ?? ''}'; })),
          ]),
        ],
        const SizedBox(height: 16),
        // UI (15 Oct): shared AppButton.
        AppButton(
          label: trT('Start Travel', 'بدء السفر'),
          onPressed: _reason == null ? null : () => Navigator.pop(context, {'reason': _reason, 'destination': _dest.text, 'locationId': _locationId}),
        ),
      ])),
    ));
  }
}


// ── Pop-up style (shared look for every dialog in the app) ──────────────────
ButtonStyle get _popCancel => TextButton.styleFrom(
  foregroundColor: AppColors.textPrimary,
  minimumSize: const Size(96, 48),
  padding: const EdgeInsets.symmetric(horizontal: 20),
  shape: StadiumBorder(side: BorderSide(color: AppColors.border)),
  textStyle: const TextStyle(fontSize: 14.5, fontWeight: FontWeight.w700),
);
ButtonStyle get _popPrimary => FilledButton.styleFrom(
  backgroundColor: AppColors.tealLight,
  foregroundColor: AppColors.textOnDark,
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
