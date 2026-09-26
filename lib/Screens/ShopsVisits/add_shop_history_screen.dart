import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import '../../AppColors.dart';
import '../../constants.dart';
import '../../Database/db_helper.dart';
import '../../Services/offline_sync_service.dart';

// ═══════════════════════════════════════════════════════════════════════════
// add_shop_history_screen.dart
//
// Clean, read-only history of shops registered through Add Shop.
//   • Toggle:  My shops | All employees
//   • Search:  shop / owner / contact / city / area
//   • Grouped by date (Today, Yesterday, dd Mon yyyy)
//   • Company code changeable from the small icon in the header
//
// Uses the SAME GET endpoint + cache key as AddShopScreen / ShopVisitScreen.
//
// Open with:
//   Navigator.push(context,
//     MaterialPageRoute(builder: (_) => const AddShopHistoryScreen()));
// ═══════════════════════════════════════════════════════════════════════════

class AddShopHistoryScreen extends StatefulWidget {
  const AddShopHistoryScreen({super.key});

  @override
  State<AddShopHistoryScreen> createState() => _AddShopHistoryScreenState();
}

class _AddShopHistoryScreenState extends State<AddShopHistoryScreen> {
  static const _brand     = AppColors.cyan;
  static const _brandDark = AppColors.primaryDark;
  static const _ink       = AppColors.textPrimary;
  static const _muted     = AppColors.textSecondary;
  static const _divider   = AppColors.divider;
  static const _danger    = AppColors.error;
  static const _syncedColor  = Color(0xFF1E9E5A);
  static const _pendingColor = Color(0xFFE08A00);

  static const String _cacheKey = 'gps_shops_v1';

  static String _shopsGetUrl(String companyCode) =>
      'http://oracle.metaxperts.net/ords/gps_workforce/gpsaddshop/shops'
          '?company_code=${Uri.encodeQueryComponent(companyCode)}';

  String _myEmpId = '';
  String _myCompany = '';
  String _company = '';

  List<Map<String, dynamic>> _all = [];
  bool _loading = true;
  String? _error;
  bool _fromCache = false;

  // Local offline queue rows (pending / rejected) from OfflineSync.
  List<Map<String, dynamic>> _local = [];

  // 0 = My records, 1 = All employees, 2 = Rejected (local only)
  int _tab = 0;
  bool get _mine => _tab == 0;
  final _searchCtrl = TextEditingController();

  // Date filter: 'Today' | 'Yesterday' | '7 days' | '30 days' | 'All'
  static const _ranges = ['Today', 'Yesterday', '7 days', '30 days', 'All'];
  String _range = 'All';

  // Employee filter (only in the All tab): '' = every employee, else EMP_ID.
  String _empFilter = '';

  @override
  void initState() {
    super.initState();
    _init();
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  Future<void> _init() async {
    final prefs = await SharedPreferences.getInstance();
    final empId = prefs.getString(prefUserId) ??
        prefs.get('emp_id')?.toString() ??
        '';
    final company = prefs.getString(prefCompanyCode) ??
        DBHelper.getCompanyCode() ??
        '';
    if (!mounted) return;
    setState(() {
      _myEmpId = empId;
      _myCompany = company;
      _company = company;
    });
    await _loadLocal();
    await OfflineSync.instance.sync(); // try to flush pending rows first
    await _loadLocal();
    _fetch();
  }

  Future<void> _loadLocal() async {
    final rows = await OfflineSync.instance.localAddShops();
    if (!mounted) return;
    setState(() => _local = rows);
  }

  /// Local row → same shape as a server record + status/reason/local_id.
  static Map<String, dynamic> _asRecord(Map<String, dynamic> r) {
    final m = Map<String, dynamic>.from(r['payload'] as Map? ?? {});
    m['_status'] = r['status'];
    m['_reason'] = r['reason'];
    m['_local_id'] = r['id'];
    m['_reported'] = r['reported'] == true ? 'Y' : '';
    m['created_at'] = r['created_at']; // used by _dateOf
    return m;
  }

  // ── Helpers ───────────────────────────────────────────────────────────────
  static dynamic _raw(Map<String, dynamic> s, String key) {
    final k = key.toLowerCase();
    for (final e in s.entries) {
      if (e.key.toString().toLowerCase() == k) return e.value;
    }
    return null;
  }

  static String _v(Map<String, dynamic> s, String key) =>
      (_raw(s, key) ?? '').toString().trim();

  static List<Map<String, dynamic>> _rowsOf(dynamic body) {
    final List list = (body is Map && body['items'] is List)
        ? body['items'] as List
        : (body is Map && body['data'] is List)
        ? body['data'] as List
        : (body is List ? body : const []);
    return list
        .whereType<Map>()
        .map((e) => e.map((k, v) => MapEntry(k.toString(), v)))
        .toList()
        .cast<Map<String, dynamic>>();
  }

  static DateTime? _dateOf(Map<String, dynamic> s) {
    for (final c in ['created_at', 'created_date', 'create_date', 'date']) {
      final v = _raw(s, c);
      if (v == null) continue;
      final str = v.toString().trim();
      if (str.isEmpty) continue;
      final d = DateTime.tryParse(str);
      if (d != null) return d;
      final m = RegExp(r'^(\d{1,2})[-/](\d{1,2})[-/](\d{4})').firstMatch(str);
      if (m != null) {
        return DateTime(int.parse(m.group(3)!), int.parse(m.group(2)!), int.parse(m.group(1)!));
      }
    }
    return null;
  }

  static bool _inRange(DateTime? d, String range) {
    if (range == 'All') return true;
    if (d == null) return false;
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final day = DateTime(d.year, d.month, d.day);
    final diff = today.difference(day).inDays;
    switch (range) {
      case 'Today': return diff == 0;
      case 'Yesterday': return diff == 1;
      case '7 days': return diff >= 0 && diff <= 6;
      case '30 days': return diff >= 0 && diff <= 29;
    }
    return true;
  }

  static const _months = ['Jan','Feb','Mar','Apr','May','Jun','Jul','Aug','Sep','Oct','Nov','Dec'];

  static String _dayLabel(DateTime? d) {
    if (d == null) return 'Unknown date';
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final day = DateTime(d.year, d.month, d.day);
    final diff = today.difference(day).inDays;
    if (diff == 0) return 'Today';
    if (diff == 1) return 'Yesterday';
    return '${day.day} ${_months[day.month - 1]} ${day.year}';
  }

  static String _timeOf(Map<String, dynamic> s, DateTime? dt) {
    final t = _v(s, 'created_time');
    if (t.isNotEmpty) return t;
    if (dt == null || (dt.hour == 0 && dt.minute == 0)) return '';
    final h = dt.hour % 12 == 0 ? 12 : dt.hour % 12;
    return '$h:${dt.minute.toString().padLeft(2, '0')} ${dt.hour < 12 ? 'AM' : 'PM'}';
  }

  String _initials(String name) {
    final t = name.trim();
    if (t.isEmpty) return '?';
    final p = t.split(RegExp(r'\s+'));
    if (p.length >= 2 && p[0].isNotEmpty && p[1].isNotEmpty) {
      return '${p[0][0]}${p[1][0]}'.toUpperCase();
    }
    return p[0][0].toUpperCase();
  }

  // ── Fetch ─────────────────────────────────────────────────────────────────
  Future<void> _refresh() async {
    await OfflineSync.instance.sync();
    await _loadLocal();
    await _fetch();
  }

  Future<void> _fetch() async {
    final code = _company.trim();
    if (code.isEmpty) {
      setState(() { _loading = false; _error = 'Company code not found.'; });
      return;
    }
    setState(() { _loading = true; _error = null; _fromCache = false; });

    final prefs = await SharedPreferences.getInstance();
    var rows = <Map<String, dynamic>>[];
    try {
      String? next = _shopsGetUrl(code);
      var pages = 0;
      while (next != null && pages < 50) {
        pages++;
        final res = await http
            .get(Uri.parse(next), headers: {'Content-Type': 'application/json'})
            .timeout(const Duration(seconds: 20));
        if (res.statusCode != 200) break;
        final body = jsonDecode(res.body);
        rows.addAll(_rowsOf(body));
        next = null;
        if (body is Map && body['links'] is List) {
          for (final l in (body['links'] as List)) {
            if (l is Map && l['rel'] == 'next' && l['href'] != null) {
              next = l['href'].toString();
              break;
            }
          }
        }
      }
      if (rows.isNotEmpty && code == _myCompany) {
        await prefs.setString(_cacheKey, jsonEncode(rows));
      }
    } catch (_) {}

    var cache = false;
    if (rows.isEmpty && code == _myCompany) {
      final raw = prefs.getString(_cacheKey);
      if (raw != null && raw.isNotEmpty) {
        try { rows = _rowsOf(jsonDecode(raw)); cache = rows.isNotEmpty; } catch (_) {}
      }
    }

    rows.sort((a, b) {
      final da = _dateOf(a), db = _dateOf(b);
      if (da == null && db == null) return 0;
      if (da == null) return 1;
      if (db == null) return -1;
      return db.compareTo(da);
    });

    if (!mounted) return;
    setState(() {
      _all = rows;
      _loading = false;
      _fromCache = cache;
      _error = (rows.isEmpty && !cache && _local.isEmpty)
          ? 'No shops found for "$code".'
          : null;
    });
  }

  /// Local pending/rejected records for the currently selected company.
  List<Map<String, dynamic>> get _localFiltered {
    final q = _searchCtrl.text.trim().toLowerCase();
    final code = _company.trim().toLowerCase();
    return _local.map(_asRecord).where((s) {
      final rejected = _v(s, '_status') == 'rejected';
      if (_tab == 2 ? !rejected : rejected) return false;
      if (_v(s, 'company_code').toLowerCase() != code) return false;
      if (!_inRange(_dateOf(s), _range)) return false;
      if (q.isEmpty) return true;
      return _matches(s, q);
    }).toList();
  }

  bool _matches(Map<String, dynamic> s, String q) {
    return _v(s, 'shop_name').toLowerCase().contains(q) ||
        _v(s, 'owner_name').toLowerCase().contains(q) ||
        _v(s, 'contact_number').toLowerCase().contains(q) ||
        _v(s, 'city').toLowerCase().contains(q) ||
        _v(s, 'area').toLowerCase().contains(q) ||
        _v(s, 'emp_name').toLowerCase().contains(q);
  }

  /// Records for the current tab, ignoring search and date range (for counts).
  List<Map<String, dynamic>> get _base {
    final me = _myEmpId.toLowerCase();
    final code = _company.trim().toLowerCase();
    final ef = _empFilter.toLowerCase();
    final server = _tab == 2
        ? const <Map<String, dynamic>>[]
        : _all.where((s) =>
    (!_mine || _v(s, 'emp_id').toLowerCase() == me) &&
        (ef.isEmpty || _v(s, 'emp_id').toLowerCase() == ef));
    final local = _local.map(_asRecord).where((s) {
      final rejected = _v(s, '_status') == 'rejected';
      if (_tab == 2 ? !rejected : rejected) return false;
      return _v(s, 'company_code').toLowerCase() == code;
    });
    return [...local, ...server];
  }

  /// Distinct employees in the loaded company data, with shop counts.
  List<Map<String, dynamic>> get _employees {
    final map = <String, Map<String, dynamic>>{};
    for (final s in _all) {
      final id = _v(s, 'emp_id');
      if (id.isEmpty) continue;
      final e = map.putIfAbsent(id, () => {'id': id, 'name': _v(s, 'emp_name'), 'count': 0});
      e['count'] = (e['count'] as int) + 1;
      if ((e['name'] as String).isEmpty) e['name'] = _v(s, 'emp_name');
    }
    final list = map.values.toList()
      ..sort((a, b) => (b['count'] as int).compareTo(a['count'] as int));
    return list;
  }

  String get _empFilterLabel {
    if (_empFilter.isEmpty) return 'All users';
    for (final e in _employees) {
      if (e['id'] == _empFilter) {
        final n = e['name'] as String;
        return n.isEmpty ? _empFilter : n;
      }
    }
    return _empFilter;
  }

  int _countFor(String range) =>
      _base.where((s) => _inRange(_dateOf(s), range)).length;

  List<Map<String, dynamic>> get _filtered {
    if (_tab == 2) return const [];
    final q = _searchCtrl.text.trim().toLowerCase();
    final me = _myEmpId.toLowerCase();
    return _all.where((s) {
      if (_mine && _v(s, 'emp_id').toLowerCase() != me) return false;
      if (_empFilter.isNotEmpty && _v(s, 'emp_id').toLowerCase() != _empFilter.toLowerCase()) return false;
      if (!_inRange(_dateOf(s), _range)) return false;
      if (q.isEmpty) return true;
      return _v(s, 'shop_name').toLowerCase().contains(q) ||
          _v(s, 'owner_name').toLowerCase().contains(q) ||
          _v(s, 'contact_number').toLowerCase().contains(q) ||
          _v(s, 'city').toLowerCase().contains(q) ||
          _v(s, 'area').toLowerCase().contains(q) ||
          _v(s, 'emp_name').toLowerCase().contains(q);
    }).toList();
  }

  // ── UI ────────────────────────────────────────────────────────────────────
  @override
  Widget build(BuildContext context) {
    final list = _filtered;
    final local = _localFiltered;
    return Scaffold(
      backgroundColor: AppColors.surface,
      body: Column(
        children: [
          _topArea(list.length + local.length),
          _summaryStrip(),
          _rangeChips(),
          if (_fromCache) _offlineBanner(),
          Expanded(
            child: RefreshIndicator(
              color: _brand,
              onRefresh: _refresh,
              child: _loading
                  ? const Center(
                child: SizedBox(
                  width: 26, height: 26,
                  child: CircularProgressIndicator(color: _brand, strokeWidth: 2.4),
                ),
              )
                  : (_error != null && _tab != 2)
                  ? _empty(Icons.cloud_off_rounded, _error!, error: true)
                  : (list.isEmpty && local.isEmpty)
                  ? _empty(_tab == 2 ? Icons.block_rounded : Icons.storefront_outlined,
                  _tab == 2 ? 'No rejected shops.' : _range == 'All' ? (_mine ? 'You have not added any shops yet.' : 'No shops found.') : 'No shops ${_range == 'Today' || _range == 'Yesterday' ? _range.toLowerCase() : 'in the last $_range'}.')
                  : _groupedList(list, local),
            ),
          ),
        ],
      ),
    );
  }

  // Gradient header with back, title, company icon, segmented toggle, search.
  Widget _topArea(int count) {
    return Container(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          colors: [_brand, _brandDark],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
        borderRadius: BorderRadius.vertical(bottom: Radius.circular(26)),
      ),
      child: SafeArea(
        bottom: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(8, 4, 16, 18),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  IconButton(
                    onPressed: () => Navigator.maybePop(context),
                    icon: const Icon(Icons.arrow_back_ios_new_rounded,
                        color: Colors.white, size: 20),
                  ),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text('Shop History',
                            style: TextStyle(
                                color: Colors.white,
                                fontSize: 22,
                                fontWeight: FontWeight.w800,
                                letterSpacing: -0.3)),
                        const SizedBox(height: 2),
                        Text(
                          _loading ? 'Loading…' : '$count shop${count == 1 ? '' : 's'}  •  $_company',
                          style: TextStyle(color: Colors.white.withOpacity(0.85), fontSize: 12.5),
                        ),
                      ],
                    ),
                  ),
                  _roundIcon(Icons.business_rounded, _changeCompany),
                  const SizedBox(width: 8),
                  _roundIcon(Icons.refresh_rounded, _loading ? null : _refresh),
                ],
              ),
              const SizedBox(height: 14),
              Padding(
                padding: const EdgeInsets.only(left: 8),
                child: _segmented(),
              ),
              const SizedBox(height: 12),
              Padding(
                padding: const EdgeInsets.only(left: 8),
                child: _search(),
              ),
              if (_tab == 1) ...[
                const SizedBox(height: 10),
                Padding(
                  padding: const EdgeInsets.only(left: 8),
                  child: _userChip(),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  // Today / Yesterday / Total at a glance.
  Widget _summaryStrip() {
    final today = _countFor('Today');
    final yest = _countFor('Yesterday');
    final total = _countFor('All');
    return Container(
      margin: const EdgeInsets.fromLTRB(16, 14, 16, 0),
      padding: const EdgeInsets.symmetric(vertical: 12),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        boxShadow: [
          BoxShadow(color: Colors.black.withOpacity(0.04), blurRadius: 14, offset: const Offset(0, 5)),
        ],
      ),
      child: IntrinsicHeight(
        child: Row(
          children: [
            _stat('Today', today, Icons.today_rounded, _brand),
            const VerticalDivider(width: 1, thickness: 1, color: _divider, indent: 6, endIndent: 6),
            _stat('Yesterday', yest, Icons.history_rounded, _brandDark),
            const VerticalDivider(width: 1, thickness: 1, color: _divider, indent: 6, endIndent: 6),
            _stat('Total', total, Icons.storefront_rounded, _ink),
          ],
        ),
      ),
    );
  }

  Widget _stat(String label, int n, IconData icon, Color c) {
    return Expanded(
      child: Column(
        children: [
          Icon(icon, size: 18, color: c),
          const SizedBox(height: 4),
          Text('$n',
              style: TextStyle(fontSize: 20, fontWeight: FontWeight.w800, color: c, height: 1.1)),
          const SizedBox(height: 2),
          Text(label,
              style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600, color: _muted)),
        ],
      ),
    );
  }

  // Date filter chips with counts.
  Widget _rangeChips() {
    return SizedBox(
      height: 52,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
        itemCount: _ranges.length,
        separatorBuilder: (_, __) => const SizedBox(width: 8),
        itemBuilder: (_, i) {
          final r = _ranges[i];
          final on = _range == r;
          final n = _countFor(r);
          return InkWell(
            onTap: () => setState(() => _range = r),
            borderRadius: BorderRadius.circular(20),
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 150),
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
              decoration: BoxDecoration(
                color: on ? _brand : Colors.white,
                borderRadius: BorderRadius.circular(20),
                border: Border.all(color: on ? _brand : _divider, width: 1.1),
              ),
              child: Row(
                children: [
                  Text(r,
                      style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w700,
                          color: on ? Colors.white : _ink)),
                  const SizedBox(width: 6),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                    decoration: BoxDecoration(
                      color: on ? Colors.white.withOpacity(0.22) : _brand.withOpacity(0.10),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Text('$n',
                        style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w800,
                            color: on ? Colors.white : _brandDark)),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  // "User: <name>" selector — shown only in the All tab.
  Widget _userChip() {
    final on = _empFilter.isNotEmpty;
    return InkWell(
      onTap: _openUserPicker,
      borderRadius: BorderRadius.circular(12),
      child: Container(
        height: 40,
        padding: const EdgeInsets.symmetric(horizontal: 12),
        decoration: BoxDecoration(
          color: on ? Colors.white : Colors.white.withOpacity(0.16),
          borderRadius: BorderRadius.circular(12),
        ),
        child: Row(
          children: [
            Icon(Icons.person_search_rounded, size: 18, color: on ? _brandDark : Colors.white),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                on ? 'User: $_empFilterLabel' : 'Filter by user',
                maxLines: 1, overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700,
                    color: on ? _brandDark : Colors.white),
              ),
            ),
            if (on)
              GestureDetector(
                onTap: () => setState(() => _empFilter = ''),
                child: const Icon(Icons.close_rounded, size: 18, color: _muted),
              )
            else
              const Icon(Icons.keyboard_arrow_down_rounded, size: 20, color: Colors.white),
          ],
        ),
      ),
    );
  }

  Future<void> _openUserPicker() async {
    final emps = _employees;
    final total = _all.length;
    final picked = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(22))),
      builder: (ctx) {
        String query = '';
        return StatefulBuilder(builder: (ctx, setSheet) {
          final q = query.trim().toLowerCase();
          final list = q.isEmpty
              ? emps
              : emps.where((e) =>
          (e['name'] as String).toLowerCase().contains(q) ||
              (e['id'] as String).toLowerCase().contains(q)).toList();
          return SafeArea(
            top: false,
            child: ConstrainedBox(
              constraints: BoxConstraints(maxHeight: MediaQuery.of(ctx).size.height * 0.75),
              child: Padding(
                padding: EdgeInsets.only(bottom: MediaQuery.of(ctx).viewInsets.bottom),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const SizedBox(height: 10),
                    Container(width: 42, height: 4,
                        decoration: BoxDecoration(color: _divider, borderRadius: BorderRadius.circular(2))),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(20, 14, 20, 6),
                      child: Row(
                        children: [
                          const Expanded(
                            child: Text('Select User',
                                style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800, color: _ink)),
                          ),
                          Text('${emps.length} users',
                              style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: _muted)),
                        ],
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 4, 16, 10),
                      child: TextField(
                        onChanged: (v) => setSheet(() => query = v),
                        style: const TextStyle(fontSize: 15, color: _ink),
                        decoration: InputDecoration(
                          hintText: 'Search user or ID…',
                          hintStyle: TextStyle(color: _muted.withOpacity(0.7)),
                          prefixIcon: const Icon(Icons.search, color: _brand, size: 20),
                          filled: true,
                          fillColor: const Color(0xFFF8FAFB),
                          contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
                          border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(13),
                              borderSide: const BorderSide(color: _divider, width: 1.2)),
                          enabledBorder: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(13),
                              borderSide: const BorderSide(color: _divider, width: 1.2)),
                          focusedBorder: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(13),
                              borderSide: const BorderSide(color: _brand, width: 1.8)),
                        ),
                      ),
                    ),
                    const Divider(height: 1, color: _divider),
                    Flexible(
                      child: ListView(
                        shrinkWrap: true,
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                        children: [
                          if (q.isEmpty)
                            _userTile('All users', '', total, _empFilter.isEmpty,
                                    () => Navigator.pop(ctx, ''), isAll: true),
                          if (list.isEmpty && q.isNotEmpty)
                            const Padding(
                              padding: EdgeInsets.symmetric(vertical: 30),
                              child: Center(child: Text('No matching users',
                                  style: TextStyle(fontSize: 14, color: _muted))),
                            ),
                          ...list.map((e) {
                            final id = e['id'] as String;
                            final name = e['name'] as String;
                            return _userTile(
                              name.isEmpty ? id : name,
                              id == _myEmpId ? 'You  •  $id' : id,
                              e['count'] as int,
                              _empFilter == id,
                                  () => Navigator.pop(ctx, id),
                            );
                          }),
                        ],
                      ),
                    ),
                    const SizedBox(height: 8),
                  ],
                ),
              ),
            ),
          );
        });
      },
    );
    if (picked != null && mounted) setState(() => _empFilter = picked);
  }

  Widget _userTile(String title, String subtitle, int count, bool selected, VoidCallback onTap,
      {bool isAll = false}) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(13),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
          decoration: BoxDecoration(
            color: selected ? _brand.withOpacity(0.08) : const Color(0xFFF8FAFB),
            borderRadius: BorderRadius.circular(13),
            border: Border.all(color: selected ? _brand.withOpacity(0.55) : _divider, width: selected ? 1.5 : 1.1),
          ),
          child: Row(
            children: [
              Container(
                width: 38, height: 38,
                decoration: BoxDecoration(color: _brand.withOpacity(0.10), borderRadius: BorderRadius.circular(11)),
                alignment: Alignment.center,
                child: isAll
                    ? const Icon(Icons.groups_rounded, color: _brand, size: 20)
                    : Text(_initials(title),
                    style: const TextStyle(color: _brand, fontWeight: FontWeight.w800, fontSize: 14)),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(title, maxLines: 1, overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: _ink)),
                    if (subtitle.isNotEmpty) ...[
                      const SizedBox(height: 2),
                      Text(subtitle, maxLines: 1, overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 12.5, color: _muted)),
                    ],
                  ],
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(color: _brand.withOpacity(0.10), borderRadius: BorderRadius.circular(8)),
                child: Text('$count',
                    style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w800, color: _brandDark)),
              ),
              if (selected) ...[
                const SizedBox(width: 8),
                const Icon(Icons.check_circle_rounded, color: _brand, size: 20),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _roundIcon(IconData icon, VoidCallback? onTap) {
    return Container(
      decoration: BoxDecoration(
        color: Colors.white.withOpacity(0.16),
        borderRadius: BorderRadius.circular(12),
      ),
      child: IconButton(
        onPressed: onTap,
        icon: Icon(icon, color: Colors.white, size: 20),
        visualDensity: VisualDensity.compact,
      ),
    );
  }

  Widget _segmented() {
    return Container(
      height: 42,
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: Colors.white.withOpacity(0.16),
        borderRadius: BorderRadius.circular(13),
      ),
      child: Row(
        children: [
          _seg('My shops', Icons.person_rounded, _tab == 0, () => setState(() { _tab = 0; _empFilter = ''; })),
          _seg('All', Icons.groups_rounded, _tab == 1, () => setState(() => _tab = 1)),
          _seg('Rejected', Icons.block_rounded, _tab == 2, () => setState(() { _tab = 2; _empFilter = ''; }), badge: _rejectedCount),
        ],
      ),
    );
  }

  int get _rejectedCount => _local.where((r) => r['status'] == 'rejected').length;

  Widget _seg(String label, IconData icon, bool on, VoidCallback onTap, {int badge = 0}) {
    return Expanded(
      child: GestureDetector(
        onTap: onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 180),
          decoration: BoxDecoration(
            color: on ? Colors.white : Colors.transparent,
            borderRadius: BorderRadius.circular(10),
          ),
          alignment: Alignment.center,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 15, color: on ? _brandDark : Colors.white),
              const SizedBox(width: 5),
              Text(label,
                  style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w700,
                      color: on ? _brandDark : Colors.white)),
              if (badge > 0) ...[
                const SizedBox(width: 5),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                  decoration: BoxDecoration(
                    color: on ? _danger : Colors.white.withOpacity(0.25),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text('$badge',
                      style: const TextStyle(fontSize: 10.5, fontWeight: FontWeight.w800, color: Colors.white)),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _search() {
    return Container(
      height: 46,
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(13),
      ),
      child: TextField(
        controller: _searchCtrl,
        onChanged: (_) => setState(() {}),
        style: const TextStyle(fontSize: 14.5, color: _ink),
        decoration: InputDecoration(
          hintText: 'Search shop, owner, city…',
          hintStyle: TextStyle(color: _muted.withOpacity(0.7), fontSize: 14),
          prefixIcon: const Icon(Icons.search_rounded, color: _brand, size: 20),
          suffixIcon: _searchCtrl.text.isEmpty
              ? null
              : IconButton(
            icon: const Icon(Icons.close_rounded, size: 18, color: _muted),
            onPressed: () => setState(() => _searchCtrl.clear()),
          ),
          border: InputBorder.none,
          contentPadding: const EdgeInsets.symmetric(vertical: 13),
        ),
      ),
    );
  }

  Widget _offlineBanner() {
    return Container(
      margin: const EdgeInsets.fromLTRB(16, 12, 16, 0),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: const Color(0xFFFFF7E6),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: const Color(0xFFFFD48A)),
      ),
      child: const Row(
        children: [
          Icon(Icons.wifi_off_rounded, size: 16, color: Color(0xFFB26A00)),
          SizedBox(width: 8),
          Text('Offline — showing last saved list',
              style: TextStyle(fontSize: 12.5, color: Color(0xFFB26A00), fontWeight: FontWeight.w600)),
        ],
      ),
    );
  }

  Widget _empty(IconData icon, String text, {bool error = false}) {
    return ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      children: [
        const SizedBox(height: 80),
        Center(
          child: Column(
            children: [
              Container(
                width: 72, height: 72,
                decoration: BoxDecoration(
                  color: (error ? _danger : _brand).withOpacity(0.10),
                  shape: BoxShape.circle,
                ),
                child: Icon(icon, color: error ? _danger : _brand, size: 32),
              ),
              const SizedBox(height: 16),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 40),
                child: Text(text,
                    textAlign: TextAlign.center,
                    style: TextStyle(fontSize: 14.5, fontWeight: FontWeight.w600,
                        color: error ? _danger : _muted)),
              ),
              if (error) ...[
                const SizedBox(height: 10),
                TextButton.icon(
                  onPressed: _refresh,
                  icon: const Icon(Icons.refresh_rounded, size: 18, color: _brand),
                  label: const Text('Retry', style: TextStyle(color: _brand, fontWeight: FontWeight.w700)),
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }

  // ── Grouped list ──────────────────────────────────────────────────────────
  Widget _groupedList(
      List<Map<String, dynamic>> list, List<Map<String, dynamic>> local) {
    final items = <Widget>[];
    if (local.isNotEmpty) {
      items.add(_tab == 2
          ? _sectionHeader('Rejected', local.length, danger: true)
          : _sectionHeader('Not synced', local.length, warn: true));
      for (final s in local) {
        items.add(_tile(s));
      }
    }
    String? lastLabel;
    for (final s in list) {
      final label = _dayLabel(_dateOf(s));
      if (label != lastLabel) {
        items.add(_sectionHeader(label,
            list.where((x) => _dayLabel(_dateOf(x)) == label).length));
        lastLabel = label;
      }
      items.add(_tile(s));
    }
    return ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.fromLTRB(16, 6, 16, 28),
      children: items,
    );
  }

  Widget _sectionHeader(String label, int n, {bool warn = false, bool danger = false}) {
    final c = danger ? _danger : warn ? _pendingColor : _brandDark;
    return Padding(
      padding: const EdgeInsets.fromLTRB(2, 10, 2, 8),
      child: Row(
        children: [
          if (warn || danger) ...[
            Icon(danger ? Icons.block_rounded : Icons.cloud_upload_outlined, size: 15, color: c),
            const SizedBox(width: 5),
          ],
          Text(label,
              style: TextStyle(fontSize: 13, fontWeight: FontWeight.w800, color: (warn || danger) ? c : _ink)),
          const SizedBox(width: 8),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
            decoration: BoxDecoration(
              color: c.withOpacity(0.12),
              borderRadius: BorderRadius.circular(8),
            ),
            child: Text('$n',
                style: TextStyle(fontSize: 11, fontWeight: FontWeight.w800, color: c)),
          ),
          const SizedBox(width: 10),
          const Expanded(child: Divider(height: 1, color: _divider)),
        ],
      ),
    );
  }

  Widget _tile(Map<String, dynamic> s) {
    final name = _v(s, 'shop_name');
    final owner = _v(s, 'owner_name');
    final type = _v(s, 'shop_type');
    final place = [if (_v(s, 'area').isNotEmpty) _v(s, 'area'), if (_v(s, 'city').isNotEmpty) _v(s, 'city')].join(', ');
    final empName = _v(s, 'emp_name');
    final empId = _v(s, 'emp_id');
    final time = _timeOf(s, _dateOf(s));
    final hasGps = _v(s, 'latitude').isNotEmpty;
    final photo = _v(s, 'shop_photo');
    final status = _v(s, '_status'); // '' = server record (synced)
    final reason = _v(s, '_reason');
    final isRejected = status == 'rejected';

    return InkWell(
      onTap: () => _openDetails(s),
      borderRadius: BorderRadius.circular(16),
      child: Container(
        margin: const EdgeInsets.only(bottom: 10),
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(16),
          border: isRejected
              ? Border.all(color: _danger.withOpacity(0.45), width: 1.2)
              : status == 'pending'
              ? Border.all(color: _pendingColor.withOpacity(0.35), width: 1.2)
              : null,
          boxShadow: [
            BoxShadow(color: Colors.black.withOpacity(0.04), blurRadius: 14, offset: const Offset(0, 5)),
          ],
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _thumb(photo, name, 50),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(name.isEmpty ? 'Shop' : name,
                            maxLines: 1, overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w800, color: _ink)),
                      ),
                      _statusChip(status),
                    ],
                  ),
                  if (time.isNotEmpty)
                    Text(time, style: const TextStyle(fontSize: 12, color: _muted, fontWeight: FontWeight.w600)),
                  if (isRejected && reason.isNotEmpty) ...[
                    const SizedBox(height: 5),
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Icon(Icons.error_outline_rounded, size: 13, color: _danger),
                        const SizedBox(width: 4),
                        Expanded(
                          child: Text(reason, maxLines: 2, overflow: TextOverflow.ellipsis,
                              style: const TextStyle(fontSize: 12, color: _danger, fontWeight: FontWeight.w600)),
                        ),
                      ],
                    ),
                  ],
                  if (owner.isNotEmpty) ...[
                    const SizedBox(height: 2),
                    Text(owner, maxLines: 1, overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 12.5, color: _muted)),
                  ],
                  if (place.isNotEmpty) ...[
                    const SizedBox(height: 4),
                    Row(
                      children: [
                        const Icon(Icons.location_on_outlined, size: 13, color: _muted),
                        const SizedBox(width: 3),
                        Expanded(
                          child: Text(place, maxLines: 1, overflow: TextOverflow.ellipsis,
                              style: const TextStyle(fontSize: 12.5, color: _muted)),
                        ),
                      ],
                    ),
                  ],
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      if (!_mine) ...[
                        const Icon(Icons.person_outline, size: 13, color: _muted),
                        const SizedBox(width: 4),
                        Flexible(
                          child: Text(
                            empId == _myEmpId ? 'You' : (empName.isNotEmpty ? empName : empId),
                            maxLines: 1, overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontSize: 12, color: _muted, fontWeight: FontWeight.w600),
                          ),
                        ),
                        const SizedBox(width: 10),
                      ],
                      if (type.isNotEmpty)
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                          decoration: BoxDecoration(
                            color: _brand.withOpacity(0.10),
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: Text(type,
                              style: const TextStyle(fontSize: 10.5, fontWeight: FontWeight.w700, color: _brandDark)),
                        ),
                      if (hasGps) ...[
                        const SizedBox(width: 8),
                        const Icon(Icons.my_location, size: 12, color: _brandDark),
                        const SizedBox(width: 3),
                        const Text('GPS', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: _brandDark)),
                      ],
                      const Spacer(),
                      Icon(Icons.chevron_right_rounded, size: 18, color: _muted.withOpacity(0.5)),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _statusChip(String status) {
    final IconData icon;
    final Color c;
    final String label;
    if (status == 'rejected') {
      icon = Icons.block_rounded; c = _danger; label = 'Rejected';
    } else if (status == 'pending') {
      icon = Icons.cloud_upload_outlined; c = _pendingColor; label = 'Not synced';
    } else {
      icon = Icons.cloud_done_rounded; c = _syncedColor; label = 'Synced';
    }
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: c.withOpacity(0.10),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 12, color: c),
          const SizedBox(width: 4),
          Text(label, style: TextStyle(fontSize: 10.5, fontWeight: FontWeight.w800, color: c)),
        ],
      ),
    );
  }

  Future<void> _removeRejected(Map<String, dynamic> s) async {
    final id = s['_local_id'];
    if (id is! int) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
        title: const Text('Remove rejected record?',
            style: TextStyle(fontWeight: FontWeight.w800, fontSize: 17)),
        content: const Text('This record was not saved on the server. Removing it only clears it from this device.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: _danger),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Remove'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    await OfflineSync.instance.removeLocalAddShop(id);
    await _loadLocal();
  }

  Widget _thumb(String b64, String name, double size) {
    final fallback = Container(
      width: size, height: size,
      decoration: BoxDecoration(color: _brand.withOpacity(0.10), borderRadius: BorderRadius.circular(13)),
      alignment: Alignment.center,
      child: Text(_initials(name),
          style: const TextStyle(color: _brand, fontWeight: FontWeight.w800, fontSize: 16)),
    );
    if (b64.isEmpty) return fallback;
    try {
      return ClipRRect(
        borderRadius: BorderRadius.circular(13),
        child: Image.memory(base64Decode(b64), width: size, height: size, fit: BoxFit.cover,
            errorBuilder: (_, __, ___) => fallback),
      );
    } catch (_) {
      return fallback;
    }
  }

  // ── Company code dialog ───────────────────────────────────────────────────
  Future<void> _changeCompany() async {
    final ctrl = TextEditingController(text: _company);
    final code = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
        title: const Text('Company Code', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 17)),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          textCapitalization: TextCapitalization.characters,
          decoration: InputDecoration(
            hintText: 'e.g. $_myCompany',
            prefixIcon: const Icon(Icons.business_rounded, color: _brand, size: 20),
            border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
            focusedBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(12),
              borderSide: const BorderSide(color: _brand, width: 1.8),
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, _myCompany),
            child: const Text('My company', style: TextStyle(color: _muted, fontWeight: FontWeight.w700)),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: _brand),
            onPressed: () => Navigator.pop(ctx, ctrl.text.trim()),
            child: const Text('Apply'),
          ),
        ],
      ),
    );
    ctrl.dispose();
    if (code != null && code.isNotEmpty && code != _company && mounted) {
      setState(() => _company = code);
      _fetch();
    }
  }

  // ── Details ───────────────────────────────────────────────────────────────
  void _openDetails(Map<String, dynamic> s) {
    final dt = _dateOf(s);
    final photo1 = _v(s, 'shop_photo');
    final photo2 = _v(s, 'shopkeeper_photo');
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(22))),
      builder: (ctx) => ConstrainedBox(
        constraints: BoxConstraints(maxHeight: MediaQuery.of(ctx).size.height * 0.88),
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 10, 20, 24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Center(
                child: Container(
                  width: 42, height: 4,
                  decoration: BoxDecoration(color: _divider, borderRadius: BorderRadius.circular(2)),
                ),
              ),
              const SizedBox(height: 16),
              if (_v(s, '_status').isNotEmpty) ...[
                _statusBanner(_v(s, '_status'), _v(s, '_reason'), reported: _v(s, '_reported') == 'Y'),
                const SizedBox(height: 14),
              ],
              Row(
                children: [
                  _thumb(photo1, _v(s, 'shop_name'), 56),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(_v(s, 'shop_name').isEmpty ? 'Shop' : _v(s, 'shop_name'),
                            style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800, color: _ink)),
                        const SizedBox(height: 2),
                        Text(
                          [
                            _dayLabel(dt),
                            if (_timeOf(s, dt).isNotEmpty) _timeOf(s, dt),
                          ].join('  •  '),
                          style: const TextStyle(fontSize: 12.5, color: _muted),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 18),
              if (photo1.isNotEmpty || photo2.isNotEmpty) ...[
                Row(
                  children: [
                    Expanded(child: _bigPhoto(photo1, 'Shop')),
                    const SizedBox(width: 10),
                    Expanded(child: _bigPhoto(photo2, 'Shopkeeper')),
                  ],
                ),
                const SizedBox(height: 18),
              ],
              _row(Icons.tag_rounded, 'Shop ID', _v(s, 'shop_id')),
              _row(Icons.category_outlined, 'Type', _v(s, 'shop_type')),
              _row(Icons.person_outline, 'Owner', _v(s, 'owner_name')),
              _row(Icons.phone_outlined, 'Contact', _v(s, 'contact_number')),
              _row(Icons.chat_outlined, 'WhatsApp', _v(s, 'whatsapp_number')),
              _row(Icons.badge_outlined, 'CNIC', _v(s, 'cnic')),
              _row(Icons.cake_outlined, 'DOB', _v(s, 'date_of_birth')),
              _row(Icons.location_city_outlined, 'City', _v(s, 'city')),
              _row(Icons.map_outlined, 'Area', _v(s, 'area')),
              _row(Icons.location_on_outlined, 'Address', _v(s, 'address')),
              _row(Icons.my_location, 'GPS',
                  _v(s, 'latitude').isEmpty ? '' : '${_v(s, 'latitude')}, ${_v(s, 'longitude')}'),
              _row(Icons.person_pin_circle_outlined, 'Added by',
                  _v(s, 'emp_name').isEmpty ? _v(s, 'emp_id') : '${_v(s, 'emp_name')} (${_v(s, 'emp_id')})'),
              _row(Icons.business_rounded, 'Company', _v(s, 'company_code')),
              if (_v(s, 'notes').isNotEmpty) ...[
                const SizedBox(height: 8),
                const Text('NOTES',
                    style: TextStyle(fontSize: 11, fontWeight: FontWeight.w800, color: _muted, letterSpacing: 1.4)),
                const SizedBox(height: 8),
                Text(_v(s, 'notes'), style: const TextStyle(fontSize: 14, color: _ink, height: 1.4)),
              ],
              if (_v(s, '_status') == 'rejected') ...[
                const SizedBox(height: 18),
                SizedBox(
                  width: double.infinity,
                  height: 48,
                  child: OutlinedButton.icon(
                    onPressed: () {
                      Navigator.pop(ctx);
                      _removeRejected(s);
                    },
                    style: OutlinedButton.styleFrom(
                      foregroundColor: _danger,
                      side: const BorderSide(color: _danger, width: 1.3),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(13)),
                    ),
                    icon: const Icon(Icons.delete_outline_rounded, size: 19),
                    label: const Text('Remove from device', style: TextStyle(fontWeight: FontWeight.w700)),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _statusBanner(String status, String reason, {bool reported = false}) {
    final rejected = status == 'rejected';
    final c = rejected ? _danger : _pendingColor;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: c.withOpacity(0.08),
        borderRadius: BorderRadius.circular(13),
        border: Border.all(color: c.withOpacity(0.35)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(rejected ? Icons.block_rounded : Icons.cloud_upload_outlined, size: 18, color: c),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  rejected ? 'Rejected — not saved on server' : 'Not synced — saved on this device',
                  style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w800, color: c),
                ),
              ),
            ],
          ),
          if (rejected && reason.isNotEmpty) ...[
            const SizedBox(height: 6),
            Text(reason, style: const TextStyle(fontSize: 13, color: _ink, height: 1.35)),
          ],
          if (rejected) ...[
            const SizedBox(height: 6),
            Row(
              children: [
                Icon(reported ? Icons.check_circle_rounded : Icons.schedule_rounded,
                    size: 14, color: reported ? _syncedColor : _muted),
                const SizedBox(width: 5),
                Text(reported ? 'Reported to server' : 'Will be reported to server on next sync',
                    style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700,
                        color: reported ? _syncedColor : _muted)),
              ],
            ),
          ],
          if (!rejected) ...[
            const SizedBox(height: 4),
            const Text('It will upload automatically when internet is available.',
                style: TextStyle(fontSize: 12.5, color: _muted)),
          ],
        ],
      ),
    );
  }

  Widget _bigPhoto(String b64, String label) {
    Widget inner;
    if (b64.isEmpty) {
      inner = const Center(child: Icon(Icons.image_not_supported_outlined, color: _muted, size: 26));
    } else {
      try {
        inner = Image.memory(base64Decode(b64), fit: BoxFit.cover);
      } catch (_) {
        inner = const Center(child: Icon(Icons.broken_image_outlined, color: _muted, size: 26));
      }
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        ClipRRect(
          borderRadius: BorderRadius.circular(14),
          child: Container(height: 130, width: double.infinity, color: const Color(0xFFF8FAFB), child: inner),
        ),
        const SizedBox(height: 5),
        Text(label, style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: _muted)),
      ],
    );
  }

  Widget _row(IconData icon, String label, String value) {
    final v = value.trim().isEmpty ? '—' : value.trim();
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, color: _brand, size: 18),
          const SizedBox(width: 12),
          SizedBox(
            width: 84,
            child: Text(label, style: const TextStyle(fontSize: 13, color: _muted, fontWeight: FontWeight.w600)),
          ),
          Expanded(
            child: Text(v, style: const TextStyle(fontSize: 14, color: _ink, fontWeight: FontWeight.w600)),
          ),
        ],
      ),
    );
  }
}
