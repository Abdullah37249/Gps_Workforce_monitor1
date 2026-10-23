import '../../AppColors.dart';
import '../../Services/wf_refresh.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import '../../ui/app_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../Database/util.dart';
import '../../Database/db_helper.dart';
import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import '../../Services/wf_api.dart';
import '../../Services/wf_read_cache.dart';
import '../SelfService/self_service_ui.dart' show errorText;
import '../../ui/app_date_fmt.dart';
import 'attendance_report_rules.dart';
import '../../Services/wf_day_sessions.dart';
import '../../Services/live_distance.dart' show ServerDistance;

// Navigate simply:  Get.to(() => const AttendanceReportScreen());

  /// Audit 23 Oct (F8-03) — pure: a stored clock-in date ("17-Oct-2026", "10/17/2026" or ISO) → "2026-10-17" (null = unknown).
String? attendanceIsoDay(dynamic v) {
  final t = '${v ?? ''}'.trim();
  if (t.isEmpty) return null;
  for (final f in const ['dd-MMM-yyyy', 'MM/dd/yyyy', 'yyyy-MM-dd']) {
    try {
      return DateFormat('yyyy-MM-dd').format(DateFormat(f).parseStrict(t.length > 11 && f == 'yyyy-MM-dd' ? t.substring(0, 10) : t));
    } catch (_) {}
  }
  return null;
}

class AttendanceReportScreen extends StatefulWidget {
  final String? empId;
  const AttendanceReportScreen({Key? key, this.empId}) : super(key: key);

  @visibleForTesting
  static String? isoDayForTest(dynamic v) => _AttendanceReportScreenState.isoDay(v);

  @override
  State<AttendanceReportScreen> createState() => _AttendanceReportScreenState();
}

class _AttendanceReportScreenState extends State<AttendanceReportScreen>
    with SingleTickerProviderStateMixin, WfRefreshOnChange<AttendanceReportScreen> {
  // Owner (17 Oct): reloads by itself when HR changes this (push / heartbeat / refresh)
  @override
  Set<String> get refreshTopics => const {'attendance', 'shift'};
  @override
  void onServerChange() => _initAndFetch();


  List<Map<String, dynamic>> records   = [];
  List<Map<String, dynamic>> _filtered = [];

  bool   isLoading    = true;
  String errorMessage = '';
  String _resolvedId  = '';
  String _serverNotice = '';   // Audit (15 Oct): server failed, only local rows shown

  DateTime? _fromDate;
  DateTime? _toDate;

  late AnimationController _animController;
  late Animation<double>   _fadeAnim;

  static const List<String> _possibleIdKeys = [
    'emp_id', 'user_id', 'userId', 'employee_id', 'employeeId',
    'id', 'ID', 'EMP_ID', 'USER_ID', 'prefUserId', 'employeeCode',
  ];

  @override
  void initState() {
    super.initState();
    _animController = AnimationController(
        vsync: this, duration: const Duration(milliseconds: 650));
    _fadeAnim  = CurvedAnimation(parent: _animController, curve: Curves.easeOut);
    _initAndFetch();
  }

  @override
  void dispose() {
    _animController.dispose();
    super.dispose();
  }

  Future<String> _resolveEmpId() async {
    if (widget.empId != null && widget.empId!.trim().isNotEmpty) {
      debugPrint('=== AttendanceScreen: empId from widget = "${widget.empId}"');
      return widget.empId!.trim();
    }

    await loadEmployeeData();
    if (emp_id.trim().isNotEmpty) {
      debugPrint('=== AttendanceScreen: empId from util = "$emp_id"');
      return emp_id.trim();
    }

    final prefs = await SharedPreferences.getInstance();
    for (final key in _possibleIdKeys) {
      final val = prefs.get(key)?.toString().trim() ?? '';
      if (val.isNotEmpty) {
        debugPrint('=== AttendanceScreen: empId from prefs["$key"] = "$val"');
        return val;
      }
    }

    debugPrint('=== AttendanceScreen: empId not found in any source!');
    return '';
  }

  Future<void> _initAndFetch() async {
    _dayCache.clear();
    _resolvedId = await _resolveEmpId();
    await _fetchAttendance();
  }

  Future<void> _fetchAttendance() async {
    if (!mounted) return;
    setState(() {
      isLoading    = true;
      errorMessage = '';
      _serverNotice = '';
      records      = [];
      _filtered    = [];
    });
    _animController.reset();

    try {
      if (_resolvedId.isEmpty) {
        throw Exception(
            'Could not find Employee ID.\nPlease log out and log in again.');
      }

      // v7 (§18.9): the employee's daily attendance from OUR server
      // (GET /attendance/history, the last 62 days). Clock-ins / clock-outs still
      // waiting on this phone are shown on top, marked "Waiting to send".
      final db = await DBHelper().database;
      final local = await db.rawQuery(
        'SELECT i.attendance_in_id, i.emp_id, i.emp_name, i.attendance_in_date, i.attendance_in_time, '
        '       coalesce(o.address, i.address) AS address, o.attendance_out_time, o.total_time, o.total_distance '
        '  FROM ${DBHelper.attendanceTable} i LEFT JOIN ${DBHelper.attendanceOutTable} o ON o.attendance_out_id = i.attendance_in_id '
        ' WHERE upper(trim(i.emp_id)) = upper(?) AND (coalesce(i.posted, 0) = 0 OR (o.attendance_out_id IS NOT NULL AND coalesce(o.posted, 0) = 0)) '
        ' ORDER BY i.attendance_in_date DESC, i.attendance_in_time DESC LIMIT 100',
        [_resolvedId],
      );
      final List<Map<String, dynamic>> parsed = [
        for (final e in local)
          {...Map<String, dynamic>.from(e), 'pending': true, 'is_today': isoDay(e['attendance_in_date']) == _fmtKey(DateTime.now()),   // Audit 23 Oct (F8-03): any stored date shape
            'address': 'Waiting to send${(e['address'] ?? '').toString().isNotEmpty ? ' · ${e['address']}' : ''}'},
      ];
      Object? serverError;
      final now = DateTime.now();
      Map<String, dynamic>? h;
      try {
        h = await WfSelf.attendanceHistory(from: now.subtract(const Duration(days: 61)), to: now);
        // device audit (20 Oct): the read's path carries today's date, so yesterday's kept copy was
        // never served offline ("Nothing to show yet") — the last good reply is also kept under
        // one fixed name
        if (h['_cached'] != true) {
          unawaited(WfReadCache.keep(_keptHistory, http.Response.bytes(utf8.encode(jsonEncode(h)), 200)));
        }
      } catch (e) {
        serverError = e;
        try {
          final kept = await WfReadCache.serve(_keptHistory);   // shows "Last updated …"
          if (kept != null) h = Map<String, dynamic>.from(jsonDecode(kept.body) as Map);
        } catch (_) {}
      }
      if (h != null) {
        final todayKey = _fmtKey(now);
        final serverRows = <Map<String, dynamic>>[];
        for (final it in (h['items'] as List? ?? const [])) {
          final d = Map<String, dynamic>.from(it as Map);
          final worked = (d['workedMinutes'] as num?)?.toInt() ?? 0;
          final lateMin = (d['lateMinutes'] as num?)?.toInt() ?? 0;
          final ot = (d['overtimeMinutes'] as num?)?.toInt() ?? 0;
          final isToday = '${d['date'] ?? ''}'.startsWith(todayKey);
          final hasIn = '${d['clockIn'] ?? ''}'.trim().isNotEmpty, hasOut = '${d['clockOut'] ?? ''}'.trim().isNotEmpty;
          // v10.10 (run 1, P1): say why the worked time is shorter than clock-in → clock-out
          final uncounted = AttendanceReportRules.uncountedNote('${d['clockIn'] ?? ''}', '${d['clockOut'] ?? ''}', worked,
              breakMinutes: (d['breakMinutes'] as num?)?.toInt());
          serverRows.add({
            'attendance_in_date': d['date'],
            'attendance_in_time': d['clockIn'],
            'attendance_out_time': d['clockOut'],
            'is_today': isToday,
            'has_punches': hasIn || hasOut,   // 17 Oct (owner's design): its sessions are listed
            // 17 Oct (Work-Force): the day's sessions come with the history (else /me/day per day)
            if (d['sessions'] is List || d['clockSessions'] is List) 'sessions': d['sessions'] ?? d['clockSessions'],
            'total_time': worked > 0 ? '${worked ~/ 60}:${(worked % 60).toString().padLeft(2, '0')}' : null,
            'address': [
              // v10.10 (run 1, P4): today is not "Absent" while the day is still running
              AttendanceReportRules.dayStatus(_statusLabel('${d['status']}'), isToday: isToday, hasIn: hasIn, hasOut: hasOut),
              if (lateMin > 0) '$lateMin min late',
              if (ot > 0) 'overtime ${AttendanceReportRules.duration(ot)}',
              if (uncounted != null) uncounted,
              // Owner (15 Oct): a day of several sessions / automatic clock-outs says so in the list
              if (((d['sessionCount'] as num?)?.toInt() ?? 0) > 1) '${(d['sessionCount'] as num).toInt()} sessions',
              if (((d['autoClockOuts'] as num?)?.toInt() ?? 0) > 0)
                '${(d['autoClockOuts'] as num).toInt()} automatic clock-out${(d['autoClockOuts'] as num).toInt() == 1 ? '' : 's'}',
            ].join(' · '),
          });
        }
        // a kept copy (offline): the days since it was made come from this phone — today's
        // punches are on the phone even though the copy is older
        final at = DateTime.tryParse('${h['_cachedAt'] ?? ''}')?.toLocal();
        parsed.addAll(at == null && serverError == null
            ? serverRows
            : AttendanceReportRules.mergeKeptWithPhone(serverRows, await _phoneRows(db, now: now), keptOn: _fmtKey(at ?? now)));
      } else {
        // Owner (17 Oct): nothing from the server and no saved copy — the clock-ins / clock-outs
        // this phone made (already sent) are the record as last synced
        parsed.addAll(await _phoneRows(db, now: now));
      }
      if (parsed.isEmpty && serverError != null) throw serverError;
        debugPrint('=== AttendanceScreen: parsed ${parsed.length} records');
        if (!mounted) return;   // Audit (15 Oct): closed while loading

        if (parsed.isEmpty) {
          setState(() => isLoading = false);   // a real empty list: the "No records yet" state
          return;
        }

        setState(() {
          // Owner (17 Oct): never an error line — the saved copy (WfReadCache) or the unsent rows show
          _serverNotice = '';
          records   = parsed;
          _filtered = parsed;
          isLoading = false;
        });
        if (_isFiltered) _applyFilter();   // Audit 23 Oct (F8-02): keep the chosen dates after a refresh
        _animController.forward();
    } catch (e) {
      if (!mounted) return;   // v10.5: the screen may be closed by now
      setState(() {
        errorMessage = errorText(e);   // Audit (core): never raw exception text
        isLoading    = false;
      });
    }
  }

  static const String _keptHistory = '/attendance/history@last';

  // Audit 23 Oct (F8-03): one tolerant parser for is_today, the date filter and phone rows
  static String? isoDay(dynamic v) => attendanceIsoDay(v);

  /// The sent clock-ins of the last 62 days on this phone, as list rows (no server needed).
  Future<List<Map<String, dynamic>>> _phoneRows(dynamic db, {required DateTime now}) async {
    try {
      final rows = await db.rawQuery(
        'SELECT i.attendance_in_date, i.attendance_in_time, coalesce(o.address, i.address) AS address, '
        '       o.attendance_out_time, o.total_time '
        '  FROM ${DBHelper.attendanceTable} i LEFT JOIN ${DBHelper.attendanceOutTable} o ON o.attendance_out_id = i.attendance_in_id '
        ' WHERE upper(trim(i.emp_id)) = upper(?) AND coalesce(i.posted, 0) = 1 '
        ' ORDER BY i.rowid DESC LIMIT 300',
        [_resolvedId],
      ) as List;
      final cut = now.subtract(const Duration(days: 62));
      final todayKey = _fmtKey(now);
      return [
        for (final e in rows)
          if (isoDay((e as Map)['attendance_in_date']) case final day?)
            if (!DateTime.parse(day).isBefore(DateTime(cut.year, cut.month, cut.day)))
              {
                'attendance_in_date': day,
                'attendance_in_time': e['attendance_in_time'],
                'attendance_out_time': e['attendance_out_time'],
                'total_time': e['total_time'],
                'address': '${e['address'] ?? ''}'.trim().isEmpty ? 'Clock-in' : e['address'],
                'is_today': day == todayKey,
              },
      ];
    } catch (_) {
      return const [];
    }
  }

  void _applyFilter() {
    setState(() {
      if (_fromDate == null && _toDate == null) {
        _filtered = records;
        return;
      }
      _filtered = records.where((r) {
        // Audit 23 Oct (F8-03): unsent rows keep "17-Oct-2026" / "10/17/2026" — one tolerant parser
        final iso = isoDay(_inDate(r));
        final d = iso == null ? null : DateTime.tryParse(iso);
        if (d == null) return false;
        final day = DateTime(d.year, d.month, d.day);
        if (_fromDate != null && day.isBefore(_fromDate!)) return false;
        if (_toDate   != null && day.isAfter(_toDate!))    return false;
        return true;
      }).toList();
    });
  }

  void _clearFilter() {
    setState(() {
      _fromDate = null;
      _toDate   = null;
      _filtered = records;
    });
  }

  bool get _isFiltered => _fromDate != null || _toDate != null;

  // v10.10 (run 1, P7): "5 Oct 2026" on the filter, like the rest of the app
  String _fmt(DateTime? d) => d == null ? 'Select' : AppDateFmt.date(d);

  static String _fmtKey(DateTime d) => '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

  /// 17 Oct (owner's design): the date filter is the banner's button — one range picker.
  Future<void> _pickRange() async {
    final now = DateTime.now();
    final last = DateTime(now.year, now.month, now.day);
    final picked = await showDateRangePicker(
      context: context,
      firstDate: DateTime(2000),
      lastDate: last,
      // v10.10 (run 1, P2): never after lastDate
      initialDateRange: _fromDate == null
          ? null
          : DateTimeRange(
              start: AttendanceReportRules.clampDay(_fromDate!, DateTime(2000), last),
              end: AttendanceReportRules.clampDay(_toDate ?? last, _fromDate!, last)),
      builder: _datePickerTheme,
    );
    if (picked != null) {
      _fromDate = DateTime(picked.start.year, picked.start.month, picked.start.day);
      _toDate = DateTime(picked.end.year, picked.end.month, picked.end.day);
      _applyFilter();
    }
  }

  Widget _datePickerTheme(BuildContext ctx, Widget? child) {
    return Theme(
      data: Theme.of(ctx).copyWith(
        colorScheme: (AppColors.isDark ? const ColorScheme.dark() : const ColorScheme.light()).copyWith(
          primary: AppColors.cyan,
          onPrimary: AppColors.textOnDark,
          surface: AppColors.cardBg,
          onSurface: AppColors.textPrimary,
        ),
      ),
      child: child!,
    );
  }

  String _v(Map<String, dynamic> row, List<String> keys) {
    for (final k in keys) {
      final v = row[k];
      if (v != null && v.toString().trim().isNotEmpty) return v.toString().trim();
    }
    return '—';
  }

  String _inDate(Map<String, dynamic> r) => _v(r, [
    'ATTENDANCE_IN_DATE', 'attendance_in_date', 'Attendance_In_Date',
  ]);

  String _inTime(Map<String, dynamic> r) => _v(r, [
    'ATTENDANCE_IN_TIME', 'attendance_in_time', 'Attendance_In_Time',
  ]);

  String _outTime(Map<String, dynamic> r) => _v(r, [
    'ATTENDANCE_OUT_TIME', 'attendance_out_time', 'Attendance_Out_Time',
  ]);

  String _totalTime(Map<String, dynamic> r) => _v(r, [
    'TOTAL_TIME', 'total_time', 'Total_Time', 'totalTime',
  ]);

  String _address(Map<String, dynamic> r) => _v(r, [
    'ADDRESS', 'address', 'Address',
    'ATTENDANCE_ADDRESS', 'attendance_address',
    'LOCATION', 'location', 'Location',
    'ADDR', 'addr',
  ]);

  String _dailyTotal(Map<String, dynamic> r) => _v(r, [
    'TOTAL_TIME_FOR_THE_DAY', 'total_time_for_the_day',
    'Total_Time_For_The_Day', 'totalTimeForTheDay',
  ]);

  String _dateOnly(String raw) =>
      (raw == '—' || raw.length < 10) ? raw : raw.substring(0, 10);

  String _formatTime(String raw) {
    if (raw == '—') return '—';
    try {
      final parts = raw.split(':');
      if (parts.length < 2) return raw;
      int h = int.parse(parts[0]);
      int m = int.parse(parts[1]);
      final period = h >= 12 ? 'PM' : 'AM';
      if (h == 0) {
        h = 12;
      } else if (h > 12) {
        h -= 12;
      }
      return '$h:${m.toString().padLeft(2, '0')} $period';
    } catch (_) { return raw; }
  }

  String _formatDateHeader(String raw) {
    if (raw == '—') return '—';
    if (raw == 'pending') return 'Waiting to send';
    final d = DateTime.tryParse(raw);
    if (d == null) return raw;
    const days   = ['Mon','Tue','Wed','Thu','Fri','Sat','Sun'];
    const months = ['Jan','Feb','Mar','Apr','May','Jun',
      'Jul','Aug','Sep','Oct','Nov','Dec'];
    return '${days[d.weekday - 1]}, ${months[d.month - 1]} ${d.day}';
  }

  int _toMinutes(String raw) {
    if (raw == '—') return 0;
    try {
      final cp = raw.split(':');
      if (cp.length >= 2) {
        return (int.tryParse(cp[0]) ?? 0) * 60 + (int.tryParse(cp[1]) ?? 0);
      }
      final h = RegExp(r'(\d+)h').firstMatch(raw);
      final m = RegExp(r'(\d+)m').firstMatch(raw);
      return (h != null ? int.parse(h.group(1)!) : 0) * 60
          + (m != null ? int.parse(m.group(1)!) : 0);
    } catch (_) { return 0; }
  }

  String _minutesToLabel(int min) {
    if (min <= 0) return '—';
    final h = min ~/ 60;
    final m = min % 60;
    if (h == 0) return '${m}m';
    if (m == 0) return '${h}h';
    return '${h}h ${m}m';
  }

  String _formatDuration(String raw) {
    if (raw == '—') return '—';
    final mins = _toMinutes(raw);
    if (mins <= 0) return raw;
    return _minutesToLabel(mins);
  }

  List<Map<String, dynamic>> _groupByDate() {
    final Map<String, List<Map<String, dynamic>>> grouped = {};
    final pending = <Map<String, dynamic>>[];
    for (final r in _filtered) {
      if (r['pending'] == true) { pending.add(r); continue; }   // v7: unsent records first
      grouped.putIfAbsent(_dateOnly(_inDate(r)), () => []).add(r);
    }
    final sortedKeys = grouped.keys.toList()..sort((a, b) => b.compareTo(a));
    return [
      if (pending.isNotEmpty) {'date': 'pending', 'records': pending},
      ...sortedKeys.map((k) => {'date': k, 'records': grouped[k]!}),
    ];
  }

  /// Daily attendance status from our server, in plain words.
  static String _statusLabel(String s) => switch (s) {
        'present' => 'Present', 'late' => 'Present (late)', 'half_day' => 'Half day', 'absent' => 'Absent',
        'incomplete' => 'Missing clock-out', 'in_progress' => 'In progress', 'weekly_off' => 'Weekly off',
        'holiday' => 'Holiday', 'leave' => 'On leave', 'weekly_off_worked' => 'Worked on weekly off',
        'holiday_worked' => 'Worked on a holiday', 'no_shift' => 'No shift',
        _ => s.replaceAll('_', ' '),
      };

  @override
  Widget build(BuildContext context) {
    // UI (15 Oct): BannerScaffold like the other screens
    final ready = !isLoading && errorMessage.isEmpty && records.isNotEmpty;
    final groups = ready ? _groupByDate() : const <Map<String, dynamic>>[];
    return BannerScaffold(
      banner: _buildAppBar(),
      body: RefreshIndicator(
        color: AppColors.tealLight,
        onRefresh: _initAndFetch,
        child: CustomScrollView(
          physics: const AlwaysScrollableScrollPhysics(parent: BouncingScrollPhysics()),
          slivers: [
            if (!ready)
              SliverToBoxAdapter(child: _buildContent())
            else ...[
              SliverToBoxAdapter(child: _listTop()),
              if (_filtered.isEmpty)
                SliverToBoxAdapter(child: _noFilterResults())
              else
                // 17 Oct (owner's design): one card per day, built as it scrolls into view
                SliverPadding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 40),
                  sliver: SliverList(
                    delegate: SliverChildBuilderDelegate(
                      (_, i) => FadeTransition(opacity: _fadeAnim, child: _dayGroup(groups[i])),
                      childCount: groups.length,
                    ),
                  ),
                ),
            ],
          ],
        ),
      ),
    );
  }

  AppBanner _buildAppBar() {
    return AppBanner(
        eyebrow: 'My account',
        title: 'Attendance',
        compact: true,   // 17 Oct (owner's design); the date range shows on the chip above the list
        subtitle: _resolvedId.isEmpty
            ? ''
            : (_isFiltered ? 'ID: $_resolvedId  •  ${_fmt(_fromDate)} – ${_fmt(_toDate)}' : 'ID: $_resolvedId  •  last 2 months'),
        leading: BannerBackButton(onTap: () => Navigator.pop(context)),
        action: BannerIconButton(icon: Icons.date_range_rounded, tooltip: 'Filter by date', onTap: _pickRange),
    );
  }

  Widget _buildContent() {
    if (isLoading)               return _stateLoading();
    if (errorMessage.isNotEmpty) return _stateError();
    return _stateEmpty();
  }

  // UI (15 Oct): shared loading / empty-state widgets.
  Widget _stateLoading() => const Padding(
    padding: EdgeInsets.fromLTRB(14, 0, 14, 0),
    child: AppLoadingList(message: 'Loading attendance...'),
  );

  // Owner (17 Oct): never an error — nothing saved on this phone yet and nothing loads now
  Widget _stateError() => Padding(
    padding: const EdgeInsets.fromLTRB(14, 0, 14, 24),
    child: AppCard(child: AppNoDataYet(what: 'your attendance', onRefresh: _initAndFetch)),
  );

  Widget _stateEmpty() => Padding(
    padding: const EdgeInsets.fromLTRB(14, 0, 14, 24),
    child: AppCard(
      child: AppEmptyState(
        icon: Icons.event_busy_rounded,
        title: 'No records yet',
        message: 'No records found for ID: $_resolvedId',
        actionLabel: 'Refresh',
        actionIcon: Icons.refresh_rounded,
        onAction: _initAndFetch,
      ),
    ),
  );

  /// Above the days: the server notice and the active date filter (tap ✕ to clear).
  Widget _listTop() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        if (_serverNotice.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Text(_serverNotice, style: TextStyle(fontSize: 12.5, color: AppColors.warning)),
          ),
        if (_isFiltered)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: InputChip(
              label: Text('${_fmt(_fromDate)} – ${_fmt(_toDate)} · ${_filtered.length} of ${records.length}'),
              labelStyle: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: AppColors.tealLight),
              backgroundColor: AppColors.tealDarkLt,
              side: BorderSide.none,
              shape: const StadiumBorder(),
              onPressed: _pickRange,
              onDeleted: _clearFilter,
              deleteIconColor: AppColors.tealLight,
            ),
          ),
      ]),
    );
  }

  // ── 17 Oct (owner's design): day header + one card with a row per session ──────────────────
  /// The sessions of each day (GET /me/day), loaded when the day comes into view; kept until refresh.
  final Map<String, Future<List<ClockSession>>> _dayCache = {};

  Future<List<ClockSession>> _sessionsFor(String dateKey) =>
      _dayCache.putIfAbsent(dateKey, () => WfSelf.attendanceDay(DateTime.parse(dateKey)).then(ClockSession.listFrom));

  Widget _dayGroup(Map<String, dynamic> group) {
    final dateKey = group['date'] as String;
    final recs = group['records'] as List<Map<String, dynamic>>;
    final dailyTotalRaw = _dailyTotal(recs.first);
    final total = dailyTotalRaw != '—'
        ? _formatDuration(dailyTotalRaw)
        : _minutesToLabel(recs.fold<int>(0, (s, r) => s + _toMinutes(_totalTime(r))));
    final row = recs.first;
    final withSessions = dateKey != 'pending' && row['has_punches'] == true && DateTime.tryParse(dateKey) != null;
    // sessions that came with the history: no extra call
    if (withSessions && row['sessions'] is List && !_dayCache.containsKey(dateKey)) {
      _dayCache[dateKey] = Future.value(ClockSession.listFrom({'clockSessions': row['sessions']}));
    }
    return Padding(
      padding: const EdgeInsets.only(top: 14),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        // the server's total; a running day (no total yet) adds up its sessions
        if (total == '—' && withSessions)
          FutureBuilder<List<ClockSession>>(
            future: _sessionsFor(dateKey),
            builder: (_, snap) {
              final now = DateTime.now();
              final sum = (snap.data ?? const <ClockSession>[]).fold<int>(0, (a, x) => a + (x.workedMinutes ??
                  (x.inP?.at != null ? (x.outP?.at ?? now).difference(x.inP!.at!).inMinutes : 0)));
              return _dayHeader(_formatDateHeader(dateKey), _minutesToLabel(sum));
            },
          )
        else
          _dayHeader(_formatDateHeader(dateKey), total),
        const SizedBox(height: 8),
        _dayCard(
          onTap: () => _openDay(row),
          rows: withSessions
              ? [
                  FutureBuilder<List<ClockSession>>(
                    future: _sessionsFor(dateKey),
                    builder: (_, snap) {
                      final list = snap.data ?? const <ClockSession>[];
                      // until the sessions arrive (or when they can't be loaded): the day's summary
                      if (list.isEmpty) return _summaryRow(row);
                      final now = DateTime.now();
                      return Column(children: [
                        for (var i = 0; i < list.length; i++) ...[
                          if (i > 0) Divider(height: 1, thickness: 1, color: AppColors.divider),
                          _sessionRow(list[i], now),
                        ],
                      ]);
                    },
                  ),
                ]
              : [
                  for (var i = 0; i < recs.length; i++) ...[
                    if (i > 0) Divider(height: 1, thickness: 1, color: AppColors.divider),
                    _summaryRow(recs[i]),
                  ],
                ],
        ),
      ]),
    );
  }

  Widget _dayHeader(String dateLabel, String totalLabel) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 4),
      child: Row(children: [
        Expanded(
          child: Text(dateLabel,
              maxLines: 1, overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: AppColors.textPrimary)),
        ),
        if (totalLabel != '—')
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
            decoration: BoxDecoration(color: AppColors.tealDarkLt, borderRadius: BorderRadius.circular(999)),
            child: Text(totalLabel,
                maxLines: 1, softWrap: false,
                style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700, color: AppColors.tealLight)),
          ),
      ]),
    );
  }

  Widget _dayCard({required List<Widget> rows, required VoidCallback onTap}) {
    return Material(
      color: AppColors.cardBg,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(18),
        side: BorderSide(color: AppColors.divider),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(onTap: onTap, child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: rows)),
    );
  }

  /// One line of a day card: icon · title · duration over the times. Nothing wraps.
  Widget _line({required IconData icon, required Color iconColor, required String title, String? duration,
      required String times, bool mutedTimes = false, Color? durationColor}) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
      child: Row(children: [
        Icon(icon, size: 20, color: iconColor),
        const SizedBox(width: 14),
        Expanded(
          child: Text(title,
              maxLines: 1, overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 15.5, fontWeight: FontWeight.w500, color: AppColors.textPrimary)),
        ),
        const SizedBox(width: 10),
        Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
          if (duration != null && duration != '—')
            Text(duration,
                maxLines: 1, softWrap: false,
                style: TextStyle(fontSize: 17, fontWeight: FontWeight.w600, color: durationColor ?? AppColors.textPrimary)),
          const SizedBox(height: 2),
          Text(times,
              maxLines: 1, softWrap: false,
              style: TextStyle(fontSize: 12.5, color: AppColors.textMuted,
                  fontStyle: mutedTimes ? FontStyle.italic : FontStyle.normal)),
        ]),
      ]),
    );
  }

  /// A session: where, how long, when; an automatic clock-out shows an amber icon, an open one "now".
  Widget _sessionRow(ClockSession x, DateTime now) {
    final icon = x.open ? Icons.radio_button_checked_rounded : (x.automatic ? Icons.timer_off_outlined : Icons.place_outlined);
    final color = x.open ? AppColors.success : (x.automatic ? AppColors.warning : AppColors.tealLight);
    final mins = x.workedMinutes ??
        (x.inP?.at != null ? ((x.outP?.at ?? now).difference(x.inP!.at!).inMinutes) : null);
    return _line(
      icon: icon, iconColor: color, title: x.place,
      duration: mins == null || mins <= 0 ? null : _minutesToLabel(mins),
      times: x.times(now),
      durationColor: x.open ? AppColors.success : null,
    );
  }

  /// A day without its sessions (not loaded yet, unsent, absent, off): the server's summary.
  Widget _summaryRow(Map<String, dynamic> row) {
    final addr = _address(row);
    final inT = _formatTime(_inTime(row));
    final outT = _formatTime(_outTime(row));
    final duration = _formatDuration(_totalTime(row));
    final isToday = row['is_today'] == true;
    final noPunches = inT == '—' && outT == '—';
    final st = addr.toLowerCase();
    final ({Color fg, IconData icon}) tone =
        row['pending'] == true ? (fg: AppColors.warning, icon: Icons.cloud_upload_outlined)
        : st.contains('absent') ? (fg: AppColors.error, icon: Icons.event_busy_outlined)
        : (st.contains('weekly off') || st.contains('holiday') || st.contains('off day')) ? (fg: AppColors.textMuted, icon: Icons.weekend_outlined)
        : (st.contains('half day') || st.contains('leave')) ? (fg: AppColors.warning, icon: Icons.timelapse_rounded)
        : (fg: AppColors.tealLight, icon: Icons.schedule_rounded);
    // v10.10 (run 1, P4): an open day shows "now" (today) or "no clock-out"
    final times = noPunches
        ? 'No punches'
        : '${inT != '—' ? inT : 'no clock-in'} – ${outT != '—' ? outT : AttendanceReportRules.missingOut(isToday: isToday)}';
    return _line(
      icon: tone.icon, iconColor: tone.fg,
      title: addr != '—' ? addr.split(' · ').first : 'Attendance',
      duration: duration, times: times, mutedTimes: noPunches,
    );
  }

  /// The day in full (status, times, worked, every session) — the list stays short.
  void _openDay(Map<String, dynamic> row) {
    final addr = _address(row);
    final inT = _formatTime(_inTime(row));
    final outT = _formatTime(_outTime(row));
    final noPunches = inT == '—' && outT == '—';
    final times = noPunches
        ? 'No punches'
        : '${inT != '—' ? inT : 'no clock-in'}  –  ${outT != '—' ? outT : AttendanceReportRules.missingOut(isToday: row['is_today'] == true)}';
    _showDay(row, addr != '—' ? addr : 'Attendance', times, _formatDuration(_totalTime(row)));
  }

  void _showDay(Map<String, dynamic> row, String status, String times, String duration) {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (c) => SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: MediaQuery.of(c).size.height * 0.85),
          child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 20, 20, 16),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(row['pending'] == true ? 'Waiting to send' : _formatDateHeader(_dateOnly(_inDate(row))),
                style: TextStyle(fontSize: 17, fontWeight: FontWeight.w800, color: AppColors.textPrimary)),
            const SizedBox(height: 10),
            Text(status, style: TextStyle(fontSize: 14, height: 1.4, color: AppColors.textPrimary)),
            const SizedBox(height: 8),
            Text(times, style: TextStyle(fontSize: 13, color: AppColors.textSecondary)),
            if (duration != '—') ...[
              const SizedBox(height: 4),
              Text('Worked: $duration', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: AppColors.textPrimary)),
            ],
            // Owner (15 Oct): every clock-in / clock-out of the day, with its place and how it ended
            if (row['pending'] != true && DateTime.tryParse(_dateOnly(_inDate(row))) != null)
              _DaySessions(date: DateTime.parse(_dateOnly(_inDate(row)))),
            const SizedBox(height: 16),
            SizedBox(width: double.infinity, child: AppButton(label: 'Close', kind: AppButtonKind.secondary, height: 46, onPressed: () => Navigator.pop(c))),
          ]),
        ),
        ),
      ),
    );
  }

  Widget _noFilterResults() {
    return Center(
      child: SingleChildScrollView(
        child: AppEmptyState(
          icon: Icons.inbox_rounded,
          title: 'No records in selected range',
          message: '',
          actionLabel: 'Clear filter',
          actionIcon: Icons.add_rounded,
          onAction: _clearFilter,
        ),
      ),
    );
  }

}

/// Owner (15 Oct): the day's sessions — place, times, length, how it ended, sent later, breaks.
class _DaySessions extends StatefulWidget {
  final DateTime date;
  const _DaySessions({required this.date});

  @override
  State<_DaySessions> createState() => _DaySessionsState();
}

class _DaySessionsState extends State<_DaySessions> {
  // D-127 (17 Oct): the day's official distance comes with the sessions (null until worked out)
  ServerDistance? _distance;
  late final Future<List<ClockSession>> _f = WfSelf.attendanceDay(widget.date).then((d) {
    _distance = ServerDistance.fromJson(d['distance']);
    return ClockSession.listFrom(d);
  });

  @override
  Widget build(BuildContext context) => FutureBuilder<List<ClockSession>>(
        future: _f,
        builder: (context, snap) {
          if (snap.connectionState != ConnectionState.done) {
            return const Padding(padding: EdgeInsets.only(top: 16), child: LinearProgressIndicator(minHeight: 2));
          }
          final list = snap.data ?? const <ClockSession>[];
          if (snap.hasError || list.isEmpty) {
            return Padding(
              padding: const EdgeInsets.only(top: 14),
              child: Text(snap.hasError ? 'The sessions of this day show here as soon as the phone is connected.' : 'No clock-ins recorded on this day.',
                  style: AppUi.caption),
            );
          }
          final now = DateTime.now();
          return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            const SizedBox(height: 16),
            Text('${list.length} session${list.length == 1 ? '' : 's'}',
                style: TextStyle(fontSize: 13, fontWeight: FontWeight.w800, color: AppColors.textPrimary)),
            _distanceRow(),
            for (final x in list) _row(x, now),
          ]);
        },
      );

  /// D-127: "Distance 42.3 km · 88% accurate · 3.1 km estimated", coloured by its band; how it is
  /// worked out underneath. Not worked out yet → said so (never the phone's figure as fact).
  Widget _distanceRow() {
    final d = _distance;
    final color = d == null ? AppColors.textMuted
        : d.band == 'green' ? AppColors.success : d.band == 'amber' ? AppColors.warning : d.band == 'red' ? AppColors.error : AppColors.textSecondary;
    return Padding(
      padding: const EdgeInsets.only(top: 6),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(d == null ? 'Distance: not worked out by the server yet' : 'Distance ${d.line()}',
            style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: color)),
        if (d != null && d.method != 'none')
          Text(d.explain(), style: TextStyle(fontSize: 11.5, height: 1.35, color: AppColors.textMuted)),
      ]),
    );
  }

  Widget _row(ClockSession x, DateTime now) {
    final later = [x.inP?.sentLater == null ? null : 'Clock-in ${x.inP!.sentLater}', x.outP?.sentLater == null ? null : 'Clock-out ${x.outP!.sentLater}']
        .whereType<String>().join(' · ');
    return Container(
      margin: const EdgeInsets.only(top: 8),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: AppColors.divider),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Icon(Icons.place_rounded, size: 16, color: AppColors.tealLight),
          const SizedBox(width: 6),
          Expanded(child: Text(x.place, style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700, color: AppColors.textPrimary))),
          if (x.workedMinutes != null)
            Text(sessionMinutes(x.workedMinutes!), style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700, color: AppColors.textPrimary)),
        ]),
        const SizedBox(height: 4),
        Text([x.times(now), if (x.inP?.inside == false) 'outside the place', if (x.overtime) 'overtime'].join(' · '),
            style: TextStyle(fontSize: 12.5, color: AppColors.textSecondary)),
        if (x.breakCount > 0)
          Text('${x.breakCount} break${x.breakCount == 1 ? '' : 's'}${x.breakMinutes == null ? '' : ' · ${sessionMinutes(x.breakMinutes!)}'}',
              style: TextStyle(fontSize: 12.5, color: AppColors.textSecondary)),
        const SizedBox(height: 4),
        Text(x.ended,
            style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600,
                color: x.open ? AppColors.success : (x.automatic ? AppColors.warning : AppColors.textSecondary))),
        if (later.isNotEmpty) Text(later, style: TextStyle(fontSize: 12, color: AppColors.textMuted)),
      ]),
    );
  }
}

