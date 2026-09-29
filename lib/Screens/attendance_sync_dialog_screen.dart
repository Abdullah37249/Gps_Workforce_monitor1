import 'dart:async';

import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:intl/intl.dart';

import '../Services/attendance_sync_service.dart';
import '../ViewModels/attendance_out_view_model.dart';
import '../ViewModels/attendance_view_model.dart';
import 'sync_status_card_screen.dart' show SyncController;

/// Shows every Clock-in → Clock-out session on the device with its sync
/// status, and runs the sync with live progress when "Sync Now" is tapped.
///
/// Usage:  await AttendanceSyncDialog.show(context);
class AttendanceSyncDialog extends StatefulWidget {
  const AttendanceSyncDialog({super.key});

  static Future<void> show(BuildContext context) {
    return showDialog(
      context: context,
      barrierDismissible: false,
      builder: (_) => const AttendanceSyncDialog(),
    );
  }

  @override
  State<AttendanceSyncDialog> createState() => _AttendanceSyncDialogState();
}

class _AttendanceSyncDialogState extends State<AttendanceSyncDialog> {
  // Palette (matches SyncStatusCard)
  static const _bg        = Color(0xFFFFFFFF);
  static const _border    = Color(0xFFD5DDDA);
  static const _textPri   = Color(0xFF0F1F1B);
  static const _textSec   = Color(0xFF1C43A8);
  static const _primary   = Color(0xFF0B6B57);
  static const _green     = Color(0xFF11652F);
  static const _greenSoft = Color(0xFFDDF3E6);
  static const _red       = Color(0xFFB42318);
  static const _redSoft   = Color(0xFFFBE0E0);
  static const _amber     = Color(0xFFB45309);
  static const _amberSoft = Color(0xFFFDEBCF);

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

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _sub?.cancel();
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
  }

  /// Sync Now: post pending rows, then verify. If nothing is left to post but
  /// some rows are synced-but-unverified, just verify.
  Future<void> _startSyncAndVerify() async {
    if (_sessions.any((s) => s.needsSync)) {
      await _startSync();          // _onFinished() runs verify afterwards
    } else {
      await _startVerify();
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
  int get _failed  => _sessions.where((s) => s.status == RecordSync.failed).length; // internal only
  int get _pct     => _total == 0 ? 100 : ((_synced * 100) / _total).round();

  // ── Sync ──────────────────────────────────────────────────────────────────
  Future<void> _startSync() async {
    if (_syncing) return;

    if (!await _svc.isOnline()) {
      setState(() {
        _banner = 'Sync failed. No internet connection. '
            'Please check your internet connection and try again.';
        _bannerIsError = true;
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
          _banner = 'Sync stopped unexpectedly: $e';
          _bannerIsError = true;
        });
      },
    );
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

    // Employee notification (visible even after the dialog closes).
    final summary = AttendanceSyncService.summary(_sessions);
    final bool allOk = _pending == 0;
    Get.snackbar(
      allOk ? '✅ Attendance Synced' : '⚠️ Attendance Sync',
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
      insetPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 24),
      backgroundColor: Colors.transparent,
      elevation: 0,
      child: Container(
        constraints: BoxConstraints(maxHeight: size.height * 0.86, maxWidth: 560),
        decoration: BoxDecoration(
          color: _bg,
          borderRadius: BorderRadius.circular(18),
          border: Border.all(color: _border),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withOpacity(0.12),
              blurRadius: 24,
              offset: const Offset(0, 8),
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
            const Divider(height: 1, color: _border),
            Flexible(child: _list()),
            const Divider(height: 1, color: _border),
            _footer(),
          ],
        ),
      ),
    );
  }

  Widget _header() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(18, 16, 8, 8),
      child: Row(
        children: [
          Container(
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(
              color: _primary.withOpacity(0.10),
              shape: BoxShape.circle,
            ),
            child: const Icon(Icons.sync_rounded, color: _primary, size: 20),
          ),
          const SizedBox(width: 10),
          const Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Attendance sync',
                    style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800, color: _textPri)),
                Text('All pending records • today\'s synced records',
                    style: TextStyle(fontSize: 11.5, color: _textSec)),
              ],
            ),
          ),
          IconButton(
            tooltip: 'Verify with server',
            onPressed: (_syncing || _verifying || _loading) ? null : () => _startVerify(),
            icon: _verifying
                ? const SizedBox(width: 18, height: 18,
                child: CircularProgressIndicator(strokeWidth: 2, color: _primary))
                : const Icon(Icons.verified_outlined, color: _primary),
          ),
          IconButton(
            tooltip: 'Close',
            onPressed: _syncing ? null : () => Navigator.of(context).pop(),
            icon: const Icon(Icons.close_rounded, color: _textSec),
          ),
        ],
      ),
    );
  }

  Widget _summaryBar() {
    Widget chip(String label, int n, Color fg, Color bg) => Expanded(
      child: Container(
        margin: const EdgeInsets.symmetric(horizontal: 3),
        padding: const EdgeInsets.symmetric(vertical: 8),
        decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(10)),
        child: Column(
          children: [
            Text('$n', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800, color: fg)),
            Text(label, style: TextStyle(fontSize: 10.5, fontWeight: FontWeight.w600, color: fg)),
          ],
        ),
      ),
    );

    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 0, 14, 10),
      child: Column(
        children: [
          Row(
            children: [
              chip('Total',   _total,   _textPri, const Color(0xFFF4F6F5)),
              chip('Synced',  _synced,  _green,   _greenSoft),
              chip('Pending', _pending, _amber,   _amberSoft),
            ],
          ),
          const SizedBox(height: 6),
          Row(
            children: [
              const Icon(Icons.sync_rounded, size: 12, color: _textSec),
              const SizedBox(width: 4),
              Expanded(
                child: Text('Last sync: ${_fmt(_lastSync)}',
                    style: const TextStyle(fontSize: 10.5, color: _textSec)),
              ),
              const Icon(Icons.verified_outlined, size: 12, color: _textSec),
              const SizedBox(width: 4),
              Expanded(
                child: Text('Server verified: ${_fmt(_lastVerified)}',
                    style: const TextStyle(fontSize: 10.5, color: _textSec)),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Row(
            children: [
              Expanded(
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(6),
                  child: LinearProgressIndicator(
                    value: _total == 0 ? 1 : _synced / _total,
                    minHeight: 8,
                    backgroundColor: const Color(0xFFEDF1EF),
                    valueColor: AlwaysStoppedAnimation<Color>(
                        _pct == 100 ? _green : _primary),
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Text('$_pct% synced',
                  style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: _textPri)),
            ],
          ),
        ],
      ),
    );
  }

  /// Same format as navbar + Sync Status card: "20 Sep, 01:53 PM".
  static String _fmt(DateTime? d) => d == null ? 'Sync now' : DateFormat('dd MMM, hh:mm a').format(d);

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
                const SizedBox(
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
                  style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: _textPri),
                ),
              ),
              Text('${p.done} / ${p.total} records (${p.percent}%)',
                  style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: _primary)),
            ],
          ),
          const SizedBox(height: 6),
          ClipRRect(
            borderRadius: BorderRadius.circular(6),
            child: LinearProgressIndicator(
              value: p.total == 0 ? 1 : p.done / p.total,
              minHeight: 6,
              backgroundColor: const Color(0xFFEDF1EF),
              valueColor: const AlwaysStoppedAnimation<Color>(_primary),
            ),
          ),
          if (running && p.currentId != null) ...[
            const SizedBox(height: 4),
            Text('Posting ${p.currentId}',
                maxLines: 1, overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 10.5, color: _textSec)),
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
      decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(12)),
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
      return const Padding(
        padding: EdgeInsets.all(32),
        child: Center(child: CircularProgressIndicator(color: _primary)),
      );
    }
    if (_sessions.isEmpty) {
      return const Padding(
        padding: EdgeInsets.all(28),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.inbox_rounded, size: 40, color: _textSec),
            SizedBox(height: 8),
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
    final bool canSync = !_syncing && !_loading && toSync > 0;
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 10, 14, 14),
      child: Row(
        children: [
          Expanded(
            child: Text(
              _syncing
                  ? 'Please keep the app open while syncing…'
                  : toSync == 0
                  ? 'All attendance data has been successfully synced.'
                  : '$toSync record${toSync == 1 ? '' : 's'} waiting to be synced',
              style: const TextStyle(fontSize: 11.5, color: _textSec),
            ),
          ),
          const SizedBox(width: 10),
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
            label: Text(_syncing ? 'Syncing…' : 'Sync Now',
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

  static const _textPri = Color(0xFF0F1F1B);
  static const _textSec = Color(0xFF1C43A8);
  static const _border  = Color(0xFFD5DDDA);

  @override
  Widget build(BuildContext context) {
    final s = session;
    final st = s.status;
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
      decoration: BoxDecoration(
        color: active ? const Color(0xFFF4F6F5) : Colors.white,
        borderRadius: BorderRadius.circular(12),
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
                  s.inDate ?? s.outDate ?? '—',
                  style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w800, color: _textPri),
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
                  time: s.hasIn ? (s.inTime ?? '—') : 'Not recorded',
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
                  time: s.hasOut ? (s.outTime ?? '—') : 'Not recorded',
                  status: s.outStatus,
                  lat: s.latOut, lng: s.lngOut,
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
              if ((s.totalDistance ?? '').isNotEmpty) _meta(Icons.route_outlined, '${_km(s.totalDistance!)} km'),
              if ((s.locationName ?? '').isNotEmpty) _meta(Icons.place_outlined, s.locationName!),
              if ((s.reason ?? '').isNotEmpty && s.reason != 'manual') _meta(Icons.info_outline, s.reason!),
            ],
          ),
          const SizedBox(height: 4),
          Text('ID: ${s.id}',
              maxLines: 1, overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 10, color: _textSec)),
          if (st == RecordSync.failed && ((s.inError ?? s.outError) ?? '').isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                'Error: ${s.inStatus == RecordSync.failed ? s.inError : s.outError}',
                maxLines: 2, overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 10, color: Color(0xFFB42318)),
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
    required RecordSync status,
    String? lat, String? lng,
    required bool selfie,
    String? serverTime,
  }) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
      decoration: BoxDecoration(
        color: const Color(0xFFF4F6F5),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text(label, style: const TextStyle(fontSize: 10.5, fontWeight: FontWeight.w700, color: _textSec)),
              const Spacer(),
              if (status != RecordSync.missing) _miniStatus(status),
            ],
          ),
          Text(time, style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: _textPri)),
          if (serverTime != null && serverTime.isNotEmpty && serverTime != time)
            Text('Server: $serverTime',
                style: const TextStyle(fontSize: 10, fontWeight: FontWeight.w600, color: Color(0xFF0B6B57))),
          if (lat != null && lng != null && lat.isNotEmpty)
            Text('${_short(lat)}, ${_short(lng)}',
                style: const TextStyle(fontSize: 10, color: _textSec)),
          Row(
            children: [
              Icon(selfie ? Icons.photo_camera_rounded : Icons.no_photography_outlined,
                  size: 11, color: selfie ? const Color(0xFF11652F) : _textSec),
              const SizedBox(width: 3),
              Text(selfie ? 'Selfie' : 'No selfie',
                  style: TextStyle(fontSize: 10, color: selfie ? const Color(0xFF11652F) : _textSec)),
            ],
          ),
        ],
      ),
    );
  }

  static String _short(String v) {
    final d = double.tryParse(v);
    return d == null ? v : d.toStringAsFixed(5);
  }

  Widget _meta(IconData icon, String text) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      Icon(icon, size: 11, color: _textSec),
      const SizedBox(width: 3),
      Text(text, style: const TextStyle(fontSize: 10.5, color: _textSec)),
    ],
  );

  static Widget _statusIcon(RecordSync st) {
    switch (st) {
      case RecordSync.verified:
        return const Icon(Icons.check_circle_rounded, color: Color(0xFF11652F), size: 20);
      case RecordSync.synced:
      case RecordSync.failed:
      case RecordSync.pending:
        return const Icon(Icons.schedule_rounded, color: Color(0xFFB45309), size: 20);
      case RecordSync.missing:
        return const Icon(Icons.help_outline_rounded, color: _textSec, size: 20);
    }
  }

  static Widget _miniStatus(RecordSync st) {
    switch (st) {
      case RecordSync.verified:
        return const Icon(Icons.check_rounded, color: Color(0xFF11652F), size: 14);
      case RecordSync.synced:
      case RecordSync.failed:
      case RecordSync.pending:
        return const Icon(Icons.schedule_rounded, color: Color(0xFFB45309), size: 14);
      case RecordSync.missing:
        return const SizedBox.shrink();
    }
  }

  static Widget _statusChip(RecordSync st) {
    late final String text; late final Color fg; late final Color bg;
    switch (st) {
      case RecordSync.verified: text = 'Synced';  fg = const Color(0xFF11652F); bg = const Color(0xFFDDF3E6); break;
      case RecordSync.synced:   text = 'Pending'; fg = const Color(0xFFB45309); bg = const Color(0xFFFDEBCF); break; // posted, awaiting server confirmation
      case RecordSync.failed:   text = 'Pending'; fg = const Color(0xFFB45309); bg = const Color(0xFFFDEBCF); break; // will retry
      case RecordSync.pending:  text = 'Pending'; fg = const Color(0xFFB45309); bg = const Color(0xFFFDEBCF); break;
      case RecordSync.missing: text = '—';       fg = _textSec;                bg = const Color(0xFFF4F6F5); break;
    }
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(20)),
      child: Text(text, style: TextStyle(fontSize: 10.5, fontWeight: FontWeight.w700, color: fg)),
    );
  }
}