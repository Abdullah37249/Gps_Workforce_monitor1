// // import 'dart:async';
import 'package:shared_preferences/shared_preferences.dart';
import '../Services/wf_setup.dart';
import '../Services/wf_sync.dart';
import 'setup_screen.dart';
// // import 'package:connectivity_plus/connectivity_plus.dart';
// // import 'package:flutter/material.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_net_monitor.dart';
import '../AppColors.dart';
import '../Services/wf_net_state.dart';


// lib/Widgets/sync_status_card_screen.dart

import 'dart:async';
import '../ui/app_date_fmt.dart';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../Database/db_helper.dart';
import '../Services/attendance_sync_service.dart';
import 'attendance_sync_dialog_screen.dart';
import 'sync_details_screen.dart';
import '../ui/sync_streams.dart';
import '../Services/wf_outbox.dart'; // v10.10 (spec V1)


// ───────────────────────────────────────────────────────────────────────────────
// PART 1 — SyncController (GetX)
// ───────────────────────────────────────────────────────────────────────────────
class SyncController extends GetxController {

  // ── Singleton helpers ──────────────────────────────────────────────────────
  static void init() {
    if (!Get.isRegistered<SyncController>()) {
      Get.put(SyncController(), permanent: true);
    }
  }

  static void maybeSetOnline(bool value) {
    if (Get.isRegistered<SyncController>()) {
      SyncController.to.setOnline(value);
    }
  }

  static void maybeComplete() {
    if (Get.isRegistered<SyncController>()) {
      SyncController.to.onSyncComplete();
    }
  }

  static void maybeStart() {
    if (Get.isRegistered<SyncController>()) {
      SyncController.to.onSyncStart();
    }
  }

  // prod (30 Oct, APP-001 on 8.6.0 (80), 3 phones): a sign-out removes every controller
  // (WfWipe: Get.deleteAll) while Home's sync card is still on screen; its next build found none —
  // "SyncController not found". The controller is put back on first use instead.
  static SyncController get to {
    init();
    return Get.find<SyncController>();
  }

  // ── Observable state ────────────────────────────────────────────────────────
  final RxBool   isOnline     = false.obs;
  final RxString lastSyncAt   = ''.obs;
  final RxInt    pendingCount = 0.obs;
  final RxBool   isSyncing    = false.obs;
  /// Run 1 (S3): records the server did not accept (Sync details → "Not accepted").
  final RxInt    refusedCount = 0.obs;

  /// Per-table breakdown: label → unsynced count
  final Rx<Map<String, int>> pendingBreakdown = Rx<Map<String, int>>({});

  // ── Attendance session stats (same source as the Sync dialog) ─────────────
  final RxInt attTotal    = 0.obs;
  final RxInt attSynced   = 0.obs;   // synced + verified
  final RxInt attVerified = 0.obs;
  final RxInt attPending  = 0.obs;
  final RxInt attFailed   = 0.obs;
  final RxString lastVerifiedAt = ''.obs;
  final RxBool statsLoaded = false.obs;
  int get attPercent => attTotal.value == 0 ? 100 : ((attSynced.value * 100) / attTotal.value).round();

  // ── Internal ─────────────────────────────────────────────────────────────────
  final Connectivity _connectivity = Connectivity();
  StreamSubscription<List<ConnectivityResult>>? _connSub;
  Timer? _pendingTimer;

  // ── CRM ViewModels (lazy loaded via Get.find) ──────────────────────────────
  // CustomerViewModel, VisitViewModel, FollowupViewModel apni khud ki
  // connectivity listener rakhte hain (onInit mein), jo internet wapas
  // ane par auto-sync call kar deti hain.
  // Is liye yahan unhe reference nahi kar rahe.

  @override
  void onInit() {
    super.onInit();
    _listenConnectivity();
    _checkConnectivityNow();
    _startPendingCheck();
  }

  @override
  void onClose() {
    _connSub?.cancel();
    _pendingTimer?.cancel();
    AttendanceSyncService.verifiedChanged.removeListener(_refreshPending);
    super.onClose();
  }

  void _listenConnectivity() {
    _connSub = _connectivity.onConnectivityChanged.listen((results) {
      isOnline.value = _hasConnection(results);
    });
  }

  void _checkConnectivityNow() async {
    try {
      final r = await _connectivity.checkConnectivity();
      isOnline.value = _hasConnection(r);
    } catch (_) {}
  }

  bool _hasConnection(List<ConnectivityResult> r) =>
      r.isNotEmpty && r.any((x) => x != ConnectivityResult.none);

  void setOnline(bool value) => isOnline.value = value;

  void onSyncStart() => isSyncing.value = true;

  void onSyncComplete() {
    isSyncing.value  = false;
    _refreshPending(); // lastSyncAt is read from prefs (set when a row posts)
  }

  // ── Pending items: read from SharedPreferences cache ──────────────────────
  void _startPendingCheck() {
    _refreshPending();
    // v10.10: the header pill and the Sync dialog showed different "verified" times; refresh
    // as soon as a verification is saved instead of on the next 30-s tick.
    AttendanceSyncService.verifiedChanged.addListener(_refreshPending);
    _pendingTimer = Timer.periodic(const Duration(seconds: 30), (_) => _refreshPending());
  }

  Future<void> _refreshPending() async {
    try {
      final counts = <String, int>{};

      // v10.10 (run 1 S7): the old Customer/Visit/Follow-up prefs stores are no longer sent;
      // they are cleared once instead of being counted as waiting forever.
      await DBHelper.clearLegacyQueuesOnce();

      // Local SQLite queues (clock-in/out, GPS, selfie, battery, …)
      try {
        final dbCounts = await DBHelper().getUnpostedCountsFromDB();
        dbCounts.forEach((k, v) { if (v > 0) counts[k] = v; });
      } catch (_) {}

      // v10.10 (audit week 1): every other queue (field operations, Help Desk, CRM, travel,
      // visits, presence checks, phone status, signed-out store). Unsent presence selfies are
      // counted there, so the DB's "Selfie" row is not counted twice.
      try {
        final other = await SyncStreams.otherQueueCounts();
        if (other.isNotEmpty) counts.remove('Selfie');
        other.forEach((k, v) => counts[k] = (counts[k] ?? 0) + v);
      } catch (_) {}

      // DS-BD3 test (30 Oct): sign-out said "66 records" while this card said 37 — the phone's own
      // small event queues (Airplane mode, dead zones, network states …) were counted there only
      try {
        final shown = counts.values.fold(0, (sum, v) => sum + v);
        final all = WfOutbox.total(await WfOutbox.pendingCounts());
        if (all > shown) counts['Phone events'] = (counts['Phone events'] ?? 0) + all - shown;
      } catch (_) {}

      pendingBreakdown.value = counts;
      pendingCount.value = counts.values.fold(0, (sum, v) => sum + v);
      WfOutbox.lastShownTotal = pendingCount.value;
      try { refusedCount.value = await SyncStreams.refusedCount(); } catch (_) {}

      // Attendance sessions — identical rule to the Sync dialog
      try {
        final sessions = await AttendanceSyncService.instance.loadSessions();
        // Employee view: Synced = server-verified only; the rest = Pending.
        attTotal.value    = sessions.length;
        attVerified.value = sessions.where((x) => x.isConfirmed).length;
        attSynced.value   = attVerified.value;
        attPending.value  = attTotal.value - attVerified.value;
        attFailed.value   = sessions.where((x) => x.status == RecordSync.failed).length;
        final lv = await AttendanceSyncService.lastVerifiedAt();
        // owner (17 Oct): the Home pill must fit a narrow phone — today only the time ("3:42 PM")
        lastVerifiedAt.value = lv == null ? '' : (DateUtils.isSameDay(lv.toLocal(), DateTime.now()) ? AppDateFmt.time(lv) : AppDateFmt.shortDay(lv));
        final ls = await AttendanceSyncService.lastSyncAt();
        if (ls != null) lastSyncAt.value = AppDateFmt.dateTime(ls);
        statsLoaded.value = true;
      } catch (_) {}
    } catch (_) {}
  }

  /// Call this after any data save so count updates immediately.
  void refreshPending() => _refreshPending();
}

// ───────────────────────────────────────────────────────────────────────────────
// PART 2 — SyncStatusCard Widget (dashboard)
//   • Online / offline pill
//   • Attendance sessions: Total · Synced · Verified · Pending · Failed + %
//   • Other local queues (GPS track, selfie, battery, CRM …)
//   • Last sync / last server verification
//   • "Sync Now" → opens the same Attendance Sync dialog as the navbar button
// ───────────────────────────────────────────────────────────────────────────────
class SyncStatusCard extends StatefulWidget {
  /// Optional. If null, the card opens [AttendanceSyncDialog] itself
  /// (same behaviour as the navbar sync button).
  final VoidCallback? onSyncNow;
  final VoidCallback? onViewPending;

  const SyncStatusCard({
    super.key,
    this.onSyncNow,
    this.onViewPending,
  });

  @override
  State<SyncStatusCard> createState() => _SyncStatusCardState();
}

class _SyncStatusCardState extends State<SyncStatusCard>
    with SingleTickerProviderStateMixin {
  static Color get _cardBg      => AppColors.cardBg;
  static Color get _border      => AppColors.divider;
  static Color get _textPri     => AppColors.textPrimary;
  static Color get _textSec     => AppColors.textSecondary;
  static Color get _primary     => AppColors.tealLight;
  static Color get _softSuccess => AppColors.successBg;
  static Color get _softWarn    => AppColors.warningBg;
  static Color get _onlineTxt   => AppColors.success;
  static Color get _offlineTxt  => AppColors.warning;
  static Color get _errTxt      => AppColors.error;

  late final AnimationController _pulse;
  bool _expanded = false;

  @override
  void initState() {
    super.initState();
    SyncController.init();
    _pulse = AnimationController(vsync: this, duration: const Duration(milliseconds: 1200))
      ..repeat(reverse: true);
    SyncController.to.refreshPending();
  }

  @override
  void dispose() {
    _pulse.dispose();
    super.dispose();
  }

  // Run 1 (S10): opening the sync sheet no longer sets the card to "Syncing… keep the app open"
  // (it stayed so behind the sheet while everything was synced); the sheet shows its own
  // progress. A second tap while it opens is ignored.
  bool _opening = false;

  Future<void> _openSync() async {
    if (_opening) return;
    _opening = true;
    try {
      if (widget.onSyncNow != null) {
        widget.onSyncNow!.call();   // home_screen refreshes the card when the sheet closes
        await Future<void>.delayed(const Duration(milliseconds: 800));
        return;
      }
      try {
        await AttendanceSyncDialog.show(context);
      } finally {
        SyncController.maybeComplete();
      }
    } finally {
      _opening = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = SyncController.to;
    return Obx(() {
      final bool online  = c.isOnline.value;
      final bool syncing = c.isSyncing.value;
      final int total    = c.attTotal.value;
      final int synced   = c.attSynced.value;
      c.attVerified.value; // read to keep this Obx subscribed to attVerified
      final int pending  = c.attPending.value;
      final int failed   = c.attFailed.value;
      final int pct      = c.attPercent;
      // v10.10 (audit week 1): "up to date" only when no queue at all is waiting
      final int otherWaiting = (Map.of(c.pendingBreakdown.value)..remove('Clock In')..remove('Clock Out'))
          .values.fold(0, (a, b) => a + b);
      final int refused = c.refusedCount.value;
      final bool allGood = pending == 0 && failed == 0 && otherWaiting == 0 && refused == 0;

      // Run 2 (F37): green only when nothing at all waits (it showed a green 100 % next to
      // "17 other items waiting")
      final Color ringColor = failed > 0 ? _errTxt : (pct == 100 && allGood ? _onlineTxt : _primary);
      return Container(
        decoration: BoxDecoration(
          color: _cardBg,
          borderRadius: BorderRadius.circular(24),
          border: Border.all(color: _border),
          boxShadow: AppColors.cardShadow,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // ── Header: progress ring + title / status ─────────────────────
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 16, 14, 4),
              child: Row(
                children: [
                  SizedBox(
                    width: 66, height: 66,
                    child: Stack(
                      alignment: Alignment.center,
                      children: [
                        SizedBox(
                          width: 66, height: 66,
                          child: CircularProgressIndicator(
                            value: total == 0 ? 0 : synced / total,
                            strokeWidth: 6,
                            strokeCap: StrokeCap.round,
                            backgroundColor: AppColors.subtleLine,
                            valueColor: AlwaysStoppedAnimation<Color>(ringColor),
                          ),
                        ),
                        // iPhone test (30 Oct): at Larger text "100%" ran into the ring — it shrinks to fit inside
                        SizedBox(
                          width: 50,
                          child: FittedBox(
                            fit: BoxFit.scaleDown,
                            child: Text(total == 0 ? '—' : '$pct%',
                                maxLines: 1,
                                style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800, color: ringColor)),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        // 29 Oct (Infinix, offline): "Internet turned off" cut the title to "Sync …";
                        // the pill now moves under the title when both do not fit on one line
                        Wrap(
                          spacing: 8, runSpacing: 6,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            Row(mainAxisSize: MainAxisSize.min, children: [
                              Icon(
                                allGood ? Icons.cloud_done_rounded : Icons.cloud_sync_rounded,
                                size: 18, color: allGood ? _onlineTxt : _offlineTxt,
                              ),
                              const SizedBox(width: 6),
                              Text('Sync status',
                                  maxLines: 1,
                                  style: TextStyle(fontSize: 15, fontWeight: FontWeight.w800, color: _textPri)),
                            ]),
                            _connPill(online, syncing),
                          ],
                        ),
                        const SizedBox(height: 6),
                        Text(
                          total == 0
                              ? 'No attendance records on this device'
                              : allGood
                              ? 'Nothing waiting on this phone'
                              : '$synced of $total confirmed by the server',
                          style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: _textPri),
                        ),
                        const SizedBox(height: 2),
                        // §30.3 (16 Oct): the one honest state, decided with the server's facts
                        _ServerSyncLine(online: online,
                            // records really waiting on the phone (an open shift is not one)
                            pending: c.pendingBreakdown.value.values.fold(0, (a, b) => a + b),
                            style: TextStyle(fontSize: 11, color: _textSec)),
                      ],
                    ),
                  ),
                ],
              ),
            ),

            // ── Counters ───────────────────────────────────────────────────
            Padding(
              padding: const EdgeInsets.fromLTRB(13, 12, 13, 4),
              child: Row(
                children: [
                  _stat('Total',    total,    _textPri,     AppColors.neutralBg),
                  _stat('Synced',   synced,   _onlineTxt,   _softSuccess),
                  _stat('Pending',  pending,  _offlineTxt,  _softWarn),
                ],
              ),
            ),

            // ── Other queues (expandable) ──────────────────────────────────
            _otherQueues(c),

            // v10.10 (spec V1): per-stream view (attendance, points, events, photos)
            InkWell(
              onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const SyncDetailsScreen())),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 4, 12, 4),
                child: Row(children: [
                  Icon(Icons.fact_check_outlined, size: 14, color: _primary),
                  const SizedBox(width: 6),
                  Expanded(child: Text('See details by type', style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700, color: _primary))),
                  Icon(Icons.chevron_right_rounded, size: 18, color: _primary),
                ]),
              ),
            ),

            // ── Footer: message + button ───────────────────────────────────
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 6, 14, 14),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      syncing
                          ? 'Syncing… keep the app open'
                          : !online
                          ? '${netOfflineLabel()} — data is saved on the device and will sync when connected'
                          : failed > 0
                          ? '$failed record${failed == 1 ? '' : 's'} could not be posted — tap Sync Now to retry'
                          : pending > 0
                          ? '$pending record${pending == 1 ? '' : 's'} waiting to be synced'
                          : otherWaiting > 0
                          ? '$otherWaiting other item${otherWaiting == 1 ? '' : 's'} waiting to be sent'
                          : refused > 0
                          ? footerRefused(refused)
                          : 'Everything is up to date',
                      style: TextStyle(
                        fontSize: 11.5, fontWeight: FontWeight.w600,
                        color: (failed > 0 || (refused > 0 && pending == 0 && otherWaiting == 0)) ? _errTxt
                            : (pending > 0 || otherWaiting > 0 || !online) ? _offlineTxt : _onlineTxt,
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  _syncButton(online: online, syncing: syncing, pending: pending + failed),
                ],
              ),
            ),
          ],
        ),
      );
    });
  }

  Widget _connPill(bool phoneOnline, bool syncing) {
    // Run 2 (F29): "Online" showed next to "Work-Force not reachable" — the pill follows the
    // server too, not only the phone's connection.
    return ValueListenableBuilder<WfNetView>(
      valueListenable: WfNetMonitor.view,
      builder: (_, v, __) {
        final serverDown = v.state.kind == NetKind.serverUnreachable;
        final online = phoneOnline && !serverDown;
        return _connPillFor(online, syncing, serverDown ? 'Server not reachable' : null);
      },
    );
  }

  Widget _connPillFor(bool online, bool syncing, String? offlineText) {
    return AnimatedBuilder(
      animation: _pulse,
      builder: (_, __) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
        decoration: BoxDecoration(
          color: online ? _softSuccess : _softWarn,
          borderRadius: BorderRadius.circular(20),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 7, height: 7,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: (online ? _onlineTxt : _offlineTxt)
                    .withOpacity(syncing ? 0.4 + 0.6 * _pulse.value : 1),
              ),
            ),
            const SizedBox(width: 6),
            Text(
              syncing ? 'Syncing' : (online ? 'Online' : (offlineText ?? netOfflineLabel())),
              style: TextStyle(
                fontSize: 11, fontWeight: FontWeight.w700,
                color: online ? _onlineTxt : _offlineTxt,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _stat(String label, int n, Color fg, Color bg) => Expanded(
    child: Container(
      margin: const EdgeInsets.symmetric(horizontal: 3),
      padding: const EdgeInsets.symmetric(vertical: 10),
      decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(14)),
      child: Column(
        children: [
          Text('$n', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w300, color: fg, height: 1.1)),
          const SizedBox(height: 2),
          Text(label, style: TextStyle(fontSize: 10.5, fontWeight: FontWeight.w700, color: fg)),
        ],
      ),
    ),
  );

  Widget _otherQueues(SyncController c) {
    // Exclude the two attendance tables — they're already shown as sessions.
    final Map<String, int> other = Map.of(c.pendingBreakdown.value)
      ..remove('Clock In')
      ..remove('Clock Out');
    if (other.isEmpty) return const SizedBox(height: 6);

    return Column(
      children: [
        InkWell(
          onTap: () => setState(() => _expanded = !_expanded),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 6, 12, 6),
            child: Row(
              children: [
                Icon(Icons.layers_outlined, size: 14, color: _textSec),
                const SizedBox(width: 6),
                Expanded(
                  // run 1 (S7): name the queues that wait (was a fixed "GPS, selfies, CRM…")
                  child: Text(otherLine(other),
                      maxLines: 2, overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 11, color: _textSec)),
                ),
                Icon(_expanded ? Icons.expand_less_rounded : Icons.expand_more_rounded,
                    size: 18, color: _textSec),
              ],
            ),
          ),
        ),
        if (_expanded)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
            child: Wrap(
              spacing: 6, runSpacing: 6,
              children: other.entries.map((e) => Container(
                padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                decoration: BoxDecoration(
                  color: _softWarn, borderRadius: BorderRadius.circular(20),
                ),
                child: Text('${e.key}: ${e.value}',
                    style: TextStyle(fontSize: 10.5, fontWeight: FontWeight.w700, color: _offlineTxt)),
              )).toList(),
            ),
          ),
      ],
    );
  }

  Widget _syncButton({required bool online, required bool syncing, required int pending}) {
    final bool enabled = !syncing;
    return GestureDetector(
      onTap: enabled ? _openSync : null,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 250),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
        decoration: BoxDecoration(
          gradient: enabled
              ? const LinearGradient(
                  colors: [Color(0xFF0B6B57), Color(0xFF083C32)],
                  begin: Alignment.topLeft, end: Alignment.bottomRight)
              : null,
          color: enabled ? null : _border,
          borderRadius: BorderRadius.circular(999),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (syncing)
              const SizedBox(width: 13, height: 13,
                  child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
            else
              Icon(pending > 0 ? Icons.cloud_upload_rounded : Icons.list_alt_rounded,
                  size: 16, color: Colors.white),
            const SizedBox(width: 6),
            Text(
              syncing ? 'Syncing…' : (pending > 0 ? 'Sync Now' : 'Details'),
              style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: Colors.white),
            ),
          ],
        ),
      ),
    );
  }
}

/// Pure (run 1, S3): the card's footer while records were not accepted by the server.
String footerRefused(int n) => '$n record${n == 1 ? ' was' : 's were'} not accepted by the server — see details';

/// Pure (run 1, S7): "N other items waiting: Help Desk 2, Phone status 1".
String otherLine(Map<String, int> other) {
  final sum = other.values.fold<int>(0, (a, b) => a + b);
  final names = other.entries.where((e) => e.value > 0).map((e) => '${e.key} ${e.value}').join(', ');
  return '$sum other item${sum == 1 ? '' : 's'} waiting${names.isEmpty ? '' : ': $names'}';
}


/// §30.3: the employee's sync line — "synced" and "last full sync" only from the server.
class _ServerSyncLine extends StatelessWidget {
  final bool online;
  final int pending;
  final TextStyle style;
  const _ServerSyncLine({required this.online, required this.pending, required this.style});

  Future<SyncView> _view() async {
    final prefs = await SharedPreferences.getInstance();
    return WfSync.decide(
      phone: prefs.getString(WfSync.kPhone) ?? '',
      setupFailed: await WfSetup.firstFailedText(),
      online: online,
      pending: pending,
      server: await WfSync.server(),
      unseenRefused: (await WfSync.unseenRefused()).length,
    );
  }

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<int>(
        valueListenable: WfSync.changed,
        builder: (_, __, ___) => FutureBuilder<SyncView>(
          future: _view(),
          builder: (ctx, snap) {
            final v = snap.data;
            if (v == null) return Text(' ', style: style);
            final tap = v.state == 'refused_items'
                ? () => Navigator.of(ctx).push(MaterialPageRoute(builder: (_) => const SyncDetailsScreen()))
                : v.state == 'setup_incomplete'
                    ? () => SetupScreen.open(ctx)
                    : null;
            return GestureDetector(
              onTap: tap,
              child: Text(v.text, maxLines: 2, overflow: TextOverflow.ellipsis,
                  style: style.copyWith(
                      fontWeight: FontWeight.w700,
                      color: v.state == 'synced' ? AppColors.success
                          : (v.state == 'refused_items' || v.state == 'signed_out_elsewhere' || v.state == 'update_required')
                              ? AppColors.error : style.color)),
            );
          },
        ),
      );
}
