// v10.10 (spec V1): per-stream sync view — what waits, since when, what was refused and why.
import '../ui/app_date_fmt.dart';
import 'package:flutter/material.dart';

import '../AppColors.dart';
import '../ui/app_ui.dart';
import 'dart:async';

import '../Services/wf_refused.dart';
import '../Services/wf_sync.dart';
import '../Services/wf_today.dart';
import '../ui/sync_streams.dart';

class SyncDetailsScreen extends StatefulWidget {
  const SyncDetailsScreen({super.key});

  @override
  State<SyncDetailsScreen> createState() => _SyncDetailsScreenState();
}

class _SyncDetailsScreenState extends State<SyncDetailsScreen> {
  List<SyncStream>? _streams;
  List<Map<String, dynamic>> _refused = const [];
  // Contract (15 Oct): GET /attendance/status for the phone's recent punches
  List<({String kind, String at, String ref})> _punches = const [];
  Map<String, Map<String, dynamic>>? _verdicts;   // null = the server could not be asked

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    await SyncStreams.cleanupRefusedOnce();   // run 1: entries of the fixed empty-event bug
    final s = await SyncStreams.load();
    // §30.2: refused clock records from the server are listed here; once shown they are sent
    // back in refusedAck so the server stops listing them
    final srv = await WfSync.unseenRefused();
    final r = [
      ...await WfRefused.all(),
      for (final x in srv)
        {'stream': 'Attendance', 'what': 'Clock record', 'when': x['at'], 'code': x['code'], 'message': x['message']},
    ];
    if (srv.isNotEmpty) unawaited(WfSync.acknowledge([for (final x in srv) '${x['clientRef']}']));
    if (mounted) setState(() { _streams = s; _refused = r.reversed.toList(); });
    final p = await WfToday.recentPunches();
    final v = await WfToday.status([for (final e in p) e.ref]);
    if (mounted) setState(() { _punches = p; _verdicts = v; });
  }

  static String _when(DateTime d) {
    final l = d.toLocal();
    final n = WfToday.lastCompanyToday ?? DateTime.now();   // Contract (15 Oct): the company's day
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
          if (_punches.isNotEmpty) ...[const SizedBox(height: 12), _punchesCard()],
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

  /// Contract (15 Oct): what the server says about each recent clock-in / clock-out.
  Widget _punchesCard() {
    final v = _verdicts;
    return AppCard(
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('Clock-ins and clock-outs on the server', style: AppUi.title.copyWith(fontSize: 15, fontWeight: FontWeight.w800)),
        if (v == null)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text('Could not ask the server right now. Pull down to try again.',
                style: TextStyle(fontSize: 12, color: AppColors.textSecondary)),
          ),
        for (final p in _punches)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('${p.kind} · ${p.at}',
                  style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: AppColors.textPrimary)),
              if (v != null) Builder(builder: (_) {
                final t = WfToday.verdict(v[p.ref]);
                final c = t.startsWith('Accepted') ? AppColors.success
                    : t.startsWith('Refused') ? AppColors.error : AppColors.warning;
                return Text(t, style: TextStyle(fontSize: 12, color: c));
              }),
            ]),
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
