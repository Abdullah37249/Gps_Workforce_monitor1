import '../Services/wf_api.dart';
import '../Services/wf_refresh.dart';
import '../Services/wf_location_settings.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_net_monitor.dart';
import 'dart:convert';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flutter/material.dart';
import 'package:geolocator/geolocator.dart' as geo;
import '../ui/app_ui.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';
import '../ui/owned_dialog.dart';

import '../AppColors.dart';
import '../Services/remote_config_service.dart';

// ══════════════════════════════════════════════════════════════════════════════
// MODEL
// ══════════════════════════════════════════════════════════════════════════════

/// Run 2 (F10): pure — "You are here" inside a circle site, otherwise "1.2 km away" / "350 m away".
bool siteDistanceInside(double metres, double radius, {bool polygon = false}) => !polygon && metres <= radius;

String siteDistanceLabel(double metres, double radius, {bool polygon = false}) {
  if (siteDistanceInside(metres, radius, polygon: polygon)) return 'You are here';
  return metres >= 1000 ? '${(metres / 1000).toStringAsFixed(1)} km away' : '${metres.round()} m away';
}

class LocationItem {
  final String  locationId;   // v10.5: the server's location id (a uuid; int.tryParse gave 0)
  final String  locationName;
  final double  lat;
  final double  lng;
  final double  radius;
  final String  locationAddress;
  final String? shapeCoords;
  final String? shapeType;

  const LocationItem({
    required this.locationId,
    required this.locationName,
    required this.lat,
    required this.lng,
    required this.radius,
    required this.locationAddress,
    this.shapeCoords,
    this.shapeType,
  });

  factory LocationItem.fromJson(Map<String, dynamic> json) {
    return LocationItem(
      locationId      : (json['location_id'] ?? '').toString(),
      // v10.5: the location's name (building_office is the floor / building line)
      locationName    : (json['location_name'] ?? json['building_office'] ?? '').toString().trim(),
      lat             : double.parse(json['lat_in'].toString()),
      lng             : double.parse(json['lng_in'].toString()),
      radius          : double.parse(json['radius'].toString()),
      locationAddress : (json['location_address'] ?? '').toString().trim(),
      shapeCoords     : json['shape_coords']?.toString(),
      shapeType       : json['shape_type']?.toString(),
    );
  }
}

/// Run 1 (A2/A7): the line above the work-site list. Plain words, real
/// counts, correct singular/plural (it printed "[] length results found").
String workSiteCountLabel({required int total, required int matches, required bool searching}) {
  String sites(int n) => n == 1 ? '1 work site' : '$n work sites';
  if (!searching) return '${sites(total)} available';
  if (matches == 0) return 'No work site matches';
  return matches == 1 ? '1 match' : '$matches matches';
}

// ══════════════════════════════════════════════════════════════════════════════
// SCREEN
// ══════════════════════════════════════════════════════════════════════════════

class LocationSelectionScreen extends StatefulWidget {
  const LocationSelectionScreen({super.key});

  @override
  State<LocationSelectionScreen> createState() =>
      _LocationSelectionScreenState();
}

class _LocationSelectionScreenState extends State<LocationSelectionScreen>
    with SingleTickerProviderStateMixin, WfRefreshOnChange<LocationSelectionScreen> {

  // 26 Oct (stale-data audit): a site added / moved / removed by HR shows while this screen is open
  // (the change came from a load that just happened → no second forced read here)
  @override
  Set<String> get refreshTopics => const {'sites', 'config'};
  @override
  void onServerChange() => _fetchLocations(quiet: true, force: false);

  bool               _isLoading  = true;
  String?            _error;        // only "no work sites assigned" (a fact, not a failure)
  bool               _notLoaded  = false;   // Owner (17 Oct): nothing loads and nothing saved — AppNoDataYet
  List<LocationItem> _locations  = [];
  geo.Position? _here;   // run 2 (F10): to show how far each site is

  Future<void> _readHere() async {
    try {
      final last = await geo.Geolocator.getLastKnownPosition();
      if (last != null && mounted) setState(() => _here = last);
      final now = await geo.Geolocator.getCurrentPosition(locationSettings: await WfLocationSettings.get()).timeout(const Duration(seconds: 8));
      if (mounted) setState(() => _here = now);
    } catch (_) {}
  }

  /// Metres from the phone to [item]'s centre, or null when the phone's position is unknown.
  double? _distanceTo(LocationItem item) => _here == null
      ? null
      : geo.Geolocator.distanceBetween(_here!.latitude, _here!.longitude, item.lat, item.lng);
  bool               _isOffline  = false;

  String _empId       = '';
  String _companyCode = '';
  String _token       = '';

  late AnimationController _fadeCtrl;
  late Animation<double>   _fadeAnim;

  // ── Real-time Search Variables ────────────────────────────────────────────
  final TextEditingController _searchController = TextEditingController();
  final RxString _searchQuery = ''.obs;

  @override
  void initState() {
    super.initState();
    _fadeCtrl = AnimationController(
        vsync: this, duration: const Duration(milliseconds: 450));
    _fadeAnim = CurvedAnimation(parent: _fadeCtrl, curve: Curves.easeOut);
    _fadeCtrl.forward();
    _loadPrefsAndFetch();
    _readHere();
  }

  @override
  void dispose() {
    _fadeCtrl.dispose();
    _searchController.dispose();
    super.dispose();
  }

  Future<void> _loadPrefsAndFetch() async {
    final prefs = await SharedPreferences.getInstance();
    _empId       = prefs.get('emp_id')?.toString() ?? '';
    _companyCode = prefs.getString('companyCode') ?? '';
    _token       = prefs.getString('auth_token') ?? '';
    await _fetchLocations();
  }

  Future<void> _fetchLocations({bool quiet = false, bool force = true}) async {
    if (!mounted) return;   // Audit (15 Oct): mounted checks after every await
    // 26 Oct (stale-data audit): a quiet reload keeps the list on screen (pull-to-refresh, HR change)
    final keep = quiet && _locations.isNotEmpty;
    setState(() { if (!keep) _isLoading = true; _error = null; _notLoaded = false; _isOffline = false; });

    // 26 Oct (stale-data audit): the sites as the server has them NOW — legacyGet reads /config
    // that may be 5 min old (a site HR just added was missing). Offline: the saved copy, quietly.
    var fresh = !force;
    if (force) {
      final asked = DateTime.now();
      try { await WfConfig.load(force: true).timeout(const Duration(seconds: 10)); } catch (_) {}
      final at = await WfConfig.fetchedAt();
      fresh = at != null && !at.isBefore(asked.subtract(const Duration(seconds: 5)));
    }
    if (!mounted) return;

    try {
      final geofenceUrl = RemoteConfigService.getGeofenceUrl(_empId, _companyCode);
      final response = await WfApi.legacyGet('geofence', Uri.parse(geofenceUrl),
        headers: {
          'Content-Type': 'application/json',
          if (_token.isNotEmpty) 'Authorization': 'Bearer $_token',
        },
      ).timeout(Duration(seconds: RemoteConfigService.getApiTimeout()));

      if (response.statusCode == 200) {
        final data  = jsonDecode(response.body) as Map<String, dynamic>;
        final items = (data['items'] ?? []) as List<dynamic>;

        if (items.isEmpty) {
          _saveToCache([]);
          if (!mounted) return;
          setState(() {
            _isLoading = false;
            _error = 'No work sites assigned to you — contact admin.';
          });
          return;
        }

        final parsed = _parseItems(items);
        _saveToCache(items);
        if (!mounted) return;
        // 26 Oct (stale-data audit): not confirmed by the server just now → "showing saved" note
        setState(() { _locations = parsed; _isLoading = false; _isOffline = !fresh; });
        return;
      }
    } catch (e) {
      debugPrint('⚠️ Network error: $e');
    }

    await _loadFromCache();
  }

  Future<void> _saveToCache(List<dynamic> rawItems) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('cached_locations', jsonEncode(rawItems));
      await prefs.setString('cached_locations_emp_id', _empId);
    } catch (e) {
      debugPrint('⚠️ [LocationSession] cache save: $e');
    }
  }

  Future<void> _loadFromCache() async {
    try {
      final prefs      = await SharedPreferences.getInstance();
      // Audit (15 Oct): a shared phone must not show another employee's sites
      final cachedFor  = prefs.get('cached_locations_emp_id')?.toString() ?? '';
      final cachedJson = cachedFor == _empId ? prefs.getString('cached_locations') : null;
      if (!mounted) return;

      if (cachedJson == null || cachedJson.isEmpty) {
        setState(() {
          _isLoading = false;
          _notLoaded = true;   // Owner (17 Oct): sites on screen stay; none → AppNoDataYet
        });
        return;
      }

      final items  = (jsonDecode(cachedJson) as List<dynamic>);
      final parsed = _parseItems(items);

      if (parsed.isEmpty) {
        setState(() {
          _isLoading = false;
          _error = 'No work sites assigned to you — contact admin.';
        });
        return;
      }

      setState(() {
        _locations = parsed;
        _isLoading = false;
        _isOffline = true;
      });
    } catch (e) {
      if (!mounted) return;   // v10.5: the screen may be closed by now
      setState(() {
        _isLoading = false;
        _notLoaded = true;   // Owner (17 Oct): sites on screen stay; none → AppNoDataYet
      });
    }
  }

  List<LocationItem> _parseItems(List<dynamic> items) {
    final parsed = <LocationItem>[];
    for (final item in items) {
      try {
        parsed.add(LocationItem.fromJson(item as Map<String, dynamic>));
      } catch (e) {
        debugPrint('⚠️ [LocationSession] bad location item skipped: $e');
      }
    }
    return parsed;
  }

  Future<void> _saveAndGoBack(LocationItem item) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(WfConfig.kSelectedLocationId, item.locationId);   // v10.5: sent as locationId
    await prefs.setString('selected_location_name', item.locationName);
    await prefs.setDouble('selected_lat', item.lat);
    await prefs.setDouble('selected_lng', item.lng);
    await prefs.setDouble('selected_radius', item.radius);
    await prefs.setString('selected_location_address', item.locationAddress);

    if (item.shapeCoords != null) {
      await prefs.setString('selected_shape_coords', item.shapeCoords!);
    } else {
      await prefs.remove('selected_shape_coords');
    }
    if (item.shapeType != null) {
      await prefs.setString('selected_shape_type', item.shapeType!);
    } else {
      await prefs.remove('selected_shape_type');
    }

    // Phase 0 (17 Oct audit): closes THIS screen once — Get.back() was swallowed by a visible
    // toast (the pick was lost), and a double tap ran it twice and closed the clock-in screen too
    if (!mounted) return;
    closeOwnRoute<Map<String, dynamic>>(context, {
      'location_id'  : item.locationId,
      'location_name': item.locationName,
      'lat'          : item.lat,
      'lng'          : item.lng,
      'radius'       : item.radius,
      'address'      : item.locationAddress,
      'shape_coords' : item.shapeCoords,
      'shape_type'   : item.shapeType,
    });
  }

  @override
  Widget build(BuildContext context) {
    SystemChrome.setSystemUIOverlayStyle(const SystemUiOverlayStyle(
      statusBarColor: Colors.transparent,
      statusBarIconBrightness: Brightness.light,
    ));

    // UI (15 Oct): BannerScaffold like the other screens (body lifts over the banner edge).
    return BannerScaffold(
      banner: _buildHeader(),
      body: FadeTransition(
        opacity: _fadeAnim,
        child: Column(
          children: [
            if (_isOffline) _buildOfflineBanner(),
            // 26 Oct (stale-data audit): pull down to re-read the sites from the server
          Expanded(child: RefreshIndicator(
            onRefresh: () => _fetchLocations(quiet: true),
            child: _buildBody(),
          )),
          ],
        ),
      ),
    );
  }

  Widget _buildOfflineBanner() {
    // UI (15 Oct): theme warning colours (readable in light and dark).
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.fromLTRB(18, 0, 18, 4),
      decoration: BoxDecoration(
        color: AppColors.warningBg,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: AppColors.warning.withValues(alpha: 0.3)),
      ),
      padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 14),
      child: Row(
        children: [
          Icon(Icons.wifi_off_rounded, color: AppColors.warning, size: 16),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              '${netOfflineLabel()} – showing saved work sites',
              style: TextStyle(color: AppColors.warning, fontSize: 12, fontWeight: FontWeight.w600),
            ),
          ),
          GestureDetector(
            onTap: _fetchLocations,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
              decoration: BoxDecoration(
                color: AppColors.warning.withValues(alpha: 0.15),
                borderRadius: BorderRadius.circular(20),
              ),
              child: Text('Retry', style: TextStyle(color: AppColors.warning, fontSize: 11, fontWeight: FontWeight.w700)),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildBody() {
    if (_isLoading)  return _buildLoader();
    if (_error != null) return _buildError();
    if (_notLoaded && _locations.isEmpty) return _buildNotLoaded();
    return _buildLocationList();
  }

  Widget _buildLoader() {
    // UI (15 Oct): shared skeleton loader.
    return ListView(padding: const EdgeInsets.fromLTRB(18, 0, 18, 24), children: const [AppLoadingList()]);
  }

  Widget _buildError() {
    return Center(
      child: SingleChildScrollView(
        physics: const AlwaysScrollableScrollPhysics(),   // 26 Oct: pull-to-refresh
        padding: const EdgeInsets.symmetric(horizontal: 18),
        child: AppCard(child: AppEmptyState(
          icon: Icons.location_off_rounded,
          title: 'No work sites',
          message: _error ?? '',
          actionLabel: 'Refresh',
          actionIcon: Icons.refresh_rounded,
          onAction: _fetchLocations,
        )),
      ),
    );
  }

  // Owner (17 Oct): never an error — nothing saved on this phone yet and nothing loads now
  Widget _buildNotLoaded() {
    return Center(
      child: SingleChildScrollView(
        physics: const AlwaysScrollableScrollPhysics(),   // 26 Oct: pull-to-refresh
        padding: const EdgeInsets.symmetric(horizontal: 18),
        child: AppCard(child: AppNoDataYet(what: 'your work sites', onRefresh: _fetchLocations)),
      ),
    );
  }

  AppBanner _buildHeader() {
    return AppBanner(
      eyebrow: 'Attendance',
      title: 'Select work site',
      subtitle: 'Choose your work site',
      leading: const BannerBackButton(),
      action: BannerIconButton(icon: Icons.refresh_rounded, tooltip: 'Refresh', onTap: _fetchLocations),
    );
  }

  // ════════════════════════════════════════════════════════════════════════
  // ✅ REAL-TIME SEARCH LIST (Corrected with Obx)
  // ════════════════════════════════════════════════════════════════════════
  // ════════════════════════════════════════════════════════════════════════
  // ✅ REAL-TIME SEARCH LIST (With Overflow Fix)
  // ════════════════════════════════════════════════════════════════════════
  Widget _buildLocationList() {
    return Obx(() {
      final query = _searchQuery.value.toLowerCase().trim();
      final filteredLocations = (query.isEmpty
          ? [..._locations]
          : _locations.where((item) {
        final nameMatch = item.locationName.toLowerCase().contains(query);
        final addressMatch = item.locationAddress.toLowerCase().contains(query);
        return nameMatch || addressMatch;
      }).toList())
        // run 2 (F10): nearest first when the phone's position is known
        ..sort((a, b) => (_distanceTo(a) ?? double.maxFinite).compareTo(_distanceTo(b) ?? double.maxFinite));

      return Column(
        children: [
          // ── Professional Search Bar ──
          Padding(
            padding: const EdgeInsets.fromLTRB(18, 0, 18, 8),
            child: Container(
              decoration: BoxDecoration(
                color: AppColors.cardBg,
                borderRadius: BorderRadius.circular(999),
                border: Border.all(color: AppColors.divider),
                boxShadow: AppColors.cardShadow,
              ),
              child: TextField(
                controller: _searchController,
                onChanged: (value) => _searchQuery.value = value,
                style: TextStyle(fontSize: 14, color: AppColors.textPrimary),
                decoration: InputDecoration(
                  hintText: 'Search work site...',
                  hintStyle: TextStyle(color: AppColors.textSecondary.withValues(alpha: 0.6), fontSize: 14),
                  prefixIcon: Icon(Icons.search_rounded, color: AppColors.textSecondary, size: 22),
                  suffixIcon: _searchQuery.value.isNotEmpty
                      ? IconButton(
                    icon: Icon(Icons.close_rounded, color: AppColors.textSecondary, size: 20),
                    onPressed: () {
                      _searchController.clear();
                      _searchQuery.value = '';
                    },
                  )
                      : null,
                  filled: true,
                  fillColor: Colors.transparent,
                  contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(999), borderSide: BorderSide.none),
                  enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(999), borderSide: BorderSide.none),
                  focusedBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(16),
                    borderSide: BorderSide(color: AppColors.primary, width: 1.5),
                  ),
                ),
              ),
            ),
          ),

          // ── Results Count (FIXED OVERFLOW) ──
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 12, 24, 8),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                // ✅ FIX: Used Expanded so text wraps instead of overflowing
                Expanded(
                  child: Text(
                    workSiteCountLabel(
                      total: _locations.length,
                      matches: filteredLocations.length,
                      searching: query.isNotEmpty,
                    ),
                    style: TextStyle(color: AppColors.textSecondary, fontSize: 12, fontWeight: FontWeight.w500),
                    overflow: TextOverflow.ellipsis, // Optional: adds "..." if still too long
                  ),
                ),
                if (query.isNotEmpty)
                // ✅ FIX: Used FittedBox so "Searching:" text scales down if needed
                  FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(
                      'Searching: "$query"',
                      style: TextStyle(color: AppColors.primary.withValues(alpha: 0.7), fontSize: 11, fontWeight: FontWeight.w600),
                    ),
                  ),
              ],
            ),
          ),

          // ── Location List ──
          Expanded(
            child: SingleChildScrollView(
              physics: const AlwaysScrollableScrollPhysics(parent: BouncingScrollPhysics()),   // 26 Oct: pull-to-refresh
              padding: const EdgeInsets.fromLTRB(18, 0, 18, 40),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (filteredLocations.isEmpty)
                    // UI (15 Oct): shared empty state.
                    AppEmptyState(
                      icon: Icons.search_off_rounded,
                      title: 'No matches',
                      message: 'No work site matches "$query"',
                    )
                  else
                    ...List.generate(filteredLocations.length, (i) {
                      final item = filteredLocations[i];
                      return Padding(
                        padding: const EdgeInsets.only(bottom: 14),
                        child: _buildLocationCard(item),
                      );
                    }),
                ],
              ),
            ),
          ),
        ],
      );
    });
  }

  Widget _buildLocationCard(LocationItem item) {
    return GestureDetector(
      onTap: () => _saveAndGoBack(item),
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.all(18),
        decoration: BoxDecoration(
          color: AppColors.cardBg,
          borderRadius: BorderRadius.circular(24),
          border: Border.all(color: AppColors.divider),
          boxShadow: AppColors.cardShadow,
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              width: 56, height: 56,
              decoration: BoxDecoration(
                gradient: AppColors.primaryButtonGradient,
                borderRadius: BorderRadius.circular(18),
              ),
              child: Icon(Icons.location_on_rounded, size: 26, color: AppColors.textOnDark),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    item.locationName,
                    style: TextStyle(color: AppColors.textPrimary, fontSize: 15, fontWeight: FontWeight.w700, letterSpacing: 0.1),
                  ),
                  if (item.locationAddress.isNotEmpty) ...[
                    const SizedBox(height: 4),
                    Text(
                      item.locationAddress,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: AppColors.textSecondary, fontSize: 12, height: 1.4),
                    ),
                  ],
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 6,
                    runSpacing: 4,
                    children: [
                      // Run 1 (A7): raw coordinates and the "circle"/"polygon"
                      // shape name meant nothing to staff; only the size of
                      // the allowed area is shown.
                      // Run 2 (F10): how far the phone is — the radius alone did not tell staff
                      // which site they were at
                      if (_distanceTo(item) != null)
                        _InfoPill(
                          icon: Icons.near_me_rounded,
                          label: siteDistanceLabel(_distanceTo(item)!, item.radius, polygon: item.shapeType == 'polygon'),
                          color: siteDistanceInside(_distanceTo(item)!, item.radius, polygon: item.shapeType == 'polygon')
                              ? AppColors.greenTeal
                              : AppColors.textSecondary,
                        ),
                      _InfoPill(
                        icon: Icons.radar_rounded,
                        label: item.shapeType == 'polygon'
                            ? 'Marked area'
                            : 'Within ${item.radius.toStringAsFixed(0)} m',
                        color: AppColors.greenTeal,
                      ),
                    ],
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            Container(
              width: 34, height: 34,
              decoration: BoxDecoration(
                color: AppColors.tealDarkLt,
                shape: BoxShape.circle,
              ),
              child: Icon(Icons.arrow_forward_ios_rounded, color: AppColors.mintText, size: 15),
            ),
          ],
        ),
      ),
    );
  }

}

class _InfoPill extends StatelessWidget {
  final IconData icon;
  final String label;
  final Color color;

  const _InfoPill({required this.icon, required this.label, required this.color});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: color.withValues(alpha: 0.18)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 11, color: color),
          const SizedBox(width: 4),
          Text(label, style: TextStyle(fontSize: 11, color: color, fontWeight: FontWeight.w600)),
        ],
      ),
    );
  }
}

