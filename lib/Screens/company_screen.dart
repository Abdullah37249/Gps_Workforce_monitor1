
import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'HomeScreenComponents/app_bottom_navbar.dart';
import 'HomeScreenComponents/navbar.dart';
import 'HomeScreenComponents/sidebar_drawer.dart';
import 'SelfService/announcement_screen.dart';
import 'SelfService/team_screen.dart';
import 'SelfService/self_service_ui.dart' show errorText, isPassingProblem;

import 'company_help_screen.dart';
import 'news_screen.dart';
import '../Services/wf_api.dart';
import '../Services/wf_refresh.dart';
import '../AppColors.dart';
import '../ui/app_ui.dart' show AppEmptyState, AppNoDataYet;
import '../constants.dart' show routeHome;

// ═══════════════════════════════════════════════════════════════════════════
// company_screen.dart
//
// Shown when the "Company" tab is tapped on the bottom nav bar.
// Tabs: News / Policy / Help / Analytics — News/Policy/Help share the same
// searchable + filterable card-list UI, Analytics shows summary stat tiles.
//
// v8.1: News and Policy come from /announcements; Help is the app guide
// (CompanyHelpTab); "My team" comes from /team. No dummy data.
// ═══════════════════════════════════════════════════════════════════════════

enum _CompanyTab { news, policy, help, analytics }

enum _FilterType { all, unread }

class _Tag {
  final String label;
  final Color bg;
  final Color textColor;
  const _Tag(this.label, this.bg, this.textColor);
}

class _CompanyItem {
  final IconData icon;
  final String title;
  final String dateTime;
  final String description;
  final List<_Tag> tags;
  final bool isUnread;
  final String? id;           // v7: announcement id on our server

  const _CompanyItem({
    required this.icon,
    required this.title,
    required this.dateTime,
    required this.description,
    required this.tags,
    this.isUnread = false,
    this.id,
  });
}

class CompanyScreen extends StatefulWidget {
  final int currentIndex;
  final int chatBadgeCount;
  final ValueChanged<int> onNavTap;

  const CompanyScreen({
    super.key,
    required this.currentIndex,
    required this.onNavTap,
    this.chatBadgeCount = 0,
  });

  @override
  State<CompanyScreen> createState() => _CompanyScreenState();
}

class _CompanyScreenState extends State<CompanyScreen> with WfRefreshOnChange {
  final GlobalKey<ScaffoldState> _scaffoldKey = GlobalKey<ScaffoldState>();

  /// v10.10 (run 1, G2): Back on the Company tab closes the side menu, then goes back to the screen
  /// below — and to Home when Company is the last screen left (it used to leave the app at once).
  /// Home asks "Press back again to exit".
  Future<void> _onBack() async {
    if (_scaffoldKey.currentState?.isDrawerOpen ?? false) {
      _scaffoldKey.currentState?.closeDrawer();
      return;
    }
    final nav = Navigator.of(context);
    if (nav.canPop()) {
      nav.pop();
      return;
    }
    Get.offAllNamed(routeHome);
  }

  // ── Design tokens ──────────────────────────────────────────────────────
  static Color get _bgCream => AppColors.surface;
  static Color get _borderColor => AppColors.divider;
  static Color get _teal => AppColors.tealLight;
  static Color get _tealDark => AppColors.tealLight;
  static Color get _tealLight => AppColors.tealSurface;
  static Color get _textDark => AppColors.textPrimary;
  static Color get _textGray => AppColors.textSecondary;



  static Color get _blueBg => AppColors.tealDarkLt;
  static Color get _blueTx => AppColors.mintText;
  static Color get _orangeBg => AppColors.warningBg;
  static Color get _orangeTx => AppColors.error;

  _CompanyTab _selectedTab  = _CompanyTab.news;
  _FilterType _activeFilter = _FilterType.all;
  String      _searchQuery  = '';
  bool        _isRefreshing = false;

  // ── Read-state tracking ─────────────────────────────────────────────────
  // Items the user has tapped (i.e. marked as read) — 26 Oct (stale-data audit): by id, so two
  // notices with the same title are not both marked (the title only when there is no id).
  final Set<String> _readTitles = {};
  static String _readKey(_CompanyItem i) => (i.id != null && i.id!.isNotEmpty) ? 'id:${i.id}' : 't:${i.title}';

  final TextEditingController _searchController = TextEditingController();

  // ── User info ────────────────────────────────────────────────────────────
  String _empName = 'Employee';

  // ── News / Policy — GET /announcements?kind=news|policy (our server) ────
  List<_CompanyItem> _newsItems = [];
  bool _newsLoading = true;
  Object? _newsError;
  bool _newsCached = false;   // Audit (15 Oct): offline copy kept on the phone

  List<_CompanyItem> _policyItems = [];
  bool _policyLoading = true;
  Object? _policyError;
  bool _policyCached = false;


  /// v7: "My team" only for employees who lead a team or head a department (/config features.team).
  bool _showTeam = false;

  /// v10.5 (audit MEDIUM): News / Policy only when the company has News & policies
  /// (/config features.announcements); otherwise the screen opens on Help.
  bool _showNews = true;

  @override
  void initState() {
    super.initState();
    _loadUserInfo();
    _loadFeatures();
  }

  // 26 Oct (stale-data audit): HR posts a notice / changes the modules → the open screen follows
  @override
  Set<String> get refreshTopics => const {'news', 'features'};

  @override
  void onServerChange() => _loadFeatures();

  void _loadFeatures() {
    WfFeatures.on('team').then((v) { if (mounted) setState(() => _showTeam = v); });
    WfFeatures.all().then((f) {
      if (!mounted) return;
      final on = f['announcements'] == true;   // audit (15 Oct): same rule as the side menu (WfFeatures.on)
      setState(() {
        _showNews = on;
        if (!on && (_selectedTab == _CompanyTab.news || _selectedTab == _CompanyTab.policy)) _selectedTab = _CompanyTab.help;
      });
      if (on) {
        _loadNews();
        _loadPolicy();
      }
    });
  }

  Future<void> _loadUserInfo() async {
    final prefs = await SharedPreferences.getInstance();
    if (!mounted) return;   // v10.5: the screen may be closed by now
    setState(() {
      _empName = prefs.getString('userName') ?? 'Employee';
    });
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  List<_CompanyItem> get _baseItems {
    switch (_selectedTab) {
      case _CompanyTab.news:
        return _newsItems;
      case _CompanyTab.policy:
        return _policyItems;
      case _CompanyTab.help:
        return const [];   // the Help tab renders CompanyHelpTab
      case _CompanyTab.analytics:
        return const [];
    }
  }

  /// An item is effectively unread when it was originally unread AND hasn't
  /// been tapped by the user yet.
  bool _isEffectivelyUnread(_CompanyItem item) =>
      item.isUnread && !_readTitles.contains(_readKey(item));

  List<_CompanyItem> get _currentItems {
    var list = _baseItems;
    if (_activeFilter == _FilterType.unread) {
      list = list.where((i) => _isEffectivelyUnread(i)).toList();
    }
    if (_searchQuery.trim().isNotEmpty) {
      final q = _searchQuery.trim().toLowerCase();
      list = list
          .where((i) =>
      i.title.toLowerCase().contains(q) ||
          i.description.toLowerCase().contains(q))
          .toList();
    }
    return list;
  }

  void _handleRefresh() async {
    if (_isRefreshing) return;
    setState(() => _isRefreshing = true);
    if (_selectedTab == _CompanyTab.news) {
      await _loadNews();
    } else if (_selectedTab == _CompanyTab.policy) {
      await _loadPolicy();
    } else {
      // Help is the app guide (nothing to reload).
    }
    if (mounted) setState(() => _isRefreshing = false);
  }

  // ── Fetch News ──────────────────────────────────────────────────────────
  Future<void> _loadNews() async {
    setState(() {
      _newsLoading = _newsItems.isEmpty;   // 26 Oct (stale-data audit): a reload keeps the list on screen
      _newsError = null;
    });
    try {
      final fetched = await NewsService.fetchKind('news');   // v10.5: GET /announcements?kind=news
      if (!mounted) return;
      setState(() {
        _newsItems = fetched.items.map(_toCompanyItem).toList();
        _newsCached = fetched.cached;
        _newsLoading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _newsError = e;   // Owner (17 Oct): shown by _errorView — never as an error
        _newsLoading = false;
      });
    }
  }

  _CompanyItem _toCompanyItem(NewsItem n) {
    // v7: from our server; read state comes from the server
    return _CompanyItem(
      icon: Icons.campaign_rounded,
      title: n.title,
      dateTime: _formatNewsDate(n.startDate),
      description: n.message,
      tags: [if (n.pinned) _Tag('PINNED', _orangeBg, _orangeTx), if (n.hasFile) _Tag('ATTACHMENT', _blueBg, _blueTx)],
      isUnread: !n.read,
      id: n.id,
    );
  }

  // ── Fetch Policy ────────────────────────────────────────────────────────
  Future<void> _loadPolicy() async {
    setState(() {
      _policyLoading = _policyItems.isEmpty;   // 26 Oct (stale-data audit): a reload keeps the list on screen
      _policyError = null;
    });
    try {
      final fetched = await NewsService.fetchKind('policy');   // v10.5: GET /announcements?kind=policy
      if (!mounted) return;
      setState(() {
        _policyItems = fetched.items.map(_toPolicyItem).toList();
        _policyCached = fetched.cached;
        _policyLoading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _policyError = e;   // Owner (17 Oct): shown by _errorView — never as an error
        _policyLoading = false;
      });
    }
  }

  _CompanyItem _toPolicyItem(NewsItem n) {
    return _CompanyItem(
      icon: Icons.shield_rounded,
      title: n.title,
      dateTime: _formatNewsDate(n.startDate),
      description: n.message,
      tags: [
        if (n.requiresAck && !n.acknowledged) _Tag('PLEASE ACKNOWLEDGE', _orangeBg, _orangeTx),
        if (n.acknowledged) _Tag('ACKNOWLEDGED', _tealLight, _tealDark),
        if (n.hasFile) _Tag('ATTACHMENT', _blueBg, _blueTx),
      ],
      isUnread: !n.read,
      id: n.id,
    );
  }

  String _formatNewsDate(DateTime? d) {
    if (d == null) return '';
    const months = [
      'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
      'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
    ];
    return '${d.day.toString().padLeft(2, '0')} ${months[d.month - 1]} ${d.year}';
  }

  void _onTabSelected(_CompanyTab tab) {
    setState(() {
      _selectedTab = tab;
      _activeFilter = _FilterType.all;
      _searchController.clear();
      _searchQuery = '';
    });
  }

  @override
  Widget build(BuildContext context) {
    // Calculate user initials
    String userInitials = '?';
    if (_empName.trim().isNotEmpty) {
      final parts = _empName.trim().split(RegExp(r'\s+'));
      if (parts.length >= 2) {
        userInitials = '${parts[0][0]}${parts[1][0]}'.toUpperCase();
      } else {
        userInitials = _empName[0].toUpperCase();
      }
    }

    return PopScope<Object?>(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) { if (!didPop) _onBack(); },
      child: Scaffold(
      key: _scaffoldKey,
      backgroundColor: _bgCream,
      appBar: Navbar(
        title: 'Company',
        eyebrow: 'Organization',
        subtitle: 'Updates, policies and insights',
        userName: _empName,
        userInitials: userInitials,
        scaffoldKey: _scaffoldKey,
        // lastSync: 'Just now', // Optional: pass if you have a sync timestamp
      ),
      drawer: const AppDrawer(),
      body: SafeArea(
        bottom: false,
        child: Column(
          children: [
            _buildHeader(),
            _buildSegmentedControl(),
            if (_selectedTab != _CompanyTab.analytics &&
                _selectedTab != _CompanyTab.help)
              _buildUnreadAndControls()
            else
              const SizedBox(height: 16),
            Expanded(
              child: _selectedTab == _CompanyTab.analytics
                  ? const TeamTodayView()   // v7: "My team" from our server (leaders)
                  : _selectedTab == _CompanyTab.help
                  ? const CompanyHelpTab()
                  : _buildList(),
            ),
          ],
        ),
      ),
      bottomNavigationBar: AppBottomNavBar(
        currentIndex: widget.currentIndex,
        chatBadgeCount: widget.chatBadgeCount,
        onTap: widget.onNavTap,
      ),
      ),
    );
  }

  // ── Header ───────────────────────────────────────────────────────────
  Widget _buildHeader() {
    return const SizedBox(height: 12);
  }

  // ── Segmented control (News / Policy / Help / Analytics) ───────────────
  Widget _buildSegmentedControl() {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: Container(
        padding: const EdgeInsets.all(4),
        decoration: BoxDecoration(
          color: AppColors.cardBg,
          borderRadius: BorderRadius.circular(999),
          border: Border.all(color: _borderColor),
          boxShadow: AppColors.cardShadow,
        ),
        child: Row(
          children: [
            if (_showNews) Expanded(child: _segmentButton(_CompanyTab.news, 'News', Icons.campaign_rounded)),
            if (_showNews) Expanded(child: _segmentButton(_CompanyTab.policy, 'Policy', Icons.shield_outlined)),
            Expanded(child: _segmentButton(_CompanyTab.help, 'Help', Icons.help_rounded, isHelp: true)),
            if (_showTeam) Expanded(child: _segmentButton(_CompanyTab.analytics, 'My team', Icons.groups_rounded)),
          ],
        ),
      ),
    );
  }

  Widget _segmentButton(_CompanyTab tab, String label, IconData icon, {bool isHelp = false}) {
    final isActive = _selectedTab == tab;
    return GestureDetector(
      onTap: () => _onTabSelected(tab),
      behavior: HitTestBehavior.opaque,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 220),
        curve: Curves.easeOut,
        padding: const EdgeInsets.symmetric(vertical: 10),
        decoration: BoxDecoration(
          gradient: isActive ? AppColors.primaryButtonGradient : null,
          color: isActive ? null : Colors.transparent,
          borderRadius: BorderRadius.circular(999),
          boxShadow: isActive
              ? [BoxShadow(color: AppColors.bannerEnd.withOpacity(0.30), blurRadius: 12, spreadRadius: -4, offset: const Offset(0, 6))]
              : [],
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          mainAxisSize: MainAxisSize.min,
          children: [
            isHelp
                ? Container(
              width: 18,
              height: 18,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: isActive ? AppColors.textOnDark : _textDark,
              ),
              child: Icon(
                Icons.question_mark_rounded,
                size: 11,
                color: isActive ? _teal : AppColors.cardBg,
              ),
            )
                : Icon(icon, size: 18, color: isActive ? AppColors.textOnDark : _textDark),
            const SizedBox(width: 6),
            Flexible(
              child: Text(
                label,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  color: isActive ? AppColors.textOnDark : _textDark,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  // ── "X unread" + search bar + refresh + filter chips ────────────────────
  Widget _buildUnreadAndControls() {
    final unreadCount = _baseItems.where((i) => _isEffectivelyUnread(i)).length;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 10),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
            decoration: BoxDecoration(
              color: unreadCount > 0 ? AppColors.tealDarkLt : AppColors.neutralBg,
              borderRadius: BorderRadius.circular(999),
            ),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              Container(
                width: 6,
                height: 6,
                decoration: BoxDecoration(
                  color: unreadCount > 0 ? _teal : AppColors.textMuted,
                  shape: BoxShape.circle,
                ),
              ),
              const SizedBox(width: 6),
              Text(
                '$unreadCount unread',
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w700,
                  color: unreadCount > 0 ? AppColors.mintText : _textGray,
                ),
              ),
            ]),
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Row(
            children: [
              Expanded(
                child: Container(
                  height: 46,
                  decoration: BoxDecoration(
                    color: AppColors.cardBg,
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(color: _borderColor),
                    boxShadow: AppColors.cardShadow,
                  ),
                  child: TextField(
                    controller: _searchController,
                    onChanged: (v) => setState(() => _searchQuery = v),
                    style: TextStyle(fontSize: 14, color: _textDark),
                    decoration: InputDecoration(
                      hintText: 'Search...',
                      hintStyle: TextStyle(color: _textGray),
                      prefixIcon: Icon(Icons.search_rounded, color: _textGray, size: 22),
                      border: InputBorder.none,
                      isCollapsed: true,
                      contentPadding: const EdgeInsets.symmetric(vertical: 14),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 10),
              GestureDetector(
                onTap: _handleRefresh,
                child: Container(
                  width: 46,
                  height: 46,
                  decoration: BoxDecoration(
                    color: AppColors.cardBg,
                    shape: BoxShape.circle,
                    border: Border.all(color: _borderColor),
                    boxShadow: AppColors.cardShadow,
                  ),
                  alignment: Alignment.center,
                  child: _isRefreshing
                      ? SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2, color: _teal),
                  )
                      : Icon(Icons.refresh_rounded, color: _textDark, size: 22),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        SizedBox(
          height: 38,
          child: ListView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 16),
            children: [
              _filterChip('All', _FilterType.all),
              const SizedBox(width: 8),
              _filterChip('Unread', _FilterType.unread),
            ],
          ),
        ),
        const SizedBox(height: 14),
      ],
    );
  }

  Widget _filterChip(String label, _FilterType type) {
    final isActive = _activeFilter == type;
    return GestureDetector(
      onTap: () => setState(() => _activeFilter = type),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 8),
        decoration: BoxDecoration(
          color: isActive ? AppColors.tealDarkLt : AppColors.cardBg,
          borderRadius: BorderRadius.circular(999),
          border: Border.all(color: isActive ? _teal.withOpacity(0.35) : _borderColor),
        ),
        alignment: Alignment.center,
        child: Text(
          label,
          style: TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.w700,
            color: isActive ? AppColors.mintText : _textDark,
          ),
        ),
      ),
    );
  }

  // ── List of cards (News / Policy / Help) ────────────────────────────────
  // Audit (15 Oct): "Pull down to retry" now really works (RefreshIndicator), and an
  // offline copy says so.
  Widget _buildList() {
    final cached = _selectedTab == _CompanyTab.news ? _newsCached : _policyCached;
    final loading = _selectedTab == _CompanyTab.news ? _newsLoading : _policyLoading;
    final error = _selectedTab == _CompanyTab.news ? _newsError : _policyError;
    return RefreshIndicator(
      color: _teal,
      onRefresh: () => _selectedTab == _CompanyTab.policy ? _loadPolicy() : _loadNews(),
      child: Column(children: [
        if (cached && !loading && error == null)
          Container(
            width: double.infinity,
            margin: const EdgeInsets.fromLTRB(16, 0, 16, 10),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            // Owner (17 Oct): a quiet note for the saved copy, not a warning
            child: Row(children: [
              Icon(Icons.history_rounded, size: 14, color: AppColors.textMuted),
              const SizedBox(width: 6),
              Expanded(child: Text('Showing the last list saved on this phone.', style: TextStyle(fontSize: 12, color: AppColors.textMuted))),
            ]),
          ),
        Expanded(child: _buildListBody()),
      ]),
    );
  }

  // Owner (17 Oct): never an error — nothing saved yet shows AppNoDataYet; a refusal (e.g. 403 not
  // enabled) keeps the server's own reason, said neutrally
  Widget _errorView(Object e, String what, VoidCallback retry) => LayoutBuilder(
        builder: (_, c) => ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          children: [
            SizedBox(
              height: c.maxHeight,
              child: Center(
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 24),
                  child: e is WfApiError && !isPassingProblem(e)
                      ? AppEmptyState(icon: Icons.info_outline_rounded, title: 'Not available', message: errorText(e), actionLabel: 'Refresh', actionIcon: Icons.refresh_rounded, onAction: retry)
                      : AppNoDataYet(what: what, onRefresh: retry),
                ),
              ),
            ),
          ],
        ),
      );

  Widget _buildListBody() {
    if (_selectedTab == _CompanyTab.news && _newsLoading) {
      return Center(
        child: CircularProgressIndicator(strokeWidth: 2, color: _teal),
      );
    }
    // Owner (17 Oct): a list on screen stays on a failed refresh
    if (_selectedTab == _CompanyTab.news && _newsError != null && _newsItems.isEmpty) return _errorView(_newsError!, 'company news', _loadNews);
    if (_selectedTab == _CompanyTab.policy && _policyLoading) {
      return Center(
        child: CircularProgressIndicator(strokeWidth: 2, color: _teal),
      );
    }
    if (_selectedTab == _CompanyTab.policy && _policyError != null && _policyItems.isEmpty) return _errorView(_policyError!, 'company policies', _loadPolicy);
    final items = _currentItems;
    if (items.isEmpty) {
      // Polished empty state: mint icon tile, title and one line, in a white card.
      return ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
        children: [
          Container(
            padding: const EdgeInsets.fromLTRB(24, 30, 24, 30),
            decoration: BoxDecoration(
              color: AppColors.cardBg,
              borderRadius: BorderRadius.circular(24),
              border: Border.all(color: AppColors.divider),
              boxShadow: AppColors.cardShadow,
            ),
            child: Column(
              children: [
                Container(
                  width: 72,
                  height: 72,
                  decoration: BoxDecoration(color: AppColors.tealDarkLt, shape: BoxShape.circle),
                  child: Icon(Icons.inbox_rounded, size: 32, color: AppColors.mintText),
                ),
                const SizedBox(height: 14),
                Text('Nothing here yet',
                    style: TextStyle(fontSize: 16.5, fontWeight: FontWeight.w800, color: AppColors.textPrimary)),
                const SizedBox(height: 6),
                Text('New items from your company will show here.',
                    textAlign: TextAlign.center,
                    style: TextStyle(fontSize: 13, height: 1.45, color: _textGray)),
              ],
            ),
          ),
        ],
      );
    }
    return ListView.builder(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 20),
      itemCount: items.length,
      itemBuilder: (context, index) {
        final item = items[index];
        return GestureDetector(
          onTap: () async {
            if (_isEffectivelyUnread(item)) {
              setState(() => _readTitles.add(_readKey(item)));
            }
            // v7: open it (marks it read on our server; policies can be acknowledged)
            if (item.id != null) {
              await Navigator.push(context, MaterialPageRoute(builder: (_) => AnnouncementScreen(id: item.id!)));
              if (_selectedTab == _CompanyTab.policy) {
                _loadPolicy();
              } else {
                _loadNews();
              }
            }
          },
          child: _buildCard(item),
        );
      },
    );
  }

  Widget _buildCard(_CompanyItem item) {
    final unread = _isEffectivelyUnread(item);
    return Container(
      margin: const EdgeInsets.only(bottom: 14),
      decoration: BoxDecoration(
        color: AppColors.cardBg,
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: _borderColor),
        boxShadow: AppColors.cardShadow,
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(24),
        child: IntrinsicHeight(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Container(width: 4, color: unread ? _teal : Colors.transparent),
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Container(
                        width: 44,
                        height: 44,
                        decoration: BoxDecoration(gradient: AppColors.primaryButtonGradient, borderRadius: BorderRadius.circular(15)),
                        child: Icon(item.icon, color: AppColors.textOnDark, size: 21),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Expanded(
                                  child: Text(
                                    item.title,
                                    style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: _textDark),
                                  ),
                                ),
                                if (unread)
                                  Container(
                                    width: 8,
                                    height: 8,
                                    margin: const EdgeInsets.only(left: 8, top: 5),
                                    decoration: BoxDecoration(shape: BoxShape.circle, color: _teal),
                                  ),
                              ],
                            ),
                            const SizedBox(height: 4),
                            Text(item.dateTime, style: TextStyle(fontSize: 12, color: _textGray)),
                            const SizedBox(height: 10),
                            Text(
                              item.description,
                              style: TextStyle(fontSize: 13.5, color: _textGray, height: 1.4),
                            ),
                            const SizedBox(height: 12),
                            Wrap(
                              spacing: 8,
                              runSpacing: 8,
                              children: item.tags
                                  .map((t) => Container(
                                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                                decoration: BoxDecoration(color: t.bg, borderRadius: BorderRadius.circular(8)),
                                child: Text(
                                  t.label,
                                  style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: t.textColor),
                                ),
                              ))
                                  .toList(),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
