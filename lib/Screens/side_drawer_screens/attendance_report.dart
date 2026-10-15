import '../../AppColors.dart';
import 'package:flutter/material.dart';
import '../../ui/app_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../Database/util.dart';
import '../../Database/db_helper.dart';
import '../../Services/wf_api.dart';
import '../SelfService/self_service_ui.dart' show errorText;
import '../../ui/app_date_fmt.dart';
import 'attendance_report_rules.dart';
import '../../Services/wf_day_sessions.dart';

// Navigate simply:  Get.to(() => const AttendanceReportScreen());

class AttendanceReportScreen extends StatefulWidget {
  final String? empId;
  const AttendanceReportScreen({Key? key, this.empId}) : super(key: key);

  @override
  State<AttendanceReportScreen> createState() => _AttendanceReportScreenState();
}

class _AttendanceReportScreenState extends State<AttendanceReportScreen>
    with SingleTickerProviderStateMixin {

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
  late Animation<Offset>   _slideAnim;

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
    _slideAnim = Tween<Offset>(begin: const Offset(0, 0.06), end: Offset.zero)
        .animate(CurvedAnimation(parent: _animController, curve: Curves.easeOut));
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
      // waiting on this phone are shown on top, marked "Not sent yet".
      final db = await DBHelper().database;
      final local = await db.rawQuery(
        'SELECT i.attendance_in_id, i.emp_id, i.emp_name, i.attendance_in_date, i.attendance_in_time, '
        '       coalesce(o.address, i.address) AS address, o.attendance_out_time, o.total_time, o.total_distance '
        '  FROM ${DBHelper.attendanceTable} i LEFT JOIN ${DBHelper.attendanceOutTable} o ON o.attendance_out_id = i.attendance_in_id '
        ' WHERE i.emp_id = ? AND (coalesce(i.posted, 0) = 0 OR (o.attendance_out_id IS NOT NULL AND coalesce(o.posted, 0) = 0)) '
        ' ORDER BY i.attendance_in_date DESC, i.attendance_in_time DESC LIMIT 100',
        [_resolvedId],
      );
      final List<Map<String, dynamic>> parsed = [
        for (final e in local)
          {...Map<String, dynamic>.from(e), 'pending': true, 'is_today': '${e['attendance_in_date'] ?? ''}'.startsWith(_fmtKey(DateTime.now())),
            'address': 'Not sent yet${(e['address'] ?? '').toString().isNotEmpty ? ' · ${e['address']}' : ''}'},
      ];
      Object? serverError;
      try {
        final now = DateTime.now();
        final todayKey = _fmtKey(now);
        final h = await WfSelf.attendanceHistory(from: now.subtract(const Duration(days: 61)), to: now);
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
          parsed.add({
            'attendance_in_date': d['date'],
            'attendance_in_time': d['clockIn'],
            'attendance_out_time': d['clockOut'],
            'is_today': isToday,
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
      } catch (e) {
        serverError = e;
      }
      if (parsed.isEmpty && serverError != null) throw Exception(errorText(serverError));
        debugPrint('=== AttendanceScreen: parsed ${parsed.length} records');
        if (!mounted) return;   // Audit (15 Oct): closed while loading

        if (parsed.isEmpty) {
          setState(() {
            errorMessage = 'No attendance in the last two months.';
            isLoading = false;
          });
          return;
        }

        setState(() {
          // Audit (15 Oct): say so when only the unsent rows could be shown
          _serverNotice = serverError != null ? 'Could not load history from the server' : '';
          records   = parsed;
          _filtered = parsed;
          isLoading = false;
        });
        _animController.forward();
    } catch (e) {
      if (!mounted) return;   // v10.5: the screen may be closed by now
      setState(() {
        errorMessage = e.toString().replaceFirst('Exception: ', '');
        isLoading    = false;
      });
    }
  }

  void _applyFilter() {
    setState(() {
      if (_fromDate == null && _toDate == null) {
        _filtered = records;
        return;
      }
      _filtered = records.where((r) {
        final raw = _dateOnly(_inDate(r));
        if (raw == '—') return false;
        final d = DateTime.tryParse(raw);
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

  Future<void> _pickFrom() async {
    final now = DateTime.now();
    final first = DateTime(2000), last = _toDate ?? now;
    final picked = await showDatePicker(
      context: context,
      // v10.10 (run 1, P2): never after lastDate (TO set to a past day made the picker assert)
      initialDate: AttendanceReportRules.clampDay(_fromDate ?? last, first, last),
      firstDate: first,
      lastDate: last,
      builder: _datePickerTheme,
    );
    if (picked != null) {
      _fromDate = DateTime(picked.year, picked.month, picked.day);
      _applyFilter();
    }
  }

  Future<void> _pickTo() async {
    final now = DateTime.now();
    final first = _fromDate ?? DateTime(2000);
    final picked = await showDatePicker(
      context: context,
      initialDate: AttendanceReportRules.clampDay(_toDate ?? now, first, now),   // v10.10 (run 1, P2)
      firstDate: first,
      lastDate: now,
      builder: _datePickerTheme,
    );
    if (picked != null) {
      _toDate = DateTime(picked.year, picked.month, picked.day);
      _applyFilter();
    }
  }

  Widget _datePickerTheme(BuildContext ctx, Widget? child) {
    return Theme(
      data: Theme.of(ctx).copyWith(
        colorScheme: (AppColors.isDark ? const ColorScheme.dark() : const ColorScheme.light()).copyWith(
          primary: AppColors.cyan,
          onPrimary: Colors.white,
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

  String _empId(Map<String, dynamic> r) => _v(r, [
    'EMP_ID', 'emp_id', 'emp_ID', 'Emp_Id', 'empId',
  ]);

  String _empName(Map<String, dynamic> r) => _v(r, [
    'EMP_NAME', 'emp_name', 'emp_NAME', 'Emp_Name', 'empName',
  ]);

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
      if (h == 0) h = 12;
      else if (h > 12) h -= 12;
      return '$h:${m.toString().padLeft(2, '0')} $period';
    } catch (_) { return raw; }
  }

  String _formatDateHeader(String raw) {
    if (raw == '—') return '—';
    if (raw == 'pending') return 'Not sent yet';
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
    return Scaffold(
      backgroundColor: AppColors.surface,
      // v10.10 (run 1, P6): edge to edge (Android 15) — the list never scrolls under the clock
      body: StatusBarScrim(
        child: CustomScrollView(
          physics: const BouncingScrollPhysics(),
          slivers: [
            _buildAppBar(),
            SliverToBoxAdapter(child: _buildContent()),
          ],
        ),
      ),
    );
  }

  Widget _buildAppBar() {
    return SliverToBoxAdapter(
      child: AppBanner(
        eyebrow: 'My account',
        title: 'Attendance report',
        subtitle: _resolvedId.isEmpty
            ? ''
            : (records.isEmpty
                ? 'ID: $_resolvedId'
                : 'ID: $_resolvedId  •  ${_filtered.length} of ${records.length} records'),
        leading: BannerBackButton(onTap: () => Navigator.pop(context)),
        action: BannerIconButton(icon: Icons.refresh_rounded, tooltip: 'Refresh', onTap: _initAndFetch),
      ),
    );
  }

  Widget _buildContent() {
    if (isLoading)               return _stateLoading();
    if (errorMessage.isNotEmpty) return _stateError();
    if (records.isEmpty)         return _stateEmpty();
    return _buildListWithFilter();
  }

  Widget _stateLoading() => SizedBox(
    height: 400,
    child: Center(
      child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
        const SizedBox(
          width: 44, height: 44,
          child: CircularProgressIndicator(
            strokeWidth: 2.5,
            valueColor: AlwaysStoppedAnimation<Color>(AppColors.cyanBright),
          ),
        ),
        const SizedBox(height: 18),
        Text(
          'Loading attendance...',
          style: TextStyle(color: AppColors.textSecondary, fontSize: 13),
        ),
      ]),
    ),
  );

  Widget _stateError() => SizedBox(
    height: 500,
    child: Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
          Container(
            width: 72, height: 72,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: AppColors.error.withOpacity(0.08),
            ),
            child: Icon(Icons.error_outline_rounded,
                color: AppColors.error, size: 34),
          ),
          const SizedBox(height: 20),
          Text(
            'Couldn’t load attendance',
            style: TextStyle(
              color: AppColors.textPrimary, fontSize: 17,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 8),
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: AppColors.error.withOpacity(0.05),
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: AppColors.error.withOpacity(0.15)),
            ),
            child: Text(
              errorMessage,
              textAlign: TextAlign.left,
              style: TextStyle(
                color: AppColors.textSecondary,
                fontSize: 11,
                fontFamily: 'monospace',
              ),
            ),
          ),
          const SizedBox(height: 24),
          _btn('Try Again', Icons.refresh_rounded, AppColors.cyan, _initAndFetch),
        ]),
      ),
    ),
  );

  Widget _stateEmpty() => SizedBox(
    height: 400,
    child: Center(
      child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
        Icon(Icons.event_busy_rounded, size: 64, color: AppColors.cyanMid),
        const SizedBox(height: 16),
        Text(
          'No records found for ID: $_resolvedId',
          textAlign: TextAlign.center,
          style: TextStyle(color: AppColors.textSecondary, fontSize: 14),
        ),
        const SizedBox(height: 16),
        _btn('Refresh', Icons.refresh_rounded, AppColors.cyan, _initAndFetch),
      ]),
    ),
  );

  Widget _buildListWithFilter() {
    return FadeTransition(
      opacity: _fadeAnim,
      child: SlideTransition(
        position: _slideAnim,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 14, 14, 48),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _filterBar(),
              const SizedBox(height: 12),
              if (_serverNotice.isNotEmpty) ...[
                Text(_serverNotice, style: TextStyle(fontSize: 12.5, color: Colors.orange.shade800)),
                const SizedBox(height: 8),
              ],
              if (_filtered.isEmpty)
                _noFilterResults()
              else
                _buildGroupedList(),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildGroupedList() {
    final groups = _groupByDate();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: groups.map((group) {
        final dateKey = group['date'] as String;
        final recs    = group['records'] as List<Map<String, dynamic>>;

        final dailyTotalRaw   = _dailyTotal(recs.first);
        final dailyTotalLabel = dailyTotalRaw != '—'
            ? _formatDuration(dailyTotalRaw)
            : _minutesToLabel(
            recs.fold<int>(0, (s, r) => s + _toMinutes(_totalTime(r))));

        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _dateHeaderRow(_formatDateHeader(dateKey), dailyTotalLabel),
            const SizedBox(height: 6),
            ...recs.map((r) => Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: _recordCard(r),
            )),
            const SizedBox(height: 10),
          ],
        );
      }).toList(),
    );
  }

  Widget _dateHeaderRow(String dateLabel, String totalLabel) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 2),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(
            dateLabel,
            style: TextStyle(
              fontSize: 15, fontWeight: FontWeight.w800,
              color: AppColors.textPrimary, letterSpacing: -0.2,
            ),
          ),
          Text(
            totalLabel,
            style: TextStyle(
              fontSize: 15, fontWeight: FontWeight.w800,
              color: AppColors.tealLight,
            ),
          ),
        ],
      ),
    );
  }

  Widget _recordCard(Map<String, dynamic> row) {
    final addr      = _address(row);
    final empId     = _empId(row);
    final empName   = _empName(row);
    final inT       = _formatTime(_inTime(row));
    final outT      = _formatTime(_outTime(row));
    final rawTotal  = _totalTime(row);
    final duration  = _formatDuration(rawTotal);
    // v10.10 (run 1, P4): no "?" — an open day shows "now" (today) or "no clock-out"
    final isToday = row['is_today'] == true;
    final timeRange = '${inT != '—' ? inT : 'no clock-in'}  –  ${outT != '—' ? outT : AttendanceReportRules.missingOut(isToday: isToday)}';
    final noPunches = inT == '—' && outT == '—';
    // Icon tile colour follows the status text already shown on the card.
    final st = '$addr $empName'.toLowerCase();
    final ({Color bg, Color fg, IconData icon, bool brand}) tone =
        st.contains('absent') ? (bg: AppColors.errorBg, fg: AppColors.error, icon: Icons.event_busy_rounded, brand: false)
        : (st.contains('weekly off') || st.contains('holiday') || st.contains('off day')) ? (bg: AppColors.neutralBg, fg: AppColors.textSecondary, icon: Icons.weekend_rounded, brand: false)
        : (st.contains('half day') || st.contains('leave')) ? (bg: AppColors.warningBg, fg: AppColors.warning, icon: Icons.timelapse_rounded, brand: false)
        : (bg: AppColors.tealLight, fg: Colors.white, icon: Icons.schedule_rounded, brand: true);

    final primaryLabel =
    addr != '—' ? addr : (empName != '—' ? empName : 'Unknown');

    final subLabel = addr != '—' && empName != '—'
        ? '$empName  ·  $empId'
        : null;

    // v10.10 (run 1, P5): the whole status reads in up to 3 lines, and a tap shows the day in full
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => _showDay(row, primaryLabel, noPunches ? 'No punches' : timeRange, duration),
      child: Container(
      decoration: BoxDecoration(
        color: AppColors.cardBg,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: AppColors.divider),
        boxShadow: AppColors.cardShadow,
      ),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Container(
            width: 40, height: 40,
            decoration: BoxDecoration(
              gradient: tone.brand ? AppColors.primaryButtonGradient : null,
              color: tone.brand ? null : tone.bg,
              borderRadius: BorderRadius.circular(13),
            ),
            child: Icon(tone.icon, size: 20, color: tone.fg),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  primaryLabel,
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w700,
                    color: AppColors.textPrimary,
                  ),
                  overflow: TextOverflow.ellipsis,
                  maxLines: 3,
                ),
                if (subLabel != null) ...[
                  const SizedBox(height: 3),
                  Text(
                    subLabel,
                    style: TextStyle(
                      fontSize: 11,
                      color: AppColors.textSecondary,
                      fontWeight: FontWeight.w500,
                    ),
                    overflow: TextOverflow.ellipsis,
                    maxLines: 1,
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(width: 12),
          Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              if (duration != '—') Text(
                duration,
                style: TextStyle(
                  fontSize: 17,
                  fontWeight: FontWeight.w400,
                  color: duration != '—'
                      ? AppColors.textPrimary
                      : AppColors.textSecondary,
                ),
              ),
              const SizedBox(height: 3),
              Text(
                noPunches ? 'No punches' : timeRange,
                style: TextStyle(
                  fontSize: 11,
                  color: noPunches ? AppColors.textMuted : AppColors.textSecondary,
                  fontStyle: noPunches ? FontStyle.italic : FontStyle.normal,
                  fontWeight: FontWeight.w400,
                ),
              ),
            ],
          ),
        ],
      ),
      ),
    );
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
            Text(row['pending'] == true ? 'Not sent yet' : _formatDateHeader(_dateOnly(_inDate(row))),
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

  Widget _filterBar() {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: AppColors.cardBg,
        borderRadius: BorderRadius.circular(24),
        border: Border.all(
          color: _isFiltered
              ? AppColors.tealLight.withOpacity(0.45)
              : AppColors.divider,
          width: _isFiltered ? 1.5 : 1,
        ),
        boxShadow: AppColors.cardShadow,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(children: [
            Container(
              width: 30, height: 30,
              decoration: BoxDecoration(
                gradient: AppColors.primaryButtonGradient,
                borderRadius: BorderRadius.circular(10),
              ),
              child: const Icon(Icons.filter_alt_outlined,
                  size: 16, color: Colors.white),
            ),
            const SizedBox(width: 10),
            Text(
              'Filter by Date',
              style: TextStyle(
                fontSize: 15, fontWeight: FontWeight.w800,
                color: AppColors.textPrimary, letterSpacing: -0.2,
              ),
            ),
            const Spacer(),
            if (_isFiltered)
              GestureDetector(
                onTap: _clearFilter,
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                  decoration: BoxDecoration(
                    color: AppColors.error.withOpacity(0.08),
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(color: AppColors.error.withOpacity(0.25)),
                  ),
                  child: Row(mainAxisSize: MainAxisSize.min, children: [
                    Icon(Icons.close_rounded, size: 11, color: AppColors.error),
                    const SizedBox(width: 4),
                    Text('Clear', style: TextStyle(
                      fontSize: 10, color: AppColors.error,
                      fontWeight: FontWeight.w600,
                    )),
                  ]),
                ),
              ),
          ]),
          const SizedBox(height: 10),
          Row(children: [
            Expanded(child: _datePicker(
              label: 'FROM',
              value: _fmt(_fromDate),
              active: _fromDate != null,
              onTap: _pickFrom,
            )),
            const SizedBox(width: 10),
            Expanded(child: _datePicker(
              label: 'TO',
              value: _fmt(_toDate),
              active: _toDate != null,
              onTap: _pickTo,
            )),
          ]),
          if (_isFiltered) ...[
            const SizedBox(height: 10),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              decoration: BoxDecoration(
                color: AppColors.tealSurface,
                borderRadius: BorderRadius.circular(12),
              ),
              child: Row(children: [
                Icon(Icons.info_outline_rounded,
                    size: 12, color: AppColors.tealLight),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    'Showing ${_filtered.length} of ${records.length} records'
                        '${_fromDate != null ? '  •  From ${_fmt(_fromDate)}' : ''}'
                        '${_toDate   != null ? '  •  To ${_fmt(_toDate)}' : ''}',
                    style: TextStyle(
                      fontSize: 10.5, color: AppColors.mintText,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),
              ]),
            ),
          ],
        ],
      ),
    );
  }

  Widget _datePicker({
    required String label,
    required String value,
    required bool active,
    required VoidCallback onTap,
  }) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
        decoration: BoxDecoration(
          color: active ? AppColors.tealDarkLt : AppColors.surface,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
            color: active
                ? AppColors.tealLight.withOpacity(0.35)
                : AppColors.divider,
          ),
        ),
        child: Row(children: [
          Icon(Icons.calendar_month_rounded, size: 13,
              color: active ? AppColors.cyan : AppColors.textSecondary),
          const SizedBox(width: 7),
          Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(
              label,
              style: TextStyle(
                fontSize: 8,
                color: active ? AppColors.cyan : AppColors.textSecondary,
                fontWeight: FontWeight.w700, letterSpacing: 0.7,
              ),
            ),
            const SizedBox(height: 1),
            Text(
              value,
              style: TextStyle(
                fontSize: 12, fontWeight: FontWeight.w600,
                color: active ? AppColors.cyan : AppColors.textSecondary,
              ),
            ),
          ]),
          const Spacer(),
          Icon(Icons.arrow_drop_down_rounded, size: 16,
              color: active ? AppColors.cyan : AppColors.textSecondary),
        ]),
      ),
    );
  }

  Widget _btn(String label, IconData icon, Color color, VoidCallback onTap) {
    return GestureDetector(
      onTap: onTap,
      child: DecoratedBox(
        decoration: BoxDecoration(
          gradient: AppColors.brandGradient,
          borderRadius: BorderRadius.circular(999),
          boxShadow: AppColors.cyanGlow,
        ),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 13),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            Icon(icon, color: Colors.white, size: 18),
            const SizedBox(width: 8),
            Text(
              label,
              style: const TextStyle(
                color: Colors.white, fontWeight: FontWeight.w600, fontSize: 14,
              ),
            ),
          ]),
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
  late final Future<List<ClockSession>> _f =
      WfSelf.attendanceDay(widget.date).then(ClockSession.listFrom);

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
              child: Text(snap.hasError ? 'Could not load the sessions of this day.' : 'No clock-ins recorded on this day.',
                  style: AppUi.caption),
            );
          }
          final now = DateTime.now();
          return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            const SizedBox(height: 16),
            Text('${list.length} session${list.length == 1 ? '' : 's'}',
                style: TextStyle(fontSize: 13, fontWeight: FontWeight.w800, color: AppColors.textPrimary)),
            for (final x in list) _row(x, now),
          ]);
        },
      );

  Widget _row(ClockSession x, DateTime now) {
    final later = [x.inP?.sentLater == null ? null : 'In ${x.inP!.sentLater}', x.outP?.sentLater == null ? null : 'Out ${x.outP!.sentLater}']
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

