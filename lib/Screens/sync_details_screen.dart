// v10.10 (spec V1): per-stream sync view — what waits, since when, what was refused and why.
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../AppColors.dart';
import '../ui/app_ui.dart';
import '../ui/sync_streams.dart';

class SyncDetailsScreen extends StatefulWidget {
  const SyncDetailsScreen({super.key});

  @override
  State<SyncDetailsScreen> createState() => _SyncDetailsScreenState();
}

class _SyncDetailsScreenState extends State<SyncDetailsScreen> {
  List<SyncStream>? _streams;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final s = await SyncStreams.load();
    if (mounted) setState(() => _streams = s);
  }

  static String _when(DateTime d) {
    final l = d.toLocal();
    final n = DateTime.now();
    final same = l.year == n.year && l.month == n.month && l.day == n.day;
    return DateFormat(same ? "'today' HH:mm" : 'd MMM, HH:mm').format(l);
  }

  @override
  Widget build(BuildContext context) {
    final s = _streams;
    final allSent = s != null && s.every((e) => e.allSent);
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
          if (allSent)
            AppCard(
              color: AppColors.successBg,
              child: Row(children: [
                Icon(Icons.cloud_done_rounded, color: AppColors.success),
                const SizedBox(width: 10),
                Expanded(child: Text('Everything is on the server',
                    style: TextStyle(fontWeight: FontWeight.w800, color: AppColors.success))),
              ]),
            ),
          for (final st in s) ...[const SizedBox(height: 12), _streamCard(st)],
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

  Widget _line(String k, String v, {Color? color}) => Padding(
        padding: const EdgeInsets.only(top: 3),
        child: Row(children: [
          Expanded(child: Text(k, style: TextStyle(fontSize: 12.5, color: AppColors.textSecondary))),
          Text(v, style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: color ?? AppColors.textPrimary)),
        ]),
      );
}
