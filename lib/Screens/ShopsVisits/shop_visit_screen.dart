import 'dart:convert';

import 'package:flutter/material.dart';
import '../../ui/app_ui.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
import 'package:http/http.dart' as http;
import 'package:geolocator/geolocator.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../Services/offline_sync_service.dart';
import '../HomeScreenComponents/app_bottom_navbar.dart';
import '../HomeScreenComponents/navbar.dart';
import '../HomeScreenComponents/sidebar_drawer.dart';

import '../../AppColors.dart';
import '../../constants.dart';
import '../../Database/db_helper.dart';
import 'shop_visit_history_screen.dart';
import 'stock_count_screen.dart';


// ═══════════════════════════════════════════════════════════════════════════
// shop_visit_screen.dart
//
// Shown only when the company's SHOP_VISIT flag is 'Y'.
//
// Loads the company's shops from the GET endpoint (same as Add Shop table),
// lets the user pick a shop, shows the selected shop's details (owner, contact,
// etc.), captures GPS location, and logs the visit (session list).
// ═══════════════════════════════════════════════════════════════════════════

class ShopVisitScreen extends StatefulWidget {
  final int currentIndex;
  final int chatBadgeCount;
  final ValueChanged<int> onNavTap;

  const ShopVisitScreen({
    super.key,
    required this.currentIndex,
    required this.chatBadgeCount,
    required this.onNavTap,
  });

  @override
  State<ShopVisitScreen> createState() => _ShopVisitScreenState();
}

class _ShopVisitScreenState extends State<ShopVisitScreen>
    with WidgetsBindingObserver {
  // ── Theme (mapped to AppColors — same palette as actions_screen) ───────────
  static const _brand     = AppColors.cyan;
  static const _brandDark = AppColors.primaryDark;
  static const _ink       = AppColors.textPrimary;
  static const _muted     = AppColors.textSecondary;
  static const _fieldFill = Color(0xFFF4F6F5);
  static const _divider   = AppColors.divider;
  static const _danger    = AppColors.error;

  // GET endpoint for shops (filtered by company-code and emp_id).
  static String _shopsGetUrl(String companyCode, String empId) =>
      'http://oracle.metaxperts.net/ords/gps_workforce/gpsaddshop/shops'
          '?company_code=${Uri.encodeQueryComponent(companyCode)}'
          '&emp_id=${Uri.encodeQueryComponent(empId)}';

  // GET endpoint for the stock assigned to the employee.
  static String _productStockGetUrl(String empId, String companyCode) =>
      'http://oracle.metaxperts.net/ords/gps_workforce/product_stock/get'
          '?emp_id=${Uri.encodeQueryComponent(empId)}'
          '&company_code=${Uri.encodeQueryComponent(companyCode)}';

  // POST endpoint for GPS_SHOP_VISIT_STOCK (trailing slash is required).
  static const String _stockPostUrl =
      'http://oracle.metaxperts.net/ords/gps_workforce/GPS_SHOP_VISIT_STOCK/post/';

  // ⚠️ SET THIS to your ORDS POST endpoint for the GPS_SHOP_VISIT table.
  static const String _visitPostUrl =
      'http://oracle.metaxperts.net/ords/gps_workforce/gpsshopvisit/post';

  final GlobalKey<ScaffoldState> _scaffoldKey = GlobalKey<ScaffoldState>();
  final _remarksCtrl = TextEditingController();

  String _empId = '';
  String _empName = '';
  String _companyCode = '';

  // Shops loaded from API
  List<Map<String, dynamic>> _shops = [];
  bool _loadingShops = false;
  String? _shopsError;
  String? _selectedShopId;
  Map<String, dynamic>? _selectedShop;

  // GPS
  double? _latitude;
  double? _longitude;
  bool _locating = false;

  // Photo (base64)
  final ImagePicker _picker = ImagePicker();
  String? _visitPhotoB64;
  String? _visitPhoto2B64;

  bool _saving = false;

  // Visit type + stock entry (UI only — not sent to the API yet).
  _VisitType _visitType = _VisitType.visitOnly;
  final Map<String, int> _stock = {}; // product id → qty

  // Products assigned to this employee (product_stock GET).
  List<StockProduct> _products = [];
  bool _loadingProducts = false;
  String? _productsError;

  // Session-only log of visits.
  final List<_Visit> _visits = [];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _init();
  }

  // Coming back to the app (e.g. after stock/shops were added on the web)
  // reloads the lists without having to leave this screen.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && _companyCode.isNotEmpty) {
      _refreshAll();
    }
  }

  Future<void> _refreshAll() async {
    OfflineSync.instance.sync(); // upload anything saved offline
    await Future.wait([_fetchShops(), _fetchProducts()]);
  }

  Future<void> _init() async {
    final prefs = await SharedPreferences.getInstance();
    final empId = prefs.getString(prefUserId) ??
        prefs.get('emp_id')?.toString() ??
        '';
    final name = prefs.getString(prefUserName) ?? '';
    final company = prefs.getString(prefCompanyCode) ??
        DBHelper.getCompanyCode() ??
        '';
    if (!mounted) return;
    setState(() {
      _empId = empId;
      _empName = name;
      _companyCode = company;
    });
    _fetchShops();
    _fetchProducts();
    OfflineSync.instance.sync(); // flush any pending offline visits
  }

  String _initials(String name) {
    final parts = name.trim().split(RegExp(r'\s+'));
    if (name.trim().isEmpty) return '?';
    if (parts.length >= 2 && parts[0].isNotEmpty && parts[1].isNotEmpty) {
      return '${parts[0][0]}${parts[1][0]}'.toUpperCase();
    }
    return parts[0][0].toUpperCase();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _remarksCtrl.dispose();
    super.dispose();
  }

  void _snack(String msg, {bool error = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(msg, style: const TextStyle(color: Colors.white)),
        backgroundColor: error ? _danger : _brand,
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        margin: const EdgeInsets.all(16),
        duration: const Duration(seconds: 3),
      ),
    );
  }

  // ── Fetch shops from API ──────────────────────────────────────────────────
  static const String _shopsCacheKey = 'gps_shops_v1';

  // Load cached shops from local storage (works offline).
  Future<void> _loadCachedShops() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_shopsCacheKey);
      if (raw == null || raw.isEmpty) return;
      final decoded = jsonDecode(raw);
      if (decoded is List) {
        final shops = decoded
            .whereType<Map>()
            .map((e) => e.map((k, v) => MapEntry(k.toString(), v)))
            .toList()
            .cast<Map<String, dynamic>>();
        if (!mounted) return;
        setState(() => _shops = shops);
      }
    } catch (_) {/* ignore cache errors */}
  }

  Future<void> _fetchShops() async {
    // 1) Show cached shops first — instant, and available offline.
    await _loadCachedShops();

    if (_companyCode.isEmpty) {
      if (_shops.isEmpty) {
        setState(() => _shopsError = 'Company code not found.');
      }
      return;
    }

    // Only show the spinner if we have nothing to display yet.
    setState(() {
      _loadingShops = _shops.isEmpty;
      _shopsError = null;
    });

    // 2) Refresh from server when possible; keep cache if offline.
    try {
      final res = await http
          .get(Uri.parse(_shopsGetUrl(_companyCode, _empId)),
          headers: {'Content-Type': 'application/json'})
          .timeout(const Duration(seconds: 20));

      if (res.statusCode == 200) {
        final body = jsonDecode(res.body);
        final list = (body is Map && body['data'] is List)
            ? body['data'] as List
            : (body is List ? body : const []);
        final shops = list
            .whereType<Map>()
            .map((e) => e.map((k, v) => MapEntry(k.toString(), v)))
            .toList()
            .cast<Map<String, dynamic>>();

        // Update local cache with the latest.
        final prefs = await SharedPreferences.getInstance();
        await prefs.setString(_shopsCacheKey, jsonEncode(list));

        if (!mounted) return;
        setState(() {
          _shops = shops;
          _loadingShops = false;
          _shopsError = null;
        });
      } else {
        if (!mounted) return;
        setState(() {
          _loadingShops = false;
          if (_shops.isEmpty) {
            _shopsError = 'Failed to load shops (${res.statusCode}).';
          }
        });
      }
    } catch (e) {
      // Offline / network error → keep whatever we loaded from cache.
      if (!mounted) return;
      setState(() {
        _loadingShops = false;
        if (_shops.isEmpty) {
          _shopsError = 'Offline — no saved shops available yet.';
        }
      });
    }
  }

  // ── Fetch assigned stock (products) from API ──────────────────────────────
  // Per employee + company, so another login on this phone never sees it.
  String get _productsCacheKey => 'gps_product_stock_v2_${_empId}_$_companyCode';

  List<Map<String, dynamic>> _rowsOf(dynamic decoded) {
    final list = (decoded is Map && decoded['items'] is List)
        ? decoded['items'] as List
        : (decoded is List ? decoded : const []);
    return list
        .whereType<Map>()
        .map((e) => e.map((k, v) => MapEntry(k.toString(), v)))
        .toList()
        .cast<Map<String, dynamic>>();
  }

  Future<void> _fetchProducts() async {
    // 1) Cached list first — instant, and available offline.
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_productsCacheKey);
      if (raw != null && raw.isNotEmpty && mounted) {
        setState(() => _products = StockProduct.fromRows(_rowsOf(jsonDecode(raw))));
      }
    } catch (_) {/* ignore cache errors */}

    if (_empId.isEmpty || _companyCode.isEmpty) {
      if (_products.isEmpty && mounted) {
        setState(() => _productsError = 'Employee or company not found.');
      }
      return;
    }

    if (!mounted) return;
    setState(() {
      _loadingProducts = _products.isEmpty;
      _productsError = null;
    });

    // 2) Refresh from server when possible; keep cache if offline.
    try {
      final res = await http
          .get(Uri.parse(_productStockGetUrl(_empId, _companyCode)),
          headers: {'Content-Type': 'application/json'})
          .timeout(const Duration(seconds: 20));

      if (res.statusCode == 200) {
        final rows = _rowsOf(jsonDecode(res.body));
        final prefs = await SharedPreferences.getInstance();
        await prefs.setString(_productsCacheKey, jsonEncode(rows));

        if (!mounted) return;
        setState(() {
          _products = StockProduct.fromRows(rows);
          _loadingProducts = false;
        });
      } else {
        if (!mounted) return;
        setState(() {
          _loadingProducts = false;
          if (_products.isEmpty) {
            _productsError = 'Failed to load stock (${res.statusCode}).';
          }
        });
      }
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loadingProducts = false;
        if (_products.isEmpty) {
          _productsError = 'Offline — no saved stock available yet.';
        }
      });
    }
  }

  String _shopName(Map<String, dynamic> s) =>
      (s['shop_name'] ?? s['SHOP_NAME'] ?? 'Shop').toString();

  String _shopIdOf(Map<String, dynamic> s) =>
      (s['id'] ?? s['ID'] ?? _shopName(s)).toString();

  String _val(Map<String, dynamic>? s, String key) {
    if (s == null) return '';
    final v = s[key] ?? s[key.toUpperCase()];
    if (v == null) return '';
    return v.toString();
  }

  // ── GPS ───────────────────────────────────────────────────────────────────
  Future<void> _captureLocation() async {
    setState(() => _locating = true);
    try {
      final serviceOn = await Geolocator.isLocationServiceEnabled();
      if (!serviceOn) {
        _snack('Location services are off. Please enable GPS.', error: true);
        return;
      }
      var perm = await Geolocator.checkPermission();
      if (perm == LocationPermission.denied) {
        perm = await Geolocator.requestPermission();
      }
      if (perm == LocationPermission.denied ||
          perm == LocationPermission.deniedForever) {
        _snack('Location permission denied.', error: true);
        return;
      }
      final pos = await Geolocator.getCurrentPosition();
      if (!mounted) return;
      setState(() {
        _latitude = double.parse(pos.latitude.toStringAsFixed(6));
        _longitude = double.parse(pos.longitude.toStringAsFixed(6));
      });
      _snack('Location captured');
    } catch (e) {
      _snack('Could not get location: $e', error: true);
    } finally {
      if (mounted) setState(() => _locating = false);
    }
  }

  // ── Photo ──────────────────────────────────────────────────────────────────
  Future<void> _pickPhoto({bool second = false}) async {
    final source = await showModalBottomSheet<ImageSource>(
      context: context,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const SizedBox(height: 8),
            Container(
              width: 40,
              height: 4,
              decoration: BoxDecoration(
                color: _divider,
                borderRadius: BorderRadius.circular(2),
              ),
            ),
            ListTile(
              leading: const Icon(Icons.photo_camera_outlined, color: _brand),
              title: const Text('Take Photo'),
              onTap: () => Navigator.pop(ctx, ImageSource.camera),
            ),
            ListTile(
              leading: const Icon(Icons.photo_library_outlined, color: _brand),
              title: const Text('Choose from Gallery'),
              onTap: () => Navigator.pop(ctx, ImageSource.gallery),
            ),
            const SizedBox(height: 6),
          ],
        ),
      ),
    );
    if (source == null) return;

    try {
      final XFile? img = await _picker.pickImage(
        source: source,
        imageQuality: 50,
        maxWidth: 1024,
      );
      if (img == null) return;
      final bytes = await img.readAsBytes();
      final b64 = base64Encode(bytes);
      if (!mounted) return;
      setState(() {
        if (second) {
          _visitPhoto2B64 = b64;
        } else {
          _visitPhotoB64 = b64;
        }
      });
    } catch (e) {
      _snack('Could not pick image: $e', error: true);
    }
  }

  // ── Log visit (POST to GPS_SHOP_VISIT) ─────────────────────────────────────
  Future<void> _logVisit() async {
    if (_selectedShop == null || _selectedShop!.isEmpty) {
      _snack('Please select a shop first.', error: true);
      return;
    }
    // Location is mandatory.
    if (_latitude == null || _longitude == null) {
      _snack('Please capture your location first', error: true);
      return;
    }
    // Remarks is mandatory.
    if (_remarksCtrl.text.trim().isEmpty) {
      _snack('Please enter remarks', error: true);
      return;
    }
    // Stock visit needs at least one product.
    final withStock = _visitType == _VisitType.withStock;
    final stockLines = [
      for (final p in _products)
        if ((_stock[p.id] ?? 0) > 0) MapEntry(p, _stock[p.id]!),
    ];
    if (withStock && stockLines.isEmpty) {
      _snack('Please add stock for at least one product', error: true);
      return;
    }

    FocusScope.of(context).unfocus();
    HapticFeedback.lightImpact();
    setState(() => _saving = true);

    final s = _selectedShop!;
    final body = <String, dynamic>{
      'emp_id': _empId,
      'emp_name': _empName,
      'company_code': _companyCode,
      'shop_id': _val(s, 'id'),
      'shop_name': _val(s, 'shop_name'),
      'owner_name': _val(s, 'owner_name'),
      'contact_number': _val(s, 'contact_number'),
      'latitude': _latitude,
      'longitude': _longitude,
      'remarks': _remarksCtrl.text.trim(),
      'visit_photo': _visitPhotoB64,
      'visit_photo2': _visitPhoto2B64,
    };

    try {
      final result =
      await OfflineSync.instance.submitShopVisit(body, _visitPostUrl);

      // Visit saved (online or queued) → post its stock.
      SyncResult? stockResult;
      if (withStock &&
          (result == SyncResult.online || result == SyncResult.offline)) {
        stockResult = await OfflineSync.instance.submitVisitStock(
          _stockBody(s, stockLines),
          _stockPostUrl,
          queueOnly: result == SyncResult.offline,
        );
      }

      if (!mounted) return;
      if (result == SyncResult.online || result == SyncResult.offline) {
        final visit = _Visit(
          shop: _shopName(s),
          owner: _val(s, 'owner_name'),
          contact: _val(s, 'contact_number'),
          latitude: _latitude,
          longitude: _longitude,
          remarks: _remarksCtrl.text.trim(),
          at: DateTime.now(),
          stockItems: stockResult == SyncResult.failed ? 0 : stockLines.length,
        );
        setState(() {
          _visits.insert(0, visit);
          if (stockResult != SyncResult.failed) _stock.clear();
          _remarksCtrl.clear();
          _latitude = null;
          _longitude = null;
          _visitPhotoB64 = null;
          _visitPhoto2B64 = null;
        });
        if (stockResult == SyncResult.failed) {
          _snack('Visit logged, but stock was rejected by the server. '
              'Please check and submit again.', error: true);
        } else if (result == SyncResult.offline ||
            stockResult == SyncResult.offline) {
          _snack('Saved offline — will sync automatically when online');
        } else {
          _snack(withStock
              ? 'Visit + stock logged for "${visit.shop}"'
              : 'Visit logged for "${visit.shop}"');
        }
      } else {
        _snack('Save failed. Please try again.', error: true);
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  // Body for GPS_SHOP_VISIT_STOCK/post — one request per visit.
  Map<String, dynamic> _stockBody(
      Map<String, dynamic> shop, List<MapEntry<StockProduct, int>> lines) {
    final now = DateTime.now();
    String two(int v) => v.toString().padLeft(2, '0');
    final shopId = _val(shop, 'id');
    return <String, dynamic>{
      // Unique per visit; lets the server ignore repeats from offline retries.
      'visit_uuid': '$_empId-$shopId-${now.millisecondsSinceEpoch}',
      'emp_id': _empId,
      'emp_name': _empName,
      'company_code': _companyCode,
      'shop_id': shopId,
      'shop_name': _val(shop, 'shop_name'),
      'latitude': _latitude,
      'longitude': _longitude,
      'visit_date': '${now.year}-${two(now.month)}-${two(now.day)} '
          '${two(now.hour)}:${two(now.minute)}:${two(now.second)}',
      'items': [
        for (final e in lines)
          {
            'product_id': int.tryParse(e.key.id) ?? e.key.id,
            'product_code': e.key.code,
            'product_name': e.key.name,
            'uom': e.key.uom,
            'qty': e.value,
          },
      ],
    };
  }

  // ── UI ─────────────────────────────────────────────────────────────────────
  @override
  Widget build(BuildContext context) {
    return Scaffold(
      key: _scaffoldKey,
      backgroundColor: AppColors.surface,
      appBar: Navbar(
        title: 'Shop visit',
        eyebrow: 'Shops',
        subtitle: 'Select a shop to log a visit',
        userName: _empName,
        userInitials: _initials(_empName),
        scaffoldKey: _scaffoldKey,
      ),
      drawer: AppDrawer(),
      body: Column(
        children: [
          _header(context),
          Expanded(
            child: RefreshIndicator(
              color: _brand,
              onRefresh: _refreshAll,
              child: SingleChildScrollView(
              physics: const AlwaysScrollableScrollPhysics(),
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _selectShopCard(),
                  if (_selectedShop != null) ...[
                    const SizedBox(height: 14),
                    _shopDetailsCard(),
                  ],
                  const SizedBox(height: 14),
                  _visitTypeCard(),
                  if (_visitType == _VisitType.withStock) ...[
                    const SizedBox(height: 14),
                    _stockCard(),
                  ],
                  const SizedBox(height: 14),
                  _locationCard(),
                  const SizedBox(height: 14),
                  _remarksCard(),
                  const SizedBox(height: 14),
                  _photoCard(),
                  const SizedBox(height: 22),
                  _logButton(),
                  const SizedBox(height: 22),
                  Text(
                    'RECENT VISITS',
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w800,
                      color: _muted.withOpacity(0.9),
                      letterSpacing: 1.4,
                    ),
                  ),
                  const SizedBox(height: 12),
                  if (_visits.isEmpty) _emptyState() else _visitList(),
                ],
              ),
              ),
            ),
          ),
        ],
      ),
      bottomNavigationBar: AppBottomNavBar(
        currentIndex: widget.currentIndex,
        chatBadgeCount: widget.chatBadgeCount,
        onTap: widget.onNavTap,
      ),
    );
  }

  Widget _header(BuildContext context) {
    return AppCard(
      lifted: true,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
      child: Row(children: [
        const IconTile(icon: Icons.storefront_rounded, size: 36),
        const SizedBox(width: 10),
        Expanded(
          child: Text(_visits.isNotEmpty ? '${_visits.length} visits today' : 'No visits logged today',
              style: AppUi.title.copyWith(fontSize: 14)),
        ),
        _historyButton(),
      ]),
    );
  }

  Widget _historyButton() {
    return Container(
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: _divider, width: 1.2),
      ),
      child: IconButton(
        tooltip: 'Visit history',
        icon: const Icon(Icons.history_rounded, color: _brand, size: 22),
        onPressed: () => Navigator.push(
          context,
          MaterialPageRoute(builder: (_) => const ShopVisitHistoryScreen()),
        ),
      ),
    );
  }

  // ── Select shop card ──────────────────────────────────────────────────────
  Widget _selectShopCard() {
    return _card(
      title: 'SELECT SHOP',
      trailing: IconButton(
        onPressed: _loadingShops ? null : _fetchShops,
        icon: const Icon(Icons.refresh_rounded, color: _brand, size: 20),
        tooltip: 'Reload shops',
      ),
      children: [
        if (_loadingShops)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 14),
            child: Center(
              child: SizedBox(
                width: 24,
                height: 24,
                child: CircularProgressIndicator(color: _brand, strokeWidth: 2.4),
              ),
            ),
          )
        else if (_shopsError != null)
          _inlineNote(_shopsError!, isError: true)
        else if (_shops.isEmpty)
            _inlineNote('No shops found for this company.')
          else
            _shopDropdown(),
      ],
    );
  }

  Widget _shopDropdown() {
    final selected = _selectedShop;
    final hasSel = selected != null && selected.isNotEmpty;
    return GestureDetector(
      onTap: _openShopPicker,
      behavior: HitTestBehavior.opaque,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
        decoration: BoxDecoration(
          color: _fieldFill,
          borderRadius: BorderRadius.circular(13),
          border: Border.all(
            color: hasSel ? _brand.withOpacity(0.55) : _divider,
            width: hasSel ? 1.6 : 1.2,
          ),
        ),
        child: Row(
          children: [
            Container(
              width: 38,
              height: 38,
              decoration: BoxDecoration(
                color: _brand.withOpacity(0.10),
                borderRadius: BorderRadius.circular(10),
              ),
              child: const Icon(Icons.storefront_outlined, color: _brand, size: 20),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: hasSel
                  ? Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    _shopName(selected),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w700,
                      color: _ink,
                    ),
                  ),
                  const SizedBox(height: 1),
                  Text(
                    _shopSubtitle(selected),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 12.5, color: _muted),
                  ),
                ],
              )
                  : const Text(
                'Choose a shop',
                style: TextStyle(fontSize: 15, color: _muted),
              ),
            ),
            const Icon(Icons.keyboard_arrow_down_rounded, color: _brand),
          ],
        ),
      ),
    );
  }

  String _shopSubtitle(Map<String, dynamic> s) {
    final owner = _val(s, 'owner_name');
    final city = _val(s, 'city');
    final parts = <String>[
      if (owner.isNotEmpty) owner,
      if (city.isNotEmpty) city,
    ];
    return parts.isEmpty ? 'Tap to view details' : parts.join('  •  ');
  }

  // ── Professional searchable shop picker (bottom sheet) ─────────────────────
  Future<void> _openShopPicker() async {
    final picked = await showModalBottomSheet<Map<String, dynamic>>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
      ),
      builder: (ctx) {
        String query = '';
        return StatefulBuilder(
          builder: (ctx, setSheet) {
            final q = query.trim().toLowerCase();
            final filtered = q.isEmpty
                ? _shops
                : _shops.where((s) {
              return _shopName(s).toLowerCase().contains(q) ||
                  _val(s, 'owner_name').toLowerCase().contains(q) ||
                  _val(s, 'city').toLowerCase().contains(q) ||
                  _val(s, 'contact_number').toLowerCase().contains(q);
            }).toList();

            final maxH = MediaQuery.of(ctx).size.height * 0.78;
            return SafeArea(
              top: false,
              child: ConstrainedBox(
                constraints: BoxConstraints(maxHeight: maxH),
                child: Padding(
                  padding: EdgeInsets.only(
                    bottom: MediaQuery.of(ctx).viewInsets.bottom,
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const SizedBox(height: 10),
                      Container(
                        width: 42,
                        height: 4,
                        decoration: BoxDecoration(
                          color: _divider,
                          borderRadius: BorderRadius.circular(2),
                        ),
                      ),
                      Padding(
                        padding: const EdgeInsets.fromLTRB(20, 14, 20, 6),
                        child: Row(
                          children: [
                            const Expanded(
                              child: Text(
                                'Select Shop',
                                style: TextStyle(
                                  fontSize: 18,
                                  fontWeight: FontWeight.w800,
                                  color: _ink,
                                ),
                              ),
                            ),
                            Text('${filtered.length}',
                                style: TextStyle(
                                    fontSize: 13,
                                    fontWeight: FontWeight.w700,
                                    color: _muted)),
                          ],
                        ),
                      ),
                      // Search box
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 4, 16, 10),
                        child: TextField(
                          autofocus: false,
                          style: const TextStyle(fontSize: 15, color: _ink),
                          onChanged: (v) => setSheet(() => query = v),
                          decoration: InputDecoration(
                            hintText: 'Search shop, owner, city…',
                            hintStyle: TextStyle(color: _muted.withOpacity(0.7)),
                            prefixIcon: const Icon(Icons.search, color: _brand, size: 20),
                            filled: true,
                            fillColor: _fieldFill,
                            contentPadding: const EdgeInsets.symmetric(
                                horizontal: 12, vertical: 12),
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(13),
                              borderSide: const BorderSide(color: _divider, width: 1.2),
                            ),
                            enabledBorder: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(13),
                              borderSide: const BorderSide(color: _divider, width: 1.2),
                            ),
                            focusedBorder: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(13),
                              borderSide: const BorderSide(color: _brand, width: 1.8),
                            ),
                          ),
                        ),
                      ),
                      const Divider(height: 1, color: _divider),
                      Flexible(
                        child: filtered.isEmpty
                            ? Padding(
                          padding: const EdgeInsets.symmetric(vertical: 40),
                          child: Column(
                            children: [
                              Icon(Icons.search_off_rounded,
                                  color: _muted.withOpacity(0.6), size: 34),
                              const SizedBox(height: 8),
                              Text('No matching shops',
                                  style:
                                  TextStyle(fontSize: 14, color: _muted)),
                            ],
                          ),
                        )
                            : ListView.separated(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 12, vertical: 8),
                          shrinkWrap: true,
                          itemCount: filtered.length,
                          separatorBuilder: (_, __) =>
                          const SizedBox(height: 6),
                          itemBuilder: (_, i) {
                            final s = filtered[i];
                            final isSel = _shopIdOf(s) == _selectedShopId;
                            return _shopPickerTile(s, isSel,
                                    () => Navigator.pop(ctx, s));
                          },
                        ),
                      ),
                      const SizedBox(height: 8),
                    ],
                  ),
                ),
              ),
            );
          },
        );
      },
    );

    if (picked != null) {
      setState(() {
        _selectedShop = picked;
        _selectedShopId = _shopIdOf(picked);
      });
    }
  }

  Widget _shopPickerTile(Map<String, dynamic> s, bool selected, VoidCallback onTap) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(13),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
        decoration: BoxDecoration(
          color: selected ? _brand.withOpacity(0.08) : _fieldFill,
          borderRadius: BorderRadius.circular(13),
          border: Border.all(
            color: selected ? _brand.withOpacity(0.55) : _divider,
            width: selected ? 1.5 : 1.1,
          ),
        ),
        child: Row(
          children: [
            Container(
              width: 40,
              height: 40,
              decoration: BoxDecoration(
                color: _brand.withOpacity(0.10),
                borderRadius: BorderRadius.circular(11),
              ),
              child: const Icon(Icons.storefront_outlined, color: _brand, size: 20),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    _shopName(s),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w700,
                      color: _ink,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    _shopSubtitle(s),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 12.5, color: _muted),
                  ),
                ],
              ),
            ),
            if (selected)
              const Icon(Icons.check_circle_rounded, color: _brand, size: 20)
            else
              Icon(Icons.chevron_right_rounded,
                  color: _muted.withOpacity(0.6), size: 20),
          ],
        ),
      ),
    );
  }

  // ── Shop details card ─────────────────────────────────────────────────────
  Widget _shopDetailsCard() {
    final s = _selectedShop!;
    return _card(
      title: 'SHOP DETAILS',
      children: [
        _detailRow(Icons.storefront_outlined, 'Shop Name', _val(s, 'shop_name')),
        _detailRow(Icons.category_outlined, 'Shop Type', _val(s, 'shop_type')),
        _detailRow(Icons.person_outline, 'Owner', _val(s, 'owner_name')),
        _detailRow(Icons.phone_outlined, 'Contact', _val(s, 'contact_number')),
        _detailRow(Icons.chat_outlined, 'WhatsApp', _val(s, 'whatsapp_number')),
        _detailRow(Icons.location_city_outlined, 'City', _val(s, 'city')),
        _detailRow(Icons.map_outlined, 'Area', _val(s, 'area')),
        _detailRow(Icons.location_on_outlined, 'Address', _val(s, 'address'),
            last: true),
      ],
    );
  }

  Widget _detailRow(IconData icon, String label, String value,
      {bool last = false}) {
    final v = value.trim().isEmpty ? '—' : value.trim();
    return Padding(
      padding: EdgeInsets.only(bottom: last ? 0 : 12),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, color: _brand, size: 18),
          const SizedBox(width: 12),
          SizedBox(
            width: 92,
            child: Text(
              label,
              style: const TextStyle(
                fontSize: 13,
                color: _muted,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          Expanded(
            child: Text(
              v,
              style: const TextStyle(
                fontSize: 14,
                color: _ink,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );
  }

  // ── Visit type (segmented toggle) ─────────────────────────────────────────
  Widget _visitTypeCard() {
    return _card(
      title: 'VISIT TYPE',
      children: [
        Container(
          height: 46,
          padding: const EdgeInsets.all(4),
          decoration: BoxDecoration(
            color: _fieldFill,
            borderRadius: BorderRadius.circular(13),
            border: Border.all(color: _divider, width: 1.1),
          ),
          child: Row(
            children: [
              _segment(_VisitType.visitOnly, Icons.storefront_outlined,
                  'Just Visit'),
              _segment(_VisitType.withStock, Icons.inventory_2_outlined,
                  'Visit + Stock'),
            ],
          ),
        ),
      ],
    );
  }

  Widget _segment(_VisitType type, IconData icon, String label) {
    final selected = _visitType == type;
    return Expanded(
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () {
          if (selected) return;
          HapticFeedback.selectionClick();
          setState(() => _visitType = type);
          // Make sure the assigned stock is current when switching to stock.
          if (type == _VisitType.withStock && !_loadingProducts) _fetchProducts();
        },
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 180),
          curve: Curves.easeOut,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: selected ? Colors.white : Colors.transparent,
            borderRadius: BorderRadius.circular(10),
            boxShadow: selected
                ? [
              BoxShadow(
                color: Colors.black.withOpacity(0.08),
                blurRadius: 6,
                offset: const Offset(0, 2),
              ),
            ]
                : null,
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 17, color: selected ? _brand : _muted),
              const SizedBox(width: 7),
              Text(
                label,
                style: TextStyle(
                  fontSize: 13.5,
                  fontWeight: selected ? FontWeight.w700 : FontWeight.w600,
                  color: selected ? _ink : _muted,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  // ── Stock card ────────────────────────────────────────────────────────────
  Future<void> _openStockCount() async {
    FocusScope.of(context).unfocus();
    if (_products.isEmpty) {
      if (!_loadingProducts) _fetchProducts();
      return;
    }
    final result = await Navigator.push<Map<String, int>>(
      context,
      MaterialPageRoute(
        builder: (_) => StockCountScreen(
          shopName: _selectedShop != null ? _shopName(_selectedShop!) : 'Shop',
          products: _products,
          initial: Map.of(_stock),
          onRefresh: () async {
            await _fetchProducts();
            return _products;
          },
        ),
      ),
    );
    if (result != null && mounted) {
      setState(() {
        _stock
          ..clear()
          ..addAll(result);
      });
    }
  }

  Widget _stockCard() {
    final lines = [
      for (final p in _products)
        if ((_stock[p.id] ?? 0) > 0) MapEntry(p, _stock[p.id]!),
    ];

    return _card(
      title: 'SHOP STOCK',
      trailing: lines.isNotEmpty
          ? TextButton(
        onPressed: _openStockCount,
        style: TextButton.styleFrom(
          foregroundColor: _brand,
          minimumSize: const Size(0, 30),
          padding: const EdgeInsets.symmetric(horizontal: 8),
        ),
        child: const Text('Edit'),
      )
          : IconButton(
        onPressed: _loadingProducts ? null : _fetchProducts,
        icon: const Icon(Icons.refresh_rounded, color: _brand, size: 20),
        tooltip: 'Reload stock',
      ),
      children: [
        if (_loadingProducts)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 14),
            child: Center(
              child: SizedBox(
                width: 24,
                height: 24,
                child: CircularProgressIndicator(color: _brand, strokeWidth: 2.4),
              ),
            ),
          )
        else if (_productsError != null)
          _inlineNote(_productsError!, isError: true)
        else if (_products.isEmpty)
          _inlineNote('No stock is assigned to you yet.')
        else if (lines.isEmpty)
          _addStockTile()
        else
          _stockTable(lines),
      ],
    );
  }

  Widget _addStockTile() {
    final n = _products.length;
    return InkWell(
      onTap: _openStockCount,
      borderRadius: BorderRadius.circular(13),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
        decoration: BoxDecoration(
          color: _fieldFill,
          borderRadius: BorderRadius.circular(13),
          border: Border.all(color: _divider, width: 1.2),
        ),
        child: Row(
          children: [
            Container(
              width: 38,
              height: 38,
              decoration: BoxDecoration(
                color: _brand.withOpacity(0.10),
                borderRadius: BorderRadius.circular(10),
              ),
              child: const Icon(Icons.add_rounded, color: _brand, size: 22),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'Add shop stock',
                    style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w700,
                      color: _ink,
                    ),
                  ),
                  const SizedBox(height: 1),
                  Text(
                    '$n assigned product${n == 1 ? '' : 's'} available',
                    style: const TextStyle(fontSize: 12.5, color: _muted),
                  ),
                ],
              ),
            ),
            const Icon(Icons.chevron_right_rounded, color: _brand),
          ],
        ),
      ),
    );
  }

  Widget _stockTable(List<MapEntry<StockProduct, int>> lines) {
    const head = TextStyle(
      fontSize: 10.5,
      fontWeight: FontWeight.w800,
      color: _muted,
      letterSpacing: 1.1,
    );
    final totalQty = lines.fold<int>(0, (sum, e) => sum + e.value);

    return Container(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(13),
        border: Border.all(color: _divider, width: 1.1),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        children: [
          Container(
            color: _fieldFill,
            padding: const EdgeInsets.fromLTRB(12, 9, 12, 9),
            child: const Row(
              children: [
                Expanded(child: Text('PRODUCT', style: head)),
                Text('QTY', style: head),
              ],
            ),
          ),
          for (final e in lines) ...[
            const Divider(height: 1, color: _divider),
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      e.key.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 13.5, color: _ink),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Text.rich(
                    TextSpan(
                      text: '${e.value}',
                      children: [
                        if (e.key.uom.isNotEmpty)
                          TextSpan(
                            text: ' ${e.key.uom}',
                            style: const TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w600,
                              color: _muted,
                            ),
                          ),
                      ],
                    ),
                    style: const TextStyle(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w700,
                      color: _ink,
                    ),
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
                  child: Text(
                    '${lines.length} product${lines.length == 1 ? '' : 's'}',
                    style: const TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w700,
                      color: _brandDark,
                    ),
                  ),
                ),
                Text(
                  'Total qty $totalQty',
                  style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w800,
                    color: _brandDark,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  // ── Location card ─────────────────────────────────────────────────────────
  Widget _locationCard() {
    final has = _latitude != null && _longitude != null;
    return _card(
      title: 'LOCATION',
      children: [
        Row(
          children: [
            Expanded(
              child: Container(
                height: 48,
                padding: const EdgeInsets.symmetric(horizontal: 12),
                alignment: Alignment.centerLeft,
                decoration: BoxDecoration(
                  color: _fieldFill,
                  borderRadius: BorderRadius.circular(13),
                  border: Border.all(color: _divider, width: 1.2),
                ),
                child: Text(
                  has
                      ? '${_latitude!.toStringAsFixed(6)}, ${_longitude!.toStringAsFixed(6)}'
                      : 'Not captured',
                  style: TextStyle(
                    fontSize: 14,
                    color: has ? _ink : _muted.withOpacity(0.7),
                  ),
                ),
              ),
            ),
            const SizedBox(width: 10),
            SizedBox(
              height: 48,
              child: ElevatedButton.icon(
                onPressed: _locating ? null : _captureLocation,
                style: ElevatedButton.styleFrom(
                  backgroundColor: _brand,
                  foregroundColor: Colors.white,
                  elevation: 0,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(13),
                  ),
                ),
                icon: _locating
                    ? const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(
                    color: Colors.white,
                    strokeWidth: 2.2,
                  ),
                )
                    : const Icon(Icons.my_location, size: 18),
                label: Text(has ? 'Update' : 'Capture'),
              ),
            ),
          ],
        ),
      ],
    );
  }

  // ── Remarks card ──────────────────────────────────────────────────────────
  Widget _remarksCard() {
    return _card(
      title: 'REMARKS',
      children: [
        TextField(
          controller: _remarksCtrl,
          maxLines: 3,
          textCapitalization: TextCapitalization.sentences,
          style: const TextStyle(fontSize: 15, color: _ink),
          decoration: _decoration('Optional notes about the visit',
              Icons.notes_outlined),
        ),
      ],
    );
  }

  // ── Photo card ─────────────────────────────────────────────────────────────
  Widget _photoCard() {
    return _card(
      title: 'PHOTOS',
      children: [
        Row(
          children: [
            Expanded(
              child: _visitPhotoBox(
                label: 'Shop Photo',
                b64: _visitPhotoB64,
                onTap: () => _pickPhoto(),
                onClear: () => setState(() => _visitPhotoB64 = null),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: _visitPhotoBox(
                label: 'Selfie',
                b64: _visitPhoto2B64,
                onTap: () => _pickPhoto(second: true),
                onClear: () => setState(() => _visitPhoto2B64 = null),
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _visitPhotoBox({
    required String label,
    required String? b64,
    required VoidCallback onTap,
    required VoidCallback onClear,
  }) {
    final has = b64 != null && b64.isNotEmpty;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: const TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.w700,
            color: _ink,
          ),
        ),
        const SizedBox(height: 7),
        GestureDetector(
          onTap: onTap,
          child: Container(
            width: double.infinity,
            height: 130,
            decoration: BoxDecoration(
              color: _fieldFill,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(
                color: has ? _brand : _divider,
                width: has ? 1.6 : 1.2,
              ),
              image: has
                  ? DecorationImage(
                image: MemoryImage(base64Decode(b64)),
                fit: BoxFit.cover,
              )
                  : null,
            ),
            child: has
                ? Align(
              alignment: Alignment.topRight,
              child: GestureDetector(
                onTap: onClear,
                child: Container(
                  margin: const EdgeInsets.all(6),
                  padding: const EdgeInsets.all(4),
                  decoration: const BoxDecoration(
                    color: Colors.black54,
                    shape: BoxShape.circle,
                  ),
                  child: const Icon(Icons.close, size: 16, color: Colors.white),
                ),
              ),
            )
                : const Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(Icons.add_a_photo_outlined, color: _brand, size: 26),
                SizedBox(height: 6),
                Text('Add photo', style: TextStyle(fontSize: 12, color: _muted)),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _logButton() {
    return SizedBox(
      width: double.infinity,
      height: 54,
      child: DecoratedBox(
        decoration: BoxDecoration(
          gradient: const LinearGradient(colors: [AppColors.tealLight, AppColors.tealLight]),
          borderRadius: BorderRadius.circular(15),
          boxShadow: [
            BoxShadow(
              color: _brand.withOpacity(0.40),
              blurRadius: 18,
              offset: const Offset(0, 8),
            ),
          ],
        ),
        child: ElevatedButton(
          onPressed: _saving ? null : _logVisit,
          style: ElevatedButton.styleFrom(
            backgroundColor: Colors.transparent,
            shadowColor: Colors.transparent,
            foregroundColor: Colors.white,
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(15)),
          ),
          child: _saving
              ? const SizedBox(
            width: 22,
            height: 22,
            child: CircularProgressIndicator(color: Colors.white, strokeWidth: 2.6),
          )
              : Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(
                  _visitType == _VisitType.withStock
                      ? Icons.inventory_2_outlined
                      : Icons.add_location_alt_outlined,
                  size: 20),
              const SizedBox(width: 10),
              Text(
                _visitType == _VisitType.withStock
                    ? 'Log Visit + Stock'
                    : 'Log Visit',
                style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 0.3,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  // ── Recent visits ─────────────────────────────────────────────────────────
  Widget _emptyState() {
    return Center(
      child: SingleChildScrollView(
        child: AppEmptyState(
          icon: Icons.inbox_rounded,
          title: 'No visits logged yet',
          message: 'Logged visits will appear here.',
        ),
      ),
    );
  }

  Widget _visitList() {
    return Column(children: _visits.map((v) => _visitTile(v)).toList());
  }

  Widget _visitTile(_Visit v) {
    final hasGps = v.latitude != null && v.longitude != null;
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(15),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(0.03),
            blurRadius: 12,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 40,
            height: 40,
            decoration: BoxDecoration(
              color: _brand.withOpacity(0.10),
              borderRadius: BorderRadius.circular(11),
            ),
            child: const Icon(Icons.storefront_outlined, color: _brand, size: 20),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  v.shop,
                  style: const TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                    color: _ink,
                  ),
                ),
                const SizedBox(height: 3),
                Row(
                  children: [
                    Text(_formatTime(v.at),
                        style: TextStyle(fontSize: 12, color: _muted)),
                    if (hasGps) ...[
                      const SizedBox(width: 8),
                      const Icon(Icons.my_location, size: 12, color: _brandDark),
                      const SizedBox(width: 3),
                      const Text('GPS',
                          style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w700,
                              color: _brandDark)),
                    ],
                    if (v.stockItems > 0) ...[
                      const SizedBox(width: 8),
                      const Icon(Icons.inventory_2_outlined,
                          size: 12, color: _brandDark),
                      const SizedBox(width: 3),
                      Text(
                          'Stock · ${v.stockItems} item${v.stockItems == 1 ? '' : 's'}',
                          style: const TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w700,
                              color: _brandDark)),
                    ],
                  ],
                ),
                if (v.owner.isNotEmpty || v.contact.isNotEmpty) ...[
                  const SizedBox(height: 4),
                  Text(
                    [
                      if (v.owner.isNotEmpty) v.owner,
                      if (v.contact.isNotEmpty) v.contact,
                    ].join('  •  '),
                    style: TextStyle(fontSize: 13, color: _muted),
                  ),
                ],
                if (v.remarks.isNotEmpty) ...[
                  const SizedBox(height: 6),
                  Text(v.remarks,
                      style: TextStyle(fontSize: 13, color: _muted, height: 1.3)),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  String _formatTime(DateTime dt) {
    final h24 = dt.hour;
    final h12 = h24 % 12 == 0 ? 12 : h24 % 12;
    final m = dt.minute.toString().padLeft(2, '0');
    final ampm = h24 < 12 ? 'AM' : 'PM';
    return '$h12:$m $ampm';
  }

  // ── Shared card / helpers ─────────────────────────────────────────────────
  Widget _card({
    required String title,
    required List<Widget> children,
    Widget? trailing,
  }) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(18),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(0.04),
            blurRadius: 16,
            offset: const Offset(0, 6),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  title,
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w800,
                    color: _muted.withOpacity(0.9),
                    letterSpacing: 1.4,
                  ),
                ),
              ),
              if (trailing != null) trailing,
            ],
          ),
          const SizedBox(height: 12),
          ...children,
        ],
      ),
    );
  }

  Widget _inlineNote(String text, {bool isError = false}) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        children: [
          Icon(isError ? Icons.error_outline : Icons.info_outline,
              size: 18, color: isError ? _danger : _muted),
          const SizedBox(width: 8),
          Expanded(
            child: Text(text,
                style: TextStyle(
                    fontSize: 13, color: isError ? _danger : _muted)),
          ),
        ],
      ),
    );
  }

  InputDecoration _decoration(String hint, IconData icon) => InputDecoration(
    hintText: hint,
    hintStyle: TextStyle(color: _muted.withOpacity(0.6)),
    filled: true,
    fillColor: _fieldFill,
    prefixIcon: Icon(icon, color: _brand, size: 20),
    contentPadding:
    const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
    border: OutlineInputBorder(
      borderRadius: BorderRadius.circular(13),
      borderSide: const BorderSide(color: _divider, width: 1.2),
    ),
    enabledBorder: OutlineInputBorder(
      borderRadius: BorderRadius.circular(13),
      borderSide: const BorderSide(color: _divider, width: 1.2),
    ),
    focusedBorder: OutlineInputBorder(
      borderRadius: BorderRadius.circular(13),
      borderSide: const BorderSide(color: _brand, width: 1.8),
    ),
  );
}

// ── Session visit model ──────────────────────────────────────────────────────
class _Visit {
  final String shop;
  final String owner;
  final String contact;
  final double? latitude;
  final double? longitude;
  final String remarks;
  final DateTime at;
  final int stockItems;

  _Visit({
    required this.shop,
    required this.owner,
    required this.contact,
    required this.latitude,
    required this.longitude,
    required this.remarks,
    required this.at,
    this.stockItems = 0,
  });
}

// ── Visit type (UI only) ─────────────────────────────────────────────────────
enum _VisitType { visitOnly, withStock }
