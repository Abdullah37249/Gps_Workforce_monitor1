import 'SelfService/self_service_ui.dart' show errorText;
import '../ui/app_date_fmt.dart';
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../Services/attendance_sync_service.dart';
import '../ViewModels/attendance_out_view_model.dart';
import '../ViewModels/attendance_view_model.dart';
import 'sync_status_card_screen.dart' show SyncController;
import '../AppColors.dart';
import '../Services/wf_api.dart' show WfGeoPlace;

import '../ui/app_toast.dart';
/// Shows every Clock-in → Clock-out session on the device with its sync
/// status, and runs the sync with live progress when "Sync Now" is tapped.
///
/// Usage:  await AttendanceSyncDialog.show(context);
///         final go = await AttendanceSyncDialog.runBeforeClockOut(context);
///
/// v10.6 (audit): the ONE sync dialog — it replaces PreClockOutSyncDialog. Before a clock-out
/// ([forClockOut]) it opens only when records are not server-verified yet, sends and verifies
/// them ("Sync & Clock Out"), retries once after 30 s, and always lets the employee continue
/// ("Clock out anyway": the records stay safe on the phone and are sent later).
class AttendanceSyncDialog extends StatefulWidget {
  final bool forClockOut;
  const AttendanceSyncDialog({super.key, this.forClockOut = false});

  static Future<void> show(BuildContext context) {
    return showDialog(
      context: context,
      barrierDismissible: false,
      builder: (_) => const AttendanceSyncDialog(),
    );
  }

  /// true = go on with the clock-out, false = the employee closed the dialog.
  static Future<bool> runBeforeClockOut(BuildContext context) async {
    final sessions = await AttendanceSyncService.instance.loadSessions();
    if (sessions.every((s) => s.isConfirmed)) return true;
    if (!context.mounted) return true;
    final r = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (_) => const AttendanceSyncDialog(forClockOut: true),
    );
    return r ?? false;
  }

  @override
  State<AttendanceSyncDialog> createState() => _AttendanceSyncDialogState();
}

class _AttendanceSyncDialogState extends State<AttendanceSyncDialog> {
  // Palette (matches SyncStatusCard)
  static Color get _bg => AppColors.cardBg;
  static Color get _border => AppColors.divider;
  static Color get _textPri => AppColors.textPrimary;
  static Color get _textSec => AppColors.textSecondary;
  static Color get _primary => AppColors.tealLight;
  static Color get _green => AppColors.success;
  static Color get _greenSoft => AppColors.successBg;
  static Color get _red => AppColors.error;
  static Color get _redSoft => AppColors.errorBg;
  static Color get _amber => AppColors.warning;
  static Color get _amberSoft => AppColors.warningBg;

  final _svc = AttendanceSyncService.instance;

  List<AttendanceSession> _sessions = [];
  bool _loading = true;
  bool _syncing = false;
  SyncProgress? _progress;
  String? _banner;          // last message (error / result)
  bool _bannerIsError = false;
  StreamSubscription<SyncProgress>? _sub;
  bool _verifying = false;
  DateTime? _lastVerified;
  DateTime? _lastSync;
  // clock-out mode (was PreClockOutSyncDialog)
  int _attempt = 0;
  bool _allowProceed = false;
  Timer? _retryTimer;

  @override
  void initState() {
    super.initState();
    _load().then((_) {
      // Run 1 (S9): the server check was older than the last sync and looked stale. When it is,
      // and something sent is not confirmed yet, check once quietly as the sheet opens.
      if (!mounted || widget.forClockOut) return;
      if (SyncSheetText.verifyIsStale(_lastSync, _lastVerified) && _sessions.any((s) => !s.needsSync && !s.isConfirmed)) {
        _startVerify(silent: true);
      }
    });
  }

  @override
  void dispose() {
    _sub?.cancel();
    _retryTimer?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    final list = await _svc.loadSessions();
    final lv = await AttendanceSyncService.lastVerifiedAt();
    final ls = await AttendanceSyncService.lastSyncAt();
    if (!mounted) return;
    setState(() {
      _sessions = list;
      _lastVerified = lv;
      _lastSync = ls;
      _loading = false;
    });
    if (widget.forClockOut && _attempt == 0 && !await _svc.isOnline() && mounted) {
      setState(() {
        _banner = 'You are offline. These records are saved on this device and will sync '
            'automatically when internet is available. You can clock out now.';
        _bannerIsError = true;
        _allowProceed = true;
      });
    }
  }

  /// Sync Now: post pending rows, then verify. If nothing is left to post but
  /// some rows are synced-but-unverified, just verify.
  Future<void> _startSyncAndVerify() async {
    _attempt++;
    _retryTimer?.cancel();
    if (_sessions.any((s) => s.needsSync)) {
      await _startSync();          // _onFinished() runs verify afterwards
    } else {
      await _startVerify();
      if (widget.forClockOut && mounted) await _clockOutCheck();
    }
  }

  // ── Verify with server ────────────────────────────────────────────────────
  Future<void> _startVerify({bool silent = false}) async {
    if (_verifying || _syncing) return;
    setState(() => _verifying = true);
    final r = await _svc.verify(syncType: 'Manual');
    if (!mounted) return;
    setState(() => _verifying = false);
    if (r.error != null) {
      setState(() { _banner = r.error; _bannerIsError = true; });
    } else if (!silent || r.requeued > 0) {
      setState(() {
        _banner = r.requeued == 0
            ? 'Server confirmed ${r.verified} record${r.verified == 1 ? '' : 's'}.'
            : '${r.requeued} record${r.requeued == 1 ? ' was' : 's were'} not on the server '
            'and ${r.requeued == 1 ? 'has' : 'have'} been re-queued. Tap Sync Now to re-send.';
        _bannerIsError = r.requeued > 0;
      });
    }
    await _load();
    if (Get.isRegistered<SyncController>()) SyncController.to.refreshPending();
  }

  // ── Counts ────────────────────────────────────────────────────────────────
  // Employee view: Synced = server-verified only; everything else = Pending.
  int get _total   => _sessions.length;
  int get _synced  => _sessions.where((s) => s.isConfirmed).length;
  int get _pending => _total - _synced;
  int get _pct     => _total == 0 ? 100 : ((_synced * 100) / _total).round();

  // ── Sync ──────────────────────────────────────────────────────────────────
  Future<void> _startSync() async {
    if (_syncing) return;

    if (!await _svc.isOnline()) {
      if (!mounted) return;   // v10.5: the screen may be closed by now
      setState(() {
        _banner = 'Sync failed. No internet connection. '
            'Please check your internet connection and try again.';
        _bannerIsError = true;
        _allowProceed = true;
      });
      return;
    }

    setState(() {
      _syncing = true;
      _banner = null;
      _progress = null;
    });

    // The repo reads the full-quality selfie from the on-disk copy, so no
    // RAM cache needs to be passed here.
    _sub = _svc.syncSessions(_sessions, inBytesCache: {}).listen(
          (p) {
        if (!mounted) return;
        setState(() {
          _progress = p;
          if (p.finished) {
            _syncing = false;
            _banner = p.message;
            _bannerIsError = p.failed > 0 || (p.total > 0 && p.synced == 0);
          }
        });
        if (p.finished) _onFinished();
      },
      onError: (e) {
        if (!mounted) return;
        setState(() {
          _syncing = false;
          _banner = 'Sync stopped unexpectedly. ${errorText(e)}';
          _bannerIsError = true;
        });
      },
    );
  }

  /// v10.6 (clock-out mode): everything verified → continue the clock-out; otherwise say so,
  /// allow "Clock out anyway" and retry once after 30 s.
  Future<void> _clockOutCheck() async {
    if (_pending == 0) {
      setState(() { _banner = 'All records synced and verified. Clocking out…'; _bannerIsError = false; });
      await Future.delayed(const Duration(milliseconds: 900));
      if (mounted) Navigator.of(context).pop(true);
      return;
    }
    setState(() {
      _allowProceed = true;
      _bannerIsError = true;
      _banner = '$_pending record${_pending == 1 ? '' : 's'} could not be verified yet. They are safe on this '
          'device and will be sent automatically.${_attempt < 2 ? ' Trying again in 30 s…' : ''}';
    });
    if (_attempt < 2) {
      _retryTimer = Timer(const Duration(seconds: 30), () { if (mounted) _startSyncAndVerify(); });
    }

  }

  Future<void> _onFinished() async {
    // Refresh VM lists so the rest of the app reflects the new posted flags.
    try {
      if (Get.isRegistered<AttendanceViewModel>()) {
        await Get.find<AttendanceViewModel>().fetchAllAttendance();
      }
      if (Get.isRegistered<AttendanceOutViewModel>()) {
        await Get.find<AttendanceOutViewModel>().fetchAllAttendanceOut();
      }
    } catch (_) {}
    await _load();
    if (!mounted) return;

    // Confirm with the server that what we just marked synced is really there.
    await _startVerify(silent: true);
    if (!mounted) return;

    // Home-screen Sync Status card refreshes immediately.
    if (Get.isRegistered<SyncController>()) SyncController.to.refreshPending();

    if (widget.forClockOut) {
      await _clockOutCheck();
      return;
    }

    // Employee notification (visible even after the dialog closes).
    final summary = AttendanceSyncService.summary(_sessions);
    final bool allOk = _pending == 0;
    AppToast.getSnackbar(
      allOk ? 'Attendance synced' : 'Attendance still waiting',
      summary,
      snackPosition: SnackPosition.TOP,
      backgroundColor: allOk ? _green : _amber,
      colorText: Colors.white,
      duration: const Duration(seconds: 4),
      margin: const EdgeInsets.all(12),
    );
  }

  // ── Build ─────────────────────────────────────────────────────────────────
  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.of(context).size;
    return Dialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 22, vertical: 24),
      backgroundColor: Colors.transparent,
      elevation: 0,
      child: Container(
        constraints: BoxConstraints(maxHeight: size.height * 0.86, maxWidth: 560),
        decoration: BoxDecoration(
          color: _bg,
          borderRadius: BorderRadius.circular(28),
          border: Border.all(color: _border),
          boxShadow: [
            BoxShadow(
              color: const Color(0xFF083C32).withOpacity(0.22),
              blurRadius: 30,
              spreadRadius: -6,
              offset: const Offset(0, 12),
            ),
          ],
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            _header(),
            _summaryBar(),
            if (_progress != null) _progressBar(),
            if (_banner != null) _bannerBox(),
            Flexible(child: _list()),
            _footer(),
          ],
        ),
      ),
    );
  }

  Widget _header() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 22, 12, 12),
      // v10.10: a Row (as in 10.9). As a Column, the Expanded title had no height limit inside the
      // dialog, the dialog never laid out and the clock-out stopped at a dimmed, empty screen.
      child: Row(
        children: [
          Container(
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(
              color: _primary.withOpacity(0.10),
              shape: BoxShape.circle,
            ),
            child: Icon(Icons.sync_rounded, color: _primary, size: 20),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(widget.forClockOut ? 'Before you clock out' : 'Attendance sync',
                    maxLines: 2, overflow: TextOverflow.ellipsis,   // v10.10: was cut to "Before you clock…"
                    style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800, letterSpacing: -0.2, color: _textPri)),
                Text('All pending records • today\'s synced records',
                    style: TextStyle(fontSize: 11.5, color: _textSec)),
              ],
            ),
          ),
          IconButton(
            tooltip: 'Verify with server',
            onPressed: (_syncing || _verifying || _loading) ? null : () => _startVerify(),
            icon: _verifying
                ? SizedBox(width: 18, height: 18,
                child: CircularProgressIndicator(strokeWidth: 2, color: _primary))
                : Icon(Icons.verified_outlined, color: _primary),
          ),
          IconButton(
            tooltip: 'Close',
            onPressed: _syncing ? null : () => Navigator.of(context).pop(widget.forClockOut ? false : null),
            icon: Icon(Icons.close_rounded, color: _textSec),
          ),
        ],
      ),
    );
  }

  Widget _summaryBar() {
    Widget chip(String label, int n, Color fg, Color bg) => Expanded(
      child: Container(
        margin: const EdgeInsets.symmetric(horizontal: 3),
        padding: const EdgeInsets.symmetric(vertical: 10),
        decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(14)),
        child: Column(
          children: [
            Text('$n', style: TextStyle(fontSize: 19, fontWeight: FontWeight.w300, height: 1.1, color: fg)),
            const SizedBox(height: 2),
            Text(label, style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700, color: fg)),
          ],
        ),
      ),
    );

    return Padding(
      padding: const EdgeInsets.fromLTRB(17, 0, 17, 10),
      child: Column(
        children: [
          Row(
            children: [
              chip('Total',   _total,   _textPri, AppColors.surface),
              chip('Synced',  _synced,  _green,   _greenSoft),
              chip('Pending', _pending, _amber,   _amberSoft),
            ],
          ),
          const SizedBox(height: 6),
          // Run 1 (S9): one line each — side by side they were squeezed and wrapped.
          _metaLine(Icons.sync_rounded, 'Last sync: ${SyncSheetText.when(_lastSync)}'),
          const SizedBox(height: 2),
          _metaLine(Icons.verified_outlined, SyncSheetText.verifiedLine(_lastSync, _lastVerified)),
          const SizedBox(height: 6),
          Row(
            children: [
              Expanded(
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(6),
                  child: LinearProgressIndicator(
                    value: _total == 0 ? 1 : _synced / _total,
                    minHeight: 8,
                    backgroundColor: AppColors.neutralBg,
                    valueColor: AlwaysStoppedAnimation<Color>(
                        _pct == 100 ? _green : _primary),
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Text('$_pct% synced',
                  style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: _textPri)),
            ],
          ),
        ],
      ),
    );
  }

  Widget _metaLine(IconData icon, String text) => Row(
        children: [
          Icon(icon, size: 12, color: _textSec),
          const SizedBox(width: 4),
          Expanded(child: Text(text, style: TextStyle(fontSize: 11.5, color: _textSec))),
        ],
      );

  Widget _progressBar() {
    final p = _progress!;
    final running = !p.finished;
    return Container(
      margin: const EdgeInsets.fromLTRB(14, 0, 14, 10),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: _primary.withOpacity(0.06),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: _primary.withOpacity(0.25)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              if (running)
                SizedBox(
                  width: 14, height: 14,
                  child: CircularProgressIndicator(strokeWidth: 2, color: _primary),
                )
              else
                Icon(p.failed == 0 ? Icons.check_circle_rounded : Icons.error_rounded,
                    size: 16, color: p.failed == 0 ? _green : _red),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  running ? 'Syncing Attendance…' : 'Sync finished',
                  style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: _textPri),
                ),
              ),
              Text('${p.done} / ${p.total} records (${p.percent}%)',
                  style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: _primary)),
            ],
          ),
          const SizedBox(height: 6),
          ClipRRect(
            borderRadius: BorderRadius.circular(6),
            child: LinearProgressIndicator(
              value: p.total == 0 ? 1 : p.done / p.total,
              minHeight: 6,
              backgroundColor: AppColors.neutralBg,
              valueColor: AlwaysStoppedAnimation<Color>(_primary),
            ),
          ),
          if (running && p.currentId != null) ...[
            const SizedBox(height: 4),
            Text('Posting ${p.currentId}',
                maxLines: 1, overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 11.5, color: _textSec)),
          ],
        ],
      ),
    );
  }

  Widget _bannerBox() {
    final fg = _bannerIsError ? _red : _green;
    final bg = _bannerIsError ? _redSoft : _greenSoft;
    return Container(
      margin: const EdgeInsets.fromLTRB(14, 0, 14, 10),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(16)),
      child: Row(
        children: [
          Icon(_bannerIsError ? Icons.wifi_off_rounded : Icons.check_circle_outline_rounded,
              size: 16, color: fg),
          const SizedBox(width: 8),
          Expanded(
            child: Text(_banner!,
                style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: fg)),
          ),
        ],
      ),
    );
  }

  Widget _list() {
    if (_loading) {
      return Padding(
        padding: const EdgeInsets.all(32),
        child: Center(child: CircularProgressIndicator(color: _primary)),
      );
    }
    if (_sessions.isEmpty) {
      return Padding(
        padding: const EdgeInsets.all(28),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.inbox_rounded, size: 40, color: _textSec),
            const SizedBox(height: 8),
            Text('No attendance records on this device.',
                style: TextStyle(fontSize: 13, color: _textSec)),
          ],
        ),
      );
    }
    return ListView.separated(
      shrinkWrap: true,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      itemCount: _sessions.length,
      separatorBuilder: (_, __) => const SizedBox(height: 8),
      itemBuilder: (_, i) => _SessionTile(
        session: _sessions[i],
        active: _syncing && _progress?.currentId == _sessions[i].id,
      ),
    );
  }

  Widget _footer() {
    final int toSync = _sessions.where((s) => !s.isConfirmed).length;
    final bool canSync = !_syncing && !_verifying && !_loading && (toSync > 0 || widget.forClockOut);   // v10.6: clock-out mode also verifies
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 12, 20, 18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            _syncing
                ? 'Please keep the app open while syncing…'
                : toSync == 0
                ? 'All attendance data has been successfully synced.'
                : '$toSync record${toSync == 1 ? '' : 's'} waiting to be synced',
            style: TextStyle(fontSize: 12.5, height: 1.4, color: _textSec),
          ),
          const SizedBox(width: 10),
          if (widget.forClockOut && _allowProceed && !_syncing)
            TextButton(
              onPressed: () => Navigator.of(context).pop(true),
              child: Text('Clock out anyway', style: TextStyle(fontWeight: FontWeight.w700, color: _amber)),
            ),
          ElevatedButton.icon(
            onPressed: canSync ? _startSyncAndVerify : null,
            style: ElevatedButton.styleFrom(
              backgroundColor: _primary,
              disabledBackgroundColor: _border,
              foregroundColor: Colors.white,
              elevation: 0,
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
            ),
            icon: _syncing
                ? const SizedBox(
                width: 14, height: 14,
                child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                : const Icon(Icons.cloud_upload_rounded, size: 18),
            label: Text(_syncing ? 'Syncing…' : widget.forClockOut ? 'Sync & Clock Out' : 'Sync Now',
                style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700)),
          ),
        ],
      ),
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════════
// One session row
// ═══════════════════════════════════════════════════════════════════════════
class _SessionTile extends StatelessWidget {
  final AttendanceSession session;
  final bool active;
  const _SessionTile({required this.session, required this.active});

  static Color get _textPri => AppColors.textPrimary;
  static Color get _textSec => AppColors.textSecondary;
  static Color get _border => AppColors.divider;

  @override
  Widget build(BuildContext context) {
    final s = session;
    final st = s.status;
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
      decoration: BoxDecoration(
        color: active ? AppColors.tealSurface : AppColors.cardBg,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: active ? const Color(0xFF0B6B57) : _border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              _statusIcon(st),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  SyncSheetText.day(s.inDate ?? s.outDate),
                  style: TextStyle(fontSize: 13, fontWeight: FontWeight.w800, color: _textPri),
                ),
              ),
              _statusChip(st),
            ],
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: _half(
                  label: 'Clock-in',
                  time: s.hasIn ? SyncSheetText.clock(s.inTime) : 'Not recorded',
                  localDate: s.inDate, localTime: s.inTime,
                  status: s.inStatus,
                  lat: s.latIn, lng: s.lngIn,
                  selfie: s.hasSelfieIn,
                  serverTime: s.inServerTime,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: _half(
                  label: 'Clock-out',
                  time: s.hasOut ? SyncSheetText.clock(s.outTime) : 'Not recorded',
                  localDate: s.outDate ?? s.inDate, localTime: s.outTime,
                  status: s.outStatus,
                  lat: s.latOut, lng: s.lngOut,
                  lastKnown: s.outLastKnown,   // build 97
                  selfie: s.hasSelfieOut,
                  serverTime: s.outServerTime,
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Wrap(
            spacing: 10,
            runSpacing: 2,
            children: [
              if ((s.totalTime ?? '').isNotEmpty) _meta(Icons.timer_outlined, s.totalTime!),
              if ((s.totalDistance ?? '').isNotEmpty) _meta(Icons.route_outlined, '${_km(s.totalDistance!)} km estimated'),   // v10.12 (P2 distance): the app's estimate; Work-Force calculates the official mileage
              if ((s.locationName ?? '').isNotEmpty) _meta(Icons.place_outlined, s.locationName!),
              if ((s.reason ?? '').isNotEmpty && s.reason != 'manual') _meta(Icons.info_outline, s.reason!),
            ],
          ),
          const SizedBox(height: 4),
          Text('ID: ${s.id}',
              maxLines: 1, overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 11.5, color: _textSec)),
          if (st == RecordSync.failed && ((s.inError ?? s.outError) ?? '').isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                'Error: ${s.inStatus == RecordSync.failed ? s.inError : s.outError}',
                maxLines: 2, overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 11.5, color: AppColors.error),
              ),
            ),
        ],
      ),
    );
  }

  static String _km(String v) {
    final d = double.tryParse(v);
    return d == null ? v : d.toStringAsFixed(2);
  }

  Widget _half({
    required String label,
    required String time,
    String? localDate, String? localTime,
    required RecordSync status,
    String? lat, String? lng,
    required bool selfie,
    String? serverTime,
    bool lastKnown = false,
  }) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text(label, style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700, color: _textSec)),
              const Spacer(),
              if (status != RecordSync.missing) _miniStatus(status),
            ],
          ),
          Text(time, style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: _textPri)),
          // Run 1 (S4): the server's time in the phone's time and format (was raw ISO UTC,
          // "2026-10-10T05:58:04.827Z", broken across lines); not shown when it is the same minute.
          if (SyncSheetText.serverTime(serverTime, localDate: localDate, localTime: localTime) case final st?)
            Text('Server: $st',
                maxLines: 1, overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600, color: AppColors.tealLight)),
          if (SyncSheetText.coords(lat, lng) case final c?)
            FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.centerLeft,
              child: Text(lastKnown ? 'Last known: $c' : c, maxLines: 1, style: TextStyle(fontSize: 11.5, color: _textSec)),
            ),
          Row(
            children: [
              Icon(selfie ? Icons.photo_camera_rounded : Icons.no_photography_outlined,
                  size: 11, color: selfie ? AppColors.success : _textSec),
              const SizedBox(width: 3),
              Text(selfie ? 'Selfie' : 'No selfie',
                  style: TextStyle(fontSize: 11.5, color: selfie ? AppColors.success : _textSec)),
            ],
          ),
        ],
      ),
    );
  }

  Widget _meta(IconData icon, String text) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      Icon(icon, size: 11, color: _textSec),
      const SizedBox(width: 3),
      Text(text, style: TextStyle(fontSize: 11.5, color: _textSec)),
    ],
  );

  static Widget _statusIcon(RecordSync st) {
    switch (st) {
      case RecordSync.verified:
        return Icon(Icons.check_circle_rounded, color: AppColors.success, size: 20);
      case RecordSync.synced:
      case RecordSync.failed:
      case RecordSync.pending:
        return Icon(Icons.schedule_rounded, color: AppColors.warning, size: 20);
      case RecordSync.missing:
        return Icon(Icons.help_outline_rounded, color: _textSec, size: 20);
      case RecordSync.refused:
        return Icon(Icons.block_rounded, color: AppColors.error, size: 20);
    }
  }

  static Widget _miniStatus(RecordSync st) {
    switch (st) {
      case RecordSync.verified:
        return Icon(Icons.check_rounded, color: AppColors.success, size: 14);
      case RecordSync.synced:
      case RecordSync.failed:
      case RecordSync.pending:
        return Icon(Icons.schedule_rounded, color: AppColors.warning, size: 14);
      case RecordSync.missing:
        return const SizedBox.shrink();
      case RecordSync.refused:
        return Icon(Icons.block_rounded, color: AppColors.error, size: 14);
    }
  }

  static Widget _statusChip(RecordSync st) {
    late final String text; late final Color fg; late final Color bg;
    switch (st) {
      case RecordSync.verified: text = 'Synced';  fg = AppColors.success; bg = AppColors.successBg; break;
      case RecordSync.synced:   text = 'Pending'; fg = AppColors.warning; bg = AppColors.warningBg; break; // posted, awaiting server confirmation
      case RecordSync.failed:   text = 'Pending'; fg = AppColors.warning; bg = AppColors.warningBg; break; // will retry
      case RecordSync.pending:  text = 'Pending'; fg = AppColors.warning; bg = AppColors.warningBg; break;
      case RecordSync.missing: text = '—';       fg = _textSec;                bg = AppColors.surface; break;
      case RecordSync.refused: text = 'Not accepted'; fg = AppColors.error; bg = AppColors.errorBg; break;   // Phase 0 (A5)
    }
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(999)),
      child: Text(text, style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700, color: fg)),
    );
  }
}
// ═══════════════════════════════════════════════════════════════════════════
// Run 1 (S4, S8, S9): the sheet's texts (pure, tested)
// ═══════════════════════════════════════════════════════════════════════════
class SyncSheetText {
  SyncSheetText._();

  static const _months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];

  /// "20 Sep, 1:53 PM"; "not yet" when there is none (S8: it showed the button's text, "Sync now").
  static String when(DateTime? d) => d == null ? 'not yet' : AppDateFmt.dateTime(d);

  /// A verification more than a minute older than the last sync says nothing about that sync.
  static bool verifyIsStale(DateTime? lastSync, DateTime? lastVerified) =>
      lastSync != null && (lastVerified == null || lastVerified.isBefore(lastSync.subtract(const Duration(minutes: 1))));

  /// S9: "Server verified: …", saying so when that check was before the last sync.
  static String verifiedLine(DateTime? lastSync, DateTime? lastVerified) {
    if (lastVerified == null) return 'Server verified: not yet';
    final base = 'Server verified: ${when(lastVerified)}';
    return verifyIsStale(lastSync, lastVerified) ? '$base (before the last sync)' : base;
  }

  /// The record's local date ("10-Oct-2026", or ISO) as a date; null when unreadable.
  static DateTime? parseDay(String? raw) {
    final s = (raw ?? '').trim();
    if (s.isEmpty) return null;
    final m = RegExp(r'^(\d{1,2})-([A-Za-z]{3})-(\d{4})').firstMatch(s);
    if (m != null) {
      final mi = _months.indexWhere((x) => x.toLowerCase() == m.group(2)!.toLowerCase());
      if (mi < 0) return null;
      return DateTime(int.parse(m.group(3)!), mi + 1, int.parse(m.group(1)!));
    }
    final d = DateTime.tryParse(s);
    return d == null ? null : DateTime(d.year, d.month, d.day);
  }

  /// The record's local time ("10:58:01", "10:58" or a full date-time) as hour and minute.
  static ({int h, int m})? parseClock(String? raw) {
    final s = (raw ?? '').trim();
    if (s.isEmpty) return null;
    final m = RegExp(r'^(\d{1,2}):(\d{2})(?::\d{2}(?:\.\d+)?)?$').firstMatch(s);
    if (m != null) {
      final h = int.parse(m.group(1)!), mi = int.parse(m.group(2)!);
      return (h < 24 && mi < 60) ? (h: h, m: mi) : null;
    }
    final d = DateTime.tryParse(s);
    return d == null ? null : (h: d.hour, m: d.minute);
  }

  /// "Sat 10 Oct 2026" style header; the raw text when unreadable.
  static String day(String? raw) {
    final d = parseDay(raw);
    if (d == null) return (raw ?? '').trim().isEmpty ? '—' : raw!.trim();
    return '${AppDateFmt.shortDay(d)} ${d.year}';
  }

  /// "10:58 AM"; the raw text when unreadable, "—" when missing.
  static String clock(String? raw) {
    final c = parseClock(raw);
    if (c == null) return (raw ?? '').trim().isEmpty ? '—' : raw!.trim();
    return AppDateFmt.time(DateTime(2000, 1, 1, c.h, c.m));
  }

  /// S4: the server's time (ISO, usually UTC) in the phone's time zone, as "10:58 AM" — with the
  /// date when it is another day than the record's. null when missing, or when it is the same
  /// minute as the phone's own time (nothing to tell). Unreadable text is shown as it is.
  static String? serverTime(String? raw, {String? localDate, String? localTime}) {
    final s = (raw ?? '').trim();
    if (s.isEmpty) return null;
    final d = DateTime.tryParse(s);
    if (d == null) return s;
    final l = d.toLocal();
    final day = parseDay(localDate);
    final c = parseClock(localTime);
    final sameDay = day == null || (day.year == l.year && day.month == l.month && day.day == l.day);
    if (sameDay && c != null && c.h == l.hour && c.m == l.minute) return null;
    return sameDay ? AppDateFmt.time(l) : AppDateFmt.dateTime(l);
  }

  /// "32.501500, 74.497770" (the app's one coordinate format); null when there are none.
  /// 0,0 is the row's "no GPS fix" (an offline clock-out indoors): "No location", never 0.000000.
  static String? coords(String? lat, String? lng) {
    final a = double.tryParse((lat ?? '').trim()), b = double.tryParse((lng ?? '').trim());
    if (a == null || b == null) return null;
    if (a.abs() < 0.001 && b.abs() < 0.001) return 'No location';
    return WfGeoPlace.coords(a, b);
  }
}
