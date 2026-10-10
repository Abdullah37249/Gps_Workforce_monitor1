import 'package:get/get.dart';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import '../../ui/app_ui.dart';
import '../../Services/wf_api.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../AppColors.dart';
import '../../Database/util.dart';
import '../../Services/wf_wipe.dart';

import '../../ui/app_toast.dart';
import '../../ui/app_date_fmt.dart';
import '../../ui/display_text.dart';
class EmployeeProfileScreen extends StatefulWidget {
  final String? empId;
  const EmployeeProfileScreen({Key? key, this.empId}) : super(key: key);

  @override
  State<EmployeeProfileScreen> createState() => _EmployeeProfileScreenState();
}

class _EmployeeProfileScreenState extends State<EmployeeProfileScreen>
    with SingleTickerProviderStateMixin {

  Map<String, dynamic>? employee;
  bool isLoading = true;
  String errorMessage = '';
  String _resolvedId = '';
  String _companyCode = '';

  late AnimationController _animController;
  late Animation<double> _fadeAnim;
  late Animation<Offset> _slideAnim;


  static const List<String> _possibleIdKeys = [
    'emp_id', 'user_id', 'userId', 'employee_id', 'employeeId',
    'id', 'ID', 'EMP_ID', 'USER_ID', 'prefUserId',
  ];

  static const List<String> _possibleCompanyCodeKeys = [
    'company_code', 'companyCode', 'company', 'COMPANY_CODE',
    'COMPANY', 'company_id', 'companyId',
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
      return widget.empId!.trim();
    }

    try {
      await loadEmployeeData();
      if (emp_id.trim().isNotEmpty) return emp_id.trim();
    } catch (e) {
      debugPrint('⚠️ [Profile] employee data: $e');
    }

    final prefs = await SharedPreferences.getInstance();
    for (final key in _possibleIdKeys) {
      final val = prefs.get(key)?.toString().trim() ?? '';
      if (val.isNotEmpty) return val;
    }
    for (final key in prefs.getKeys()) {
      final val = prefs.get(key)?.toString().trim() ?? '';
      if (val.isNotEmpty && int.tryParse(val) != null) return val;
    }
    return '';
  }

  Future<String> _resolveCompanyCode() async {
    final prefs = await SharedPreferences.getInstance();

    for (final key in _possibleCompanyCodeKeys) {
      final val = prefs.get(key)?.toString().trim() ?? '';
      if (val.isNotEmpty) return val;
    }

    for (final key in prefs.getKeys()) {
      final val = prefs.get(key)?.toString().trim() ?? '';
      if (val.isNotEmpty && val.length <= 3 && RegExp(r'^\d+$').hasMatch(val)) {
        return val;
      }
    }

    return '';
  }

  Future<void> _initAndFetch() async {
    _resolvedId = await _resolveEmpId();
    _companyCode = await _resolveCompanyCode();

    if (_resolvedId.isEmpty) {
      if (!mounted) return;   // v10.5: the screen may be closed by now
      setState(() {
        errorMessage = 'Could not find Employee ID.\nPlease log out and log in again.';
        isLoading = false;
      });
      return;
    }

    if (_companyCode.isEmpty) {
      setState(() {
        errorMessage = 'Could not find Company Code.\nPlease log out and log in again.';
        isLoading = false;
      });
      return;
    }

    await _fetchEmployee();
  }

  // ✅ UPDATED: Using Remote Config base URL
  Future<void> _fetchEmployee() async {
    setState(() { isLoading = true; errorMessage = ''; employee = null; });
    _animController.reset();
    try {
      if (_resolvedId.isEmpty) {
        throw Exception('Employee ID is required');
      }

      if (_companyCode.isEmpty) {
        throw Exception('Company Code is required');
      }

      // v7: GET /mobile/me on OUR server (old empinfo/get removed). Pay amounts
      // and bank numbers are not sent to the app; the ID number comes masked.
      final me = await WfSelf.me();
      // v10.10 (run 1, P3/P7): dates as "10 May 2007" (a placeholder like 1900-01-05 shows as —) and
      // server words as plain words ("male" → Male, "permanent" → Permanent, "app" → App).
      final Map<String, dynamic> parsed = {
        'emp_id': me['code'], 'emp_name': me['name'], 'father_name': me['fatherName'], 'cnic_no': me['idNumber'],
        'contact_no': me['phone'], 'email': me['email'], 'address': me['address'], 'gender': PlainLabel.of(me['gender']),
        'dob': AppDateFmt.calendarDate(me['dateOfBirth']), 'dep_name': me['department'], 'job': me['designation'],
        'hiring_date': AppDateFmt.calendarDate(me['hiringDate']),
        'active': 'Y' /* the server refuses every call of an inactive employee */, 'branch': me['branch'], 'company': me['company'], 'manager': me['managerName'],
        'employment_type': PlainLabel.of(me['employmentType']), 'id_type': me['idType'], 'city': me['city'],
        'manager_code': me['managerCode'], 'probation_end': AppDateFmt.calendarDate(me['probationEndDate']),
        'confirmation': AppDateFmt.calendarDate(me['confirmationDate']),
        'emergency_name': me['emergencyName'], 'emergency_relation': PlainLabel.of(me['emergencyRelation']), 'emergency_phone': me['emergencyPhone'],
        'attendance_source': PlainLabel.of(me['attendanceSource']), 'geofencing': me['geofencing'] == true ? 'On' : 'Off',
        'teams': (me['teams'] as List? ?? const []).map((t) => '${(t as Map)['name']} (${t['role'] == 'leader' ? 'leader' : 'member'})').join(', '),
        // v10.12 (P1 profile): Task Manager teams (/me taskTeams [{code, name, role lead|member}])
        'task_teams': taskTeamsOf(me['taskTeams']),
      };
      // v8.1: the photo comes from GET /me/photo with the sign-in token (null = no photo on file)
      if (me['photoUrl'] != null) {
        try { _photo = (await WfSelf.download('/me/photo')).$1; } catch (_) { _photo = null; }
      }
      if (!mounted) return;   // v10.5: the screen may be closed by now
      setState(() { employee = parsed; isLoading = false; });
      _animController.forward();
    } catch (e) {
      if (!mounted) return;   // v10.5: the screen may be closed by now
      setState(() {
        errorMessage = e.toString().replaceFirst('Exception: ', '');
        isLoading = false;
      });
    }
  }

  // ============================================================
  // ALL YOUR EXISTING HELPER METHODS AND UI CODE BELOW
  // (keep everything exactly as is - _v, getters, _buildAppBar,
  //  _buildAvatar, _buildProfile, _card, _pair, _full, _cell,
  //  _color, _btn, _logout, etc.)
  // ============================================================

  // v8.1: only fields /me really returns (the old ORDS rows — salary, marital
  // status, education, overtime / deduction flags — are not sent and are gone).
  Uint8List? _photo;
  String get _branch   => _v(['branch']);
  String get _company  => _v(['company']);
  String get _manager  => _v(['manager']);
  String get _empType  => _v(['employment_type']);
  String get _idType   => _v(['id_type']);
  String get _city     => _v(['city']);
  String get _probation => _v(['probation_end']);
  String get _confirm  => _v(['confirmation']);
  String get _emName   => _v(['emergency_name']);
  String get _emRel    => _v(['emergency_relation']);
  String get _emPhone  => _v(['emergency_phone']);
  String get _attSrc   => _v(['attendance_source']);
  String get _geo      => _v(['geofencing']);
  String get _teams    => _v(['teams']);

  String _v(List<String> keys) {
    if (employee == null) return '—';
    for (final k in keys) {
      final v = employee![k];
      if (v != null && v.toString().trim().isNotEmpty) return v.toString().trim();
    }
    return '—';
  }

  String get _empId      => _v(['EMP_ID',    'emp_id',    'employee_id']);
  String get _empName    => _v(['EMP_NAME',  'emp_name',  'name', 'full_name']);
  String get _fatherName => _v(['FATHER_NAME','father_name']);
  String get _cnic       => _v(['CNIC_NO',   'cnic_no',   'cnic']);
  String get _contact    => _v(['CONTACT_NO','contact_no','phone','mobile']);
  String get _email      => _v(['EMAIL',     'email']);
  String get _address    => _v(['ADDRESS',   'address']);
  String get _gender     => _v(['GENDER',    'gender']);
  String get _dob        => _v(['DOB',       'dob','date_of_birth']);
  String get _dept       => _v(['DEP_NAME',  'dep_name',  'department']);
  String get _job        => _v(['JOB',       'job','designation','job_title']);
  String get _hiringDate => _v(['HIRING_DATE','hiring_date','join_date']);
  String get _active     => _v(['ACTIVE',    'active',    'status']);

  bool get _isActive {
    final s = _active.toLowerCase();
    return s == 'y' || s == 'yes' || s == '1' || s == 'active';
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.surface,
      // v10.10 (run 1, P6): edge to edge (Android 15) — the content never scrolls under the clock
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
      child: Column(
        children: [
          AppBanner(
            eyebrow: 'My account',
            title: 'My profile',
            subtitle: 'Your employee record',
            leading: BannerBackButton(onTap: () => Navigator.pop(context)),
            action: BannerIconButton(icon: Icons.refresh_rounded, tooltip: 'Refresh', onTap: _initAndFetch),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 16, 14, 0),
            child: SizedBox(
              width: double.infinity,
              child: AppCard(
                padding: const EdgeInsets.all(16),
                child: Column(
                  children: [
                    _buildAvatar(),
                    if (!isLoading && errorMessage.isEmpty) ...[
                      const SizedBox(height: 8),
                      Text(_empName, textAlign: TextAlign.center, style: AppUi.title.copyWith(fontSize: 19, fontWeight: FontWeight.w800)),
                      const SizedBox(height: 2),
                      Text(_job, textAlign: TextAlign.center, style: AppUi.caption),
                      const SizedBox(height: 10),
                      Wrap(
                        alignment: WrapAlignment.center,
                        spacing: 6,
                        runSpacing: 6,
                        children: [
                          if (_empId.isNotEmpty) StatusChip(label: _empId, icon: Icons.badge_outlined),
                          if (_email.isNotEmpty) StatusChip(label: _email == '—' ? 'No email' : _email, icon: Icons.mail_outline_rounded),
                        ],
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildAvatar() {

    return Container(
      width: 80, height: 80,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        gradient: const LinearGradient(
          colors: [Color(0xFF8FE3C6), Color(0xFF3DAF93)],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
        border: Border.all(color: AppColors.cardBg, width: 3),
        boxShadow: [
          BoxShadow(
              color: AppColors.bannerEnd.withOpacity(0.30),
              blurRadius: 20, spreadRadius: -4, offset: const Offset(0, 8)),
        ],
      ),
      child: ClipOval(
        child: _photo != null
            ? Image.memory(_photo!, fit: BoxFit.cover, errorBuilder: (_, __, ___) => _avatarPlaceholder())
            : _avatarPlaceholder(),
      ),
    );
  }

  Widget _avatarPlaceholder() => Container(
    decoration: const BoxDecoration(
      gradient: LinearGradient(
        colors: [Color(0xFF0B6B57), Color(0xFF0A5F4D), Color(0xFF083C32)],
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
      ),
    ),
    child: Center(
      child: Icon(
        Icons.person,
        size: 40,
        color: Colors.white.withOpacity(0.8),
      ),
    ),
  );

  Widget _buildContent() {
    if (isLoading)               return _stateLoading();
    if (errorMessage.isNotEmpty) return _stateError();
    if (employee == null)        return _stateEmpty();
    return _buildProfile();
  }

  Widget _stateLoading() => SizedBox(height: 400, child: Center(
    child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
      const SizedBox(width: 44, height: 44,
          child: CircularProgressIndicator(strokeWidth: 2.5,
              valueColor: AlwaysStoppedAnimation<Color>(AppColors.cyanBright))),
      const SizedBox(height: 18),
      Text('Loading profile...',
          style: TextStyle(color: AppColors.textSecondary, fontSize: 13)),
    ]),
  ));

  Widget _stateError() => SizedBox(height: 400, child: Center(
    child: Padding(padding: const EdgeInsets.all(32),
      child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
        Container(width: 72, height: 72,
            decoration: BoxDecoration(shape: BoxShape.circle,
                color: AppColors.error.withOpacity(0.08)),
            child: Icon(Icons.error_outline_rounded,
                color: AppColors.error, size: 34)),
        const SizedBox(height: 20),
        Text('Couldn’t load your profile',
            style: TextStyle(color: AppColors.textPrimary, fontSize: 17,
                fontWeight: FontWeight.w600)),
        const SizedBox(height: 8),
        Text(errorMessage, textAlign: TextAlign.center,
            style: TextStyle(color: AppColors.textSecondary, fontSize: 13)),
        const SizedBox(height: 24),
        _btn('Try Again', Icons.refresh_rounded, AppColors.cyan, _initAndFetch),
        const SizedBox(height: 12),
        _btn('Logout', Icons.logout_rounded, AppColors.error, _logout),
      ]),
    ),
  ));

  Widget _stateEmpty() => SizedBox(height: 400, child: Center(
    child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
      Icon(Icons.person_search_rounded, size: 64, color: AppColors.cyanMid),
      const SizedBox(height: 16),
      Text('No data found for ID: $_resolvedId\nCompany: $_companyCode',
          style: TextStyle(color: AppColors.textSecondary, fontSize: 14),
          textAlign: TextAlign.center),
      const SizedBox(height: 16),
      _btn('Refresh', Icons.refresh_rounded, AppColors.cyan, _initAndFetch),
    ]),
  ));

  Widget _buildProfile() {
    return FadeTransition(
      opacity: _fadeAnim,
      child: SlideTransition(
        position: _slideAnim,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 14, 14, 48),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _activeBadge(),
                const SizedBox(height: 18),
                _sectionHeader('Personal Information',
                    Icons.person_outline_rounded, AppColors.tealLight),
                const SizedBox(height: 8),
                _card([
                  _pair('FATHER NAME', _fatherName, 'DATE OF BIRTH', _dob),
                  _pair('GENDER',      _gender,     _idType == '—' ? 'ID NUMBER' : _idType.toUpperCase(), _cnic),
                  _pair('CONTACT NO',  _contact,    'EMAIL',         _email),
                  _pair('CITY',        _city,       'ADDRESS',       _address),
                ]),
                const SizedBox(height: 18),
                _sectionHeader('Job Information',
                    Icons.work_outline_rounded, AppColors.tealLight),
                const SizedBox(height: 8),
                _card([
                  _pair('COMPANY',     _company,    'BRANCH',        _branch),
                  _pair('DEPARTMENT',  _dept,       'DESIGNATION',   _job),
                  _pair('MANAGER',     _manager,    'EMPLOYMENT TYPE', _empType),
                  _pair('HIRING DATE', _hiringDate, 'PROBATION ENDS', _probation),
                  _pair('CONFIRMED ON', _confirm,   'TEAMS',         _teams),
                ]),
                if (_taskTeams.isNotEmpty) ...[
                  const SizedBox(height: 18),
                  _sectionHeader('Task teams', Icons.groups_rounded, AppColors.tealLight),
                  const SizedBox(height: 8),
                  _card([for (final t in _taskTeams) _taskTeamRow(t)]),
                ],
                const SizedBox(height: 18),
                _sectionHeader('Attendance',
                    Icons.access_time_rounded, AppColors.warning),
                const SizedBox(height: 8),
                _card([
                  _pair('ATTENDANCE BY', _attSrc,   'GEO-FENCING',   _geo),
                ]),
                const SizedBox(height: 18),
                _sectionHeader('Emergency Contact',
                    Icons.contact_phone_outlined, AppColors.error),
                const SizedBox(height: 8),
                _card([
                  _pair('NAME', _emName, 'RELATION', _emRel),
                  _full('PHONE', _emPhone),
                ]),
              ]),
        ),
      ),
    );
  }

  // v10.12 (P1 profile): the Task teams list (empty → the section is hidden)
  List<Map<String, String>> get _taskTeams =>
      (employee?['task_teams'] as List?)?.cast<Map<String, String>>() ?? const [];

  Widget _taskTeamRow(Map<String, String> t) {
    final lead = t['role'] == 'lead';
    final color = lead ? AppColors.tealLight : AppColors.textSecondary;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      child: Row(children: [
        Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(t['name']!, style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: AppColors.textPrimary)),
          if (t['code']!.isNotEmpty)
            Text(t['code']!, style: TextStyle(fontSize: 11, color: AppColors.textMuted)),
        ])),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
          decoration: BoxDecoration(color: color.withOpacity(0.12), borderRadius: BorderRadius.circular(999)),
          child: Text(lead ? 'Lead' : 'Member',
              style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: color)),
        ),
      ]),
    );
  }

  Widget _activeBadge() {
    final has   = _active != '—';
    final color = has ? (_isActive ? AppColors.success : AppColors.warning) : AppColors.textSecondary;
    final label = has ? (_isActive ? 'ACTIVE' : 'INACTIVE') : 'EMPLOYEE';

    return Center(child: Container(
      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 6),
      decoration: BoxDecoration(
        color: color.withOpacity(0.10),
        borderRadius: BorderRadius.circular(999),
      ),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        Container(width: 7, height: 7,
            decoration: BoxDecoration(shape: BoxShape.circle, color: color)),
        const SizedBox(width: 8),
        Text(label,
            style: TextStyle(color: color, fontSize: 11,
                fontWeight: FontWeight.w700, letterSpacing: 1.3)),
      ]),
    ));
  }

  Widget _sectionHeader(String title, IconData icon, Color color) {
    // Brand chip for teal sections; semantic tint (warning / error) kept for the others.
    final brand = color == AppColors.tealLight;
    return Padding(
      padding: const EdgeInsets.only(left: 4),
      child: Row(children: [
        Container(
          width: 30, height: 30,
          decoration: BoxDecoration(
              gradient: brand ? AppColors.primaryButtonGradient : null,
              color: brand ? null : color.withOpacity(0.12),
              borderRadius: BorderRadius.circular(10)),
          child: Icon(icon, size: 16, color: brand ? Colors.white : color),
        ),
        const SizedBox(width: 10),
        Text(title,
            style: TextStyle(color: AppColors.textPrimary, fontSize: 15,
                fontWeight: FontWeight.w800, letterSpacing: -0.2)),
      ]),
    );
  }

  Widget _card(List<Widget> rows) {
    return Container(
      decoration: BoxDecoration(
        color: AppColors.cardBg,
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: AppColors.divider),
        boxShadow: AppColors.cardShadow,
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch,
          children: rows.asMap().entries.map((e) => Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              e.value,
              if (e.key < rows.length - 1)
                Divider(height: 1, thickness: 1, color: AppColors.divider),
            ],
          )).toList()),
    );
  }

  Widget _pair(
      String lLabel, String lVal,
      String rLabel, String rVal, {
        bool leftYesNo  = false,
        bool rightYesNo = false,
      }) {
    return IntrinsicHeight(
      child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Expanded(child: _cell(lLabel, lVal, yesNo: leftYesNo)),
        VerticalDivider(width: 1, thickness: 1, color: AppColors.divider),
        Expanded(child: _cell(rLabel, rVal, yesNo: rightYesNo)),
      ]),
    );
  }

  Widget _full(String label, String val,
      {bool yesNo = false, Color? valueColor}) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 13),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(label,
            style: TextStyle(fontSize: 9.5, color: AppColors.tealLight,
                fontWeight: FontWeight.w800, letterSpacing: 0.8)),
        const SizedBox(height: 3),
        Text(val,
            style: TextStyle(fontSize: 13, fontWeight: val == '—' ? FontWeight.w400 : FontWeight.w600,
                fontStyle: val == '—' ? FontStyle.italic : FontStyle.normal,
                color: val == '—' ? AppColors.textMuted : (valueColor ?? _color(val, yesNo: yesNo)))),
      ]),
    );
  }

  Widget _cell(String label, String val, {bool yesNo = false}) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 13),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(label,
            style: TextStyle(fontSize: 9.5, color: AppColors.tealLight,
                fontWeight: FontWeight.w800, letterSpacing: 0.8)),
        const SizedBox(height: 3),
        Text(val,
            style: TextStyle(fontSize: 13, fontWeight: val == '—' ? FontWeight.w400 : FontWeight.w600,
                fontStyle: val == '—' ? FontStyle.italic : FontStyle.normal,
                color: val == '—' ? AppColors.textMuted : _color(val, yesNo: yesNo))),
      ]),
    );
  }

  Color _color(String val, {bool yesNo = false}) {
    if (val == '—') return AppColors.textSecondary;
    if (yesNo) {
      final v = val.toLowerCase();
      if (v == 'no'  || v == 'n' || v == '0') return AppColors.error;
      if (v == 'yes' || v == 'y' || v == '1') return AppColors.success;
    }
    return AppColors.textPrimary;
  }

  Widget _btn(String label, IconData icon, Color color, VoidCallback onTap) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 13),
        decoration: BoxDecoration(
          gradient: AppColors.primaryButtonGradient,
          borderRadius: BorderRadius.circular(999),
          boxShadow: AppColors.cyanGlow,
        ),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(icon, color: Colors.white, size: 18),
          const SizedBox(width: 8),
          Text(label, style: const TextStyle(
              color: Colors.white, fontWeight: FontWeight.w600, fontSize: 14)),
        ]),
      ),
    );
  }

  // v9.3 (§19.8): the same full sign-out as the side menu
  /// v10.5 (audit MEDIUM): the same rule as the side menu — no sign-out while clocked in.
  Future<void> _logout() async {
    final prefs = await SharedPreferences.getInstance();
    if (prefs.getBool('isClockedIn') ?? false) {
      AppToast.getSnackbar('Can’t sign out yet', 'Please clock out before logging out', snackPosition: SnackPosition.TOP);
      return;
    }
    await WfWipe.signOutAndWipe(tellServer: true);
  }
}

/// Pure (v10.12 (P1 profile)): /me taskTeams → [{code, name, role lead|member}]; missing / bad → [].
List<Map<String, String>> taskTeamsOf(Object? raw) => [
      if (raw is List)
        for (final t in raw)
          if (t is Map && '${t['name'] ?? t['code'] ?? ''}'.trim().isNotEmpty)
            {
              'code': '${t['code'] ?? ''}'.trim(),
              'name': '${t['name'] ?? t['code']}'.trim(),
              'role': '${t['role']}' == 'lead' ? 'lead' : 'member',
            },
    ];
