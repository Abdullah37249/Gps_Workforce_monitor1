// ═══════════════════════════════════════════════════════════════════════════
// fo_summary_screen.dart — My summary (v10.0, D-98, MOBILE_API.md §20.3)
// This period vs the previous one of the same length (visits, shops, days, shops added,
// flagged) and my place among colleagues by visits ("3rd of 12"; no names).
// ═══════════════════════════════════════════════════════════════════════════
import 'package:flutter/material.dart';

import '../../AppColors.dart';
import '../../Services/wf_field_ops.dart';
import '../../ui/app_ui.dart';
import '../SelfService/self_service_ui.dart';
import 'fo_widgets.dart';

class FoSummaryScreen extends StatefulWidget {
  const FoSummaryScreen({super.key});
  @override
  State<FoSummaryScreen> createState() => _FoSummaryScreenState();
}

class _FoSummaryScreenState extends State<FoSummaryScreen> {
  int _period = 1;   // Today · This month · Last 30 days
  Map<String, dynamic>? _r;
  Object? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  (DateTime, DateTime) get _range {
    final t = foToday();
    return switch (_period) {
      0 => (t, t),
      2 => (t.subtract(const Duration(days: 29)), t),
      _ => (DateTime(t.year, t.month, 1), t),
    };
  }

  int _req = 0;   // Audit (15 Oct): only the latest period's answer is shown

  Future<void> _load() async {
    final (f, t) = _range;
    final req = ++_req;
    try {
      final r = await WfFieldOps.summary(f, t);
      if (mounted && req == _req) setState(() { _r = r; _error = null; });
    } catch (e) {
      if (mounted && req == _req) setState(() => _error = e);
    }
  }

  /// F16: "1 Oct 2026", not "2026-10-01".
  static String _day(dynamic v) {
    final d = DateTime.tryParse('${v ?? ''}');
    return d == null ? '${v ?? ''}' : foDay(d);
  }

  @override
  Widget build(BuildContext context) {
    final cur = (_r?['current'] as Map?) ?? const {};
    final prev = (_r?['previous'] as Map?) ?? const {};
    final rank = _r?['rank'] as Map?;
    Widget row(String label, String key, {bool lowerIsBetter = false}) {
      final a = (cur[key] as num?) ?? 0, b = (prev[key] as num?) ?? 0;
      final diff = a - b;
      final good = lowerIsBetter ? diff < 0 : diff > 0;
      return AppCard(child: Row(children: [
        Expanded(child: Text(label, style: AppUi.body)),
        Text('$a', style: AppUi.mono.copyWith(fontSize: 21, fontWeight: FontWeight.w300)),
        const SizedBox(width: 10),
        SizedBox(width: 70, child: Text(
          diff == 0 ? 'same' : '${diff > 0 ? '▲' : '▼'} ${diff.abs()}',
          textAlign: TextAlign.end,
          style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700,
              color: diff == 0 ? AppColors.textMuted : good ? AppColors.success : AppColors.warning),
        )),
      ]));
    }

    return BannerScaffold(
      banner: selfBanner(context, eyebrow: 'FIELD OPERATIONS', title: 'My summary',
          subtitle: _r == null ? null : '${_day(_r!['from'])} – ${_day(_r!['to'])} · vs. previous period'),
      onRefresh: _load,
      children: [
        AppFilterChips(labels: const ['Today', 'This month', 'Last 30 days'], index: _period, onChanged: (i) { setState(() { _period = i; _r = null; _error = null; }); _load(); }),
        if (_error != null && _r == null)
          AppEmptyState(icon: Icons.cloud_off_rounded, title: 'Could not load', message: errorText(_error!), actionLabel: 'Try again', onAction: _load)
        else if (_r == null)
          const AppLoadingList(count: 3)
        else ...[
          // Hero: dark brand gradient like the clock card
          Container(
            padding: const EdgeInsets.all(18),
            decoration: BoxDecoration(
              gradient: AppColors.brandGradient,
              borderRadius: BorderRadius.circular(AppUi.rCard),
              boxShadow: AppUi.liftShadow,
            ),
            child: Row(children: [
              Container(
                width: 52, height: 52,
                decoration: BoxDecoration(color: Colors.white.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(18),
                    border: Border.all(color: Colors.white.withValues(alpha: 0.18))),
                child: const Icon(Icons.emoji_events_rounded, size: 26, color: Color(0xFFF2C94C)),
              ),
              const SizedBox(width: 14),
              Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(rank == null ? 'No visits yet in this period' : '${ordinal((rank['rank'] as num).toInt())} of ${rank['of']}',
                    style: const TextStyle(fontSize: 24, fontWeight: FontWeight.w300, color: Colors.white, height: 1.15)),
                const SizedBox(height: 2),
                Text(rank == null ? 'Log a visit to appear in the ranking.' : 'Your place by visits among your colleagues',
                    style: TextStyle(fontSize: 12.5, color: Colors.white.withValues(alpha: 0.78))),
              ])),
            ]),
          ),
          row('Visits', 'visits'),
          row('Shops visited', 'shops'),
          row('Days with visits', 'days'),
          row('Shops added', 'shops_added'),
          row('Flagged visits', 'flagged', lowerIsBetter: true),
          Text('▲ / ▼ = change from the period of the same length just before.', style: AppUi.caption),
        ],
      ],
    );
  }
}
