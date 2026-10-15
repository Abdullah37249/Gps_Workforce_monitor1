// ═════════════════════════════════════════════════════════════════════════════
// v10.12 (MOBILE_API §18.16): My timeline — the employee's own day as the server sees it
// (network, location, power, app, time and attendance rows), with a way to explain a gap.
// Opened from the Device Health Check screen. Today or the last 31 days.
// ═════════════════════════════════════════════════════════════════════════════
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../AppColors.dart';
import '../Services/wf_timeline.dart';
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

class _MyTimelineScreenState extends State<MyTimelineScreen> {
  DateTime _date = DateTime.now();
  TimelineDay? _day;
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final d = await WfTimeline.load(_date);
      if (!mounted) return;
      setState(() {
        _day = d;
        _error = d == null ? 'Could not load this day. Please try again.' : null;
      });
    } catch (_) {
      // Audit (15 Oct): drop the previous day's rows so they don't show under the new date
      if (mounted) setState(() { _day = null; _error = 'Can\'t reach Work-Force right now. Check your internet, then pull down to try again.'; });
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _pickDate() async {
    final now = DateTime.now();
    final d = await showDatePicker(
      context: context,
      initialDate: _date,
      firstDate: now.subtract(const Duration(days: WfTimeline.daysBack)),
      lastDate: now,
    );
    if (d != null) {
      _date = d;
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
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('Sent. Your manager will see your explanation.')));
      }
      await _load();
    }
  }

  @override
  Widget build(BuildContext context) {
    final isToday = WfTimeline.dayOf(_date) == WfTimeline.dayOf(DateTime.now());
    return Scaffold(
      backgroundColor: AppColors.surface,
      appBar: AppBar(
        backgroundColor: AppColors.surface,
        elevation: 0,
        foregroundColor: AppColors.textPrimary,
        title: Text('My timeline', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w800, color: AppColors.textPrimary)),
        actions: [
          TextButton.icon(
            onPressed: _loading ? null : _pickDate,
            icon: Icon(Icons.calendar_today_rounded, size: 16, color: AppColors.tealLight),
            label: Text(isToday ? 'Today' : DateFormat('d MMM').format(_date),
                style: TextStyle(fontWeight: FontWeight.w700, color: AppColors.tealLight)),
          ),
        ],
      ),
      body: SafeArea(
        child: RefreshIndicator(
          onRefresh: _load,
          child: _loading && _day == null
              ? ListView(children: [
                  const SizedBox(height: 160),
                  Center(child: CircularProgressIndicator(color: AppColors.tealLight)),
                ])
              : ListView(
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
                  physics: const AlwaysScrollableScrollPhysics(),
                  children: [
                    if (_error != null) _message(_error!),
                    if (_day != null) ...[
                      _summary(_day!),
                      const SizedBox(height: 12),
                      if (_day!.rows.isEmpty) _message('Nothing recorded for this day.'),
                      for (final r in _day!.rows) _row(r),
                    ],
                  ],
                ),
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
    final time = r.at == null ? '' : DateFormat('HH:mm').format(r.at!);
    final end = r.endedAt == null ? '' : '–${DateFormat('HH:mm').format(r.endedAt!)}';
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
            if (r.canExplain)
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
