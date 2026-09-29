import 'dart:async';

import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../Services/attendance_sync_service.dart';
import 'sync_status_card_screen.dart' show SyncController;

/// Shown when the employee taps Clock Out while some attendance records are
/// not yet server-verified.
///
/// Flow
///   1. Lists every pending (not server-verified) record.
///   2. "Sync & Clock Out" → posts + verifies. All verified → returns true.
///   3. Failure → waits 30 s, retries once. Still pending → explains the
///      records are safe on the device and will sync on next app open;
///      user may then continue with "Clock Out anyway".
///
/// Returns `true` when clock-out should proceed, `false` when cancelled.
/// If nothing is pending, resolves `true` immediately without a dialog.
class PreClockOutSyncDialog extends StatefulWidget {
  const PreClockOutSyncDialog({super.key});

  static Future<bool> run(BuildContext context) async {
    final sessions = await AttendanceSyncService.instance.loadSessions();
    final pending = sessions.where((s) => !s.isConfirmed).toList();
    if (pending.isEmpty) return true;
    if (!context.mounted) return true;
    final r = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (_) => const PreClockOutSyncDialog(),
    );
    return r ?? false;
  }

  @override
  State<PreClockOutSyncDialog> createState() => _PreClockOutSyncDialogState();
}

class _PreClockOutSyncDialogState extends State<PreClockOutSyncDialog> {
  static const _border  = Color(0xFFD5DDDA);
  static const _textPri = Color(0xFF0F1F1B);
  static const _textSec = Color(0xFF1C43A8);
  static const _primary = Color(0xFF0B6B57);
  static const _amber   = Color(0xFFB45309);
  static const _amberSoft = Color(0xFFFDEBCF);
  static const _red     = Color(0xFFB42318);
  static const _redSoft = Color(0xFFFBE0E0);
  static const _green   = Color(0xFF11652F);
  static const _greenSoft = Color(0xFFDDF3E6);

  final _svc = AttendanceSyncService.instance;

  List<AttendanceSession> _pending = [];
  bool _loading = true;
  bool _syncing = false;
  SyncProgress? _progress;
  int _attempt = 0;             // 0 = not tried, 1 = first, 2 = retry done
  int _countdown = 0;           // seconds until automatic retry
  Timer? _countdownTimer;
  String? _banner;
  bool _bannerIsError = false;
  bool _allowProceed = false;   // "Clock Out anyway" visible
  bool _offline = false;        // no internet → skip sync, allow clock-out

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _countdownTimer?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    final all = await _svc.loadSessions();
    final online = await _svc.isOnline();
    if (!mounted) return;
    setState(() {
      _pending = all.where((s) => !s.isConfirmed).toList();
      _loading = false;
      _offline = !online;
      if (_offline) {
        _banner = 'You are offline. These records are not synced or verified yet. '
            'They are saved on this device and will sync automatically when '
            'internet is available. You can clock out now.';
        _bannerIsError = true;
        _allowProceed = true;
      }
    });
    if (_pending.isEmpty && mounted) {
      Navigator.of(context).pop(true);
    }
  }

  // ── Sync attempt ─────────────────────────────────────────────────────────
  Future<void> _sync() async {
    if (_syncing) return;
    _countdownTimer?.cancel();
    setState(() {
      _syncing = true;
      _attempt++;
      _banner = null;
      _progress = null;
      _countdown = 0;
    });

    if (!await _svc.isOnline()) {
      _countdownTimer?.cancel();
      setState(() {
        _syncing = false;
        _offline = true;
        _countdown = 0;
        _banner = 'You are offline. These records are not synced or verified yet. '
            'They are saved on this device and will sync automatically when '
            'internet is available. You can clock out now.';
        _bannerIsError = true;
        _allowProceed = true;
      });
      return;
    }
    if (mounted) setState(() => _offline = false);

    // Post everything that still needs posting …
    try {
      await for (final p in _svc.syncSessions(_pending, inBytesCache: {})) {
        if (!mounted) return;
        setState(() => _progress = p);
      }
    } catch (e) {
      _fail('Sync stopped unexpectedly: $e');
      return;
    }

    // … then confirm with the server. A just-posted row can take a few
    // seconds to become visible, so poll verify() up to 6× (≈30 s) instead
    // of failing immediately.
    ({int verified, int requeued, String? error}) v =
    (verified: 0, requeued: 0, error: null);
    List<AttendanceSession> stillPending = [];
    for (int i = 0; i < 6; i++) {
      v = await _svc.verify(syncType: 'Manual');
      if (!mounted) return;
      final all = await _svc.loadSessions();
      if (!mounted) return;
      stillPending = all.where((s) => !s.isConfirmed).toList();
      if (stillPending.isEmpty || v.error != null) break;
      setState(() {
        _pending = stillPending;
        _banner = 'Waiting for server confirmation… (${(i + 1) * 5} s)';
        _bannerIsError = false;
      });
      await Future.delayed(const Duration(seconds: 5));
    }
    if (Get.isRegistered<SyncController>()) SyncController.to.refreshPending();

    if (stillPending.isEmpty) {
      setState(() {
        _pending = [];
        _syncing = false;
        _banner = 'All records synced and verified. Clocking out…';
        _bannerIsError = false;
      });
      await Future.delayed(const Duration(milliseconds: 900));
      if (mounted) Navigator.of(context).pop(true);
      return;
    }

    setState(() => _pending = stillPending);
    _fail(v.error ??
        '${stillPending.length} record${stillPending.length == 1 ? '' : 's'} could not be verified with the server.');
  }

  void _fail(String msg) {
    if (!mounted) return;
    if (_attempt < 2) {
      // Automatic retry after 30 s.
      setState(() {
        _syncing = false;
        _banner = '$msg\nRetrying automatically in 30 s…';
        _bannerIsError = true;
        _countdown = 30;
      });
      _countdownTimer = Timer.periodic(const Duration(seconds: 1), (t) {
        if (!mounted) { t.cancel(); return; }
        if (_countdown <= 1) {
          t.cancel();
          _sync();
        } else {
          setState(() {
            _countdown--;
            _banner = '$msg\nRetrying automatically in $_countdown s…';
          });
        }
      });
    } else {
      setState(() {
        _syncing = false;
        _banner = '$msg\n\nThese records are saved safely on this device. '
            'They will be synced automatically the next time you open the app '
            'with internet. You can clock out now.';
        _bannerIsError = true;
        _allowProceed = true;
      });
    }
  }

  // ── UI ───────────────────────────────────────────────────────────────────
  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.of(context).size;
    return Dialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
      backgroundColor: Colors.transparent,
      elevation: 0,
      child: Container(
        constraints: BoxConstraints(maxHeight: size.height * 0.8, maxWidth: 520),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(18),
          border: Border.all(color: _border),
          boxShadow: [BoxShadow(color: Colors.black.withOpacity(0.12), blurRadius: 24, offset: const Offset(0, 8))],
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            _header(),
            if (_progress != null) _progressBox(),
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
      padding: const EdgeInsets.fromLTRB(18, 16, 12, 10),
      child: Row(
        children: [
          Container(
            padding: const EdgeInsets.all(8),
            decoration: const BoxDecoration(color: _amberSoft, shape: BoxShape.circle),
            child: const Icon(Icons.cloud_upload_rounded, color: _amber, size: 20),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('Syncing before clock-out',
                    style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800, color: _textPri)),
                Text(
                  _loading
                      ? 'Checking records…'
                      : '${_pending.length} record${_pending.length == 1 ? '' : 's'} not yet verified with the server',
                  style: const TextStyle(fontSize: 11.5, color: _textSec),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _progressBox() {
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
              if (running || _syncing)
                const SizedBox(width: 14, height: 14,
                    child: CircularProgressIndicator(strokeWidth: 2, color: _primary))
              else
                const Icon(Icons.check_circle_rounded, size: 16, color: _green),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  running ? 'Syncing Attendance…' : (_syncing ? 'Verifying with server…' : 'Sync finished'),
                  style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: _textPri),
                ),
              ),
              Text('${p.done} / ${p.total} (${p.percent}%)',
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
          const SizedBox(height: 5),
          Row(
            children: [
              const Icon(Icons.speed_rounded, size: 12, color: _textSec),
              const SizedBox(width: 4),
              Text('Upload speed: ${p.speedLabel}',
                  style: const TextStyle(fontSize: 10.5, color: _textSec)),
            ],
          ),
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
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(_offline ? Icons.wifi_off_rounded : (_bannerIsError ? Icons.error_outline_rounded : Icons.check_circle_outline_rounded), size: 16, color: fg),
          const SizedBox(width: 8),
          Expanded(
            child: Text(_banner!,
                style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: fg, height: 1.35)),
          ),
        ],
      ),
    );
  }

  Widget _list() {
    if (_loading) {
      return const Padding(
        padding: EdgeInsets.all(28),
        child: Center(child: CircularProgressIndicator(color: _primary)),
      );
    }
    return ListView.separated(
      shrinkWrap: true,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      itemCount: _pending.length,
      separatorBuilder: (_, __) => const SizedBox(height: 6),
      itemBuilder: (_, i) {
        final s = _pending[i];
        final active = _syncing && _progress?.currentId == s.id;
        final inTxt  = s.hasIn  ? 'In ${s.inTime ?? '—'}'   : 'In —';
        final outTxt = s.hasOut ? 'Out ${s.outTime ?? '—'}' : 'Out —';
        return Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
          decoration: BoxDecoration(
            color: active ? const Color(0xFFF4F6F5) : const Color(0xFFF4F6F5),
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: active ? const Color(0xFF0B6B57) : _border),
          ),
          child: Row(
            children: [
              const Icon(Icons.schedule_rounded, color: _amber, size: 18),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(s.inDate ?? s.outDate ?? '—',
                        style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w800, color: _textPri)),
                    Text('$inTxt  ·  $outTxt',
                        style: const TextStyle(fontSize: 11, color: _textSec)),
                    Text(s.id, maxLines: 1, overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 9.5, color: _textSec)),
                  ],
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(color: _amberSoft, borderRadius: BorderRadius.circular(20)),
                child: const Text('Pending',
                    style: TextStyle(fontSize: 10.5, fontWeight: FontWeight.w700, color: _amber)),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _footer() {
    final bool busy = _syncing || _countdown > 0;
    if (_offline && !_syncing) {
      // Offline: no sync attempt / no 30 s retry — just let the user clock out.
      return Padding(
        padding: const EdgeInsets.fromLTRB(14, 10, 14, 14),
        child: Row(
          children: [
            Expanded(
              child: TextButton(
                onPressed: () => Navigator.of(context).pop(false),
                child: const Text('Cancel', style: TextStyle(color: _textSec, fontWeight: FontWeight.w700)),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              flex: 2,
              child: ElevatedButton.icon(
                onPressed: () => Navigator.of(context).pop(true),
                style: ElevatedButton.styleFrom(
                  backgroundColor: _amber,
                  foregroundColor: Colors.white,
                  elevation: 0,
                  padding: const EdgeInsets.symmetric(vertical: 13),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                ),
                icon: const Icon(Icons.logout_rounded, size: 18),
                label: const Text('Clock Out', style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700)),
              ),
            ),
          ],
        ),
      );
    }
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 10, 14, 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ElevatedButton.icon(
            onPressed: busy ? null : _sync,
            style: ElevatedButton.styleFrom(
              backgroundColor: _primary,
              disabledBackgroundColor: _border,
              foregroundColor: Colors.white,
              elevation: 0,
              padding: const EdgeInsets.symmetric(vertical: 13),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
            ),
            icon: busy
                ? const SizedBox(width: 15, height: 15,
                child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                : const Icon(Icons.sync_rounded, size: 18),
            label: Text(
              _syncing
                  ? 'Syncing…'
                  : _countdown > 0
                  ? 'Retrying in $_countdown s'
                  : _attempt == 0 ? 'Sync & Clock Out' : 'Try again',
              style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700),
            ),
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: TextButton(
                  onPressed: _syncing ? null : () => Navigator.of(context).pop(false),
                  child: const Text('Cancel', style: TextStyle(color: _textSec, fontWeight: FontWeight.w700)),
                ),
              ),
              if (_allowProceed)
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: _syncing ? null : () => Navigator.of(context).pop(true),
                    style: OutlinedButton.styleFrom(
                      foregroundColor: _amber,
                      side: const BorderSide(color: _amber),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                    ),
                    icon: const Icon(Icons.logout_rounded, size: 16),
                    label: const Text('Clock Out Anyway', style: TextStyle(fontWeight: FontWeight.w700)),
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }
}