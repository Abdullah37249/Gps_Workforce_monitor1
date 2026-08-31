import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:http/io_client.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:intl/intl.dart';

import '../../ViewModels/login_view_model.dart';

// ═══════════════════════════════════════════════════════════════════════════════
// wagers_leave_screen.dart
// ═══════════════════════════════════════════════════════════════════════════════

class WagersLeaveScreen extends StatefulWidget {
  const WagersLeaveScreen({super.key});

  @override
  State<WagersLeaveScreen> createState() => _WagersLeaveScreenState();
}

class _WagersLeaveScreenState extends State<WagersLeaveScreen> {
  // ── Palette ─────────────────────────────────────────────────────────────────
  static const _primary = Color(0xFF1A6E59);
  static const _bg = Color(0xFFE8F5F3);
  static const _teal = Color(0xFF0C6B64);
  static const _tealLight = Color(0xFFE0F5F3);
  static const _textDark = Color(0xFF1F2937);
  static const _textMuted = Color(0xFF6B7280);
  static const _border = Color(0xFFE5E7EB);

  // ── State ───────────────────────────────────────────────────────────────────
  List<Map<String, dynamic>> _wagers = [];
  bool _loadingWagers = true;
  String _fetchError = '';

  Map<String, dynamic>? _selectedWager;
  String? _selectedLeaveType;
  DateTime? _fromDate;
  DateTime? _toDate;
  int _totalDays = 0;
  final _noteCtrl = TextEditingController();
  bool _submitting = false;

  static const List<String> _leaveTypes = [
    'Annual Leave',
    'Sick Leave',
    'Casual Leave',
    'Other',
  ];

  // ── User info ──────────────────────────────────────────────────────────────
  String _timekeeperId = '';
  String _timekeeperName = '';
  String _companyCode = '';

  @override
  void initState() {
    super.initState();
    _loadUserInfo();
    _fetchWagers();
  }

  @override
  void dispose() {
    _noteCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadUserInfo() async {
    final loginVM = Get.find<LoginViewModel>();
    final user = loginVM.currentUser.value;
    final prefs = await SharedPreferences.getInstance();

    _timekeeperId = user?.emp_id?.toString() ??
        prefs.getString('emp_id') ??
        prefs.getString('userId') ??
        '';

    _timekeeperName = user?.emp_name ?? '';

    _companyCode = user?.company_code?.toString() ??
        prefs.getString('company_code') ??
        prefs.getString('companyCode') ??
        '';
  }

  // ── Fetch active wagers ─────────────────────────────────────────────────────
  Future<void> _fetchWagers() async {
    setState(() {
      _loadingWagers = true;
      _fetchError = '';
    });

    final loginVM = Get.find<LoginViewModel>();
    final user = loginVM.currentUser.value;
    final prefs = await SharedPreferences.getInstance();

    final empId = user?.emp_id?.toString() ??
        prefs.getString('emp_id') ??
        prefs.getString('userId') ??
        '';

    final companyCode = user?.company_code?.toString() ??
        prefs.getString('company_code') ??
        prefs.getString('companyCode') ??
        '';

    final uri = Uri.parse(
      'http://oracle.metaxperts.net/ords/gps_workforce/wagerdetail/get',
    ).replace(queryParameters: {
      'emp_id': empId,
      'company_code': companyCode,
    });

    try {
      final httpClient = HttpClient()
        ..badCertificateCallback = (cert, host, port) => true;
      final ioClient = IOClient(httpClient);

      final response = await ioClient
          .get(uri, headers: {'Content-Type': 'application/json'})
          .timeout(const Duration(seconds: 15));

      if (response.statusCode == 200) {
        final decoded = jsonDecode(response.body);
        final List<dynamic> items = decoded['items'] ?? decoded['data'] ?? [];

        final activeOnly = items
            .map((e) => Map<String, dynamic>.from(e))
            .where((w) {
          final status = _val(w, ['status']).toString().trim().toUpperCase();
          // Only show active wagers (status = ACTIVE)
          return status == 'ACTIVE';
        })
            .toList();

        setState(() {
          _wagers = activeOnly;
          _loadingWagers = false;
        });
      } else {
        setState(() {
          _fetchError = 'Error ${response.statusCode}';
          _loadingWagers = false;
        });
      }
    } catch (e) {
      setState(() {
        _fetchError = 'Exception: $e';
        _loadingWagers = false;
      });
    }
  }

  // ── Helpers ─────────────────────────────────────────────────────────────────
  String _val(Map<String, dynamic> w, List<String> keys) {
    for (final k in keys) {
      final v = w[k];
      if (v != null && v.toString().trim().isNotEmpty) return v.toString();
    }
    return '—';
  }

  String get _selectedId => _selectedWager == null ? '' :
  _val(_selectedWager!, ['wager_id', 'wagerId', 'id', 'emp_id']);
  String get _selectedName => _selectedWager == null ? '' :
  _val(_selectedWager!, ['emp_name', 'name', 'wager_name', 'employee_name']);
  String get _selectedFather => _selectedWager == null ? '' :
  _val(_selectedWager!, ['father_name', 'fatherName', 'father', 'f_name']);
  String get _selectedContact => _selectedWager == null ? '' :
  _val(_selectedWager!, ['contact', 'phone', 'mobile', 'contact_no']);
  String get _selectedDeptId => _selectedWager == null ? '' :
  _val(_selectedWager!, ['dep_id', 'department_id', 'dept_id']);
  String get _selectedDeptName => _selectedWager == null ? '' :
  _val(_selectedWager!, ['dep_name', 'department_name', 'dept_name']);

  void _onWagerSelected(Map<String, dynamic>? wager) {
    setState(() {
      _selectedWager = wager;
      _selectedLeaveType = null;
      _fromDate = null;
      _toDate = null;
      _totalDays = 0;
      _noteCtrl.clear();
    });
  }

  void _calculateTotalDays() {
    if (_fromDate != null && _toDate != null) {
      final difference = _toDate!.difference(_fromDate!).inDays + 1;
      setState(() {
        _totalDays = difference > 0 ? difference : 0;
      });
    } else {
      setState(() {
        _totalDays = 0;
      });
    }
  }

  // ── Submit Leave ──────────────────────────────────────────────────────────
  Future<void> _submitLeave() async {
    if (_selectedWager == null) {
      _showSnack('Please select a wager', isError: true);
      return;
    }
    if (_selectedLeaveType == null) {
      _showSnack('Please select leave type', isError: true);
      return;
    }
    if (_fromDate == null || _toDate == null) {
      _showSnack('Please select from and to dates', isError: true);
      return;
    }
    if (_toDate!.isBefore(_fromDate!)) {
      _showSnack('To date cannot be before from date', isError: true);
      return;
    }
    if (_totalDays <= 0) {
      _showSnack('Total days must be greater than 0', isError: true);
      return;
    }

    // Confirm dialog
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (_) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: const Row(
          children: [
            Icon(Icons.warning_amber_rounded, color: Color(0xFFDC2626), size: 22),
            SizedBox(width: 8),
            Text(
              'Confirm Leave Request',
              style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
            ),
          ],
        ),
        content: Text(
          'Are you sure you want to submit a leave request for "$_selectedName"?',
          style: const TextStyle(fontSize: 14, color: Color(0xFF4B5563)),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel', style: TextStyle(color: Color(0xFF6B7280))),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(context, true),
            style: ElevatedButton.styleFrom(
              backgroundColor: _primary,
              foregroundColor: Colors.white,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
            ),
            child: const Text('Submit', style: TextStyle(fontWeight: FontWeight.w700)),
          ),
        ],
      ),
    );

    if (confirmed != true) return;

    setState(() => _submitting = true);

    // ✅ Format dates as YYYY-MM-DD
    final fromDateStr = DateFormat('yyyy-MM-dd').format(_fromDate!);
    final toDateStr = DateFormat('yyyy-MM-dd').format(_toDate!);

    // Build request body
    final requestBody = {
      'leave_id': '', // API will auto-generate
      'wager_id': _selectedId,
      'wager_name': _selectedName,
      'department_id': _selectedDeptId,
      'department_name': _selectedDeptName,
      'father_name': _selectedFather,
      'contact_no': _selectedContact,
      'leave_type': _selectedLeaveType,
      'from_date': fromDateStr,
      'to_date': toDateStr,
      'total_days': _totalDays,
      'additional_note': _noteCtrl.text.trim(),
      'timekeeper_id': _timekeeperId,
      'timekeeper_name': _timekeeperName,
      'company_code': _companyCode,
    };

    debugPrint('╔══ LEAVE SUBMIT ════════════════════════════════');
    debugPrint('║ URL: http://oracle.metaxperts.net/ords/gps_workforce/wagerleave/post/');
    debugPrint('║ Body: ${jsonEncode(requestBody)}');
    debugPrint('╚═══════════════════════════════════════════════════');

    try {
      final httpClient = HttpClient()
        ..badCertificateCallback = (cert, host, port) => true;
      final ioClient = IOClient(httpClient);

      final response = await ioClient.post(
        Uri.parse('http://oracle.metaxperts.net/ords/gps_workforce/wagerleave/post/'),
        headers: {
          'Content-Type': 'application/json',
          'Accept': 'application/json',
        },
        body: jsonEncode(requestBody),
      ).timeout(const Duration(seconds: 30));

      debugPrint('║ Response Status: ${response.statusCode}');
      debugPrint('║ Response Body: ${response.body}');
      debugPrint('╚═══════════════════════════════════════════════════');

      // ✅ Handle 502 error
      if (response.statusCode == 502) {
        _showSnack('Server error (502): Please try again later', isError: true);
        return;
      }

      // ✅ Check if response is HTML (error page)
      if (response.body.trim().startsWith('<!DOCTYPE') ||
          response.body.trim().startsWith('<html')) {
        _showSnack('Server error: HTML response received', isError: true);
        return;
      }

      if (response.statusCode == 200 || response.statusCode == 201) {
        try {
          final decoded = jsonDecode(response.body);
          if (decoded['success'] == true) {
            _showSnack(decoded['message'] ?? 'Leave request submitted!', isError: false);
            _resetForm();
          } else {
            _showSnack(decoded['message'] ?? 'Submission failed', isError: true);
          }
        } catch (e) {
          _showSnack('Leave request submitted successfully!', isError: false);
          _resetForm();
        }
      } else if (response.statusCode == 400) {
        try {
          final decoded = jsonDecode(response.body);
          _showSnack(decoded['message'] ?? 'Bad request', isError: true);
        } catch (_) {
          _showSnack('Bad request: ${response.statusCode}', isError: true);
        }
      } else if (response.statusCode == 409) {
        try {
          final decoded = jsonDecode(response.body);
          _showSnack(decoded['message'] ?? 'Duplicate leave ID', isError: true);
        } catch (_) {
          _showSnack('Duplicate leave ID', isError: true);
        }
      } else {
        _showSnack('Server Error: ${response.statusCode}', isError: true);
      }
    } catch (e) {
      debugPrint('║ Error: $e');
      _showSnack('Network Error: ${e.toString()}', isError: true);
    } finally {
      if (mounted) {
        setState(() => _submitting = false);
      }
    }
  }

  void _resetForm() {
    setState(() {
      _selectedWager = null;
      _selectedLeaveType = null;
      _fromDate = null;
      _toDate = null;
      _totalDays = 0;
      _noteCtrl.clear();
    });
  }

  void _showSnack(String msg, {required bool isError}) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Row(
          children: [
            Icon(
              isError ? Icons.error_outline_rounded : Icons.check_circle_outline_rounded,
              color: Colors.white,
              size: 18,
            ),
            const SizedBox(width: 8),
            Expanded(child: Text(msg, style: const TextStyle(fontSize: 13))),
          ],
        ),
        backgroundColor: isError ? const Color(0xFFDC2626) : _primary,
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
        margin: const EdgeInsets.all(16),
        duration: const Duration(seconds: 4),
      ),
    );
  }

  // ── Build ────────────────────────────────────────────────────────────────────
  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: _bg,
      body: Column(
        children: [
          _WagersGradientHeader(
            title: 'Wager Leave',
            subtitle: 'Submit leave request',
            icon: Icons.beach_access_rounded,
            rightIconBg: Colors.white.withOpacity(0.2),
          ),

          Expanded(
            child: _loadingWagers
                ? _buildLoading()
                : _fetchError.isNotEmpty
                ? _buildError()
                : SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(16, 20, 16, 32),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _SectionLabel(label: 'SELECT WAGER', icon: Icons.person_search_rounded),
                  const SizedBox(height: 12),
                  _buildWagerDropdown(),

                  if (_selectedWager != null) ...[
                    const SizedBox(height: 16),
                    _buildWagerInfoCard(),
                  ],

                  const SizedBox(height: 24),

                  _SectionLabel(label: 'LEAVE DETAILS', icon: Icons.beach_access_rounded),
                  const SizedBox(height: 12),
                  _buildLeaveTypeDropdown(),
                  const SizedBox(height: 14),
                  _buildDateRow(),
                  const SizedBox(height: 10),
                  _buildTotalDaysField(),
                  const SizedBox(height: 14),
                  _buildNoteField(),

                  const SizedBox(height: 32),
                  _buildSubmitButton(),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  // ── Wager Dropdown ──────────────────────────────────────────────────────────
  Widget _buildWagerDropdown() {
    return Container(
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: _border),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(0.04),
            blurRadius: 8,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: DropdownButtonHideUnderline(
        child: ButtonTheme(
          alignedDropdown: true,
          child: DropdownButton<Map<String, dynamic>>(
            value: _selectedWager,
            hint: const Padding(
              padding: EdgeInsets.symmetric(horizontal: 4),
              child: Text(
                'Select wager...',
                style: TextStyle(color: Color(0xFF9CA3AF), fontSize: 14),
              ),
            ),
            isExpanded: true,
            icon: const Icon(Icons.keyboard_arrow_down_rounded, color: _teal),
            borderRadius: BorderRadius.circular(14),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
            items: _wagers.map((w) {
              final id = _val(w, ['wager_id', 'wagerId', 'id', 'emp_id']);
              final name = _val(w, ['emp_name', 'name', 'wager_name', 'employee_name']);
              return DropdownMenuItem<Map<String, dynamic>>(
                value: w,
                child: Row(
                  children: [
                    Container(
                      width: 34,
                      height: 34,
                      decoration: BoxDecoration(
                        color: _tealLight,
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: const Icon(Icons.person_rounded, color: _teal, size: 18),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            name,
                            style: const TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.w600,
                              color: _textDark,
                            ),
                            overflow: TextOverflow.ellipsis,
                          ),
                          Text(
                            'ID: $id',
                            style: const TextStyle(
                              fontSize: 11,
                              color: _textMuted,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              );
            }).toList(),
            onChanged: _onWagerSelected,
          ),
        ),
      ),
    );
  }

  // ── Wager Info Card ──────────────────────────────────────────────────────────
  Widget _buildWagerInfoCard() {
    return Container(
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: _tealLight, width: 1.5),
        boxShadow: [
          BoxShadow(
            color: _teal.withOpacity(0.07),
            blurRadius: 12,
            offset: const Offset(0, 3),
          ),
        ],
      ),
      child: Column(
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            decoration: BoxDecoration(
              color: _tealLight,
              borderRadius: const BorderRadius.vertical(top: Radius.circular(13)),
            ),
            child: const Row(
              children: [
                Icon(Icons.info_outline_rounded, color: _teal, size: 16),
                SizedBox(width: 6),
                Text(
                  'Wager Details',
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                    color: _teal,
                  ),
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 10, 14, 14),
            child: Column(
              children: [
                _InfoRow(icon: Icons.badge_outlined, label: 'Wager ID', value: _selectedId),
                _InfoRow(icon: Icons.person_outline, label: 'Name', value: _selectedName),
                _InfoRow(icon: Icons.person_2_outlined, label: 'Father Name', value: _selectedFather),
                _InfoRow(icon: Icons.phone_outlined, label: 'Contact', value: _selectedContact),
                _InfoRow(icon: Icons.corporate_fare_outlined, label: 'Department', value: _selectedDeptName, isLast: true),
              ],
            ),
          ),
        ],
      ),
    );
  }

  // ── Leave Type Dropdown ──────────────────────────────────────────────────────
  Widget _buildLeaveTypeDropdown() {
    return Container(
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: _selectedLeaveType != null ? _primary.withOpacity(0.4) : _border,
        ),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(0.04),
            blurRadius: 8,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: DropdownButtonHideUnderline(
        child: ButtonTheme(
          alignedDropdown: true,
          child: DropdownButton<String>(
            value: _selectedLeaveType,
            hint: const Padding(
              padding: EdgeInsets.symmetric(horizontal: 4),
              child: Text(
                'Select leave type...',
                style: TextStyle(color: Color(0xFF9CA3AF), fontSize: 14),
              ),
            ),
            isExpanded: true,
            icon: const Icon(Icons.keyboard_arrow_down_rounded, color: _primary),
            borderRadius: BorderRadius.circular(14),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
            items: _leaveTypes.map((type) => DropdownMenuItem<String>(
              value: type,
              child: Row(
                children: [
                  Container(
                    width: 8,
                    height: 8,
                    decoration: BoxDecoration(
                      color: _primary,
                      shape: BoxShape.circle,
                    ),
                  ),
                  const SizedBox(width: 10),
                  Text(
                    type,
                    style: const TextStyle(fontSize: 14, color: _textDark),
                  ),
                ],
              ),
            )).toList(),
            onChanged: (v) => setState(() => _selectedLeaveType = v),
          ),
        ),
      ),
    );
  }

  // ── Date Row ────────────────────────────────────────────────────────────────
  Widget _buildDateRow() {
    return Row(
      children: [
        Expanded(
          child: _buildDateField(
            label: 'From Date',
            date: _fromDate,
            onTap: () async {
              final picked = await showDatePicker(
                context: context,
                initialDate: _fromDate ?? DateTime.now(),
                firstDate: DateTime(2020),
                lastDate: DateTime(2030),
                builder: (context, child) => Theme(
                  data: Theme.of(context).copyWith(
                    colorScheme: const ColorScheme.light(
                      primary: _primary,
                      onPrimary: Colors.white,
                      surface: Colors.white,
                      onSurface: _textDark,
                    ),
                    dialogBackgroundColor: Colors.white,
                  ),
                  child: child!,
                ),
              );
              if (picked != null) {
                setState(() {
                  _fromDate = picked;
                  _calculateTotalDays();
                });
              }
            },
          ),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: _buildDateField(
            label: 'To Date',
            date: _toDate,
            onTap: () async {
              final picked = await showDatePicker(
                context: context,
                initialDate: _toDate ?? DateTime.now(),
                firstDate: DateTime(2020),
                lastDate: DateTime(2030),
                builder: (context, child) => Theme(
                  data: Theme.of(context).copyWith(
                    colorScheme: const ColorScheme.light(
                      primary: _primary,
                      onPrimary: Colors.white,
                      surface: Colors.white,
                      onSurface: _textDark,
                    ),
                    dialogBackgroundColor: Colors.white,
                  ),
                  child: child!,
                ),
              );
              if (picked != null) {
                setState(() {
                  _toDate = picked;
                  _calculateTotalDays();
                });
              }
            },
          ),
        ),
      ],
    );
  }

  Widget _buildDateField({
    required String label,
    required DateTime? date,
    required VoidCallback onTap,
  }) {
    final hasDate = date != null;
    final displayText = hasDate
        ? '${date!.day.toString().padLeft(2, '0')}/'
        '${date.month.toString().padLeft(2, '0')}/'
        '${date.year}'
        : 'Select date...';

    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
            color: hasDate ? _primary.withOpacity(0.4) : _border,
          ),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withOpacity(0.04),
              blurRadius: 8,
              offset: const Offset(0, 2),
            ),
          ],
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              label,
              style: const TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w600,
                color: _textMuted,
                letterSpacing: 0.3,
              ),
            ),
            const SizedBox(height: 2),
            Row(
              children: [
                Icon(
                  Icons.calendar_today_rounded,
                  color: hasDate ? _primary : _textMuted,
                  size: 16,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    displayText,
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: hasDate ? FontWeight.w700 : FontWeight.w400,
                      color: hasDate ? _textDark : const Color(0xFF9CA3AF),
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  // ── Total Days Field ─────────────────────────────────────────────────────────
  Widget _buildTotalDaysField() {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: _primary.withOpacity(0.3), width: 1.5),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(0.04),
            blurRadius: 8,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: Row(
        children: [
          Container(
            width: 36,
            height: 36,
            decoration: BoxDecoration(
              color: _primary.withOpacity(0.1),
              borderRadius: BorderRadius.circular(9),
            ),
            child: Icon(Icons.calendar_month_rounded, color: _primary, size: 18),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                const Text(
                  'Total Days',
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                    color: _textMuted,
                    letterSpacing: 0.3,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  _totalDays > 0 ? '$_totalDays day(s)' : 'Auto-calculated',
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                    color: _totalDays > 0 ? _primary : const Color(0xFF9CA3AF),
                  ),
                ),
              ],
            ),
          ),
          if (_totalDays > 0)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
              decoration: BoxDecoration(
                color: _primary.withOpacity(0.1),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Text(
                '$_totalDays days',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  color: _primary,
                ),
              ),
            ),
        ],
      ),
    );
  }

  // ── Note Field ──────────────────────────────────────────────────────────────
  Widget _buildNoteField() {
    return Container(
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: _border),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(0.04),
            blurRadius: 8,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: TextField(
        controller: _noteCtrl,
        maxLines: 3,
        minLines: 3,
        keyboardType: TextInputType.multiline,
        textInputAction: TextInputAction.newline,
        style: const TextStyle(fontSize: 14, color: _textDark),
        decoration: InputDecoration(
          hintText: 'Additional note (optional)...',
          hintStyle: const TextStyle(color: Color(0xFF9CA3AF), fontSize: 14),
          prefixIcon: const Padding(
            padding: EdgeInsets.only(left: 12, top: 12),
            child: Icon(Icons.edit_note_rounded, color: _textMuted, size: 20),
          ),
          prefixIconConstraints: const BoxConstraints(minWidth: 0, minHeight: 0),
          contentPadding: const EdgeInsets.fromLTRB(12, 14, 14, 14),
          border: InputBorder.none,
          filled: false,
        ),
      ),
    );
  }

  // ── Submit Button ────────────────────────────────────────────────────────────
  Widget _buildSubmitButton() {
    return SizedBox(
      width: double.infinity,
      height: 52,
      child: ElevatedButton.icon(
        onPressed: _submitting ? null : _submitLeave,
        icon: _submitting
            ? const SizedBox(
          width: 18,
          height: 18,
          child: CircularProgressIndicator(
            strokeWidth: 2,
            color: Colors.white,
          ),
        )
            : const Icon(Icons.beach_access_rounded, size: 20),
        label: Text(
          _submitting ? 'Submitting...' : 'Submit Leave Request',
          style: const TextStyle(
            fontSize: 15,
            fontWeight: FontWeight.w700,
          ),
        ),
        style: ElevatedButton.styleFrom(
          backgroundColor: _primary,
          foregroundColor: Colors.white,
          disabledBackgroundColor: _primary.withOpacity(0.6),
          disabledForegroundColor: Colors.white,
          elevation: 0,
          shadowColor: Colors.transparent,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        ),
      ),
    );
  }

  // ── Loading / Error states ───────────────────────────────────────────────────
  Widget _buildLoading() {
    return const Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          CircularProgressIndicator(color: Color(0xFF0C6B64), strokeWidth: 2.5),
          SizedBox(height: 14),
          Text(
            'Loading wagers...',
            style: TextStyle(color: Color(0xFF6B7280), fontSize: 13),
          ),
        ],
      ),
    );
  }

  Widget _buildError() {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.wifi_off_rounded, size: 48, color: Color(0xFF9CA3AF)),
            const SizedBox(height: 12),
            Text(
              _fetchError,
              textAlign: TextAlign.center,
              style: const TextStyle(color: Color(0xFF6B7280), fontSize: 13),
            ),
            const SizedBox(height: 20),
            ElevatedButton.icon(
              onPressed: _fetchWagers,
              icon: const Icon(Icons.refresh_rounded, size: 18),
              label: const Text('Retry'),
              style: ElevatedButton.styleFrom(
                backgroundColor: const Color(0xFF0C6B64),
                foregroundColor: Colors.white,
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 11),
                textStyle: const TextStyle(fontWeight: FontWeight.w600, fontSize: 14),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Gradient Header
// ─────────────────────────────────────────────────────────────────────────────
class _WagersGradientHeader extends StatelessWidget {
  final String title;
  final String subtitle;
  final IconData icon;
  final Color rightIconBg;

  const _WagersGradientHeader({
    required this.title,
    required this.subtitle,
    required this.icon,
    this.rightIconBg = const Color(0x33FFFFFF),
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          colors: [Color(0xFF3DAF93), Color(0xFF1A6E59)],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
        borderRadius: BorderRadius.only(
          bottomLeft: Radius.circular(28),
          bottomRight: Radius.circular(28),
        ),
      ),
      child: SafeArea(
        bottom: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(8, 8, 8, 20),
          child: Row(
            children: [
              GestureDetector(
                onTap: () => Get.back(),
                child: Container(
                  width: 42,
                  height: 42,
                  decoration: BoxDecoration(
                    color: Colors.white.withOpacity(0.2),
                    borderRadius: BorderRadius.circular(13),
                  ),
                  child: const Icon(Icons.arrow_back_ios_new_rounded,
                      color: Colors.white, size: 18),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(title,
                        style: const TextStyle(
                            fontSize: 22,
                            fontWeight: FontWeight.w700,
                            color: Colors.white)),
                    const SizedBox(height: 2),
                    Text(subtitle,
                        style: const TextStyle(
                            fontSize: 13, color: Colors.white70)),
                  ],
                ),
              ),
              Container(
                width: 42,
                height: 42,
                decoration: BoxDecoration(
                  color: rightIconBg,
                  borderRadius: BorderRadius.circular(13),
                ),
                child: Icon(icon, color: Colors.white, size: 20),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Section Label
// ─────────────────────────────────────────────────────────────────────────────
class _SectionLabel extends StatelessWidget {
  final String label;
  final IconData icon;

  const _SectionLabel({required this.label, required this.icon});

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Icon(icon, size: 14, color: const Color(0xFF9CA3AF)),
        const SizedBox(width: 6),
        Text(
          label,
          style: const TextStyle(
            fontSize: 11,
            fontWeight: FontWeight.w700,
            color: Color(0xFF6B7280),
            letterSpacing: 1.0,
          ),
        ),
      ],
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Info Row
// ─────────────────────────────────────────────────────────────────────────────
class _InfoRow extends StatelessWidget {
  final IconData icon;
  final String label;
  final String value;
  final bool isLast;

  const _InfoRow({
    required this.icon,
    required this.label,
    required this.value,
    this.isLast = false,
  });

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.only(bottom: isLast ? 0 : 7),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 14, color: const Color(0xFF9CA3AF)),
          const SizedBox(width: 7),
          SizedBox(
            width: 78,
            child: Text(
              label,
              style: const TextStyle(
                fontSize: 12,
                color: Color(0xFF6B7280),
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
          Expanded(
            child: Text(
              value,
              style: const TextStyle(
                fontSize: 12,
                color: Color(0xFF1F2937),
                fontWeight: FontWeight.w600,
              ),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ],
      ),
    );
  }
}