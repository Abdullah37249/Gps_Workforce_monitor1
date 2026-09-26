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
import 'add_shop_history_screen.dart';


// ═══════════════════════════════════════════════════════════════════════════
// add_shop_screen.dart
//
// Shown only when the company's SHOP_VISIT flag is 'Y'
// (LoginViewModel.isShopVisitEnabled → navbar filter).
//
// Registers a new shop into the ADD_SHOP table via ORDS. Posts ALL columns:
//   emp_id, emp_name, company_code        → auto-filled from the logged-in user
//   shop_name, shop_type, owner_name,
//   contact_number, city, address, notes  → form fields
//   whatsapp_number, cnic, date_of_birth,
//   area                                  → form fields
//   latitude, longitude                   → GPS "Capture Location"
//   shop_photo, shopkeeper_photo          → camera/gallery (base64 BLOB)
//   shop_id                               → auto-generated
//   created_date, created_time            → left to DB defaults (SYSDATE)
//
// ⚠️ REQUIRES in pubspec.yaml (add if not already present):
//     image_picker: ^1.0.0
//     geolocator:   ^10.0.0
//
// No existing app logic is touched by this screen.
// ═══════════════════════════════════════════════════════════════════════════

class AddShopScreen extends StatefulWidget {
  final int currentIndex;
  final int chatBadgeCount;
  final ValueChanged<int> onNavTap;

  const AddShopScreen({
    super.key,
    required this.currentIndex,
    required this.chatBadgeCount,
    required this.onNavTap,
  });

  @override
  State<AddShopScreen> createState() => _AddShopScreenState();
}

class _AddShopScreenState extends State<AddShopScreen> {
  // ── Brand tokens (matched to AppBottomNavBar) ──────────────────────────────
  // ── Theme (mapped to AppColors — same palette as actions_screen) ───────────
  static const _brand      = AppColors.cyan;
  static const _brandDark  = AppColors.primaryDark;
  static const _ink        = AppColors.textPrimary;
  static const _muted      = AppColors.textSecondary;
  static const _fieldFill  = Color(0xFFF8FAFB);
  static const _divider    = AppColors.divider;
  static const _danger     = AppColors.error;

  // ⚠️ SET THIS to your ORDS POST endpoint for the ADD_SHOP table.
  static const String _addShopPostUrl =
      'http://oracle.metaxperts.net/ords/gps_workforce/gpsaddshop/post';

  // GET endpoint for the CITY list (SR_NO, CITY ordered by SR_NO).
  static const String _cityGetUrl =
      'http://oracle.metaxperts.net/ords/gps_workforce/city/get/';
  static const String _cityCacheKey = 'gps_cities_v1';

  static const _shopTypes = <String>[
    'Retail',
    'Wholesale',
    'Distributor',
    'Pharmacy',
    'General Store',
    'Super Market',
    'Other',
  ];

  final _formKey = GlobalKey<FormState>();
  final GlobalKey<ScaffoldState> _scaffoldKey = GlobalKey<ScaffoldState>();

  // Shop
  final _shopNameCtrl = TextEditingController();
  final _ownerCtrl    = TextEditingController();
  final _contactCtrl  = TextEditingController();
  final _whatsappCtrl = TextEditingController();
  final _cnicCtrl     = TextEditingController();
  final _dobCtrl      = TextEditingController();
  // Location
  final _cityCtrl     = TextEditingController();
  final _areaCtrl     = TextEditingController();
  final _addressCtrl  = TextEditingController();
  final _notesCtrl    = TextEditingController();

  String _shopType = _shopTypes.first;

  // Cities loaded from API (kept as plain strings; _cityCtrl still holds
  // the chosen value so the Save logic is completely unchanged).
  List<String> _cities = [];
  bool _loadingCities = false;

  // Auto-filled (read-only)
  String _empId = '';
  String _empName = '';
  String _companyCode = '';

  // GPS
  double? _latitude;
  double? _longitude;
  bool _locating = false;

  // Photos (base64)
  final ImagePicker _picker = ImagePicker();
  String? _shopPhotoB64;
  String? _shopkeeperPhotoB64;

  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _loadUser();
    _fetchCities(); // load city list (cache first, then network)
    OfflineSync.instance.sync(); // flush any pending offline records
  }

  Future<void> _loadUser() async {
    final prefs = await SharedPreferences.getInstance();
    final empId = prefs.getString(prefUserId) ??
        prefs.get('emp_id')?.toString() ??
        '';
    final empName = prefs.getString(prefUserName) ?? '';
    final company = prefs.getString(prefCompanyCode) ??
        DBHelper.getCompanyCode() ??
        '';
    if (!mounted) return;
    setState(() {
      _empId = empId;
      _empName = empName;
      _companyCode = company;
    });
  }

  // ── Fetch cities from API ──────────────────────────────────────────────────
  // Loads the cached list first (instant / offline-friendly), then refreshes
  // from the ORDS endpoint. Handles ORDS shapes: {items:[...]}, {data:[...]}
  // or a plain list, and follows "next" pagination links so the full list
  // (not just the first page) is loaded. Keys may be CITY/city.
  Future<void> _loadCachedCities() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_cityCacheKey);
      if (raw == null || raw.isEmpty) return;
      final decoded = jsonDecode(raw);
      if (decoded is List) {
        final cities = decoded.map((e) => e.toString()).toList();
        if (!mounted) return;
        setState(() => _cities = cities);
      }
    } catch (_) {/* ignore cache errors */}
  }

  Future<void> _fetchCities() async {
    // 1) Cached first.
    await _loadCachedCities();

    setState(() => _loadingCities = _cities.isEmpty);

    // 2) Refresh from server; keep cache if offline.
    try {
      final seen = <String>{};
      final collected = <String>[];
      String? nextUrl = _cityGetUrl;
      var pages = 0;

      while (nextUrl != null && pages < 50) {
        pages++;
        final res = await http
            .get(Uri.parse(nextUrl),
            headers: {'Content-Type': 'application/json'})
            .timeout(const Duration(seconds: 20));

        if (res.statusCode != 200) break;

        final body = jsonDecode(res.body);
        final List list = (body is Map && body['items'] is List)
            ? body['items'] as List
            : (body is Map && body['data'] is List)
            ? body['data'] as List
            : (body is List ? body : const []);

        for (final row in list) {
          if (row is Map) {
            final v = (row['city'] ?? row['CITY'] ?? row['City'])?.toString().trim();
            if (v != null && v.isNotEmpty && seen.add(v.toLowerCase())) {
              collected.add(v);
            }
          } else {
            final v = row.toString().trim();
            if (v.isNotEmpty && seen.add(v.toLowerCase())) collected.add(v);
          }
        }

        // Follow ORDS pagination ("next" link) if present.
        nextUrl = null;
        if (body is Map && body['links'] is List) {
          for (final l in (body['links'] as List)) {
            if (l is Map && l['rel'] == 'next' && l['href'] != null) {
              nextUrl = l['href'].toString();
              break;
            }
          }
        }
      }

      if (collected.isNotEmpty) {
        final prefs = await SharedPreferences.getInstance();
        await prefs.setString(_cityCacheKey, jsonEncode(collected));
        if (!mounted) return;
        setState(() {
          _cities = collected;
          _loadingCities = false;
        });
      } else {
        if (mounted) setState(() => _loadingCities = false);
      }
    } catch (_) {
      // Offline / server error → keep whatever cache we already have.
      if (mounted) setState(() => _loadingCities = false);
    }
  }

  // ── Professional searchable city picker (bottom sheet) ─────────────────────
  Future<void> _openCityPicker() async {
    if (_cities.isEmpty && _loadingCities) {
      _snack('Loading cities… please wait');
      return;
    }
    if (_cities.isEmpty) {
      _snack('City list unavailable. Check your connection.', error: true);
      _fetchCities();
      return;
    }

    final picked = await showModalBottomSheet<String>(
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
            List<String> filtered;
            if (q.isEmpty) {
              filtered = _cities;
            } else {
              // Rank: startsWith matches first, then contains — feels smarter.
              final starts = <String>[];
              final contains = <String>[];
              for (final c in _cities) {
                final lc = c.toLowerCase();
                if (lc.startsWith(q)) {
                  starts.add(c);
                } else if (lc.contains(q)) {
                  contains.add(c);
                }
              }
              filtered = [...starts, ...contains];
            }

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
                                'Select City',
                                style: TextStyle(
                                  fontSize: 18,
                                  fontWeight: FontWeight.w800,
                                  color: _ink,
                                ),
                              ),
                            ),
                            Text('${filtered.length}',
                                style: const TextStyle(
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
                          autofocus: true,
                          style: const TextStyle(fontSize: 15, color: _ink),
                          onChanged: (v) => setSheet(() => query = v),
                          decoration: InputDecoration(
                            hintText: 'Search city…',
                            hintStyle: TextStyle(color: _muted.withOpacity(0.7)),
                            prefixIcon:
                            const Icon(Icons.search, color: _brand, size: 20),
                            filled: true,
                            fillColor: _fieldFill,
                            contentPadding: const EdgeInsets.symmetric(
                                horizontal: 12, vertical: 12),
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(13),
                              borderSide:
                              const BorderSide(color: _divider, width: 1.2),
                            ),
                            enabledBorder: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(13),
                              borderSide:
                              const BorderSide(color: _divider, width: 1.2),
                            ),
                            focusedBorder: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(13),
                              borderSide:
                              const BorderSide(color: _brand, width: 1.8),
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
                              const Text('No matching cities',
                                  style: TextStyle(
                                      fontSize: 14, color: _muted)),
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
                            final c = filtered[i];
                            final isSel = c.toLowerCase() ==
                                _cityCtrl.text.trim().toLowerCase();
                            return _cityPickerTile(
                                c, isSel, () => Navigator.pop(ctx, c));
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
      setState(() => _cityCtrl.text = picked);
    }
  }

  Widget _cityPickerTile(String city, bool selected, VoidCallback onTap) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(13),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
        decoration: BoxDecoration(
          color: selected ? _brand.withOpacity(0.08) : _fieldFill,
          borderRadius: BorderRadius.circular(13),
          border: Border.all(
            color: selected ? _brand.withOpacity(0.55) : _divider,
            width: selected ? 1.6 : 1.2,
          ),
        ),
        child: Row(
          children: [
            Container(
              width: 36,
              height: 36,
              decoration: BoxDecoration(
                color: _brand.withOpacity(0.10),
                borderRadius: BorderRadius.circular(10),
              ),
              child: const Icon(Icons.location_city_outlined,
                  color: _brand, size: 19),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                city,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 15,
                  fontWeight: selected ? FontWeight.w700 : FontWeight.w600,
                  color: _ink,
                ),
              ),
            ),
            if (selected)
              const Icon(Icons.check_circle_rounded, color: _brand, size: 20),
          ],
        ),
      ),
    );
  }

  @override
  void dispose() {
    _shopNameCtrl.dispose();
    _ownerCtrl.dispose();
    _contactCtrl.dispose();
    _whatsappCtrl.dispose();
    _cnicCtrl.dispose();
    _dobCtrl.dispose();
    _cityCtrl.dispose();
    _areaCtrl.dispose();
    _addressCtrl.dispose();
    _notesCtrl.dispose();
    super.dispose();
  }

  String _initials(String name) {
    final parts = name.trim().split(RegExp(r'\s+'));
    if (name.trim().isEmpty) return '?';
    if (parts.length >= 2 && parts[0].isNotEmpty && parts[1].isNotEmpty) {
      return '${parts[0][0]}${parts[1][0]}'.toUpperCase();
    }
    return parts[0][0].toUpperCase();
  }

  void _snack(String msg, {bool error = false}) {    if (!mounted) return;
  ScaffoldMessenger.of(context).showSnackBar(
    SnackBar(
      content: Text(msg, style: const TextStyle(color: Colors.white)),
      backgroundColor: error ? _danger : _brand,
      behavior: SnackBarBehavior.floating,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      margin: const EdgeInsets.all(16),
      duration: Duration(seconds: error ? 6 : 3),
    ),
  );
  }

  // ── GPS ────────────────────────────────────────────────────────────────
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

  // ── Photos ───────────────────────────────────────────────────────────────
  Future<void> _pickPhoto({required bool isShop}) async {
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
        if (isShop) {
          _shopPhotoB64 = b64;
        } else {
          _shopkeeperPhotoB64 = b64;
        }
      });
    } catch (e) {
      _snack('Could not pick image: $e', error: true);
    }
  }

  // ── Save (POST all columns) ────────────────────────────────────────────────
  Future<void> _save() async {
    if (!_formKey.currentState!.validate()) {
      _snack('Please fill all required fields.', error: true);
      return;
    }
    if (_latitude == null || _longitude == null) {
      _snack('Location missing — tap "Capture Location" so the shop is pinned '
          'to its GPS position before saving.', error: true);
      return;
    }
    FocusScope.of(context).unfocus();
    HapticFeedback.lightImpact();
    setState(() => _saving = true);

    // ── Duplicate check (uses the same GET API as Shop Visit) ────────────────
    // Blocks save when a shop with the SAME shop name + owner name + contact
    // number already exists, OR when the SAME CNIC already exists.
    try {
      final dup = await _findDuplicateShop();
      if (dup != null) {
        if (mounted) setState(() => _saving = false);
        _snack(dup, error: true);
        return;
      }
    } catch (e) {
      // If the check itself fails unexpectedly, do not block the user.
      debugPrint('[AddShop] duplicate check failed: $e');
    }

    final shopId =
        '${_companyCode.isEmpty ? 'SHOP' : _companyCode}-${DateTime.now().millisecondsSinceEpoch}';

    final body = <String, dynamic>{
      'emp_id': _empId,
      'emp_name': _empName,
      'company_code': _companyCode,
      'shop_name': _shopNameCtrl.text.trim(),
      'shop_type': _shopType,
      'owner_name': _ownerCtrl.text.trim(),
      'contact_number': _contactCtrl.text.trim(),
      'city': _cityCtrl.text.trim(),
      'address': _addressCtrl.text.trim(),
      'notes': _notesCtrl.text.trim(),
      'latitude': _latitude,
      'longitude': _longitude,
      'shop_id': shopId,
      'whatsapp_number': _whatsappCtrl.text.trim(),
      'cnic': _cnicCtrl.text.trim(),
      'date_of_birth': _dobCtrl.text.trim(),
      'area': _areaCtrl.text.trim(),
      'shop_photo': _shopPhotoB64,
      'shopkeeper_photo': _shopkeeperPhotoB64,
    };

    try {
      final result =
      await OfflineSync.instance.submitAddShop(body, _addShopPostUrl);

      if (!mounted) return;
      if (result == SyncResult.online) {
        _snack('Shop "${_shopNameCtrl.text.trim()}" saved');
        _resetForm();
      } else if (result == SyncResult.offline) {
        _snack('Saved offline — will sync automatically when online');
        _resetForm();
      } else {
        _snack('Save failed. Please try again.', error: true);
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  // ── Duplicate detection helpers ───────────────────────────────────────────
  // Same GET endpoint and cache key used by ShopVisitScreen.
  static const String _shopsCacheKey = 'gps_shops_v1';
  static String _shopsGetUrl(String companyCode) =>
      'http://oracle.metaxperts.net/ords/gps_workforce/gpsaddshop/shops'
          '?company_code=${Uri.encodeQueryComponent(companyCode)}';

  static String _norm(dynamic v) =>
      (v ?? '').toString().trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ');
  static String _digits(dynamic v) =>
      (v ?? '').toString().replaceAll(RegExp(r'[^0-9]'), '');
  static dynamic _shopVal(Map<String, dynamic> s, String key) {
    final k = key.toLowerCase();
    for (final e in s.entries) {
      if (e.key.toString().toLowerCase() == k) return e.value;
    }
    return null;
  }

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

  /// Fetches ALL existing shops (server first, following ORDS pagination;
  /// cached list if offline) and returns an error message if the shop being
  /// added already exists.
  Future<String?> _findDuplicateShop() async {
    var shops = <Map<String, dynamic>>[];
    final prefs = await SharedPreferences.getInstance();

    if (_companyCode.isNotEmpty) {
      try {
        String? nextUrl = _shopsGetUrl(_companyCode);
        var pages = 0;
        while (nextUrl != null && pages < 50) {
          pages++;
          final res = await http
              .get(Uri.parse(nextUrl),
              headers: {'Content-Type': 'application/json'})
              .timeout(const Duration(seconds: 20));
          if (res.statusCode != 200) break;
          final body = jsonDecode(res.body);
          shops.addAll(_rowsOf(body));

          nextUrl = null;
          if (body is Map && body['links'] is List) {
            for (final l in (body['links'] as List)) {
              if (l is Map && l['rel'] == 'next' && l['href'] != null) {
                nextUrl = l['href'].toString();
                break;
              }
            }
          }
        }
        if (shops.isNotEmpty) {
          await prefs.setString(_shopsCacheKey, jsonEncode(shops));
        }
      } catch (_) {
        // offline → fall back to cache below
      }
    }

    if (shops.isEmpty) {
      final raw = prefs.getString(_shopsCacheKey);
      if (raw != null && raw.isNotEmpty) {
        try {
          shops = _rowsOf(jsonDecode(raw));
        } catch (_) {}
      }
    }
    debugPrint('[AddShop] duplicate check: ${shops.length} shops loaded'
        '${shops.isNotEmpty ? ' · keys: ${shops.first.keys.join(', ')}' : ''}');
    if (shops.isEmpty) {
      _snack('Offline: could not check for duplicate shops — saving anyway. '
          'It will be validated when the record syncs.');
      return null;
    }

    final name    = _norm(_shopNameCtrl.text);
    final contact = _digits(_contactCtrl.text);
    final cnic    = _digits(_cnicCtrl.text);
    debugPrint('[AddShop] entered → name="$name" contact="$contact" cnic="$cnic"');

    for (final s in shops) {
      final sName    = _norm(_shopVal(s, 'shop_name'));
      final sContact = _digits(_shopVal(s, 'contact_number'));
      final sCnic    = _digits(_shopVal(s, 'cnic'));

      // Rule 1: same CNIC (only when a CNIC was entered).
      if (cnic.isNotEmpty && sCnic == cnic) {
        debugPrint('[AddShop] duplicate by CNIC → ${_shopVal(s, 'shop_id')}');
        return 'Duplicate CNIC ${_cnicCtrl.text.trim()} — already registered '
            'for "${(_shopVal(s, 'shop_name') ?? 'Shop').toString()}" '
            '(owner: ${(_shopVal(s, 'owner_name') ?? '—').toString()}, '
            '${(_shopVal(s, 'city') ?? '—').toString()}). '
            'Use Shop Visit for this shop or enter a different CNIC.';
      }
      // Rule 2: same contact number.
      if (contact.isNotEmpty && sContact == contact) {
        debugPrint('[AddShop] duplicate by contact → ${_shopVal(s, 'shop_id')}');
        return 'Duplicate contact ${_contactCtrl.text.trim()} — already used by '
            '"${(_shopVal(s, 'shop_name') ?? 'Shop').toString()}" '
            '(owner: ${(_shopVal(s, 'owner_name') ?? '—').toString()}, '
            '${(_shopVal(s, 'city') ?? '—').toString()}). '
            'Check the number or open that shop in Shop Visit.';
      }
      // Rule 3: same shop name.
      if (name.isNotEmpty && sName == name) {
        debugPrint('[AddShop] duplicate by shop name → ${_shopVal(s, 'shop_id')}');
        return 'Duplicate shop name — "${_shopNameCtrl.text.trim()}" is already '
            'registered in ${(_shopVal(s, 'city') ?? '—').toString()} '
            '(owner: ${(_shopVal(s, 'owner_name') ?? '—').toString()}, '
            'contact: ${(_shopVal(s, 'contact_number') ?? '—').toString()}). '
            'Add a distinguishing word to the name, e.g. area or branch.';
      }
    }
    return null;
  }

  void _resetForm() {
    _formKey.currentState!.reset();
    _shopNameCtrl.clear();
    _ownerCtrl.clear();
    _contactCtrl.clear();
    _whatsappCtrl.clear();
    _cnicCtrl.clear();
    _dobCtrl.clear();
    _cityCtrl.clear();
    _areaCtrl.clear();
    _addressCtrl.clear();
    _notesCtrl.clear();
    setState(() {
      _shopType = _shopTypes.first;
      _latitude = null;
      _longitude = null;
      _shopPhotoB64 = null;
      _shopkeeperPhotoB64 = null;
    });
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
              child: Form(
                key: _formKey,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _empCard(),
                    const SizedBox(height: 14),
                    _card(
                      title: 'SHOP DETAILS',
                      children: [
                        _field(
                          controller: _shopNameCtrl,
                          label: 'Shop Name',
                          hint: 'e.g. Al-Madina Store',
                          icon: Icons.storefront_outlined,
                          required: true,
                          cap: TextCapitalization.words,
                        ),
                        _dropdown(
                          label: 'Shop Type',
                          icon: Icons.category_outlined,
                          value: _shopType,
                          items: _shopTypes,
                          onChanged: (v) => setState(() => _shopType = v ?? _shopType),
                        ),
                      ],
                    ),
                    const SizedBox(height: 14),
                    _card(
                      title: 'OWNER / SHOPKEEPER',
                      children: [
                        _field(
                          controller: _ownerCtrl,
                          label: 'Owner Name',
                          hint: 'e.g. Ahmed Ali',
                          icon: Icons.person_outline,
                          required: true,
                          cap: TextCapitalization.words,
                        ),
                        _field(
                          controller: _contactCtrl,
                          label: 'Contact Number',
                          hint: 'e.g. 0300-1234567',
                          icon: Icons.phone_outlined,
                          required: true,
                          keyboard: TextInputType.phone,
                          formatters: [_PhoneNumberFormatter()],
                          validatorOverride: (v) {
                            final digits = (v ?? '').replaceAll(RegExp(r'\D'), '');
                            if (digits.isEmpty) return 'Contact Number is required';
                            if (digits.length != 11) return 'Enter a valid 11-digit number';
                            return null;
                          },
                        ),
                        _field(
                          controller: _whatsappCtrl,
                          label: 'WhatsApp Number',
                          hint: 'e.g. 0300-1234567',
                          icon: Icons.chat_outlined,
                          keyboard: TextInputType.phone,
                          formatters: [_PhoneNumberFormatter()],
                          validatorOverride: (v) {
                            final digits = (v ?? '').replaceAll(RegExp(r'\D'), '');
                            if (digits.isEmpty) return null; // optional
                            if (digits.length != 11) return 'Enter a valid 11-digit number';
                            return null;
                          },
                        ),
                        _field(
                          controller: _cnicCtrl,
                          label: 'CNIC',
                          hint: 'e.g. 34603-1234567-1',
                          icon: Icons.badge_outlined,
                          keyboard: TextInputType.number,
                          formatters: [_CnicFormatter()],
                          validatorOverride: (v) {
                            final digits = (v ?? '').replaceAll(RegExp(r'\D'), '');
                            if (digits.isEmpty) return null; // optional
                            if (digits.length != 13) return 'Enter a valid 13-digit CNIC';
                            return null;
                          },
                        ),
                        _dateField(),
                      ],
                    ),
                    const SizedBox(height: 14),
                    _card(
                      title: 'LOCATION',
                      children: [
                        _cityField(),
                        _field(
                          controller: _areaCtrl,
                          label: 'Area',
                          hint: 'e.g. Cantt',
                          icon: Icons.map_outlined,
                          cap: TextCapitalization.words,
                        ),
                        _field(
                          controller: _addressCtrl,
                          label: 'Address',
                          hint: 'Full street address',
                          icon: Icons.location_on_outlined,
                          required: true,
                          maxLines: 2,
                          cap: TextCapitalization.sentences,
                        ),
                        _gpsRow(),
                      ],
                    ),
                    const SizedBox(height: 14),
                    _card(
                      title: 'PHOTOS',
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: _photoBox(
                                label: 'Shop Photo',
                                b64: _shopPhotoB64,
                                onTap: () => _pickPhoto(isShop: true),
                                onClear: () => setState(() => _shopPhotoB64 = null),
                              ),
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: _photoBox(
                                label: 'Shopkeeper Photo',
                                b64: _shopkeeperPhotoB64,
                                onTap: () => _pickPhoto(isShop: false),
                                onClear: () =>
                                    setState(() => _shopkeeperPhotoB64 = null),
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                    const SizedBox(height: 14),
                    _card(
                      title: 'NOTES',
                      children: [
                        _field(
                          controller: _notesCtrl,
                          label: 'Notes',
                          hint: 'Optional remarks',
                          icon: Icons.notes_outlined,
                          maxLines: 3,
                          cap: TextCapitalization.sentences,
                        ),
                      ],
                    ),
                    const SizedBox(height: 22),
                    _saveButton(),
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
            child: const Icon(Icons.add_business_rounded, color: _brand, size: 24),
          ),
          const SizedBox(width: 14),
          const Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Add Shop',
                  style: TextStyle(
                    color: _ink,
                    fontSize: 24,
                    fontWeight: FontWeight.w800,
                    letterSpacing: -0.3,
                  ),
                ),
                SizedBox(height: 2),
                Text(
                  'Register a new shop',
                  style: TextStyle(color: _muted, fontSize: 13),
                ),
              ],
            ),
          ),
          // History button (UI only — opens AddShopHistoryScreen)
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
        tooltip: 'Shop History',
        icon: const Icon(Icons.history_rounded, color: _brand, size: 22),
        onPressed: () => Navigator.push(
          context,
          MaterialPageRoute(builder: (_) => const AddShopHistoryScreen()),
        ),
      ),
    );
  }

  Widget _empCard() {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: _brand.withOpacity(0.08),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: _brand.withOpacity(0.25)),
      ),
      child: Row(
        children: [
          const Icon(Icons.person_pin_circle_outlined, color: _brandDark, size: 22),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  _empName.isEmpty ? 'Employee' : _empName,
                  style: const TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w700,
                    color: _ink,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  'ID: ${_empId.isEmpty ? '—' : _empId}   •   ${_companyCode.isEmpty ? '—' : _companyCode}',
                  style: const TextStyle(fontSize: 12, color: _muted),
                ),
              ],
            ),
          ),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
            decoration: BoxDecoration(
              color: _brand,
              borderRadius: BorderRadius.circular(20),
            ),
            child: const Text(
              'Auto',
              style: TextStyle(
                color: Colors.white,
                fontSize: 11,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _card({required String title, required List<Widget> children}) {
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
          Text(
            title,
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w800,
              color: _muted.withOpacity(0.9),
              letterSpacing: 1.4,
            ),
          ),
          const SizedBox(height: 14),
          ...children,
        ],
      ),
    );
  }

  Widget _field({
    required TextEditingController controller,
    required String label,
    required String hint,
    required IconData icon,
    bool required = false,
    int maxLines = 1,
    TextInputType? keyboard,
    TextCapitalization cap = TextCapitalization.none,
    List<TextInputFormatter>? formatters,
    String? Function(String?)? validatorOverride,
  }) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _labelText(label, required),
          const SizedBox(height: 7),
          TextFormField(
            controller: controller,
            maxLines: maxLines,
            keyboardType: keyboard,
            textCapitalization: cap,
            inputFormatters: formatters,
            style: const TextStyle(fontSize: 15, color: _ink),
            validator: validatorOverride ??
                (required
                    ? (v) => (v == null || v.trim().isEmpty) ? '$label is required' : null
                    : null),
            decoration: _decoration(hint, icon),
          ),
        ],
      ),
    );
  }

  Widget _dateField() {
    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _labelText('Date of Birth', false),
          const SizedBox(height: 7),
          TextFormField(
            controller: _dobCtrl,
            readOnly: true,
            style: const TextStyle(fontSize: 15, color: _ink),
            onTap: () async {
              FocusScope.of(context).unfocus();
              final now = DateTime.now();
              final picked = await showDatePicker(
                context: context,
                initialDate: DateTime(now.year - 25),
                firstDate: DateTime(1940),
                lastDate: now,
                builder: (ctx, child) => Theme(
                  data: Theme.of(ctx).copyWith(
                    colorScheme: const ColorScheme.light(primary: _brand),
                  ),
                  child: child!,
                ),
              );
              if (picked != null) {
                final d = picked.day.toString().padLeft(2, '0');
                final m = picked.month.toString().padLeft(2, '0');
                _dobCtrl.text = '$d-$m-${picked.year}';
              }
            },
            decoration: _decoration('DD-MM-YYYY', Icons.cake_outlined),
          ),
        ],
      ),
    );
  }

  Widget _dropdown({
    required String label,
    required IconData icon,
    required String value,
    required List<String> items,
    required ValueChanged<String?> onChanged,
  }) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _labelText(label, false),
          const SizedBox(height: 7),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            decoration: BoxDecoration(
              color: _fieldFill,
              borderRadius: BorderRadius.circular(13),
              border: Border.all(color: _divider, width: 1.2),
            ),
            child: Row(
              children: [
                Icon(icon, color: _brand, size: 20),
                const SizedBox(width: 10),
                Expanded(
                  child: DropdownButtonHideUnderline(
                    child: DropdownButton<String>(
                      value: value,
                      isExpanded: true,
                      icon: const Icon(Icons.keyboard_arrow_down_rounded, color: _brand),
                      borderRadius: BorderRadius.circular(13),
                      style: const TextStyle(fontSize: 15, color: _ink),
                      items: items
                          .map((e) => DropdownMenuItem(value: e, child: Text(e)))
                          .toList(),
                      onChanged: onChanged,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  // Tappable, searchable City selector. Keeps required validation working
  // through the form (same behaviour as the old text field) by wrapping the
  // box in a FormField. The chosen value still lives in _cityCtrl.
  Widget _cityField() {
    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: FormField<String>(
        initialValue: _cityCtrl.text,
        validator: (_) =>
        _cityCtrl.text.trim().isEmpty ? 'City is required' : null,
        builder: (state) {
          final has = _cityCtrl.text.trim().isNotEmpty;
          final err = state.hasError;
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _labelText('City', true),
              const SizedBox(height: 7),
              GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () async {
                  FocusScope.of(context).unfocus();
                  await _openCityPicker();
                  state.didChange(_cityCtrl.text); // clears error once picked
                },
                child: Container(
                  padding:
                  const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
                  decoration: BoxDecoration(
                    color: _fieldFill,
                    borderRadius: BorderRadius.circular(13),
                    border: Border.all(
                      color: err
                          ? _danger
                          : (has ? _brand.withOpacity(0.55) : _divider),
                      width: err ? 1.5 : (has ? 1.6 : 1.2),
                    ),
                  ),
                  child: Row(
                    children: [
                      const Icon(Icons.location_city_outlined,
                          color: _brand, size: 20),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          has ? _cityCtrl.text : 'Select city',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 15,
                            color: has ? _ink : _muted.withOpacity(0.6),
                            fontWeight:
                            has ? FontWeight.w600 : FontWeight.w400,
                          ),
                        ),
                      ),
                      if (_loadingCities)
                        const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(
                              color: _brand, strokeWidth: 2.2),
                        )
                      else
                        const Icon(Icons.keyboard_arrow_down_rounded,
                            color: _brand),
                    ],
                  ),
                ),
              ),
              if (err)
                Padding(
                  padding: const EdgeInsets.only(top: 6, left: 12),
                  child: Text(
                    state.errorText!,
                    style: const TextStyle(color: _danger, fontSize: 12),
                  ),
                ),
            ],
          );
        },
      ),
    );
  }

  Widget _gpsRow() {
    final has = _latitude != null && _longitude != null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _labelText('GPS Coordinates', false),
        const SizedBox(height: 7),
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
        const SizedBox(height: 14),
      ],
    );
  }

  Widget _photoBox({
    required String label,
    required String? b64,
    required VoidCallback onTap,
    required VoidCallback onClear,
  }) {
    final has = b64 != null && b64.isNotEmpty;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _labelText(label, false),
        const SizedBox(height: 7),
        GestureDetector(
          onTap: onTap,
          child: Container(
            width: double.infinity,
            height: 120,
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
                Text('Add', style: TextStyle(fontSize: 12, color: _muted)),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _labelText(String text, bool required) => RichText(
    text: TextSpan(
      text: text,
      style: const TextStyle(
        fontSize: 13,
        fontWeight: FontWeight.w700,
        color: _ink,
      ),
      children: required
          ? const [TextSpan(text: '  *', style: TextStyle(color: _danger))]
          : const [],
    ),
  );

  InputDecoration _decoration(String hint, IconData icon) => InputDecoration(
    hintText: hint,
    hintStyle: TextStyle(color: _muted.withOpacity(0.6)),
    filled: true,
    fillColor: _fieldFill,
    prefixIcon: Icon(icon, color: _brand, size: 20),
    contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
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
    errorBorder: OutlineInputBorder(
      borderRadius: BorderRadius.circular(13),
      borderSide: const BorderSide(color: _danger, width: 1.5),
    ),
    focusedErrorBorder: OutlineInputBorder(
      borderRadius: BorderRadius.circular(13),
      borderSide: const BorderSide(color: _danger, width: 1.8),
    ),
  );

  Widget _saveButton() {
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
          onPressed: _saving ? null : _save,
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
              Icon(Icons.check_circle_outline_rounded, size: 20),
              SizedBox(width: 10),
              Text(
                'Save Shop',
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
}

// ── Input formatters ────────────────────────────────────────────────────────
// Phone / Contact / WhatsApp: max 11 digits, auto-dash as 0300-1234567
class _PhoneNumberFormatter extends TextInputFormatter {
  @override
  TextEditingValue formatEditUpdate(
      TextEditingValue oldValue, TextEditingValue newValue) {
    var digits = newValue.text.replaceAll(RegExp(r'\D'), '');
    if (digits.length > 11) digits = digits.substring(0, 11);
    final buf = StringBuffer();
    for (int i = 0; i < digits.length; i++) {
      if (i == 4) buf.write('-'); // after first 4 digits
      buf.write(digits[i]);
    }
    final text = buf.toString();
    return TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: text.length),
    );
  }
}

// CNIC: max 13 digits, auto-dash as 34603-1234567-1
class _CnicFormatter extends TextInputFormatter {
  @override
  TextEditingValue formatEditUpdate(
      TextEditingValue oldValue, TextEditingValue newValue) {
    var digits = newValue.text.replaceAll(RegExp(r'\D'), '');
    if (digits.length > 13) digits = digits.substring(0, 13);
    final buf = StringBuffer();
    for (int i = 0; i < digits.length; i++) {
      if (i == 5 || i == 12) buf.write('-'); // after 5th and 12th digit
      buf.write(digits[i]);
    }
    final text = buf.toString();
    return TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: text.length),
    );
  }
}