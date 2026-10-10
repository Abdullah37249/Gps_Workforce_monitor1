// v10.10 (spec V1): per-stream sync view — what waits, since when, what was refused and why.
import '../ui/app_date_fmt.dart';
import 'package:flutter/material.dart';

import '../AppColors.dart';
import '../ui/app_ui.dart';
import '../Services/wf_refused.dart';
import '../ui/sync_streams.dart';

class SyncDetailsScreen extends StatefulWidget {
  const SyncDetailsScreen({super.key});

  @override
  State<SyncDetailsScreen> createState() => _SyncDetailsScreenState();
}

class _SyncDetailsScreenState extends State<SyncDetailsScreen> {
  List<SyncStream>? _streams;
  List<Map<String, dynamic>> _refused = const [];

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    await SyncStreams.cleanupRefusedOnce();   // run 1: entries of the fixed empty-event bug
    final s = await SyncStreams.load();
    final r = await WfRefused.all();
    if (mounted) setState(() { _streams = s; _refused = r.reversed.toList(); });
  }

  static String _when(DateTime d) {
    final l = d.toLocal();
    final n = DateTime.now();
    final same = l.year == n.year && l.month == n.month && l.day == n.day;
    return same ? 'today ${AppDateFmt.time(l)}' : AppDateFmt.dateTime(l);
  }

  @override
  Widget build(BuildContext context) {
    final s = _streams;
    final allSent = s != null && s.every((e) => e.allSent) && _refused.isEmpty;
    final headline = s == null ? '' : SyncStreams.headline(s, _refused.length);
    return BannerScaffold(
      banner: const AppBanner(
        eyebrow: 'Sync',
        title: 'Sync details',
        subtitle: 'What is still on this phone',
        leading: BannerBackButton(),
      ),
      onRefresh: _load,
      children: [
        if (s == null)
          const Padding(padding: EdgeInsets.all(32), child: Center(child: CircularProgressIndicator()))
        else ...[
          AppCard(
            color: allSent ? AppColors.successBg : AppColors.warningBg,
            child: Row(children: [
              Icon(allSent ? Icons.cloud_done_rounded : Icons.cloud_sync_rounded,
                  color: allSent ? AppColors.success : AppColors.warning),
              const SizedBox(width: 10),
              Expanded(child: Text(headline,
                  style: TextStyle(fontWeight: FontWeight.w800, color: allSent ? AppColors.success : AppColors.warning))),
            ]),
          ),
          for (final st in s) ...[const SizedBox(height: 12), _streamCard(st)],
          // v10.10 (audit week 1): records a queue gave up on, with the server's reason
          if (_refused.isNotEmpty) ...[const SizedBox(height: 12), _refusedCard()],
        ],
      ],
    );
  }

  Widget _streamCard(SyncStream st) {
    final tone = st.refused > 0 ? ChipTone.danger : (st.waiting > 0 ? ChipTone.warning : ChipTone.success);
    final chip = st.allSent ? 'All sent' : (st.refused > 0 ? '${st.refused} refused' : '${st.waiting} waiting');
    return AppCard(
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Expanded(child: Text(st.title, style: AppUi.title.copyWith(fontSize: 15, fontWeight: FontWeight.w800))),
          StatusChip(label: chip, tone: tone),
        ]),
        const SizedBox(height: 8),
        if (st.allSent)
          Text('Everything is on the server', style: TextStyle(fontSize: 12.5, color: AppColors.success))
        else ...[
          _line('Waiting to be sent', '${st.waiting}'),
          if (st.refused > 0) _line('Refused by the server', '${st.refused}', color: AppColors.error),
          if (st.oldest != null) _line('Oldest recorded', _when(st.oldest!)),
          if (st.lastErrorPlain != null) ...[
            const SizedBox(height: 6),
            Text('Last problem: ${st.lastErrorPlain}', style: TextStyle(fontSize: 12, color: AppColors.textSecondary)),
          ],
        ],
      ]),
    );
  }

  Widget _refusedCard() {
    final shown = _refused.take(50).toList();
    return AppCard(
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Expanded(child: Text('Not accepted by the server', style: AppUi.title.copyWith(fontSize: 15, fontWeight: FontWeight.w800))),
          StatusChip(label: '${_refused.length}', tone: ChipTone.danger),
        ]),
        const SizedBox(height: 4),
        // run 1 (S2): plain words, and a way to clear the list once it has been read
        Text('The server did not keep these records, and the phone will not send them again. '
            'If one of them was important, tell your manager.',
            style: TextStyle(fontSize: 12, color: AppColors.textSecondary)),
        for (final e in shown)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('${e['stream']} · ${SyncStreams.plainWhat('${e['what']}')}',
                  style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: AppColors.textPrimary)),
              Text(SyncStreams.plainReason(e) + _whenOf(e), style: TextStyle(fontSize: 12, color: AppColors.error)),
            ]),
          ),
        const SizedBox(height: 4),
        Align(
          alignment: Alignment.centerRight,
          child: TextButton.icon(
            onPressed: _clearRefused,
            icon: const Icon(Icons.done_all_rounded, size: 18),
            label: const Text('Clear this list'),
          ),
        ),
      ]),
    );
  }

  Future<void> _clearRefused() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Clear this list?'),
        content: const Text('The records stay not accepted. Only this list on your phone is cleared.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          TextButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Clear')),
        ],
      ),
    );
    if (ok != true) return;
    await WfRefused.clear();
    await _load();
  }

  static String _whenOf(Map<String, dynamic> e) {
    final d = DateTime.tryParse('${e['when']}');
    return d == null ? '' : ' · ${_when(d)}';
  }

  Widget _line(String k, String v, {Color? color}) => Padding(
        padding: const EdgeInsets.only(top: 3),
        child: Row(children: [
          Expanded(child: Text(k, style: TextStyle(fontSize: 12.5, color: AppColors.textSecondary))),
          Text(v, style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: color ?? AppColors.textPrimary)),
        ]),
      );
}
