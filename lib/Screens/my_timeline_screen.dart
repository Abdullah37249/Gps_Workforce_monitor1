// ═════════════════════════════════════════════════════════════════════════════
// v10.12 (MOBILE_API §18.16): My timeline — the employee's own day as the server sees it
// (network, location, power, app, time and attendance rows), with a way to explain a gap.
// Opened from the Device Health Check screen. Today or the last 31 days.
// ═════════════════════════════════════════════════════════════════════════════
import 'package:flutter/material.dart';

import '../AppColors.dart';
import '../Services/wf_refresh.dart';
import '../Services/wf_timeline.dart';
import '../Services/wf_today.dart';
import '../ui/app_date_fmt.dart';
import '../ui/app_toast.dart';
import '../ui/app_ui.dart';

/// Pure: "1 h 05 min" / "12 min".
String timelineMinutes(int m) => m >= 60 ? '${m ~/ 60} h ${(m % 60).toString().padLeft(2, '0')} min' : '$m min';

/// Pure: the note's status line.
String timelineNoteStatus(TimelineNote n) => switch (n.status) {
      'accepted' => 'Explanation accepted',
      'rejected' => 'Explanation not accepted',
      _ => 'Explanation waiting for your manager',
    };

class MyTimelineScreen extends StatefulWidget {
  const MyTimelineScreen({super.key});

  @override
  State<MyTimelineScreen> createState() => _MyTimelineScreenState();
}

class _MyTimelineScreenState extends State<MyTimelineScreen>
    with WfRefreshOnChange<MyTimelineScreen>, WidgetsBindingObserver {
  // 26 Oct (stale-data audit): an attendance change (correction, server clock-out) shows at once
  @override
  Set<String> get refreshTopics => const {'attendance'};
  @override
  void onServerChange() => _load();

  // 26 Oct (stale-data audit): "today" is the company day (server clock); while the employee has
  // not picked another date the screen follows it (open past midnight → the new day)
  DateTime _today = WfToday.lastCompanyToday ?? DateTime.now();
  bool _followToday = true;
  DateTime _date = WfToday.lastCompanyToday ?? DateTime.now();
  TimelineDay? _day;
  String? _dayKey;   // Owner (17 Oct): the day _day is for — kept on screen when a refresh of that day fails
  bool _loading = true;
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);   // 26 Oct (stale-data audit): resume reload
    _load();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && mounted && !_loading) _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _failed = false;
    });
    try {
      final t = await WfToday.companyToday();
      if (!mounted) return;
      _today = t;
      if (_followToday) _date = t;
    } catch (_) {}
    final key = WfTimeline.dayOf(_date);
    try {
      final d = await WfTimeline.load(_date);
      if (!mounted) return;
      setState(() {
        // Owner (17 Oct): a failed refresh keeps the day on screen; another day's rows are dropped
        if (d != null || _dayKey != key) {
          _day = d;
          _dayKey = d == null ? null : key;
        }
        _failed = d == null;
      });
    } catch (_) {
      // Audit (15 Oct): drop the previous day's rows so they don't show under the new date
      if (mounted) {
        setState(() {
          if (_dayKey != key) {
            _day = null;
            _dayKey = null;
          }
          _failed = true;
        });
      }
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _pickDate() async {
    final now = _today;   // 26 Oct (stale-data audit): the company day
    final d = await showDatePicker(
      context: context,
      initialDate: _date,
      firstDate: now.subtract(const Duration(days: WfTimeline.daysBack)),
      lastDate: now,
    );
    if (d != null) {
      _date = d;
      _followToday = WfTimeline.dayOf(d) == WfTimeline.dayOf(_today);
      await _load();
    }
  }

  Future<void> _explain(TimelineRow r) async {
    // Run 2 (F58): the sheet owns its text controller and disposes it when it is gone — disposing
    // it here, while the closing animation still drew the field, crashed the screen.
    final sent = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      backgroundColor: AppColors.cardBg,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(AppUi.rSheet))),
      builder: (_) => _ExplainSheet(row: r),
    );
    if (sent == true) {
      if (mounted) {
        // UI (15 Oct): app toast instead of a plain SnackBar.
        AppToast.show('Sent. Your manager will see your explanation.', tone: ToastTone.success);
      }
      await _load();
    }
  }

  @override
  Widget build(BuildContext context) {
    final isToday = WfTimeline.dayOf(_date) == WfTimeline.dayOf(_today);
    // UI (15 Oct): banner layout like the other screens; date picker lives in the banner pill.
    return BannerScaffold(
      banner: AppBanner(
        eyebrow: 'Device health',
        title: 'My timeline',
        subtitle: 'Your day as Work-Force sees it',
        leading: const BannerBackButton(),
        action: BannerPill(
          label: isToday ? 'Today' : AppDateFmt.date(_date),
          icon: Icons.calendar_today_rounded,
          onTap: _loading ? null : _pickDate,
        ),
      ),
      body: RefreshIndicator(
        color: AppColors.tealLight,
        onRefresh: _load,
        child: _loading && _day == null
            ? ListView(padding: const EdgeInsets.fromLTRB(16, 0, 16, 24), children: const [AppLoadingList()])
            : ListView(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
                physics: const AlwaysScrollableScrollPhysics(),
                children: [
                  // Owner (17 Oct): never an error — saved copy (WfApi) or AppNoDataYet
                  if (_failed && _day == null)
                    AppCard(child: AppNoDataYet(what: 'your timeline for this day', onRefresh: _load)),
                  if (_day != null) ...[
                    _summary(_day!),
                    const SizedBox(height: 12),
                    if (_day!.rows.isEmpty)
                      const AppCard(child: AppEmptyState(icon: Icons.timeline_rounded, title: 'Nothing recorded', message: 'Nothing recorded for this day.')),
                    for (final r in _day!.rows) _row(r),
                  ],
                ],
              ),
      ),
    );
  }

  Widget _message(String t) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 24),
        child: Text(t, textAlign: TextAlign.center, style: AppUi.caption),
      );

  Widget _summary(TimelineDay d) {
    if (d.summary == null) return _message('No duty time on this day.');
    final cov = d.gpsCoveragePct;
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: AppColors.cardBg,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: AppColors.divider),
      ),
      child: Row(children: [
        _stat('On duty', d.dutyMinutes == null ? '–' : timelineMinutes(d.dutyMinutes!)),
        _stat('Online', d.onlineMinutes == null ? '–' : timelineMinutes(d.onlineMinutes!)),
        _stat('GPS', cov == null ? '–' : '${cov.round()}%'),
      ]),
    );
  }

  Widget _stat(String k, String v) => Expanded(
        child: Column(children: [
          Text(v, style: TextStyle(fontSize: 15, fontWeight: FontWeight.w800, color: AppColors.textPrimary)),
          const SizedBox(height: 2),
          Text(k, style: TextStyle(fontSize: 11.5, color: AppColors.textSecondary)),
        ]),
      );

  static IconData _icon(String category) => switch (category) {
        'network' => Icons.wifi_rounded,
        'location' => Icons.location_on_rounded,
        'power' => Icons.battery_charging_full_rounded,
        'app' => Icons.phone_android_rounded,
        'time' => Icons.schedule_rounded,
        'integrity' => Icons.shield_outlined,
        'attendance' => Icons.badge_outlined,
        _ => Icons.circle_outlined,
      };

  Color _tone(String severity) => switch (severity) {
        'high' => AppColors.error,
        'medium' => AppColors.warning,
        _ => AppColors.textSecondary,
      };

  Widget _row(TimelineRow r) {
    // UI (15 Oct): app-wide time format.
    // 29 Oct (prod): an item still open from an earlier day showed only "6:33 PM" (read as later today)
    final time = r.at == null ? '' : stampFor(r.at!, _date);
    // 30 Oct (build 86 test): "Wed 28 Oct, 03:23 PM–02:36 PM" — the end of an item that started on
    // another day names its day too
    final end = r.endedAt == null ? '' : '–${spanEndFor(r.at, r.endedAt!, _date)}';
    final tone = _tone(r.severity);
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: AppColors.cardBg,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: AppColors.divider),
      ),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Icon(_icon(r.category), size: 20, color: tone),
        const SizedBox(width: 12),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(r.label, style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: AppColors.textPrimary)),
            const SizedBox(height: 2),
            Text(
              [
                '$time$end',
                if (r.minutes != null && r.minutes! > 0) timelineMinutes(r.minutes!),
                if (r.confidence == 'estimated') 'estimated',
                if (r.confidence == 'unverified') 'not confirmed',
              ].where((s) => s.isNotEmpty).join(' · '),
              style: TextStyle(fontSize: 12, color: AppColors.textSecondary),
            ),
            if (r.why.isNotEmpty) ...[
              const SizedBox(height: 4),
              Text(r.why, style: TextStyle(fontSize: 12.5, height: 1.35, color: AppColors.textSecondary)),
            ],
            if (r.note != null) ...[
              const SizedBox(height: 6),
              Text(timelineNoteStatus(r.note!),
                  style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                      color: r.note!.status == 'accepted'
                          ? AppColors.success
                          : (r.note!.status == 'rejected' ? AppColors.error : AppColors.warning))),
              if (r.note!.decisionNote != null && r.note!.decisionNote!.isNotEmpty)
                Text(r.note!.decisionNote!, style: TextStyle(fontSize: 12, color: AppColors.textSecondary)),
            ],
            if (r.canExplainOn(_date))
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton(
                  style: TextButton.styleFrom(padding: EdgeInsets.zero, minimumSize: const Size(0, 36)),
                  onPressed: () => _explain(r),
                  child: Text(r.note?.status == 'rejected' ? 'Explain again' : 'Explain this',
                      style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w800, color: AppColors.tealLight)),
                ),
              ),
          ]),
        ),
      ]),
    );
  }
}

/// The "Explain this" sheet (owns and disposes its controller).
class _ExplainSheet extends StatefulWidget {
  final TimelineRow row;
  const _ExplainSheet({required this.row});

  @override
  State<_ExplainSheet> createState() => _ExplainSheetState();
}

class _ExplainSheetState extends State<_ExplainSheet> {
  final _c = TextEditingController();
  String? _err;
  bool _sending = false;

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  Future<void> _send() async {
    setState(() {
      _sending = true;
      _err = null;
    });
    final res = await WfTimeline.sendNote(widget.row.id, _c.text);
    if (!mounted) return;
    if (res.ok) {
      Navigator.of(context).pop(true);
    } else {
      setState(() {
        _sending = false;
        _err = res.message;
      });
    }
  }

  @override
  Widget build(BuildContext context) => Padding(
        padding: EdgeInsets.fromLTRB(16, 16, 16, 16 + MediaQuery.of(context).viewInsets.bottom),
        child: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('Explain this', style: AppUi.title.copyWith(fontSize: 16, fontWeight: FontWeight.w800)),
            const SizedBox(height: 4),
            Text(widget.row.label, style: AppUi.caption),
            const SizedBox(height: 12),
            TextField(
              controller: _c,
              maxLines: 4,
              maxLength: WfTimeline.maxNote,
              autofocus: true,
              style: AppUi.body,
              decoration: InputDecoration(
                hintText: 'What happened? For example: no signal in the basement.',
                errorText: _err,
                border: OutlineInputBorder(borderRadius: BorderRadius.circular(AppUi.rInput)),
              ),
            ),
            const SizedBox(height: 8),
            SizedBox(
              width: double.infinity,
              child: AppButton(
                label: _sending ? 'Sending…' : 'Send to my manager',
                height: 50,
                onPressed: _sending ? null : _send,
              ),
            ),
          ]),
        ),
      );
}

/// Pure: the time of day, with the day in front when [at] is not on the [shown] day
/// ("Mon 19 Oct, 6:33 PM").
/// The end of a period: with its day when the start or the end is not on [shown].
String spanEndFor(DateTime? start, DateTime end, DateTime shown) {
  final s = start?.toLocal();
  final sameStart = s == null || (s.year == shown.year && s.month == shown.month && s.day == shown.day);
  return sameStart ? stampFor(end, shown) : '${AppDateFmt.shortDay(end)}, ${AppDateFmt.time(end)}';
}

String stampFor(DateTime at, DateTime shown) {
  final l = at.toLocal();
  final same = l.year == shown.year && l.month == shown.month && l.day == shown.day;
  return same ? AppDateFmt.time(at) : '${AppDateFmt.shortDay(at)}, ${AppDateFmt.time(at)}';
}
