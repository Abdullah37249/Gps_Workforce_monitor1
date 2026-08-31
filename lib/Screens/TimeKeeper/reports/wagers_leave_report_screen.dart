// import 'dart:convert';
// import 'dart:io';
// import 'package:flutter/material.dart';
// import 'package:get/get.dart';
// import 'package:http/io_client.dart';
// import 'package:intl/intl.dart';
// import 'package:shared_preferences/shared_preferences.dart';
//
// import '../../../ViewModels/login_view_model.dart';
//
//
// // ═══════════════════════════════════════════════════════════════════════════════
// // wagers_leave_report_screen.dart - Admin Leave Report (Read-Only)
// // ═══════════════════════════════════════════════════════════════════════════════
//
// class WagersLeaveReportScreen extends StatefulWidget {
//   const WagersLeaveReportScreen({super.key});
//
//   @override
//   State<WagersLeaveReportScreen> createState() => _WagersLeaveReportScreenState();
// }
//
// class _WagersLeaveReportScreenState extends State<WagersLeaveReportScreen> {
//   static const _primary = Color(0xFF1A6E59);
//   static const _bg = Color(0xFFF4F6FB);
//   static const _textDark = Color(0xFF1F2937);
//   static const _textMuted = Color(0xFF6B7280);
//
//   // ── State ───────────────────────────────────────────────────────────────────
//   List<Map<String, dynamic>> _allLeaves = [];
//   List<Map<String, dynamic>> _filteredLeaves = [];
//   bool _loading = true;
//   String _error = '';
//   String _companyCode = '';
//
//   // Filters
//   String _selectedStatusFilter = 'All';
//   String _selectedLeaveTypeFilter = 'All';
//
//   final TextEditingController _searchCtrl = TextEditingController();
//
//   // ── Leave Types ─────────────────────────────────────────────────────────────
//   final List<String> _leaveTypes = [
//     'All',
//     'Annual Leave',
//     'Sick Leave',
//     'Casual Leave',
//     'Other',
//   ];
//
//   final List<String> _statusOptions = [
//     'All',
//     'PENDING',
//     'APPROVED',
//     'REJECTED',
//   ];
//
//   // ── Admin Info ──────────────────────────────────────────────────────────────
//   String _adminId = '';
//
//   @override
//   void initState() {
//     super.initState();
//     _loadUserInfo();
//     _searchCtrl.addListener(_applyFilters);
//   }
//
//   @override
//   void dispose() {
//     _searchCtrl.dispose();
//     super.dispose();
//   }
//
//   Future<void> _loadUserInfo() async {
//     final loginVM = Get.find<LoginViewModel>();
//     final user = loginVM.currentUser.value;
//     final prefs = await SharedPreferences.getInstance();
//
//     _adminId = user?.emp_id?.toString() ??
//         prefs.getString('emp_id') ??
//         prefs.getString('userId') ??
//         '';
//
//     _companyCode = user?.company_code?.toString() ??
//         prefs.getString('company_code') ??
//         prefs.getString('companyCode') ??
//         '';
//
//     await _fetchAllLeaves();
//   }
//
//   // ── Fetch All Leaves ────────────────────────────────────────────────────────
//   Future<void> _fetchAllLeaves() async {
//     setState(() { _loading = true; _error = ''; });
//
//     final uri = Uri.parse(
//       'http://oracle.metaxperts.net/ords/gps_workforce/wagerleavesget/get/$_adminId/$_companyCode',
//     );
//
//     debugPrint('📋 [FETCH ALL LEAVES] URL: $uri');
//
//     try {
//       final httpClient = HttpClient()
//         ..badCertificateCallback = (cert, host, port) => true;
//       final ioClient = IOClient(httpClient);
//
//       final response = await ioClient
//           .get(uri, headers: {'Content-Type': 'application/json'})
//           .timeout(const Duration(seconds: 15));
//
//       debugPrint('📋 [FETCH ALL LEAVES] Status: ${response.statusCode}');
//
//       if (response.statusCode == 200) {
//         final decoded = jsonDecode(response.body);
//         final List<dynamic> items = decoded['items'] ?? decoded['data'] ?? [];
//
//         setState(() {
//           _allLeaves = items.map((e) => Map<String, dynamic>.from(e)).toList();
//           _filteredLeaves = List.from(_allLeaves);
//           _loading = false;
//         });
//       } else {
//         setState(() {
//           _error = 'Error ${response.statusCode}';
//           _loading = false;
//         });
//       }
//     } catch (e) {
//       debugPrint('❌ [FETCH ALL LEAVES] Exception: $e');
//       setState(() {
//         _error = 'Exception: $e';
//         _loading = false;
//       });
//     }
//   }
//
//   // ── Apply Filters ──────────────────────────────────────────────────────────
//   void _applyFilters() {
//     final query = _searchCtrl.text.trim().toLowerCase();
//
//     setState(() {
//       _filteredLeaves = _allLeaves.where((leave) {
//         // Status filter
//         if (_selectedStatusFilter != 'All') {
//           final status = (leave['STATUS'] ?? leave['status'] ?? '').toString().toUpperCase();
//           if (status != _selectedStatusFilter) return false;
//         }
//
//         // Leave type filter
//         if (_selectedLeaveTypeFilter != 'All') {
//           final type = (leave['LEAVE_TYPE'] ?? leave['leave_type'] ?? '').toString();
//           if (type != _selectedLeaveTypeFilter) return false;
//         }
//
//         // Search filter
//         if (query.isNotEmpty) {
//           final wagerName = (leave['WAGER_NAME'] ?? leave['wager_name'] ?? '').toString().toLowerCase();
//           final wagerId = (leave['WAGER_ID'] ?? leave['wager_id'] ?? '').toString().toLowerCase();
//           final leaveId = (leave['LEAVE_ID'] ?? leave['leave_id'] ?? '').toString().toLowerCase();
//           if (!wagerName.contains(query) &&
//               !wagerId.contains(query) &&
//               !leaveId.contains(query)) {
//             return false;
//           }
//         }
//
//         return true;
//       }).toList();
//     });
//   }
//
//   // ── Helpers ──────────────────────────────────────────────────────────────────
//   String getValue(Map<String, dynamic> data, String key, {String defaultValue = '—'}) {
//     final val = data[key] ?? data[key.toUpperCase()] ?? data[key.toLowerCase()];
//     if (val == null || val.toString().trim().isEmpty) return defaultValue;
//     return val.toString();
//   }
//
//   Color _getStatusColor(String status) {
//     switch (status.toUpperCase()) {
//       case 'APPROVED':
//         return const Color(0xFF059669);
//       case 'REJECTED':
//         return const Color(0xFFDC2626);
//       case 'PENDING':
//       default:
//         return const Color(0xFFD97706);
//     }
//   }
//
//   IconData _getStatusIcon(String status) {
//     switch (status.toUpperCase()) {
//       case 'APPROVED':
//         return Icons.check_circle_outline;
//       case 'REJECTED':
//         return Icons.cancel_outlined;
//       default:
//         return Icons.hourglass_empty;
//     }
//   }
//
//   String _formatDate(String? dateStr) {
//     if (dateStr == null || dateStr.isEmpty) return '—';
//     try {
//       final parsed = DateTime.parse(dateStr);
//       return DateFormat('dd MMM yyyy').format(parsed);
//     } catch (_) {
//       return dateStr;
//     }
//   }
//
//   String _formatDateTime(String? dateStr) {
//     if (dateStr == null || dateStr.isEmpty) return '—';
//     try {
//       final parsed = DateTime.parse(dateStr);
//       return DateFormat('dd MMM yyyy hh:mm a').format(parsed);
//     } catch (_) {
//       return dateStr;
//     }
//   }
//
//   int _getStatusCount(String status) {
//     return _allLeaves.where((l) {
//       final s = (l['STATUS'] ?? l['status'] ?? '').toString().toUpperCase();
//       return s == status;
//     }).length;
//   }
//
//   // ── Show Leave Details ─────────────────────────────────────────────────────
//   void _showLeaveDetails(Map<String, dynamic> leave) {
//     final status = getValue(leave, 'STATUS', defaultValue: 'PENDING').toUpperCase();
//     final color = _getStatusColor(status);
//
//     showDialog(
//       context: context,
//       builder: (_) => AlertDialog(
//         shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
//         title: Row(
//           children: [
//             Container(
//               padding: const EdgeInsets.all(8),
//               decoration: BoxDecoration(
//                 color: color.withOpacity(0.1),
//                 shape: BoxShape.circle,
//               ),
//               child: Icon(_getStatusIcon(status), color: color),
//             ),
//             const SizedBox(width: 10),
//             Expanded(
//               child: Text(
//                 'Leave Details',
//                 style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
//               ),
//             ),
//           ],
//         ),
//         content: SingleChildScrollView(
//           child: Column(
//             crossAxisAlignment: CrossAxisAlignment.start,
//             mainAxisSize: MainAxisSize.min,
//             children: [
//               // Wager Info
//               _DetailTile(label: 'Wager Name', value: getValue(leave, 'WAGER_NAME')),
//               _DetailTile(label: 'Wager ID', value: getValue(leave, 'WAGER_ID')),
//               _DetailTile(label: 'Father Name', value: getValue(leave, 'FATHER_NAME')),
//               _DetailTile(label: 'Department', value: getValue(leave, 'DEPARTMENT_NAME')),
//               _DetailTile(label: 'Contact', value: getValue(leave, 'CONTACT_NO')),
//
//               const Divider(height: 20),
//
//               // Leave Info
//               _DetailTile(label: 'Leave Type', value: getValue(leave, 'LEAVE_TYPE')),
//               _DetailTile(label: 'From Date', value: _formatDate(getValue(leave, 'FROM_DATE'))),
//               _DetailTile(label: 'To Date', value: _formatDate(getValue(leave, 'TO_DATE'))),
//               _DetailTile(label: 'Total Days', value: getValue(leave, 'TOTAL_DAYS') + ' days'),
//               _DetailTile(label: 'Additional Note', value: getValue(leave, 'ADDITIONAL_NOTE'), isLast: true),
//
//               const Divider(height: 20),
//
//               // Status Info
//               _DetailTile(label: 'Status', value: status, isStatus: true, statusColor: color),
//               _DetailTile(label: 'Requested By', value: getValue(leave, 'TIMEKEEPER_NAME')),
//               _DetailTile(label: 'Requested At', value: _formatDateTime(getValue(leave, 'CREATED_AT'))),
//
//               if (status == 'APPROVED') ...[
//                 _DetailTile(label: 'Approved By', value: getValue(leave, 'APPROVED_BY_NAME')),
//                 _DetailTile(label: 'Approved At', value: _formatDateTime(getValue(leave, 'APPROVED_AT')), isLast: true),
//               ],
//
//               if (status == 'REJECTED') ...[
//                 _DetailTile(label: 'Rejected By', value: getValue(leave, 'REJECTED_BY_NAME')),
//                 _DetailTile(label: 'Rejected At', value: _formatDateTime(getValue(leave, 'REJECTED_AT'))),
//                 _DetailTile(label: 'Rejection Reason', value: getValue(leave, 'REJECTION_REASON'), isLast: true),
//               ],
//             ],
//           ),
//         ),
//         actions: [
//           TextButton(
//             onPressed: () => Navigator.pop(context),
//             child: const Text('Close', style: TextStyle(color: _textMuted)),
//           ),
//         ],
//       ),
//     );
//   }
//
//   @override
//   Widget build(BuildContext context) {
//     final pendingCount = _getStatusCount('PENDING');
//
//     return Scaffold(
//       backgroundColor: _bg,
//       body: Column(
//         children: [
//           // ── Gradient Header (same style as other screens) ─────────────────
//           _LeaveReportGradientHeader(
//             title: 'Leave Report',
//             subtitle: '${_filteredLeaves.length} leave record(s)',
//             icon: Icons.assessment_rounded,
//             loading: _loading,
//           ),
//
//           // ── Stats Bar ──────────────────────────────────────────────────
//           if (!_loading && _error.isEmpty)
//             Container(
//               padding: const EdgeInsets.fromLTRB(16, 14, 16, 8),
//               child: SingleChildScrollView(
//                 scrollDirection: Axis.horizontal,
//                 child: Row(
//                   children: [
//                     _buildStatChip(
//                       label: 'Total',
//                       count: _allLeaves.length,
//                       color: _primary,
//                     ),
//                     const SizedBox(width: 8),
//                     _buildStatChip(
//                       label: 'Pending',
//                       count: pendingCount,
//                       color: const Color(0xFFD97706),
//                     ),
//                     const SizedBox(width: 8),
//                     _buildStatChip(
//                       label: 'Approved',
//                       count: _getStatusCount('APPROVED'),
//                       color: const Color(0xFF059669),
//                     ),
//                     const SizedBox(width: 8),
//                     _buildStatChip(
//                       label: 'Rejected',
//                       count: _getStatusCount('REJECTED'),
//                       color: const Color(0xFFDC2626),
//                     ),
//                   ],
//                 ),
//               ),
//             ),
//
//           // ── Search & Filters ──────────────────────────────────────────────
//           if (!_loading && _error.isEmpty)
//             Container(
//               padding: const EdgeInsets.symmetric(horizontal: 16),
//               child: Column(
//                 children: [
//                   // Search Bar
//                   TextField(
//                     controller: _searchCtrl,
//                     style: const TextStyle(fontSize: 14, color: _textDark),
//                     decoration: InputDecoration(
//                       hintText: 'Search by name, ID...',
//                       hintStyle: const TextStyle(color: Color(0xFF9CA3AF), fontSize: 14),
//                       prefixIcon: const Icon(Icons.search_rounded, color: Color(0xFF6B7280), size: 20),
//                       suffixIcon: ValueListenableBuilder(
//                         valueListenable: _searchCtrl,
//                         builder: (_, v, __) => v.text.isNotEmpty
//                             ? IconButton(
//                           icon: const Icon(Icons.close_rounded, size: 18, color: Color(0xFF6B7280)),
//                           onPressed: () => _searchCtrl.clear(),
//                         )
//                             : const SizedBox.shrink(),
//                       ),
//                       filled: true,
//                       fillColor: Colors.white,
//                       contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
//                       border: OutlineInputBorder(
//                         borderRadius: BorderRadius.circular(12),
//                         borderSide: BorderSide.none,
//                       ),
//                       enabledBorder: OutlineInputBorder(
//                         borderRadius: BorderRadius.circular(12),
//                         borderSide: const BorderSide(color: Color(0xFFE5E7EB)),
//                       ),
//                       focusedBorder: OutlineInputBorder(
//                         borderRadius: BorderRadius.circular(12),
//                         borderSide: const BorderSide(color: _primary, width: 1.5),
//                       ),
//                     ),
//                   ),
//                   const SizedBox(height: 8),
//                   // Status and Type Filters
//                   Row(
//                     children: [
//                       Expanded(
//                         child: _buildFilterDropdown(
//                           value: _selectedStatusFilter,
//                           items: _statusOptions,
//                           onChanged: (val) {
//                             setState(() => _selectedStatusFilter = val!);
//                             _applyFilters();
//                           },
//                           label: 'Status',
//                         ),
//                       ),
//                       const SizedBox(width: 8),
//                       Expanded(
//                         child: _buildFilterDropdown(
//                           value: _selectedLeaveTypeFilter,
//                           items: _leaveTypes,
//                           onChanged: (val) {
//                             setState(() => _selectedLeaveTypeFilter = val!);
//                             _applyFilters();
//                           },
//                           label: 'Leave Type',
//                         ),
//                       ),
//                       const SizedBox(width: 8),
//                       Container(
//                         padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
//                         decoration: BoxDecoration(
//                           color: _primary.withOpacity(0.1),
//                           borderRadius: BorderRadius.circular(12),
//                         ),
//                         child: Text(
//                           '${_filteredLeaves.length}',
//                           style: TextStyle(
//                             color: _primary,
//                             fontWeight: FontWeight.w700,
//                             fontSize: 14,
//                           ),
//                         ),
//                       ),
//                     ],
//                   ),
//                 ],
//               ),
//             ),
//
//           const SizedBox(height: 8),
//
//           // ── Body ──────────────────────────────────────────────────────────
//           Expanded(
//             child: _loading
//                 ? const Center(
//               child: Column(
//                 mainAxisSize: MainAxisSize.min,
//                 children: [
//                   CircularProgressIndicator(color: Color(0xFF1A6E59), strokeWidth: 2.5),
//                   SizedBox(height: 14),
//                   Text('Loading leave records...', style: TextStyle(color: Color(0xFF6B7280), fontSize: 13)),
//                 ],
//               ),
//             )
//                 : _error.isNotEmpty
//                 ? _buildError()
//                 : _filteredLeaves.isEmpty
//                 ? const Center(
//               child: Column(
//                 mainAxisSize: MainAxisSize.min,
//                 children: [
//                   Icon(Icons.inbox_outlined, size: 48, color: Color(0xFF9CA3AF)),
//                   SizedBox(height: 12),
//                   Text('No leave records found', style: TextStyle(color: Color(0xFF6B7280), fontSize: 14)),
//                 ],
//               ),
//             )
//                 : RefreshIndicator(
//               color: _primary,
//               onRefresh: _fetchAllLeaves,
//               child: ListView.builder(
//                 padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
//                 itemCount: _filteredLeaves.length,
//                 itemBuilder: (_, i) {
//                   final leave = _filteredLeaves[i];
//                   return _LeaveCard(
//                     leave: leave,
//                     onTap: () => _showLeaveDetails(leave),
//                     getStatusColor: _getStatusColor,
//                     getStatusIcon: _getStatusIcon,
//                     formatDate: _formatDate,
//                     getValue: getValue,
//                   );
//                 },
//               ),
//             ),
//           ),
//         ],
//       ),
//     );
//   }
//
//   Widget _buildStatChip({required String label, required int count, required Color color}) {
//     return Container(
//       padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
//       decoration: BoxDecoration(
//         color: color.withOpacity(0.1),
//         borderRadius: BorderRadius.circular(12),
//         border: Border.all(color: color.withOpacity(0.2)),
//       ),
//       child: Row(
//         mainAxisSize: MainAxisSize.min,
//         children: [
//           Container(
//             width: 6,
//             height: 6,
//             decoration: BoxDecoration(
//               color: color,
//               shape: BoxShape.circle,
//             ),
//           ),
//           const SizedBox(width: 4),
//           Text(
//             '$label: $count',
//             style: TextStyle(
//               color: color,
//               fontWeight: FontWeight.w600,
//               fontSize: 12,
//             ),
//           ),
//         ],
//       ),
//     );
//   }
//
//   Widget _buildFilterDropdown({
//     required String value,
//     required List<String> items,
//     required ValueChanged<String?> onChanged,
//     required String label,
//   }) {
//     return Container(
//       padding: const EdgeInsets.symmetric(horizontal: 4),
//       decoration: BoxDecoration(
//         color: Colors.white,
//         borderRadius: BorderRadius.circular(8),
//         border: Border.all(color: const Color(0xFFE5E7EB)),
//       ),
//       child: DropdownButton<String>(
//         value: value,
//         isExpanded: true,
//         underline: const SizedBox(),
//         icon: const Icon(Icons.keyboard_arrow_down, size: 18, color: _primary),
//         style: const TextStyle(fontSize: 12, color: _textDark),
//         items: items.map((item) {
//           return DropdownMenuItem<String>(
//             value: item,
//             child: Text(item),
//           );
//         }).toList(),
//         onChanged: onChanged,
//       ),
//     );
//   }
//
//   Widget _buildError() {
//     return Center(
//       child: Padding(
//         padding: const EdgeInsets.all(32),
//         child: Column(
//           mainAxisSize: MainAxisSize.min,
//           children: [
//             const Icon(Icons.wifi_off_rounded, size: 48, color: Color(0xFF9CA3AF)),
//             const SizedBox(height: 12),
//             Text(
//               _error,
//               textAlign: TextAlign.center,
//               style: const TextStyle(color: Color(0xFF6B7280), fontSize: 13),
//             ),
//             const SizedBox(height: 20),
//             ElevatedButton.icon(
//               onPressed: _fetchAllLeaves,
//               icon: const Icon(Icons.refresh_rounded, size: 18),
//               label: const Text('Retry'),
//               style: ElevatedButton.styleFrom(
//                 backgroundColor: _primary,
//                 foregroundColor: Colors.white,
//                 shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
//                 padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 11),
//               ),
//             ),
//           ],
//         ),
//       ),
//     );
//   }
// }
//
// // ─────────────────────────────────────────────────────────────────────────────
// // Gradient Header — same style as other screens
// // ─────────────────────────────────────────────────────────────────────────────
// class _LeaveReportGradientHeader extends StatelessWidget {
//   final String title;
//   final String subtitle;
//   final IconData icon;
//   final bool loading;
//
//   const _LeaveReportGradientHeader({
//     required this.title,
//     required this.subtitle,
//     required this.icon,
//     this.loading = false,
//   });
//
//   @override
//   Widget build(BuildContext context) {
//     return Container(
//       decoration: const BoxDecoration(
//         gradient: LinearGradient(
//           colors: [Color(0xFF3DAF93), Color(0xFF1A6E59)],
//           begin: Alignment.topLeft,
//           end: Alignment.bottomRight,
//         ),
//         borderRadius: BorderRadius.only(
//           bottomLeft: Radius.circular(28),
//           bottomRight: Radius.circular(28),
//         ),
//       ),
//       child: SafeArea(
//         bottom: false,
//         child: Padding(
//           padding: const EdgeInsets.fromLTRB(8, 8, 8, 20),
//           child: Row(
//             children: [
//               // Back button
//               GestureDetector(
//                 onTap: () => Get.back(),
//                 child: Container(
//                   width: 42,
//                   height: 42,
//                   decoration: BoxDecoration(
//                     color: Colors.white.withOpacity(0.2),
//                     borderRadius: BorderRadius.circular(13),
//                   ),
//                   child: const Icon(Icons.arrow_back_ios_new_rounded,
//                       color: Colors.white, size: 18),
//                 ),
//               ),
//               const SizedBox(width: 12),
//               // Title + subtitle
//               Expanded(
//                 child: Column(
//                   crossAxisAlignment: CrossAxisAlignment.start,
//                   children: [
//                     Text(title,
//                         style: const TextStyle(
//                             fontSize: 22,
//                             fontWeight: FontWeight.w700,
//                             color: Colors.white)),
//                     const SizedBox(height: 2),
//                     Text(loading ? 'Fetching records…' : subtitle,
//                         style: const TextStyle(
//                             fontSize: 13, color: Colors.white70)),
//                   ],
//                 ),
//               ),
//               // Right icon with refresh
//               Row(
//                 children: [
//                   GestureDetector(
//                     onTap: () {
//                       // Find the state and refresh
//                       final state = context.findAncestorStateOfType<_WagersLeaveReportScreenState>();
//                       state?._fetchAllLeaves();
//                     },
//                     child: Container(
//                       width: 42,
//                       height: 42,
//                       decoration: BoxDecoration(
//                         color: Colors.white.withOpacity(0.2),
//                         borderRadius: BorderRadius.circular(13),
//                       ),
//                       child: const Icon(Icons.refresh_rounded,
//                           color: Colors.white, size: 20),
//                     ),
//                   ),
//                   const SizedBox(width: 8),
//                   Container(
//                     width: 42,
//                     height: 42,
//                     decoration: BoxDecoration(
//                       color: Colors.white.withOpacity(0.2),
//                       borderRadius: BorderRadius.circular(13),
//                     ),
//                     child: Icon(icon, color: Colors.white, size: 20),
//                   ),
//                 ],
//               ),
//             ],
//           ),
//         ),
//       ),
//     );
//   }
// }
//
// // ─────────────────────────────────────────────────────────────────────────────
// // Leave Card Widget (Read-Only)
// // ─────────────────────────────────────────────────────────────────────────────
// class _LeaveCard extends StatelessWidget {
//   final Map<String, dynamic> leave;
//   final VoidCallback onTap;
//   final Color Function(String) getStatusColor;
//   final IconData Function(String) getStatusIcon;
//   final String Function(String?) formatDate;
//   final String Function(Map<String, dynamic>, String, {String defaultValue}) getValue;
//
//   const _LeaveCard({
//     required this.leave,
//     required this.onTap,
//     required this.getStatusColor,
//     required this.getStatusIcon,
//     required this.formatDate,
//     required this.getValue,
//   });
//
//   @override
//   Widget build(BuildContext context) {
//     final status = (leave['STATUS'] ?? leave['status'] ?? 'PENDING').toString().toUpperCase();
//     final color = getStatusColor(status);
//
//     return GestureDetector(
//       onTap: onTap,
//       child: Container(
//         margin: const EdgeInsets.only(bottom: 12),
//         decoration: BoxDecoration(
//           color: Colors.white,
//           borderRadius: BorderRadius.circular(14),
//           boxShadow: [
//             BoxShadow(
//               color: Colors.black.withOpacity(0.04),
//               blurRadius: 8,
//               offset: const Offset(0, 2),
//             ),
//           ],
//         ),
//         child: Column(
//           children: [
//             // ── Header ──────────────────────────────────────────────────────
//             Container(
//               padding: const EdgeInsets.fromLTRB(14, 12, 14, 10),
//               decoration: BoxDecoration(
//                 color: color.withOpacity(0.05),
//                 borderRadius: const BorderRadius.vertical(top: Radius.circular(14)),
//                 border: Border(bottom: BorderSide(color: color.withOpacity(0.15))),
//               ),
//               child: Row(
//                 children: [
//                   Container(
//                     padding: const EdgeInsets.all(6),
//                     decoration: BoxDecoration(
//                       color: color.withOpacity(0.15),
//                       borderRadius: BorderRadius.circular(8),
//                     ),
//                     child: Icon(
//                       getStatusIcon(status),
//                       color: color,
//                       size: 16,
//                     ),
//                   ),
//                   const SizedBox(width: 10),
//                   Expanded(
//                     child: Text(
//                       getValue(leave, 'WAGER_NAME', defaultValue: 'Unknown'),
//                       style: const TextStyle(
//                         fontSize: 15,
//                         fontWeight: FontWeight.w700,
//                         color: Color(0xFF1F2937),
//                       ),
//                     ),
//                   ),
//                   Container(
//                     padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
//                     decoration: BoxDecoration(
//                       color: color.withOpacity(0.1),
//                       borderRadius: BorderRadius.circular(12),
//                       border: Border.all(color: color.withOpacity(0.3)),
//                     ),
//                     child: Text(
//                       status,
//                       style: TextStyle(
//                         color: color,
//                         fontWeight: FontWeight.w700,
//                         fontSize: 11,
//                       ),
//                     ),
//                   ),
//                 ],
//               ),
//             ),
//
//             // ── Body ────────────────────────────────────────────────────────
//             Padding(
//               padding: const EdgeInsets.all(14),
//               child: Column(
//                 children: [
//                   Row(
//                     children: [
//                       const Icon(Icons.calendar_today, size: 14, color: Color(0xFF6B7280)),
//                       const SizedBox(width: 6),
//                       Text(
//                         '${formatDate(getValue(leave, 'FROM_DATE'))} → ${formatDate(getValue(leave, 'TO_DATE'))}',
//                         style: const TextStyle(fontSize: 13, color: Color(0xFF1F2937)),
//                       ),
//                       const Spacer(),
//                       Container(
//                         padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
//                         decoration: BoxDecoration(
//                           color: const Color(0xFFE8F5F3),
//                           borderRadius: BorderRadius.circular(10),
//                         ),
//                         child: Text(
//                           '${getValue(leave, 'TOTAL_DAYS', defaultValue: '0')} days',
//                           style: const TextStyle(
//                             fontSize: 12,
//                             fontWeight: FontWeight.w600,
//                             color: Color(0xFF1A6E59),
//                           ),
//                         ),
//                       ),
//                     ],
//                   ),
//                   const SizedBox(height: 6),
//                   Row(
//                     children: [
//                       const Icon(Icons.assignment_outlined, size: 14, color: Color(0xFF6B7280)),
//                       const SizedBox(width: 6),
//                       Text(
//                         getValue(leave, 'LEAVE_TYPE', defaultValue: 'N/A'),
//                         style: const TextStyle(fontSize: 12, color: Color(0xFF6B7280)),
//                       ),
//                       const SizedBox(width: 16),
//                       const Icon(Icons.person_outline, size: 14, color: Color(0xFF6B7280)),
//                       const SizedBox(width: 6),
//                       Text(
//                         'ID: ${getValue(leave, 'WAGER_ID', defaultValue: 'N/A')}',
//                         style: const TextStyle(fontSize: 12, color: Color(0xFF6B7280)),
//                       ),
//                     ],
//                   ),
//                   const SizedBox(height: 6),
//                   Row(
//                     children: [
//                       const Icon(Icons.person_2_outlined, size: 12, color: Color(0xFF6B7280)),
//                       const SizedBox(width: 4),
//                       Text(
//                         'By: ${getValue(leave, 'TIMEKEEPER_NAME', defaultValue: 'N/A')}',
//                         style: const TextStyle(fontSize: 11, color: Color(0xFF6B7280)),
//                       ),
//                     ],
//                   ),
//                   if (getValue(leave, 'ADDITIONAL_NOTE', defaultValue: '').isNotEmpty &&
//                       getValue(leave, 'ADDITIONAL_NOTE', defaultValue: '') != '—') ...[
//                     const SizedBox(height: 8),
//                     Container(
//                       padding: const EdgeInsets.all(8),
//                       decoration: BoxDecoration(
//                         color: Colors.grey.shade50,
//                         borderRadius: BorderRadius.circular(8),
//                         border: Border.all(color: Colors.grey.shade200),
//                       ),
//                       child: Row(
//                         children: [
//                           const Icon(Icons.note_outlined, size: 14, color: Color(0xFF6B7280)),
//                           const SizedBox(width: 6),
//                           Expanded(
//                             child: Text(
//                               getValue(leave, 'ADDITIONAL_NOTE'),
//                               style: const TextStyle(fontSize: 12, color: Color(0xFF4B5563)),
//                               maxLines: 2,
//                               overflow: TextOverflow.ellipsis,
//                             ),
//                           ),
//                         ],
//                       ),
//                     ),
//                   ],
//                 ],
//               ),
//             ),
//           ],
//         ),
//       ),
//     );
//   }
// }
//
// // ─────────────────────────────────────────────────────────────────────────────
// // Detail Tile
// // ─────────────────────────────────────────────────────────────────────────────
// class _DetailTile extends StatelessWidget {
//   final String label;
//   final String value;
//   final bool isLast;
//   final bool isStatus;
//   final Color? statusColor;
//
//   const _DetailTile({
//     required this.label,
//     required this.value,
//     this.isLast = false,
//     this.isStatus = false,
//     this.statusColor,
//   });
//
//   @override
//   Widget build(BuildContext context) {
//     return Padding(
//       padding: EdgeInsets.only(bottom: isLast ? 0 : 6),
//       child: Row(
//         crossAxisAlignment: CrossAxisAlignment.start,
//         children: [
//           SizedBox(
//             width: 100,
//             child: Text(
//               label,
//               style: const TextStyle(
//                 fontSize: 12,
//                 color: Color(0xFF6B7280),
//                 fontWeight: FontWeight.w500,
//               ),
//             ),
//           ),
//           const SizedBox(width: 8),
//           Expanded(
//             child: isStatus
//                 ? Container(
//               padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
//               decoration: BoxDecoration(
//                 color: statusColor?.withOpacity(0.1),
//                 borderRadius: BorderRadius.circular(8),
//               ),
//               child: Text(
//                 value,
//                 style: TextStyle(
//                   fontSize: 12,
//                   fontWeight: FontWeight.w600,
//                   color: statusColor,
//                 ),
//               ),
//             )
//                 : Text(
//               value,
//               style: const TextStyle(
//                 fontSize: 12,
//                 color: Color(0xFF1F2937),
//               ),
//             ),
//           ),
//         ],
//       ),
//     );
//   }
// }

import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:http/io_client.dart';
import 'package:intl/intl.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../ViewModels/login_view_model.dart';
import '../../../Repositories/LoginRepositories/login_repository.dart';


// ═══════════════════════════════════════════════════════════════════════════════
// wagers_leave_report_screen.dart - Admin Leave Report (Read-Only)
// ═══════════════════════════════════════════════════════════════════════════════

class WagersLeaveReportScreen extends StatefulWidget {
  const WagersLeaveReportScreen({super.key});

  @override
  State<WagersLeaveReportScreen> createState() => _WagersLeaveReportScreenState();
}

class _WagersLeaveReportScreenState extends State<WagersLeaveReportScreen> {
  static const _primary = Color(0xFF1A6E59);
  static const _bg = Color(0xFFF4F6FB);
  static const _textDark = Color(0xFF1F2937);
  static const _textMuted = Color(0xFF6B7280);

  // ── State ───────────────────────────────────────────────────────────────────
  List<Map<String, dynamic>> _allLeaves = [];
  List<Map<String, dynamic>> _filteredLeaves = [];
  bool _loading = true;
  bool _isOffline = false;
  String _error = '';
  String _companyCode = '';

  // Filters
  String _selectedStatusFilter = 'All';
  String _selectedLeaveTypeFilter = 'All';

  final TextEditingController _searchCtrl = TextEditingController();

  // ── Leave Types ─────────────────────────────────────────────────────────────
  final List<String> _leaveTypes = [
    'All',
    'Annual Leave',
    'Sick Leave',
    'Casual Leave',
    'Other',
  ];

  final List<String> _statusOptions = [
    'All',
    'PENDING',
    'APPROVED',
    'REJECTED',
  ];

  // ── Admin Info ──────────────────────────────────────────────────────────────
  String _adminId = '';

  @override
  void initState() {
    super.initState();
    _loadUserInfo();
    _searchCtrl.addListener(_applyFilters);
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadUserInfo() async {
    final loginVM = Get.find<LoginViewModel>();
    final user = loginVM.currentUser.value;
    final prefs = await SharedPreferences.getInstance();

    _adminId = user?.emp_id?.toString() ??
        prefs.getString('emp_id') ??
        prefs.getString('userId') ??
        '';

    _companyCode = user?.company_code?.toString() ??
        prefs.getString('company_code') ??
        prefs.getString('companyCode') ??
        '';

    await _fetchAllLeaves();
  }

  // ── Fetch All Leaves ────────────────────────────────────────────────────────
  // ── Fetch All Leaves ────────────────────────────────────────────────────────
  Future<void> _fetchAllLeaves() async {
    setState(() { _loading = true; _error = ''; _isOffline = false; });

    final loginRepo = _resolveLoginRepo();
    final cacheKey = '${LoginRepository.prefCachedLeaveReports}_${_adminId}_$_companyCode';
    final prefs = await SharedPreferences.getInstance(); // ✅ Add this line

    final uri = Uri.parse(
      'http://oracle.metaxperts.net/ords/gps_workforce/wagerleavesget/get/$_adminId/$_companyCode',
    );

    debugPrint('📋 [FETCH ALL LEAVES] URL: $uri');

    try {
      final httpClient = HttpClient()
        ..badCertificateCallback = (cert, host, port) => true;
      final ioClient = IOClient(httpClient);

      final response = await ioClient
          .get(uri, headers: {'Content-Type': 'application/json'})
          .timeout(const Duration(seconds: 15));

      debugPrint('📋 [FETCH ALL LEAVES] Status: ${response.statusCode}');

      if (response.statusCode == 200) {
        final decoded = jsonDecode(response.body);
        final List<dynamic> items = decoded['items'] ?? decoded['data'] ?? [];

        // Save to cache
        await prefs.setString(cacheKey, jsonEncode(items));

        setState(() {
          _allLeaves = items.map((e) => Map<String, dynamic>.from(e)).toList();
          _filteredLeaves = List.from(_allLeaves);
          _loading = false;
          _isOffline = false;
        });
      } else {
        await _loadFromCacheOrShowError(prefs, cacheKey, 'Error ${response.statusCode}');
      }
    } catch (e) {
      debugPrint('❌ [FETCH ALL LEAVES] Exception: $e');
      await _loadFromCacheOrShowError(prefs, cacheKey, 'Exception: $e');
    }
  }

  // ── Load from cache when offline ──────────────────────────────────────────
  Future<void> _loadFromCacheOrShowError(
      SharedPreferences prefs,
      String cacheKey,
      String errorMessage,
      ) async {
    final cached = prefs.getString(cacheKey);

    if (cached != null && cached.isNotEmpty) {
      try {
        final items = jsonDecode(cached) as List<dynamic>;
        debugPrint('📦 [LEAVE REPORTS] Offline — showing cached data (${items.length} records)');
        setState(() {
          _allLeaves = items.map((e) => Map<String, dynamic>.from(e)).toList();
          _filteredLeaves = List.from(_allLeaves);
          _loading = false;
          _isOffline = true;
          _error = '';
        });
        return;
      } catch (e) {
        debugPrint('⚠️ [LEAVE REPORTS] Cached data corrupt: $e');
      }
    }

    setState(() {
      _error = errorMessage;
      _loading = false;
      _isOffline = false;
    });
  }

  LoginRepository _resolveLoginRepo() {
    try {
      return Get.find<LoginRepository>();
    } catch (_) {
      return LoginRepository();
    }
  }

  // ── Apply Filters ──────────────────────────────────────────────────────────
  void _applyFilters() {
    final query = _searchCtrl.text.trim().toLowerCase();

    setState(() {
      _filteredLeaves = _allLeaves.where((leave) {
        // Status filter
        if (_selectedStatusFilter != 'All') {
          final status = (leave['STATUS'] ?? leave['status'] ?? '').toString().toUpperCase();
          if (status != _selectedStatusFilter) return false;
        }

        // Leave type filter
        if (_selectedLeaveTypeFilter != 'All') {
          final type = (leave['LEAVE_TYPE'] ?? leave['leave_type'] ?? '').toString();
          if (type != _selectedLeaveTypeFilter) return false;
        }

        // Search filter
        if (query.isNotEmpty) {
          final wagerName = (leave['WAGER_NAME'] ?? leave['wager_name'] ?? '').toString().toLowerCase();
          final wagerId = (leave['WAGER_ID'] ?? leave['wager_id'] ?? '').toString().toLowerCase();
          final leaveId = (leave['LEAVE_ID'] ?? leave['leave_id'] ?? '').toString().toLowerCase();
          if (!wagerName.contains(query) &&
              !wagerId.contains(query) &&
              !leaveId.contains(query)) {
            return false;
          }
        }

        return true;
      }).toList();
    });
  }

  // ── Helpers ──────────────────────────────────────────────────────────────────
  String getValue(Map<String, dynamic> data, String key, {String defaultValue = '—'}) {
    final val = data[key] ?? data[key.toUpperCase()] ?? data[key.toLowerCase()];
    if (val == null || val.toString().trim().isEmpty) return defaultValue;
    return val.toString();
  }

  Color _getStatusColor(String status) {
    switch (status.toUpperCase()) {
      case 'APPROVED':
        return const Color(0xFF059669);
      case 'REJECTED':
        return const Color(0xFFDC2626);
      case 'PENDING':
      default:
        return const Color(0xFFD97706);
    }
  }

  IconData _getStatusIcon(String status) {
    switch (status.toUpperCase()) {
      case 'APPROVED':
        return Icons.check_circle_outline;
      case 'REJECTED':
        return Icons.cancel_outlined;
      default:
        return Icons.hourglass_empty;
    }
  }

  String _formatDate(String? dateStr) {
    if (dateStr == null || dateStr.isEmpty) return '—';
    try {
      final parsed = DateTime.parse(dateStr);
      return DateFormat('dd MMM yyyy').format(parsed);
    } catch (_) {
      return dateStr;
    }
  }

  String _formatDateTime(String? dateStr) {
    if (dateStr == null || dateStr.isEmpty) return '—';
    try {
      final parsed = DateTime.parse(dateStr);
      return DateFormat('dd MMM yyyy hh:mm a').format(parsed);
    } catch (_) {
      return dateStr;
    }
  }

  int _getStatusCount(String status) {
    return _allLeaves.where((l) {
      final s = (l['STATUS'] ?? l['status'] ?? '').toString().toUpperCase();
      return s == status;
    }).length;
  }

  // ── Show Leave Details ─────────────────────────────────────────────────────
  void _showLeaveDetails(Map<String, dynamic> leave) {
    final status = getValue(leave, 'STATUS', defaultValue: 'PENDING').toUpperCase();
    final color = _getStatusColor(status);

    showDialog(
      context: context,
      builder: (_) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: Row(
          children: [
            Container(
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                color: color.withOpacity(0.1),
                shape: BoxShape.circle,
              ),
              child: Icon(_getStatusIcon(status), color: color),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                'Leave Details',
                style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
              ),
            ),
          ],
        ),
        content: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              // Wager Info
              _DetailTile(label: 'Wager Name', value: getValue(leave, 'WAGER_NAME')),
              _DetailTile(label: 'Wager ID', value: getValue(leave, 'WAGER_ID')),
              _DetailTile(label: 'Father Name', value: getValue(leave, 'FATHER_NAME')),
              _DetailTile(label: 'Department', value: getValue(leave, 'DEPARTMENT_NAME')),
              _DetailTile(label: 'Contact', value: getValue(leave, 'CONTACT_NO')),

              const Divider(height: 20),

              // Leave Info
              _DetailTile(label: 'Leave Type', value: getValue(leave, 'LEAVE_TYPE')),
              _DetailTile(label: 'From Date', value: _formatDate(getValue(leave, 'FROM_DATE'))),
              _DetailTile(label: 'To Date', value: _formatDate(getValue(leave, 'TO_DATE'))),
              _DetailTile(label: 'Total Days', value: getValue(leave, 'TOTAL_DAYS') + ' days'),
              _DetailTile(label: 'Additional Note', value: getValue(leave, 'ADDITIONAL_NOTE'), isLast: true),

              const Divider(height: 20),

              // Status Info
              _DetailTile(label: 'Status', value: status, isStatus: true, statusColor: color),
              _DetailTile(label: 'Requested By', value: getValue(leave, 'TIMEKEEPER_NAME')),
              _DetailTile(label: 'Requested At', value: _formatDateTime(getValue(leave, 'CREATED_AT'))),

              if (status == 'APPROVED') ...[
                _DetailTile(label: 'Approved By', value: getValue(leave, 'APPROVED_BY_NAME')),
                _DetailTile(label: 'Approved At', value: _formatDateTime(getValue(leave, 'APPROVED_AT')), isLast: true),
              ],

              if (status == 'REJECTED') ...[
                _DetailTile(label: 'Rejected By', value: getValue(leave, 'REJECTED_BY_NAME')),
                _DetailTile(label: 'Rejected At', value: _formatDateTime(getValue(leave, 'REJECTED_AT'))),
                _DetailTile(label: 'Rejection Reason', value: getValue(leave, 'REJECTION_REASON'), isLast: true),
              ],
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Close', style: TextStyle(color: _textMuted)),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final pendingCount = _getStatusCount('PENDING');

    return Scaffold(
      backgroundColor: _bg,
      body: Column(
        children: [
          // ── Gradient Header (same style as other screens) ─────────────────
          _LeaveReportGradientHeader(
            title: 'Leave Report',
            subtitle: '${_filteredLeaves.length} leave record(s)',
            icon: Icons.assessment_rounded,
            loading: _loading,
          ),

          // ── Offline Banner ────────────────────────────────────────────────
          if (!_loading && _error.isEmpty && _isOffline)
            const _OfflineBanner(),

          // ── Stats Bar ──────────────────────────────────────────────────
          if (!_loading && _error.isEmpty)
            Container(
              padding: const EdgeInsets.fromLTRB(16, 14, 16, 8),
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: [
                    _buildStatChip(
                      label: 'Total',
                      count: _allLeaves.length,
                      color: _primary,
                    ),
                    const SizedBox(width: 8),
                    _buildStatChip(
                      label: 'Pending',
                      count: pendingCount,
                      color: const Color(0xFFD97706),
                    ),
                    const SizedBox(width: 8),
                    _buildStatChip(
                      label: 'Approved',
                      count: _getStatusCount('APPROVED'),
                      color: const Color(0xFF059669),
                    ),
                    const SizedBox(width: 8),
                    _buildStatChip(
                      label: 'Rejected',
                      count: _getStatusCount('REJECTED'),
                      color: const Color(0xFFDC2626),
                    ),
                  ],
                ),
              ),
            ),

          // ── Search & Filters ──────────────────────────────────────────────
          if (!_loading && _error.isEmpty)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Column(
                children: [
                  // Search Bar
                  TextField(
                    controller: _searchCtrl,
                    style: const TextStyle(fontSize: 14, color: _textDark),
                    decoration: InputDecoration(
                      hintText: 'Search by name, ID...',
                      hintStyle: const TextStyle(color: Color(0xFF9CA3AF), fontSize: 14),
                      prefixIcon: const Icon(Icons.search_rounded, color: Color(0xFF6B7280), size: 20),
                      suffixIcon: ValueListenableBuilder(
                        valueListenable: _searchCtrl,
                        builder: (_, v, __) => v.text.isNotEmpty
                            ? IconButton(
                          icon: const Icon(Icons.close_rounded, size: 18, color: Color(0xFF6B7280)),
                          onPressed: () => _searchCtrl.clear(),
                        )
                            : const SizedBox.shrink(),
                      ),
                      filled: true,
                      fillColor: Colors.white,
                      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12),
                        borderSide: BorderSide.none,
                      ),
                      enabledBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12),
                        borderSide: const BorderSide(color: Color(0xFFE5E7EB)),
                      ),
                      focusedBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12),
                        borderSide: const BorderSide(color: _primary, width: 1.5),
                      ),
                    ),
                  ),
                  const SizedBox(height: 8),
                  // Status and Type Filters
                  Row(
                    children: [
                      Expanded(
                        child: _buildFilterDropdown(
                          value: _selectedStatusFilter,
                          items: _statusOptions,
                          onChanged: (val) {
                            setState(() => _selectedStatusFilter = val!);
                            _applyFilters();
                          },
                          label: 'Status',
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: _buildFilterDropdown(
                          value: _selectedLeaveTypeFilter,
                          items: _leaveTypes,
                          onChanged: (val) {
                            setState(() => _selectedLeaveTypeFilter = val!);
                            _applyFilters();
                          },
                          label: 'Leave Type',
                        ),
                      ),
                      const SizedBox(width: 8),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                        decoration: BoxDecoration(
                          color: _primary.withOpacity(0.1),
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: Text(
                          '${_filteredLeaves.length}',
                          style: TextStyle(
                            color: _primary,
                            fontWeight: FontWeight.w700,
                            fontSize: 14,
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),

          const SizedBox(height: 8),

          // ── Body ──────────────────────────────────────────────────────────
          Expanded(
            child: _loading
                ? const Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  CircularProgressIndicator(color: Color(0xFF1A6E59), strokeWidth: 2.5),
                  SizedBox(height: 14),
                  Text('Loading leave records...', style: TextStyle(color: Color(0xFF6B7280), fontSize: 13)),
                ],
              ),
            )
                : _error.isNotEmpty
                ? _buildError()
                : _filteredLeaves.isEmpty
                ? const Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.inbox_outlined, size: 48, color: Color(0xFF9CA3AF)),
                  SizedBox(height: 12),
                  Text('No leave records found', style: TextStyle(color: Color(0xFF6B7280), fontSize: 14)),
                ],
              ),
            )
                : RefreshIndicator(
              color: _primary,
              onRefresh: _fetchAllLeaves,
              child: ListView.builder(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
                itemCount: _filteredLeaves.length,
                itemBuilder: (_, i) {
                  final leave = _filteredLeaves[i];
                  return _LeaveCard(
                    leave: leave,
                    onTap: () => _showLeaveDetails(leave),
                    getStatusColor: _getStatusColor,
                    getStatusIcon: _getStatusIcon,
                    formatDate: _formatDate,
                    getValue: getValue,
                  );
                },
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildStatChip({required String label, required int count, required Color color}) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: color.withOpacity(0.1),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: color.withOpacity(0.2)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 6,
            height: 6,
            decoration: BoxDecoration(
              color: color,
              shape: BoxShape.circle,
            ),
          ),
          const SizedBox(width: 4),
          Text(
            '$label: $count',
            style: TextStyle(
              color: color,
              fontWeight: FontWeight.w600,
              fontSize: 12,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildFilterDropdown({
    required String value,
    required List<String> items,
    required ValueChanged<String?> onChanged,
    required String label,
  }) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 4),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: const Color(0xFFE5E7EB)),
      ),
      child: DropdownButton<String>(
        value: value,
        isExpanded: true,
        underline: const SizedBox(),
        icon: const Icon(Icons.keyboard_arrow_down, size: 18, color: _primary),
        style: const TextStyle(fontSize: 12, color: _textDark),
        items: items.map((item) {
          return DropdownMenuItem<String>(
            value: item,
            child: Text(item),
          );
        }).toList(),
        onChanged: onChanged,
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
              _error,
              textAlign: TextAlign.center,
              style: const TextStyle(color: Color(0xFF6B7280), fontSize: 13),
            ),
            const SizedBox(height: 20),
            ElevatedButton.icon(
              onPressed: _fetchAllLeaves,
              icon: const Icon(Icons.refresh_rounded, size: 18),
              label: const Text('Retry'),
              style: ElevatedButton.styleFrom(
                backgroundColor: _primary,
                foregroundColor: Colors.white,
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 11),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Gradient Header — same style as other screens
// ─────────────────────────────────────────────────────────────────────────────
class _LeaveReportGradientHeader extends StatelessWidget {
  final String title;
  final String subtitle;
  final IconData icon;
  final bool loading;

  const _LeaveReportGradientHeader({
    required this.title,
    required this.subtitle,
    required this.icon,
    this.loading = false,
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
              // Back button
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
              // Title + subtitle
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
                    Text(loading ? 'Fetching records…' : subtitle,
                        style: const TextStyle(
                            fontSize: 13, color: Colors.white70)),
                  ],
                ),
              ),
              // Right icon with refresh
              Row(
                children: [
                  GestureDetector(
                    onTap: () {
                      final state = context.findAncestorStateOfType<_WagersLeaveReportScreenState>();
                      state?._fetchAllLeaves();
                    },
                    child: Container(
                      width: 42,
                      height: 42,
                      decoration: BoxDecoration(
                        color: Colors.white.withOpacity(0.2),
                        borderRadius: BorderRadius.circular(13),
                      ),
                      child: const Icon(Icons.refresh_rounded,
                          color: Colors.white, size: 20),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Container(
                    width: 42,
                    height: 42,
                    decoration: BoxDecoration(
                      color: Colors.white.withOpacity(0.2),
                      borderRadius: BorderRadius.circular(13),
                    ),
                    child: Icon(icon, color: Colors.white, size: 20),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Offline Banner
// ─────────────────────────────────────────────────────────────────────────────
class _OfflineBanner extends StatelessWidget {
  const _OfflineBanner();

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.fromLTRB(16, 10, 16, 0),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
      decoration: BoxDecoration(
        color: const Color(0xFFFFFBEB),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: const Color(0xFFFDE68A)),
      ),
      child: Row(
        children: const [
          Icon(Icons.cloud_off_rounded, size: 16, color: Color(0xFFB45309)),
          SizedBox(width: 8),
          Expanded(
            child: Text(
              'No internet — showing last saved data',
              style: TextStyle(
                fontSize: 12.5,
                color: Color(0xFFB45309),
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Leave Card Widget (Read-Only)
// ─────────────────────────────────────────────────────────────────────────────
class _LeaveCard extends StatelessWidget {
  final Map<String, dynamic> leave;
  final VoidCallback onTap;
  final Color Function(String) getStatusColor;
  final IconData Function(String) getStatusIcon;
  final String Function(String?) formatDate;
  final String Function(Map<String, dynamic>, String, {String defaultValue}) getValue;

  const _LeaveCard({
    required this.leave,
    required this.onTap,
    required this.getStatusColor,
    required this.getStatusIcon,
    required this.formatDate,
    required this.getValue,
  });

  @override
  Widget build(BuildContext context) {
    final status = (leave['STATUS'] ?? leave['status'] ?? 'PENDING').toString().toUpperCase();
    final color = getStatusColor(status);

    return GestureDetector(
      onTap: onTap,
      child: Container(
        margin: const EdgeInsets.only(bottom: 12),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(14),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withOpacity(0.04),
              blurRadius: 8,
              offset: const Offset(0, 2),
            ),
          ],
        ),
        child: Column(
          children: [
            // ── Header ──────────────────────────────────────────────────────
            Container(
              padding: const EdgeInsets.fromLTRB(14, 12, 14, 10),
              decoration: BoxDecoration(
                color: color.withOpacity(0.05),
                borderRadius: const BorderRadius.vertical(top: Radius.circular(14)),
                border: Border(bottom: BorderSide(color: color.withOpacity(0.15))),
              ),
              child: Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(6),
                    decoration: BoxDecoration(
                      color: color.withOpacity(0.15),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Icon(
                      getStatusIcon(status),
                      color: color,
                      size: 16,
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      getValue(leave, 'WAGER_NAME', defaultValue: 'Unknown'),
                      style: const TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w700,
                        color: Color(0xFF1F2937),
                      ),
                    ),
                  ),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                    decoration: BoxDecoration(
                      color: color.withOpacity(0.1),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: color.withOpacity(0.3)),
                    ),
                    child: Text(
                      status,
                      style: TextStyle(
                        color: color,
                        fontWeight: FontWeight.w700,
                        fontSize: 11,
                      ),
                    ),
                  ),
                ],
              ),
            ),

            // ── Body ────────────────────────────────────────────────────────
            Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                children: [
                  Row(
                    children: [
                      const Icon(Icons.calendar_today, size: 14, color: Color(0xFF6B7280)),
                      const SizedBox(width: 6),
                      Text(
                        '${formatDate(getValue(leave, 'FROM_DATE'))} → ${formatDate(getValue(leave, 'TO_DATE'))}',
                        style: const TextStyle(fontSize: 13, color: Color(0xFF1F2937)),
                      ),
                      const Spacer(),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                        decoration: BoxDecoration(
                          color: const Color(0xFFE8F5F3),
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: Text(
                          '${getValue(leave, 'TOTAL_DAYS', defaultValue: '0')} days',
                          style: const TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            color: Color(0xFF1A6E59),
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Row(
                    children: [
                      const Icon(Icons.assignment_outlined, size: 14, color: Color(0xFF6B7280)),
                      const SizedBox(width: 6),
                      Text(
                        getValue(leave, 'LEAVE_TYPE', defaultValue: 'N/A'),
                        style: const TextStyle(fontSize: 12, color: Color(0xFF6B7280)),
                      ),
                      const SizedBox(width: 16),
                      const Icon(Icons.person_outline, size: 14, color: Color(0xFF6B7280)),
                      const SizedBox(width: 6),
                      Text(
                        'ID: ${getValue(leave, 'WAGER_ID', defaultValue: 'N/A')}',
                        style: const TextStyle(fontSize: 12, color: Color(0xFF6B7280)),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Row(
                    children: [
                      const Icon(Icons.person_2_outlined, size: 12, color: Color(0xFF6B7280)),
                      const SizedBox(width: 4),
                      Text(
                        'By: ${getValue(leave, 'TIMEKEEPER_NAME', defaultValue: 'N/A')}',
                        style: const TextStyle(fontSize: 11, color: Color(0xFF6B7280)),
                      ),
                    ],
                  ),
                  if (getValue(leave, 'ADDITIONAL_NOTE', defaultValue: '').isNotEmpty &&
                      getValue(leave, 'ADDITIONAL_NOTE', defaultValue: '') != '—') ...[
                    const SizedBox(height: 8),
                    Container(
                      padding: const EdgeInsets.all(8),
                      decoration: BoxDecoration(
                        color: Colors.grey.shade50,
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: Colors.grey.shade200),
                      ),
                      child: Row(
                        children: [
                          const Icon(Icons.note_outlined, size: 14, color: Color(0xFF6B7280)),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Text(
                              getValue(leave, 'ADDITIONAL_NOTE'),
                              style: const TextStyle(fontSize: 12, color: Color(0xFF4B5563)),
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Detail Tile
// ─────────────────────────────────────────────────────────────────────────────
class _DetailTile extends StatelessWidget {
  final String label;
  final String value;
  final bool isLast;
  final bool isStatus;
  final Color? statusColor;

  const _DetailTile({
    required this.label,
    required this.value,
    this.isLast = false,
    this.isStatus = false,
    this.statusColor,
  });

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.only(bottom: isLast ? 0 : 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 100,
            child: Text(
              label,
              style: const TextStyle(
                fontSize: 12,
                color: Color(0xFF6B7280),
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: isStatus
                ? Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
              decoration: BoxDecoration(
                color: statusColor?.withOpacity(0.1),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Text(
                value,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: statusColor,
                ),
              ),
            )
                : Text(
              value,
              style: const TextStyle(
                fontSize: 12,
                color: Color(0xFF1F2937),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
