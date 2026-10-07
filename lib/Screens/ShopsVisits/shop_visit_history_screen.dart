import 'dart:convert';

import 'package:flutter/material.dart';
import '../../ui/app_ui.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import '../../AppColors.dart';
import '../../constants.dart';
import '../../Database/db_helper.dart';
import '../../Services/offline_sync_service.dart';

// ═══════════════════════════════════════════════════════════════════════════
// shop_visit_history_screen.dart
//
// Clean, read-only history of visits logged through Shop Visit.
//   • Toggle:  My visits | All employees
//   • Search:  shop / owner / contact / remarks
//   • Grouped by date (Today, Yesterday, dd Mon yyyy)
//   • Company code changeable from the small icon in the header
//
// GET: gpsshopvisitget/get/:emp_id/:company_code  (logged-in employee only,
// so this screen shows My visits | Rejected).
// GET: gps_stock_get/get?emp_id=&company_code=  (stock posted with visits).
//   • Toggle:  With stock | Without stock (visits split by linked stock)
//   • A visit is linked to its stock by shop + time (±3 min), since the visit
//     table has no visit_uuid.
//
// Open with:
//   Navigator.push(context,
//     MaterialPageRoute(builder: (_) => const ShopVisitHistoryScreen()));
// ═══════════════════════════════════════════════════════════════════════════

class ShopVisitHistoryScreen extends StatefulWidget {
  const ShopVisitHistoryScreen({super.key});

  @override
  State<ShopVisitHistoryScreen> createState() => _ShopVisitHistoryScreenState();
}

class _ShopVisitHistoryScreenState extends State<ShopVisitHistoryScreen> {
  static const _brand     = AppColors.cyan;
  static const _brandDark = AppColors.primaryDark;
  static const _ink       = AppColors.textPrimary;
  static const _muted     = AppColors.textSecondary;
  static const _divider   = AppColors.divider;
  static const _danger    = AppColors.error;
  static const _syncedColor  = Color(0xFF0B6B57);
  static const _pendingColor = Color(0xFFB45309);

  static const String _cacheKey = 'gps_visit_history_v1';

  static String _visitsGetUrl(String empId, String companyCode) =>
      'http://oracle.metaxperts.net/ords/gps_workforce/gpsshopvisitget/get/'
          '${Uri.encodeComponent(empId)}/${Uri.encodeComponent(companyCode)}';

  // Per employee + company, so another login on this phone never sees it.
  String get _stockCacheKey => 'gps_visit_stock_history_v2_${_myEmpId}_$_myCompany';

  static String _stockGetUrl(String empId, String companyCode) =>
      'http://oracle.metaxperts.net/ords/gps_workforce/gps_stock_get/get'
          '?emp_id=${Uri.encodeQueryComponent(empId)}'
          '&company_code=${Uri.encodeQueryComponent(companyCode)}';

  // Stock entries (grouped per visit) from the server and the offline queue.
  List<_StockVisit> _stockVisits = [];
  List<_StockVisit> _localStock = [];
  bool _withStock = true; // With stock | Without stock toggle

  String _myEmpId = '';
  String _myCompany = '';
  String _company = '';

  List<Map<String, dynamic>> _all = [];
  bool _loading = true;
  String? _error;
  bool _fromCache = false;

  // Local offline queue rows (pending / rejected) from OfflineSync.
  List<Map<String, dynamic>> _local = [];

  // 0 = My visits, 2 = Rejected (local only)
  int _tab = 0;
  bool get _mine => _tab == 0;
  final _searchCtrl = TextEditingController();

  // Date filter: 'Today' | 'Yesterday' | '7 days' | '30 days' | 'All'
  static const _ranges = ['Today', 'Yesterday', '7 days', '30 days', 'All'];
  String _range = 'All';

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
    final rows = await OfflineSync.instance.localShopVisits();
    final stockRows = await OfflineSync.instance.localVisitStocks();
    if (!mounted) return;
    setState(() {
      _local = rows;
      _localStock = [
        for (final r in stockRows)
          _StockVisit.fromPayload(
            Map<String, dynamic>.from(r['payload'] as Map? ?? {}),
            status: (r['status'] ?? 'pending').toString(),
            reason: (r['reason'] ?? '').toString(),
          ),
      ];
    });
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
    for (final c in ['created_at', 'visit_date', 'visit_datetime', 'created_date', 'date']) {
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
    final t = _v(s, 'visit_time').isNotEmpty ? _v(s, 'visit_time') : _v(s, 'created_time');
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
    if (code.isEmpty || _myEmpId.isEmpty) {
      setState(() { _loading = false; _error = 'Employee / company code not found.'; });
      return;
    }
    setState(() { _loading = true; _error = null; _fromCache = false; });

    final prefs = await SharedPreferences.getInstance();
    var rows = <Map<String, dynamic>>[];
    try {
      String? next = _visitsGetUrl(_myEmpId, code);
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

    final stock = await _fetchStock(code, prefs);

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
      _stockVisits = stock;
      _loading = false;
      _fromCache = cache;
      _error = (rows.isEmpty && !cache && _local.isEmpty)
          ? 'No visits found for "$code".'
          : null;
    });
  }

  Future<List<_StockVisit>> _fetchStock(
      String code, SharedPreferences prefs) async {
    var rows = <Map<String, dynamic>>[];
    var ok = false;
    try {
      final res = await http
          .get(Uri.parse(_stockGetUrl(_myEmpId, code)),
          headers: {'Content-Type': 'application/json'})
          .timeout(const Duration(seconds: 20));
      if (res.statusCode == 200) {
        rows = _rowsOf(jsonDecode(res.body));
        ok = true;
        if (code == _myCompany) {
          await prefs.setString(_stockCacheKey, jsonEncode(rows));
        }
      }
    } catch (_) {}
    if (!ok && code == _myCompany) {
      final raw = prefs.getString(_stockCacheKey);
      if (raw != null && raw.isNotEmpty) {
        try { rows = _rowsOf(jsonDecode(raw)); } catch (_) {}
      }
    }
    return _StockVisit.fromRows(rows);
  }

  // ── Visit ↔ stock link ────────────────────────────────────────────────────
  // Wall-clock time without timezone (server dates come back with a 'Z').
  static DateTime _naive(DateTime d) =>
      DateTime(d.year, d.month, d.day, d.hour, d.minute, d.second);

  List<_StockVisit> get _allStock => [
        ..._localStock.where((sv) => sv.status != 'rejected'),
        ..._stockVisits,
      ];

  /// True when the visit belongs to the selected tab (With / Without stock).
  bool _inStockTab(Map<String, dynamic> s) =>
      (_stockFor(s) != null) == _withStock;

  /// Stock posted with this visit: same visit_uuid if present, otherwise the
  /// same shop within ±3 minutes (closest wins).
  _StockVisit? _stockFor(Map<String, dynamic> visit) {
    final uuid = _v(visit, 'visit_uuid');
    if (uuid.isNotEmpty) {
      for (final sv in _allStock) {
        if (sv.uuid == uuid) return sv;
      }
    }
    final shopId = _v(visit, 'shop_id');
    final d = _dateOf(visit);
    if (shopId.isEmpty || d == null) return null;
    final t = _naive(d);
    _StockVisit? best;
    var bestDiff = const Duration(minutes: 3);
    for (final sv in _allStock) {
      if (sv.shopId != shopId || sv.date == null) continue;
      final diff = sv.date!.difference(t).abs();
      if (diff <= bestDiff) {
        best = sv;
        bestDiff = diff;
      }
    }
    return best;
  }

  /// Local pending/rejected records for the currently selected company.
  List<Map<String, dynamic>> get _localFiltered {
    final q = _searchCtrl.text.trim().toLowerCase();
    final code = _company.trim().toLowerCase();
    return _local.map(_asRecord).where((s) {
      final rejected = _v(s, '_status') == 'rejected';
      if (_tab == 2 ? !rejected : rejected) return false;
      if (_v(s, 'company_code').toLowerCase() != code) return false;
      if (!_inStockTab(s)) return false;
      if (!_inRange(_dateOf(s), _range)) return false;
      if (q.isEmpty) return true;
      return _matches(s, q);
    }).toList();
  }

  bool _matches(Map<String, dynamic> s, String q) {
    return _v(s, 'shop_name').toLowerCase().contains(q) ||
        _v(s, 'owner_name').toLowerCase().contains(q) ||
        _v(s, 'contact_number').toLowerCase().contains(q) ||
        _v(s, 'remarks').toLowerCase().contains(q) ||
        _v(s, 'emp_name').toLowerCase().contains(q) ||
        (_stockFor(s)?.items.any((i) =>
                i.name.toLowerCase().contains(q) ||
                i.code.toLowerCase().contains(q)) ??
            false);
  }

  /// Records for the current tab (With / Without stock), ignoring search and
  /// date range (for counts).
  List<Map<String, dynamic>> get _base => _baseAll.where(_inStockTab).toList();

  /// All records of both stock tabs.
  List<Map<String, dynamic>> get _baseAll {
    final me = _myEmpId.toLowerCase();
    final code = _company.trim().toLowerCase();
    final server = _tab == 2
        ? const <Map<String, dynamic>>[]
        : _all.where((s) => !_mine || _v(s, 'emp_id').toLowerCase() == me);
    final local = _local.map(_asRecord).where((s) {
      final rejected = _v(s, '_status') == 'rejected';
      if (_tab == 2 ? !rejected : rejected) return false;
      return _v(s, 'company_code').toLowerCase() == code;
    });
    return [...local, ...server];
  }

  int _countFor(String range) =>
      _base.where((s) => _inRange(_dateOf(s), range)).length;

  List<Map<String, dynamic>> get _filtered {
    if (_tab == 2) return const [];
    final q = _searchCtrl.text.trim().toLowerCase();
    final me = _myEmpId.toLowerCase();
    return _all.where((s) {
      if (_mine && _v(s, 'emp_id').toLowerCase() != me) return false;
      if (!_inStockTab(s)) return false;
      if (!_inRange(_dateOf(s), _range)) return false;
      if (q.isEmpty) return true;
      return _matches(s, q);
    }).toList();
  }

  // ── UI ────────────────────────────────────────────────────────────────────
  @override
  Widget build(BuildContext context) {
    final list = _filtered;
    final local = _localFiltered;
    final count = list.length + local.length;
    final kind = _withStock ? 'with stock' : 'without stock';
    return Scaffold(
      backgroundColor: AppColors.surface,
      body: Column(
        children: [
          _topArea(count),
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
                  ? _empty(_withStock ? Icons.inventory_2_outlined : Icons.route_outlined,
                  _range == 'All' ? 'No visits $kind yet.' : 'No visits $kind ${_range == 'Today' || _range == 'Yesterday' ? _range.toLowerCase() : 'in the last $_range'}.')
                  : _groupedList(list, local),
            ),
          ),
        ],
      ),
    );
  }

  // Gradient header with back, title, company icon, segmented toggle, search.
  Widget _topArea(int count) {
    return Column(
      children: [
        AppBanner(
          eyebrow: 'Shops',
          title: 'Visit history',
          subtitle: _loading
              ? 'Loading…'
              : '$count visit${count == 1 ? '' : 's'} ${_withStock ? 'with' : 'without'} stock  •  $_company',
          leading: BannerBackButton(onTap: () => Navigator.maybePop(context)),
          action: Row(mainAxisSize: MainAxisSize.min, children: [
            BannerIconButton(icon: Icons.business_rounded, tooltip: 'Company', onTap: _changeCompany),
            const SizedBox(width: 8),
            BannerIconButton(icon: Icons.refresh_rounded, tooltip: 'Refresh', onTap: _loading ? null : _refresh),
          ]),
        ),
        Transform.translate(
          offset: const Offset(0, -36),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Column(children: [
              Container(
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(color: AppColors.divider),
                  boxShadow: AppUi.liftShadow,
                ),
                child: _search(),
              ),
              const SizedBox(height: 10),
              _viewToggle(),
            ]),
          ),
        ),
      ],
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
            _stat('Total', total, Icons.route_rounded, _ink),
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


  Widget _segmented() {
    // Single mode (My visits) — kept as a static label pill.
    return Container(
      height: 42,
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: Colors.white.withOpacity(0.16),
        borderRadius: BorderRadius.circular(13),
      ),
      child: Row(
        children: [
          _seg('My visits', Icons.person_rounded, _tab == 0, () => setState(() => _tab = 0)),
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

  // With stock | Without stock
  Widget _viewToggle() {
    Widget seg(String label, IconData icon, bool on, int n, VoidCallback onTap) {
      return Expanded(
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 180),
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: on ? _brand : Colors.transparent,
              borderRadius: BorderRadius.circular(10),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(icon, size: 16, color: on ? Colors.white : _muted),
                const SizedBox(width: 6),
                Text(label,
                    style: TextStyle(
                        fontSize: 13,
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
        ),
      );
    }

    final all = _baseAll;
    final withStock = all.where((s) => _stockFor(s) != null).length;
    final withoutStock = all.length - withStock;
    return Container(
      height: 46,
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: _divider),
        boxShadow: [
          BoxShadow(color: Colors.black.withOpacity(0.04), blurRadius: 12, offset: const Offset(0, 4)),
        ],
      ),
      child: Row(
        children: [
          seg('With stock', Icons.inventory_2_outlined, _withStock, withStock,
                  () => setState(() => _withStock = true)),
          seg('Without stock', Icons.storefront_outlined, !_withStock, withoutStock,
                  () => setState(() => _withStock = false)),
        ],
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
          hintText: _withStock ? 'Search shop, owner, product…' : 'Search shop, owner, remarks…',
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
        color: const Color(0xFFFDEBCF),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: const Color(0xFFFCD34D)),
      ),
      child: const Row(
        children: [
          Icon(Icons.wifi_off_rounded, size: 16, color: Color(0xFFB45309)),
          SizedBox(width: 8),
          Text('Offline — showing last saved list',
              style: TextStyle(fontSize: 12.5, color: Color(0xFFB45309), fontWeight: FontWeight.w600)),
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
    final remarks = _v(s, 'remarks');
    final empName = _v(s, 'emp_name');
    final empId = _v(s, 'emp_id');
    final time = _timeOf(s, _dateOf(s));
    final hasGps = _v(s, 'latitude').isNotEmpty;
    final photo = _v(s, 'visit_photo');
    final status = _v(s, '_status'); // '' = server record (synced)
    final reason = _v(s, '_reason');
    final isRejected = status == 'rejected';
    final stock = _stockFor(s);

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
                  if (remarks.isNotEmpty) ...[
                    const SizedBox(height: 6),
                    Text(remarks, maxLines: 2, overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 13, color: _ink, height: 1.3)),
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
                      if (hasGps) ...[
                        const Icon(Icons.my_location, size: 12, color: _brandDark),
                        const SizedBox(width: 3),
                        const Text('GPS', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: _brandDark)),
                      ],
                      if (stock != null) ...[
                        if (hasGps) const SizedBox(width: 8),
                        _stockBadge(stock),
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
    await OfflineSync.instance.removeLocalShopVisit(id);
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

  // ── Stock (Stock tab + visit details) ─────────────────────────────────────
  Widget _stockBadge(_StockVisit sv) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
      decoration: BoxDecoration(
        color: AppColors.tealSurface,
        borderRadius: BorderRadius.circular(7),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(Icons.inventory_2_outlined, size: 12, color: _brandDark),
          const SizedBox(width: 4),
          Text('Stock · ${sv.items.length} item${sv.items.length == 1 ? '' : 's'}',
              style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w800, color: _brandDark)),
        ],
      ),
    );
  }

  Widget _stockSectionTitle(_StockVisit sv) {
    return Row(
      children: [
        const Text('STOCK',
            style: TextStyle(fontSize: 11, fontWeight: FontWeight.w800, color: _muted, letterSpacing: 1.4)),
        const SizedBox(width: 8),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
          decoration: BoxDecoration(
            color: _brand.withOpacity(0.10),
            borderRadius: BorderRadius.circular(8),
          ),
          child: Text('${sv.items.length}',
              style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w800, color: _brandDark)),
        ),
      ],
    );
  }

  Widget _stockTable(_StockVisit sv) {
    const head = TextStyle(fontSize: 10.5, fontWeight: FontWeight.w800, color: _muted, letterSpacing: 1.1);
    return Container(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(13),
        border: Border.all(color: _divider),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        children: [
          Container(
            color: const Color(0xFFF4F6F5),
            padding: const EdgeInsets.fromLTRB(12, 9, 12, 9),
            child: const Row(
              children: [
                Expanded(child: Text('PRODUCT', style: head)),
                Text('QTY', style: head),
              ],
            ),
          ),
          for (final i in sv.items) ...[
            const Divider(height: 1, color: _divider),
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(i.name,
                            style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600, color: _ink)),
                        if (i.code.isNotEmpty)
                          Text(i.code, style: const TextStyle(fontSize: 11.5, color: _muted)),
                      ],
                    ),
                  ),
                  const SizedBox(width: 10),
                  Text.rich(
                    TextSpan(
                      text: '${i.qty}',
                      children: [
                        if (i.uom.isNotEmpty)
                          TextSpan(
                            text: ' ${i.uom}',
                            style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: _muted),
                          ),
                      ],
                    ),
                    style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w800, color: _ink),
                  ),
                ],
              ),
            ),
          ],
          Container(
            color: AppColors.tealSurface,
            padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
            child: Row(
              children: [
                Expanded(
                  child: Text('${sv.items.length} product${sv.items.length == 1 ? '' : 's'}',
                      style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: _brandDark)),
                ),
                Text('Total qty ${sv.totalQty}',
                    style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w800, color: _brandDark)),
              ],
            ),
          ),
        ],
      ),
    );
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
    final photo1 = _v(s, 'visit_photo');
    final photo2 = _v(s, 'visit_photo2');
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
                    Expanded(child: _bigPhoto(photo2, 'Selfie')),
                  ],
                ),
                const SizedBox(height: 18),
              ],
              _row(Icons.person_outline, 'Owner', _v(s, 'owner_name')),
              _row(Icons.phone_outlined, 'Contact', _v(s, 'contact_number')),
              _row(Icons.my_location, 'GPS',
                  _v(s, 'latitude').isEmpty ? '' : '${_v(s, 'latitude')}, ${_v(s, 'longitude')}'),
              _row(Icons.person_pin_circle_outlined, 'Visited by',
                  _v(s, 'emp_name').isEmpty ? _v(s, 'emp_id') : '${_v(s, 'emp_name')} (${_v(s, 'emp_id')})'),
              _row(Icons.business_rounded, 'Company', _v(s, 'company_code')),
              if (_v(s, 'remarks').isNotEmpty) ...[
                const SizedBox(height: 8),
                const Text('REMARKS',
                    style: TextStyle(fontSize: 11, fontWeight: FontWeight.w800, color: _muted, letterSpacing: 1.4)),
                const SizedBox(height: 8),
                Text(_v(s, 'remarks'), style: const TextStyle(fontSize: 14, color: _ink, height: 1.4)),
              ],
              if (_stockFor(s) case final sv?) ...[
                const SizedBox(height: 18),
                _stockSectionTitle(sv),
                const SizedBox(height: 8),
                _stockTable(sv),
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
          child: Container(height: 130, width: double.infinity, color: const Color(0xFFF4F6F5), child: inner),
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

// ── Stock entry (all products posted with one visit) ─────────────────────────
class _StockItem {
  final String name;
  final String code;
  final String uom;
  final int qty;
  const _StockItem({required this.name, required this.code, required this.uom, required this.qty});
}

class _StockVisit {
  final String uuid;
  final String shopId;
  final String shopName;
  final String empId;
  final String empName;
  final String companyCode;
  final String lat;
  final String lng;
  final DateTime? date; // wall-clock visit time
  final List<_StockItem> items;
  final String status; // '' = synced, 'pending', 'rejected'
  final String reason;

  _StockVisit({
    required this.uuid,
    required this.shopId,
    required this.shopName,
    required this.empId,
    required this.empName,
    required this.companyCode,
    required this.lat,
    required this.lng,
    required this.date,
    required this.items,
    this.status = '',
    this.reason = '',
  });

  int get totalQty => items.fold(0, (sum, i) => sum + i.qty);

  String get timeLabel {
    final d = date;
    if (d == null) return '';
    final h = d.hour % 12 == 0 ? 12 : d.hour % 12;
    return '$h:${d.minute.toString().padLeft(2, '0')} ${d.hour < 12 ? 'AM' : 'PM'}';
  }

  static String _s(Map m, String k) =>
      (m[k] ?? m[k.toUpperCase()] ?? '').toString().trim();

  static int _n(Map m, String k) => num.tryParse(_s(m, k))?.toInt() ?? 0;

  // "2026-10-06 16:23:49" → local wall-clock time.
  static DateTime? _date(String v) {
    final d = DateTime.tryParse(v);
    if (d == null) return null;
    return DateTime(d.year, d.month, d.day, d.hour, d.minute, d.second);
  }

  static _StockItem _item(Map m) => _StockItem(
        name: _s(m, 'product_name').isEmpty ? 'Product ${_s(m, 'product_id')}' : _s(m, 'product_name'),
        code: _s(m, 'product_code'),
        uom: _s(m, 'uom'),
        qty: _n(m, 'qty'),
      );

  /// Server rows (one per product) → one entry per visit_uuid, newest first.
  static List<_StockVisit> fromRows(List<Map<String, dynamic>> rows) {
    final groups = <String, List<Map<String, dynamic>>>{};
    for (final r in rows) {
      final key = _s(r, 'visit_uuid').isNotEmpty
          ? _s(r, 'visit_uuid')
          : '${_s(r, 'shop_id')}|${_s(r, 'visit_date')}';
      groups.putIfAbsent(key, () => []).add(r);
    }
    final list = groups.entries.map((g) {
      final f = g.value.first;
      return _StockVisit(
        uuid: _s(f, 'visit_uuid'),
        shopId: _s(f, 'shop_id'),
        shopName: _s(f, 'shop_name'),
        empId: _s(f, 'emp_id'),
        empName: _s(f, 'emp_name'),
        companyCode: _s(f, 'company_code'),
        lat: _s(f, 'latitude'),
        lng: _s(f, 'longitude'),
        date: _date(_s(f, 'visit_date')),
        items: g.value.map(_item).toList(),
      );
    }).toList();
    list.sort((a, b) {
      if (a.date == null && b.date == null) return 0;
      if (a.date == null) return 1;
      if (b.date == null) return -1;
      return b.date!.compareTo(a.date!);
    });
    return list;
  }

  /// Offline-queue payload (the body sent to GPS_SHOP_VISIT_STOCK/post).
  factory _StockVisit.fromPayload(Map<String, dynamic> p,
      {String status = 'pending', String reason = ''}) {
    final items = (p['items'] is List ? p['items'] as List : const [])
        .whereType<Map>()
        .map(_item)
        .toList();
    return _StockVisit(
      uuid: _s(p, 'visit_uuid'),
      shopId: _s(p, 'shop_id'),
      shopName: _s(p, 'shop_name'),
      empId: _s(p, 'emp_id'),
      empName: _s(p, 'emp_name'),
      companyCode: _s(p, 'company_code'),
      lat: _s(p, 'latitude'),
      lng: _s(p, 'longitude'),
      date: _date(_s(p, 'visit_date')),
      items: items,
      status: status,
      reason: reason,
    );
  }
}
