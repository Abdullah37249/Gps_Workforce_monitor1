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

/// Audit 23 Oct (F1-03): a server number may arrive as a num or a numeric string — anything else is null (never a crash).
num? foNum(dynamic v) => v is num ? v : (v is String ? num.tryParse(v.trim()) : null);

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
    // Audit 23 Oct (F1-03): odd shapes read as empty instead of crashing the screen
    final cur = _r?['current'] is Map ? _r!['current'] as Map : const {};
    final prev = _r?['previous'] is Map ? _r!['previous'] as Map : const {};
    final rankNo = _r?['rank'] is Map ? foNum((_r!['rank'] as Map)['rank']) : null;
    final rank = rankNo == null ? null : _r!['rank'] as Map;
    Widget row(String label, String key, {bool lowerIsBetter = false}) {
      final a = foNum(cur[key]) ?? 0, b = foNum(prev[key]) ?? 0;   // Audit 23 Oct (F1-03)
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
        // Owner (17 Oct): never an error — saved copy or AppNoDataYet
        if (_error != null && _r == null)
          FoNoData(error: _error, what: 'your summary', onRefresh: _load)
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
                Text(rank == null ? 'No visits yet in this period' : '${ordinal(rankNo!.toInt())} of ${rank['of']}',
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
