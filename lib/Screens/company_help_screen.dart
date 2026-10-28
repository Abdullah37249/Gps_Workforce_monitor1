
import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';
import '../Services/wf_api.dart';
import '../AppColors.dart';

import '../ui/app_toast.dart';
import '../ui/app_ui.dart';
// ═══════════════════════════════════════════════════════════════════════════
// company_help_tab.dart
//
// Content rendered inside CompanyScreen's body when the "Help" segment is
// selected (see company_screen.dart). Self-contained: info banner, search
// bar, category grid, and a tappable help-topics list.
//
// v8.1: _categories and _topics are the APP's own how-to guide (how this app
// version works), not company data. Every step matches a real screen of v8.1;
// company-specific facts (policies, news) come from /announcements.
// ═══════════════════════════════════════════════════════════════════════════

class _HelpCategory {
  final String key;
  final IconData icon;
  final String title;
  final String description;

  const _HelpCategory({
    required this.key,
    required this.icon,
    required this.title,
    required this.description,
  });
}

class _HelpTopic {
  final String categoryKey;
  final String title;
  final String subtitle;
  final List<String> steps;

  const _HelpTopic({
    required this.categoryKey,
    required this.title,
    required this.subtitle,
    required this.steps,
  });
}

class CompanyHelpTab extends StatefulWidget {
  const CompanyHelpTab({super.key});

  @override
  State<CompanyHelpTab> createState() => _CompanyHelpTabState();
}

/// Pure (MOBILE_API §6, 28 Oct): the seller's public contacts from `/config.support`
/// {name, url, whatsapp, phone, email} as (label, link) pairs; empty when none.
List<(String, String)> supportLinks(dynamic support) {
  if (support is! Map) return const [];
  String v(String k) => '${support[k] ?? ''}'.trim();
  final digits = v('whatsapp').replaceAll(RegExp(r'[^0-9]'), '');
  return [
    if (v('phone').isNotEmpty) ('Call ${v('phone')}', 'tel:${v('phone').replaceAll(' ', '')}'),
    if (digits.isNotEmpty) ('WhatsApp', 'https://wa.me/$digits'),
    if (v('email').isNotEmpty) (v('email'), 'mailto:${v('email')}'),
    if (v('url').startsWith('https://') || v('url').startsWith('http://')) ('Website', v('url')),
  ];
}

class _CompanyHelpTabState extends State<CompanyHelpTab> {
  Map<dynamic, dynamic>? _support;   // /config.support (MOBILE_API §6)
  // ── Design tokens — mirrors CompanyScreen's palette for visual consistency ──
  static Color get _bgCream => AppColors.tealDarkLt;
  static Color get _teal => AppColors.tealLight;
  static Color get _tealDark => AppColors.tealLight;
  static Color get _tealLight => AppColors.tealSurface;
  static Color get _borderColor => AppColors.divider;
  static Color get _textDark => AppColors.textPrimary;
  static Color get _textGray => AppColors.textSecondary;

  final TextEditingController _searchController = TextEditingController();
  String _query = '';
  String? _selectedCategoryKey;

  // Scroll controller for list view
  final ScrollController _scrollController = ScrollController();
  // Key for the attendance topics section
  final GlobalKey _attendanceSectionKey = GlobalKey();

  // ── App guide — categories (how this app works) ───────────────────────
  static const List<_HelpCategory> _categories = [
    _HelpCategory(
      key: 'attendance',
      icon: Icons.event_available_rounded,
      title: 'Attendance',
      description: 'Clock in, clock out and attendance basics.',
    ),
    _HelpCategory(
      key: 'requests',
      icon: Icons.send_rounded,
      title: 'Requests',
      description: 'Leaves, expenses, loans and complaints.',
    ),
    _HelpCategory(
      key: 'tasks',
      icon: Icons.checklist_rounded,
      title: 'Tasks',
      description: 'Working on assigned and self-created tasks.',
    ),
    _HelpCategory(
      key: 'breaks',
      icon: Icons.coffee_rounded,
      title: 'Breaks',
      description: 'Lunch and short break recording.',
    ),
    _HelpCategory(
      key: 'gps',
      icon: Icons.location_on_rounded,
      title: 'GPS & Location',
      description: 'Location services and geo fence.',
    ),
    _HelpCategory(
      key: 'reports',
      icon: Icons.bar_chart_rounded,
      title: 'My records',
      description: 'Attendance, payslips, timesheet.',   // v10.10 (run 1, C6): fits the tile
    ),
  ];

  // ── App guide — topics (each step is a real v8.1 screen) ──────────────
  static const List<_HelpTopic> _topics = [
    _HelpTopic(
      categoryKey: 'attendance',
      title: 'How to Clock In',
      subtitle: 'Record your start of duty with time and location.',
      // v10.10 (run 1, C1): the steps the app really shows today
      steps: [
        'Open the Home tab and turn on Location (GPS) and the internet.',
        'Tap Clock In.',
        'If your company has more than one work site, choose the site you are at.',
        'The phone checks itself (location, time, battery and other settings). Fix anything shown in red, then try again.',
        'If asked, take a selfie: hold the phone at face height in good light until your face is checked.',
        'Wait for the success message. The Home card then shows your clock-in time.',
      ],
    ),
    _HelpTopic(
      categoryKey: 'attendance',
      title: 'How to Clock Out',
      subtitle: 'End your duty and record total worked time.',
      steps: [
        'Open the Home tab.',
        'End any break that is still running.',
        'Tap Clock Out.',
        'If asked, take a selfie the same way as at clock-in.',
        'Wait for the success message with your total worked time.',
      ],
    ),
    _HelpTopic(
      categoryKey: 'attendance',
      title: 'Selfie / face check',
      subtitle: 'Why the app asks for your face and what to do if it fails.',
      steps: [
        'Your company may ask for a selfie at clock-in and clock-out, so nobody else can clock in for you.',
        'Remove sunglasses or a mask, face the light, and hold the phone still at face height.',
        'If the check fails, try again in better light.',
        'Still failing? Tell your HR or manager — they can see what happened.',
      ],
    ),
    _HelpTopic(
      categoryKey: 'gps',
      title: 'Why GPS verification is required',
      subtitle: 'Confirms you are at the assigned site before clocking in.',
      steps: [
        'Your live location is compared with the saved site coordinates.',
        'A radius around the site (geofence) decides if you are in range.',
        'Clock-in only succeeds when you are inside this radius.',
        'If you are out of range, an Out of Range message appears instead.',
      ],
    ),
    _HelpTopic(
      categoryKey: 'requests',
      title: 'How to Submit a Leave Request',
      subtitle: 'Apply for leave and track its approval status.',
      steps: [
        // Audit (15 Oct): the real path (Requests → Leaves card → New Request; History for status)
        'Open the Requests tab.',
        'On the Leaves card, tap New Request (for part of a day, use the Half Day card).',
        'Select the leave type and date range.',
        'Add a reason and attach a document if needed.',
        'Tap Send for approval, then follow the status with History on the Leaves card.',
      ],
    ),
    _HelpTopic(
      categoryKey: 'tasks',
      title: 'Completing an Assigned Task',
      subtitle: 'Start, chat, and finish a task.',
      steps: [
        'Open the Tasks tab and tap the task.',
        'Tap Start — the clock runs and your time goes to your timesheet.',
        'Tick the checklist items and use Chat to talk to your lead.',
        'Tap Hold (with a reason) if you are stuck.',
        'Tap Done; if the task needs proof, take the photo at the place.',
      ],
    ),
    _HelpTopic(
      categoryKey: 'breaks',
      title: 'Recording a Break',
      subtitle: 'Log lunch and short breaks during your shift.',
      steps: [
        'Open the Breaks tab while you are clocked in.',
        'Choose a break allowed by your company break policy.',
        'Tap Start, take your break, then tap End.',
        'The number of breaks a day is limited by your company.',
      ],
    ),
    _HelpTopic(
      categoryKey: 'reports',
      title: 'Viewing Your Records',
      subtitle: 'Attendance history, payslips and timesheet.',
      steps: [
        'Open the side menu.',
        'Attendance shows your days, times and status from the server.',
        'Salary Slip shows your payslips (if your company uses payroll).',
        'My Timesheet shows your time on tasks for each day.',
      ],
    ),
  ];

  @override
  void dispose() {
    _searchController.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  List<_HelpTopic> get _filteredTopics {
    var list = _topics;
    if (_selectedCategoryKey != null) {
      list = list.where((t) => t.categoryKey == _selectedCategoryKey).toList();
    }
    final q = _query.trim().toLowerCase();
    if (q.isNotEmpty) {
      // v10.10 (run 1, C2): the steps count too ("selfie", "site", "break" …)
      list = list
          .where((t) =>
      t.title.toLowerCase().contains(q) ||
          t.subtitle.toLowerCase().contains(q) ||
          t.steps.any((s) => s.toLowerCase().contains(q)))
          .toList();
    }
    return list;
  }

  String? get _selectedCategoryTitle {
    if (_selectedCategoryKey == null) return null;
    return _categories
        .firstWhere((c) => c.key == _selectedCategoryKey)
        .title;
  }

  void _onCategoryTap(String key) {
    setState(() {
      _selectedCategoryKey = _selectedCategoryKey == key ? null : key;
    });

    // ✅ FIX: Scroll to the BOTTOM where filtered topics appear
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scrollController.hasClients) {
        // Get the maximum scroll extent (bottom of the list)
        final maxScroll = _scrollController.position.maxScrollExtent;
        _scrollController.animateTo(
          maxScroll,
          duration: const Duration(milliseconds: 400),
          curve: Curves.easeInOut,
        );
      }
    });
  }

  void _showInfoTip() {
    AppToast.show('Tap a category to filter topics, or search for keywords above.', tone: ToastTone.info);
  }

  void _openTopic(_HelpTopic topic) {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      builder: (context) => ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.of(context).size.height * 0.85,
        ),
        child: SafeArea(
          top: false,
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(22, 14, 22, 28),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: Text(
                        topic.title,
                        style: TextStyle(
                          fontSize: 18,
                          fontWeight: FontWeight.w800,
                          color: _textDark,
                          letterSpacing: -0.2,
                        ),
                      ),
                    ),
                    const SizedBox(width: 12),
                    GestureDetector(
                      onTap: () => Navigator.of(context).pop(),
                      child: Container(
                        width: 38,
                        height: 38,
                        decoration: BoxDecoration(
                          color: _bgCream,
                          shape: BoxShape.circle,
                        ),
                        alignment: Alignment.center,
                        child: Icon(Icons.close_rounded,
                            size: 20, color: _textDark),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 16),
                Divider(height: 1, thickness: 1, color: _borderColor),
                const SizedBox(height: 16),
                Text(
                  topic.subtitle,
                  style: TextStyle(fontSize: 15, color: _textGray, height: 1.4),
                ),
                const SizedBox(height: 20),
                Text(
                  'STEP-BY-STEP',
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w800,
                    color: _textGray,
                    letterSpacing: 1.0,
                  ),
                ),
                const SizedBox(height: 14),
                for (var i = 0; i < topic.steps.length; i++)
                  Padding(
                    padding: EdgeInsets.only(
                      bottom: i == topic.steps.length - 1 ? 0 : 12,
                    ),
                    child: _buildStepRow(i + 1, topic.steps[i]),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildStepRow(int number, String text) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        Container(
          width: 34,
          height: 34,
          decoration: BoxDecoration(color: _teal, shape: BoxShape.circle),
          alignment: Alignment.center,
          child: Text(
            '$number',
            style: const TextStyle(
                fontSize: 14, fontWeight: FontWeight.w800, color: AppColors.textOnDark),
          ),
        ),
        const SizedBox(width: 14),
        Expanded(
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
            decoration: BoxDecoration(
              color: AppColors.tealDarkLt,
              borderRadius: BorderRadius.circular(18),
            ),
            child: Text(
              text,
              style: TextStyle(fontSize: 14.5, color: _textDark, height: 1.3),
            ),
          ),
        ),
      ],
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_support == null) {
      WfConfig.cached().then((c) {
        final s = c?['support'];
        if (mounted && s is Map) setState(() => _support = s);
      }).catchError((_) {});
    }
  }

  /// MOBILE_API §6: "Help" shows the seller's contacts.
  Widget _buildSupportCard() {
    final name = '${_support?['name'] ?? ''}'.trim();
    return AppCard(
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(name.isEmpty ? 'Need more help?' : 'Need more help? Contact $name', style: AppUi.title),
        const SizedBox(height: 10),
        Wrap(spacing: 8, runSpacing: 8, children: [
          for (final (label, link) in supportLinks(_support))
            ActionChip(
              label: Text(label, overflow: TextOverflow.ellipsis),
              onPressed: () => launchUrl(Uri.parse(link), mode: LaunchMode.externalApplication).catchError((_) => false),
            ),
        ]),
      ]),
    );
  }

  @override
  Widget build(BuildContext context) {
    final topics = _filteredTopics;
    final activeCategory = _selectedCategoryTitle;

    // Check if attendance topics exist in filtered list
    final hasAttendanceTopics = topics.any((t) => t.categoryKey == 'attendance');

    return ListView(
      controller: _scrollController,
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
      children: [
        _buildInfoBanner(),
        const SizedBox(height: 14),
        if (supportLinks(_support).isNotEmpty) ...[_buildSupportCard(), const SizedBox(height: 14)],
        _buildSearchBar(),
        const SizedBox(height: 18),
        // v10.10 (run 1, C2): while searching, the results come right under the search box
        // (they were below all six category tiles, so the search looked broken)
        if (_query.trim().isEmpty) ...[
          _buildCategoryGrid(),
          const SizedBox(height: 18),
        ],
        if (activeCategory != null) ...[
          _buildActiveFilterChip(activeCategory),
          const SizedBox(height: 14),
        ],
        if (topics.isEmpty)
          _buildEmptyTopics()
        else ...[
          // Attendance section with key for scrolling
          if (hasAttendanceTopics && _selectedCategoryKey == null) ...[
            Container(
              key: _attendanceSectionKey,
              padding: const EdgeInsets.only(bottom: 8),
              child: Text(
                'Attendance Topics',
                style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w700,
                  color: _textDark,
                ),
              ),
            ),
          ],
          ...topics.map((topic) => _buildTopicCard(topic)),
        ],
      ],
    );
  }

  // ── Active category filter chip ─────────────────────────────────────
  Widget _buildActiveFilterChip(String title) {
    return Align(
      alignment: Alignment.centerLeft,
      child: GestureDetector(
        onTap: () => setState(() => _selectedCategoryKey = null),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
          decoration: BoxDecoration(
            color: AppColors.tealDarkLt,
            borderRadius: BorderRadius.circular(999),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                'Showing: $title',
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w700,
                  color: _tealDark,
                ),
              ),
              const SizedBox(width: 6),
              Icon(Icons.close_rounded, size: 15, color: _tealDark),
            ],
          ),
        ),
      ),
    );
  }

  // ── Info banner ──────────────────────────────────────────────────────
  Widget _buildInfoBanner() {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: AppColors.cardBg,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: _borderColor),
        boxShadow: AppColors.cardShadow,
      ),
      child: Row(
        children: [
          // One "i" only: the tappable tip on the right. The lead icon is a hint bulb.
          Icon(Icons.tips_and_updates_rounded, size: 18, color: _teal),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              'Search help topics or pick a category below.',
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w500,
                color: _textGray,
              ),
            ),
          ),
          const SizedBox(width: 8),
          GestureDetector(
            onTap: _showInfoTip,
            child: Container(
              width: 22,
              height: 22,
              decoration: BoxDecoration(
                color: _tealLight,
                shape: BoxShape.circle,
              ),
              alignment: Alignment.center,
              child: Icon(Icons.info_rounded, size: 13, color: _tealDark),
            ),
          ),
        ],
      ),
    );
  }

  // ── Search bar ───────────────────────────────────────────────────────
  Widget _buildSearchBar() {
    return Container(
      height: 48,
      decoration: BoxDecoration(
        color: AppColors.cardBg,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: _borderColor),
        boxShadow: AppColors.cardShadow,
      ),
      child: TextField(
        controller: _searchController,
        onChanged: (v) => setState(() => _query = v),
        style: TextStyle(fontSize: 14, color: _textDark),
        decoration: InputDecoration(
          hintText: 'Search help topics...',
          hintStyle: TextStyle(color: _textGray),
          prefixIcon: Icon(Icons.search_rounded, color: _textGray, size: 22),
          border: InputBorder.none,
          isCollapsed: true,
          contentPadding: const EdgeInsets.symmetric(vertical: 14),
        ),
      ),
    );
  }

  // ── Category grid ───────────────────────────────────────────────────
  Widget _buildCategoryGrid() {
    // Owner (17 Oct): cards as tall as their content on every phone, never width-sized
    return AppGrid(columns: 2, spacing: 14, children: [for (final c in _categories) _buildCategoryCard(c)]);
  }

  Widget _buildCategoryCard(_HelpCategory category) {
    final isSelected = _selectedCategoryKey == category.key;
    return GestureDetector(
      onTap: () => _onCategoryTap(category.key),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 180),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 18),
        decoration: BoxDecoration(
          color: AppColors.cardBg,
          borderRadius: BorderRadius.circular(24),
          border: Border.all(
            color: isSelected ? _teal : _borderColor,
            width: isSelected ? 1.6 : 1,
          ),
          boxShadow: isSelected
              ? [
            BoxShadow(
              color: _teal.withOpacity(0.18),
              blurRadius: 12,
              offset: const Offset(0, 4),
            ),
          ]
              : AppColors.cardShadow,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 56,
              height: 56,
              decoration: BoxDecoration(
                gradient: const LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: [AppColors.bannerStart, AppColors.bannerEnd],
                ),
                borderRadius: BorderRadius.circular(18),
              ),
              child: Icon(category.icon, color: AppColors.textOnDark, size: 26),
            ),
            const SizedBox(height: 12),
            // owner (17 Oct): one word never breaks ("Attendanc / e") — it shrinks to fit
            FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(
                category.title,
                textAlign: TextAlign.center,
                maxLines: 1,
                style: TextStyle(
                    fontSize: 15.5, fontWeight: FontWeight.w800, color: _textDark),
              ),
            ),
            const SizedBox(height: 6),
            Text(
              category.description,
              textAlign: TextAlign.center,
              maxLines: 4,   // owner (17 Oct): the tile grows (AppGrid) — never cut on a narrow phone
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 12, color: _textGray, height: 1.3),
            ),
          ],
        ),
      ),
    );
  }

  // ── Topic list ───────────────────────────────────────────────────────
  Widget _buildTopicCard(_HelpTopic topic) {
    return GestureDetector(
      onTap: () => _openTopic(topic),
      child: Container(
        margin: const EdgeInsets.only(bottom: 12),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
        decoration: BoxDecoration(
          color: AppColors.cardBg,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: _borderColor),
          boxShadow: AppColors.cardShadow,
        ),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    topic.title,
                    style: TextStyle(
                        fontSize: 15, fontWeight: FontWeight.w700, color: _textDark),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    topic.subtitle,
                    style: TextStyle(fontSize: 13, color: _textGray, height: 1.3),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            Icon(Icons.chevron_right_rounded, color: _textGray),
          ],
        ),
      ),
    );
  }

  // UI (15 Oct): the shared empty state.
  Widget _buildEmptyTopics() {
    return const Padding(
      padding: EdgeInsets.symmetric(vertical: 12),
      child: AppEmptyState(
        icon: Icons.search_off_rounded,
        title: 'No topics found',
        message: 'Try a different word, or clear the search to see every topic.',
      ),
    );
  }
}