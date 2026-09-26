import 'dart:convert';

import 'package:flutter/material.dart';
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

class _ShopVisitScreenState extends State<ShopVisitScreen> {
  // ── Theme (mapped to AppColors — same palette as actions_screen) ───────────
  static const _brand     = AppColors.cyan;
  static const _brandDark = AppColors.primaryDark;
  static const _ink       = AppColors.textPrimary;
  static const _muted     = AppColors.textSecondary;
  static const _fieldFill = Color(0xFFF8FAFB);
  static const _divider   = AppColors.divider;
  static const _danger    = AppColors.error;

  // GET endpoint for shops (company-code passed as query param).
  static String _shopsGetUrl(String companyCode) =>
      'http://oracle.metaxperts.net/ords/gps_workforce/gpsaddshop/shops'
          '?company_code=${Uri.encodeQueryComponent(companyCode)}';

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

  // Session-only log of visits.
  final List<_Visit> _visits = [];

  @override
  void initState() {
    super.initState();
    _init();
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
          .get(Uri.parse(_shopsGetUrl(_companyCode)),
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
        );
        setState(() {
          _visits.insert(0, visit);
          _remarksCtrl.clear();
          _latitude = null;
          _longitude = null;
          _visitPhotoB64 = null;
          _visitPhoto2B64 = null;
        });
        _snack(result == SyncResult.online
            ? 'Visit logged for "${visit.shop}"'
            : 'Saved offline — will sync automatically when online');
      } else {
        _snack('Save failed. Please try again.', error: true);
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  // ── UI ─────────────────────────────────────────────────────────────────────
  @override
  Widget build(BuildContext context) {
    return Scaffold(
      key: _scaffoldKey,
      backgroundColor: AppColors.surface,
      appBar: Navbar(
        userName: _empName,
        userInitials: _initials(_empName),
        scaffoldKey: _scaffoldKey,
      ),
      drawer: AppDrawer(),
      body: Column(
        children: [
          _header(context),
          Expanded(
            child: SingleChildScrollView(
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
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 18, 20, 6),
      child: Row(
        children: [
          Container(
            width: 44,
            height: 44,
            decoration: BoxDecoration(
              color: _brand.withOpacity(0.12),
              borderRadius: BorderRadius.circular(13),
            ),
            child: const Icon(Icons.storefront, color: _brand, size: 24),
          ),
          const SizedBox(width: 14),
          const Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Shop Visit',
                  style: TextStyle(
                    color: _ink,
                    fontSize: 24,
                    fontWeight: FontWeight.w800,
                    letterSpacing: -0.3,
                  ),
                ),
                SizedBox(height: 2),
                Text(
                  'Select a shop to log a visit',
                  style: TextStyle(color: _muted, fontSize: 13),
                ),
              ],
            ),
          ),
          if (_visits.isNotEmpty) ...[
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
              decoration: BoxDecoration(
                color: _brand.withOpacity(0.12),
                borderRadius: BorderRadius.circular(20),
              ),
              child: Text(
                '${_visits.length} today',
                style: const TextStyle(
                  color: _brandDark,
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
            const SizedBox(width: 8),
          ],
          // History button (UI only — opens ShopVisitHistoryScreen)
          _historyButton(),
        ],
      ),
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
        tooltip: 'Visit History',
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
          gradient: const LinearGradient(colors: [_brand, _brandDark]),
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
              : const Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(Icons.add_location_alt_outlined, size: 20),
              SizedBox(width: 10),
              Text(
                'Log Visit',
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
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(vertical: 34, horizontal: 20),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: _divider, width: 1.1),
      ),
      child: Column(
        children: [
          Container(
            width: 58,
            height: 58,
            decoration: BoxDecoration(
              color: _brand.withOpacity(0.10),
              shape: BoxShape.circle,
            ),
            child: const Icon(Icons.store_mall_directory_outlined,
                color: _brand, size: 28),
          ),
          const SizedBox(height: 14),
          const Text(
            'No visits logged yet',
            style: TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.w700,
              color: _ink,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            'Logged visits will appear here.',
            style: TextStyle(fontSize: 13, color: _muted),
          ),
        ],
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

  _Visit({
    required this.shop,
    required this.owner,
    required this.contact,
    required this.latitude,
    required this.longitude,
    required this.remarks,
    required this.at,
  });
}