// ═══════════════════════════════════════════════════════════════════════════
// tk_profile_screen.dart — a crew member's profile (Timekeeper UI round 3, 16 Oct)
//   Photo or initials, name, ID, type, father name, contact (tap to call), department,
//   designation, shift, the day's state with in / out, and the last 14 days of attendance
//   (round 4: GET /timekeeper/people/:id first; else GET /timekeeper/attendance, filtered).
//   Fields the server does not send are left out, never shown blank.
// ═══════════════════════════════════════════════════════════════════════════
import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';
import '../../Services/wf_day_status.dart';

import '../../AppColors.dart';
import '../../Services/wf_timekeeper.dart';
import '../../ui/app_date_fmt.dart';
import '../../ui/app_ui.dart';
import '../FieldOps/fo_widgets.dart';
import '../SelfService/self_service_ui.dart';
import 'tk_crew_screen.dart' show TkAvatar, tkStateLabel, tkStateTone;
import 'tk_report_screen.dart' show dayStatusWords;

class TkProfileScreen extends StatefulWidget {
  final Map<String, dynamic> row;
  final List<Map<String, dynamic>> sent;   // open leave / termination requests (crew markers)
  final bool isToday;                      // false: the row is of an earlier day of My crew
  const TkProfileScreen({super.key, required this.row, this.sent = const [], this.isToday = true});
  @override
  State<TkProfileScreen> createState() => _TkProfileScreenState();
}

class _TkProfileScreenState extends State<TkProfileScreen> {
  List<Map<String, dynamic>>? _days;
  Object? _error;
  Map<String, dynamic>? _person;   // round 4: GET /timekeeper/people/:id (null: older server)

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final now = DateTime.now();
    // round 4: the person's own profile first; the crew row and the report are the fallback
    try {
      final p = await WfTimekeeper.person('${widget.row['id']}');
      if (p != null) {
        if (mounted) setState(() { _person = p; _days = WfTimekeeper.recentDays(p); _error = null; });
        if (p['recent'] is List) return;
      }
    } catch (_) {}
    try {
      final j = await WfTimekeeper.attendance(DateTime(now.year, now.month, now.day - 13), now);
      final me = WfTimekeeper.reportPeople(j).where((p) => '${p['id']}' == '${widget.row['id']}').firstOrNull;
      final days = me == null ? <Map<String, dynamic>>[] : WfTimekeeper.reportDays(me);
      days.sort((a, b) => '${b['date']}'.compareTo('${a['date']}'));   // newest first
      if (mounted) setState(() { _days = days; _error = null; });
    } catch (e) {
      if (mounted) setState(() => _error = e);
    }
  }

  static String _s(dynamic v) => v == null ? '' : '$v'.trim();

  @override
  Widget build(BuildContext context) {
    final r = WfTimekeeper.profileRow(widget.row, _person, today: widget.isToday);
    final shift = r['shift'] is Map ? r['shift'] as Map : null;
    final shiftText = [
      _s(r['shift_name']).isNotEmpty ? _s(r['shift_name']) : shift == null ? _s(r['shift']) : _s(shift['name']),
      if (shift != null && _s(shift['start']).isNotEmpty) AppDateFmt.clockRange(shift['start'], shift['end'], sep: '–'),
      _s(r['shift_summary']),
    ].where((e) => e.isNotEmpty).join(' · ');
    final phone = _s(r['phone']);
    final state = WfTimekeeper.shownState(r, isToday: widget.isToday);
    final open = WfTimekeeper.openRequestFor(widget.sent, '${r['id']}', DateTime.now());
    final facts = <(IconData, String, String)>[
      if (_s(r['code']).isNotEmpty) (Icons.badge_rounded, 'ID', _s(r['code'])),
      (Icons.engineering_rounded, 'Type', WfTimekeeper.isWager(r) ? 'Wager' : 'Employee'),
      if (_s(r['father_name']).isNotEmpty) (Icons.family_restroom_rounded, 'Father name', _s(r['father_name'])),
      if (_s(r['department']).isNotEmpty) (Icons.apartment_rounded, 'Department', _s(r['department'])),
      if (_s(r['designation']).isNotEmpty) (Icons.work_outline_rounded, 'Designation', _s(r['designation'])),
      if (shiftText.isNotEmpty) (Icons.schedule_rounded, 'Shift', shiftText),
      if (_s(r['site_name']).isNotEmpty) (Icons.location_on_rounded, 'Site', _s(r['site_name'])),
    ];
    return BannerScaffold(
      banner: selfBanner(context, eyebrow: 'TIMEKEEPER', title: _s(r['full_name']), subtitle: WfTimekeeper.isWager(r) ? 'Wager' : 'Employee'),
      onRefresh: _load,
      children: [
        AppCard(child: Row(children: [
          TkAvatar(row: r, headers: null, radius: 36),
          const SizedBox(width: 14),
          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(_s(r['full_name']), style: AppUi.title, maxLines: 2, overflow: TextOverflow.ellipsis),
            if (_s(r['code']).isNotEmpty) Text('ID: ${_s(r['code'])}', style: AppUi.caption),
            const SizedBox(height: 6),
            StatusChip(label: tkStateLabel(state), tone: tkStateTone(state)),
          ])),
        ])),
        SectionCard(title: 'Details', children: [
          for (final (icon, label, value) in facts) _fact(icon, label, value),
          if (phone.isNotEmpty)
            InkWell(
              onTap: () => launchUrl(Uri(scheme: 'tel', path: phone)),
              child: _fact(Icons.phone_rounded, 'Contact', phone, link: true),
            ),
        ]),
        SectionCard(title: widget.isToday ? 'Today' : 'That day', children: [
          _fact(Icons.circle_outlined, 'State', tkStateLabel(state)),
          // round 5: the open session's start; the day's finished sessions below
          if (state == 'in' && WfTimekeeper.sessionStart(r) != null)
            _fact(Icons.timer_outlined, 'In since', foWhen(WfTimekeeper.sessionStart(r)))
          else if (r['in_at'] != null) _fact(Icons.login_rounded, 'In', foWhen(r['in_at'])),
          // round 5: while in, the last OUT belongs to an earlier session (listed below) — not shown;
          // worked = the sum of today's finished sessions, never first in → last out (gaps included)
          if (r['out_at'] != null && '${r['state'] ?? ''}' != 'in') _fact(Icons.logout_rounded, 'Out', foWhen(r['out_at'])),
          // audit 2 (overtime): the end time while in overtime, else the after-shift state
          if (WfTimekeeper.overtimeEndLine(r, DateTime.now(), AppDateFmt.time) case final ot? when widget.isToday)
            _fact(Icons.more_time_rounded, 'Overtime', ot)
          else if (WfTimekeeper.overtimeLabel(r, DateTime.now()) case final ot? when widget.isToday && state != 'in')
            _fact(Icons.more_time_rounded, 'Overtime', ot),
          if (WfTimekeeper.workedToday(r).isNotEmpty)
            _fact(Icons.timer_outlined, 'Worked', WfTimekeeper.workedToday(r)),
          if (r['leave'] is Map) _fact(Icons.beach_access_rounded, 'Leave', WfTimekeeper.leaveWords(r['leave'])),
          if (open == 'leave') _fact(Icons.hourglass_top_rounded, 'Request', 'Leave waiting for HR'),
          if (open == 'termination') _fact(Icons.hourglass_top_rounded, 'Request', 'Termination waiting for HR'),
          for (final x in WfTimekeeper.sessionsToday(r)) _fact(Icons.history_rounded, 'Session', WfTimekeeper.sessionText(x, AppDateFmt.time)),
        ]),
        SectionCard(title: 'Last 14 days', children: [
          if (_days == null && _error == null) const Padding(padding: EdgeInsets.all(16), child: Center(child: CircularProgressIndicator())),
          // Owner (17 Oct): never an error — a quiet note until the days can be read
          if (_days == null && _error != null) Text('The last 14 days show here as soon as the phone is connected.', style: AppUi.caption),
          if (_days != null && _days!.isEmpty) Text('No attendance in these days.', style: AppUi.caption),
          for (final d in _days ?? const <Map<String, dynamic>>[]) _day(d),
        ]),
        const SizedBox(height: 48),
      ],
    );
  }

  Widget _fact(IconData icon, String label, String value, {bool link = false}) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Row(children: [
          Icon(icon, size: 18, color: AppColors.tealLight),
          const SizedBox(width: 10),
          SizedBox(width: 100, child: Text(label, style: AppUi.caption)),
          Expanded(child: Text(value, style: AppUi.body.copyWith(color: link ? AppColors.tealLight : null, fontWeight: link ? FontWeight.w700 : null))),
        ]),
      );

  Widget _day(Map<String, dynamic> d) {
    final date = DateTime.tryParse('${d['date'] ?? ''}');
    final red = WfTimekeeper.dayMissing(d);
    final sessions = WfTimekeeper.reportSessions(d);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(children: [
        SizedBox(width: 100, child: Text(date == null ? '${d['date'] ?? ''}' : foDay(date), style: AppUi.caption)),
        Expanded(child: Text(
            sessions.isEmpty ? (runningDayWords(d) ?? dayStatusWords('${d['status'] ?? ''}'))
                : [for (final s in sessions) '${s['inLocal'] == null ? '?' : AppDateFmt.clock(s['inLocal'])} → ${s['outLocal'] == null ? '?' : AppDateFmt.clock(s['outLocal'])}'].join(', '),
            style: AppUi.caption.copyWith(color: red ? AppColors.error : null))),
        if ((d['totalMinutes'] ?? 0) != 0) Text(WfTimekeeper.minutesText(d['totalMinutes']), style: AppUi.caption),
      ]),
    );
  }
}
