

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../AppColors.dart';
import 'HomeScreenComponents/app_bottom_navbar.dart';
import 'HomeScreenComponents/navbar.dart';
import 'HomeScreenComponents/sidebar_drawer.dart';
import 'WidgetDesignes/request_summary_widget.dart';
import 'expense_claim_screen.dart';
import 'expense_history_screen.dart';
import 'leave_screen.dart';
import 'loan_advance_screen.dart';
import 'loan_history_screen.dart';
import 'leave_report_get_screen.dart';
import 'complaint_screen.dart';
import '../Services/wf_api.dart';
import '../Services/wf_config_refresher.dart';
import '../Services/wf_refresh.dart';
import 'suggestion_screen.dart';
import 'requests_common.dart';
import '../ui/app_feedback.dart';
import '../ui/nav_guard.dart';


// ═══════════════════════════════════════════════════════════════════════════
// actions_screen.dart
//
// Actions Screen — Request / Expense / Others tabs
// + RequestSummaryWidget: Leave aur Loan ke combined counts
// ═══════════════════════════════════════════════════════════════════════════

class ActionsScreen extends StatefulWidget {
  final int currentIndex;
  final int chatBadgeCount;
  final ValueChanged<int>? onNavTap;

  const ActionsScreen({
    super.key,
    this.currentIndex = 1,
    this.chatBadgeCount = 0,
    this.onNavTap,
  });

  @override
  State<ActionsScreen> createState() => _ActionsScreenState();
}

class _ActionsScreenState extends State<ActionsScreen> with WfRefreshOnChange {
  final GlobalKey<ScaffoldState> _scaffoldKey = GlobalKey<ScaffoldState>();

  // 0 = Request, 1 = Expense, 2 = Others
  int _selectedTab = 0;

  // ── Summary state (Mobile API stage 2, D-87) ───────────────────────────
  Map<String, dynamic>? _leaveSum;
  Map<String, dynamic>? _loanSum;
  Map<String, dynamic>? _expenseSum;
  /// v10.10 (run 1, R5): counts by state from the rows of all three lists, so the tiles add up
  /// and approved / rejected loans and expenses count too (their summaries give amounts only).
  RequestCounts? _counts;
  bool _sumLoading = true;
  // /config features: cards the company's plan does not have are hidden
  bool _fLeave = false, _fLoans = false, _fExpenses = false, _fComplaints = false, _fSuggestions = false;
  String _empName     = 'Employee';
  /// Audit (15 Oct): no /config features saved yet (every card hidden) — say so instead of blank tabs.
  bool _noSettings = false;
  bool _featuresRead = false;   // prod test (19 Oct)

  // ── Design Tokens  (mapped to AppColors) ──────────────────────────────
  static Color get _bgColor => AppColors.surface;
  static Color get _cardBg => AppColors.cardBg;
  static Color get _borderColor => AppColors.divider;
  static Color get _textGray => AppColors.textSecondary;

  // ── Request tab cards ──────────────────────────────────────────────────
  static List<_ActionCard> get _requestCards => [
    _ActionCard(
      iconBg: AppColors.cyan,
      icon: Icons.beach_access_rounded,
      title: 'Leaves',
      subtitle: 'Apply for full-day leave.',
      pendingCount: 0,   // v8.1: template only — the count comes from the server summary
    ),
    _ActionCard(
      iconBg: AppColors.greenTeal,
      icon: Icons.access_time_rounded,
      title: 'Half Day',
      subtitle: 'Apply for leave for part of the day.',
      pendingCount: 0,
    ),
    _ActionCard(
      iconBg: AppColors.warning,
      icon: Icons.attach_money_rounded,
      title: 'Loan / Advance',
      subtitle: 'Request salary advance or employee loan.',
      pendingCount: 0,   // v8.1: template only — the count comes from the server summary
    ),
  ];

  // ── Expense tab cards ──────────────────────────────────────────────────
  static List<_ActionCard> get _expenseCards => [
    const _ActionCard(
      iconBg: AppColors.greenTealDk,
      icon: Icons.receipt_long_rounded,
      title: 'Expense Claim',
      subtitle: 'Submit your work-related expenses.',
      pendingCount: 0,
    ),
  ];

  // ── Others tab cards ───────────────────────────────────────────────────
  static List<_ActionCard> get _othersCards => [
    _ActionCard(
      iconBg: AppColors.primary,
      icon: Icons.feedback_rounded,
      title: 'Suggestion',
      subtitle: 'Share your ideas or workplace suggestions.',
      pendingCount: 0,
    ),
    const _ActionCard(
      iconBg: AppColors.primaryDark,
      icon: Icons.report_problem_rounded,
      title: 'Complaint',
      subtitle: 'Report a workplace issue or concern.',
      pendingCount: 0,
    ),
  ];

  List<_ActionCard> get _currentCards {
    final src = switch (_selectedTab) { 0 => _requestCards, 1 => _expenseCards, _ => _othersCards };
    final out = <_ActionCard>[];
    for (final c in src) {
      final on = switch (c.title) {
        'Leaves' || 'Half Day' => _fLeave,
        'Loan / Advance' => _fLoans,
        'Expense Claim' => _fExpenses,
        'Complaint' => _fComplaints,       // v7: /config features
        'Suggestion' => _fSuggestions,
        _ => true,
      };
      if (!on) continue;
      final pending = switch (c.title) {
        'Leaves' => (_leaveSum?['pending'] as num?)?.toInt() ?? 0,
        'Half Day' => (_leaveSum?['_halfPending'] as int?) ?? 0,   // Audit (15 Oct): pending half days from the rows
        'Loan / Advance' => (_loanSum?['pending'] as num?)?.toInt() ?? 0,
        'Expense Claim' => (_expenseSum?['pending'] as num?)?.toInt() ?? 0,
        _ => 0,
      };
      final failed = switch (c.title) {
        'Leaves' || 'Half Day' => _leaveSum?['_failed'] == true,
        'Loan / Advance' => _loanSum?['_failed'] == true,
        'Expense Claim' => _expenseSum?['_failed'] == true,
        _ => false,
      };
      out.add(_ActionCard(iconBg: c.iconBg, icon: c.icon, title: c.title, subtitle: c.subtitle, pendingCount: pending, loadFailed: failed));
    }
    return out;
  }

  // ── NEW: Load user info + fetch both Leave & Loan data ─────────────────
  @override
  void initState() {
    super.initState();
    _loadAndFetch();
  }

  // 26 Oct (stale-data audit): a decision / module change reaches the open Requests screen
  @override
  Set<String> get refreshTopics => const {'leave', 'loans', 'expenses', 'config'};

  @override
  void onServerChange() => _loadAndFetch();

  Future<void> _loadAndFetch() async {
    final prefs  = await SharedPreferences.getInstance();
    _empName     = prefs.getString('userName') ?? 'Employee';
    _noSettings  = (await WfFeatures.all()).isEmpty;
    _fLeave    = await WfFeatures.on('leave');
    _fLoans    = await WfFeatures.on('loans');
    _fExpenses = await WfFeatures.on('expenses');
    _fComplaints = await WfFeatures.on('complaints');
    _fSuggestions = await WfFeatures.on('suggestions');
    _featuresRead = true;
    if (!mounted) return;
    setState(() => _sumLoading = true);

    // Summaries from the new server (D-87).
    // Audit (15 Oct): a failed list is marked ('_failed') so its card and the totals say so.
    Future<Map<String, dynamic>?> sum(bool on, Future<Map<String, dynamic>> Function() f) async {
      if (!on) return null;
      try {
        final j = await f();
        final rows = requestItems(j);
        return {
          ...Map<String, dynamic>.from(j['summary'] as Map? ?? const {}),
          '_counts': RequestCounts.of(rows),
          '_halfPending': rows.where((r) => isHalfDayLeave(r) && RequestCounts.of([r]).pending == 1).length,
        };
      } catch (_) {
        return const {'_failed': true};
      }
    }
    final r = await Future.wait([
      sum(_fLeave, () => WfSelf.leaveList()),
      sum(_fLoans, () => WfSelf.loanList()),
      sum(_fExpenses, () => WfSelf.expenseList()),
    ]);
    if (!mounted) return;
    // Owner (17 Oct): a list that fails on a refresh keeps its last summary on screen
    Map<String, dynamic>? keep(Map<String, dynamic>? now, Map<String, dynamic>? old) =>
        now?['_failed'] == true && old != null && old['_failed'] != true ? old : now;
    setState(() {
      _leaveSum = keep(r[0], _leaveSum);
      _loanSum = keep(r[1], _loanSum);
      _expenseSum = keep(r[2], _expenseSum);
      final parts = [
        for (final m in [_leaveSum, _loanSum, _expenseSum]) if (m?['_counts'] is RequestCounts) m!['_counts'] as RequestCounts,
      ];   // failed lists are left out (noted under the tiles)
      _counts = parts.isEmpty ? null : parts.fold<RequestCounts>(RequestCounts.empty, (a, b) => a + b);
      _sumLoading = false;
    });
  }

  List<String> get _failedLists => [
        if (_leaveSum?['_failed'] == true) 'leaves',
        if (_loanSum?['_failed'] == true) 'loans',
        if (_expenseSum?['_failed'] == true) 'expenses',
      ];

  /// Audit (15 Oct): pull to refresh — fetches /config first when it was never loaded.
  Future<void> _refresh() async {
    if (_noSettings) await WfConfigRefresher.refresh(maxAge: Duration.zero);
    await _loadAndFetch();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      key:             _scaffoldKey,
      backgroundColor: _bgColor,
      appBar: Navbar(
        title: 'Requests',
        eyebrow: 'Requests',
        subtitle: 'Leave, expenses and feedback',
        userName:     _empName,
        userInitials: _empName.trim().split(RegExp(r'\s+')).length >= 2
            ? '${_empName.trim().split(RegExp(r'\s+'))[0][0]}${_empName.trim().split(RegExp(r'\s+'))[1][0]}'.toUpperCase()
            : _empName.isNotEmpty ? _empName[0].toUpperCase() : '?',
        scaffoldKey:  _scaffoldKey,
      ),
      drawer: const AppDrawer(),
      bottomNavigationBar: widget.onNavTap != null
          ? AppBottomNavBar(
        currentIndex: widget.currentIndex,
        chatBadgeCount: widget.chatBadgeCount,
        onTap: widget.onNavTap!,
      )
          : null,
      body: SafeArea(
        child: RefreshIndicator(
          color: AppColors.tealLight,
          onRefresh: _refresh,
          child: CustomScrollView(
          physics: const AlwaysScrollableScrollPhysics(parent: BouncingScrollPhysics()),
          slivers: [
            // ── Subtitle (one quiet caption line) ────────────────────────
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(20, 18, 20, 12),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(Icons.info_outline_rounded, size: 15, color: _textGray.withOpacity(0.8)),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'Manage your workplace actions such as leave requests, expense claims, complaints, and suggestions.',
                        style: TextStyle(
                          fontSize: 12.5,
                          color: _textGray.withOpacity(0.85),
                          height: 1.45,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),

            // ── Summary Card ──────────────────────────────────────────────
            SliverToBoxAdapter(
              child: RequestSummaryWidget(
                counts:  _counts,
                loading: _sumLoading,
              ),
            ),
            // Audit (15 Oct): totals without a list that failed to load are partial — say which.
            if (!_sumLoading && _failedLists.isNotEmpty)
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
                  // Owner (17 Oct): a quiet note, never an error
                  child: Text('Totals do not include ${_failedLists.join(', ')} yet — they are added as soon as the phone is connected.',
                      style: TextStyle(fontSize: 12, color: AppColors.textMuted)),
                ),
              ),

            // ── Tab selector (sticky) ─────────────────────────────────────
            SliverPersistentHeader(
              pinned: true,
              delegate: _StickyTabDelegate(
                child: Container(
                  color: _bgColor,
                  padding: const EdgeInsets.fromLTRB(20, 8, 20, 12),
                  child: Container(
                    decoration: BoxDecoration(
                      color: _cardBg,
                      borderRadius: BorderRadius.circular(999),
                      border: Border.all(color: _borderColor),
                      boxShadow: AppColors.cardShadow,
                    ),
                    padding: const EdgeInsets.all(5),
                    child: Row(
                      children: [
                        _TabButton(
                          icon: Icons.description_rounded,
                          label: 'Request',
                          isActive: _selectedTab == 0,
                          onTap: () {
                            AppFeedback.play(FeedbackKind.selection);
                            setState(() => _selectedTab = 0);
                          },
                        ),
                        _TabButton(
                          icon: Icons.receipt_outlined,
                          label: 'Expense',
                          isActive: _selectedTab == 1,
                          onTap: () {
                            AppFeedback.play(FeedbackKind.selection);
                            setState(() => _selectedTab = 1);
                          },
                        ),
                        _TabButton(
                          icon: Icons.more_horiz_rounded,
                          label: 'Others',
                          isActive: _selectedTab == 2,
                          onTap: () {
                            AppFeedback.play(FeedbackKind.selection);
                            setState(() => _selectedTab = 2);
                          },
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),

            // ── Action Cards ──────────────────────────────────────────────
            // prod test (19 Oct): a tab whose modules are all off for the company was blank — say so
            if (_featuresRead && _currentCards.isEmpty)
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(20, 8, 20, 32),
                  child: Text(_noSettings ? 'Settings not loaded yet — pull to refresh.' : 'Not available for your company.',
                      textAlign: TextAlign.center,
                      style: TextStyle(fontSize: 13.5, color: _textGray)),
                ),
              ),
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 32),
              sliver: SliverList(
                delegate: SliverChildBuilderDelegate(
                      (context, index) {
                    final cards = _currentCards;
                    if (index >= cards.length) return null;
                    return Padding(
                      padding: EdgeInsets.only(
                        bottom: index < cards.length - 1 ? 14 : 0,
                      ),
                      child: _ActionCardWidget(card: cards[index], onChanged: _loadAndFetch),
                    );
                  },
                  childCount: _currentCards.length,
                  // key forces rebuild on tab switch for animation
                  findChildIndexCallback: (_) => null,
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

// ─────────────────────────────────────────────────────────────────────────────
// Sticky Tab Delegate — tab bar top pe stick karta hai scroll karte waqt
// ─────────────────────────────────────────────────────────────────────────────
class _StickyTabDelegate extends SliverPersistentHeaderDelegate {
  final Widget child;
  // tab bar height (5 padding + ~48 tab + 12 bottom padding)
  static const double _h = 73;

  const _StickyTabDelegate({required this.child});

  @override double get minExtent => _h;
  @override double get maxExtent => _h;

  @override
  Widget build(BuildContext context, double shrinkOffset, bool overlapsContent) {
    return SizedBox.expand(child: child);
  }

  @override
  bool shouldRebuild(_StickyTabDelegate old) => old.child != child;
}

// ─────────────────────────────────────────────────────────────────────────────
// Tab Button  (unchanged)
// ─────────────────────────────────────────────────────────────────────────────
class _TabButton extends StatelessWidget {
  final IconData icon;
  final String label;
  final bool isActive;
  final VoidCallback onTap;

  static const _textActive = AppColors.textOnDark;
  static Color get _textMuted => AppColors.textSecondary;

  const _TabButton({
    required this.icon,
    required this.label,
    required this.isActive,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Expanded(
      child: GestureDetector(
        onTap: onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 220),
          curve: Curves.easeInOut,
          padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 6),
          decoration: BoxDecoration(
            color: isActive ? null : Colors.transparent,
            gradient: isActive ? AppColors.primaryButtonGradient : null,
            borderRadius: BorderRadius.circular(999),
            boxShadow: isActive
                ? [
              BoxShadow(
                color: AppColors.bannerEnd.withOpacity(0.25),
                blurRadius: 12,
                offset: const Offset(0, 4),
              )
            ]
                : [],
          ),
          // owner (17 Oct): the label shrinks on a narrow phone instead of being cut
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: Row(
            mainAxisSize: MainAxisSize.min,
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(
                icon,
                size: 16,
                color: isActive ? _textActive : _textMuted,
              ),
              const SizedBox(width: 5),
              Text(
                label,
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: isActive ? FontWeight.w700 : FontWeight.w500,
                  color: isActive ? _textActive : _textMuted,
                  letterSpacing: 0.1,
                ),
              ),
            ],
          ),
          ),
        ),
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Action Card Data Model  (unchanged)
// ─────────────────────────────────────────────────────────────────────────────
class _ActionCard {
  final Color iconBg;
  final IconData icon;
  final String title;
  final String subtitle;
  final int pendingCount;
  final bool loadFailed;   // Audit (15 Oct): its list could not be loaded

  const _ActionCard({
    required this.iconBg,
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.pendingCount,
    this.loadFailed = false,
  });
}

// ─────────────────────────────────────────────────────────────────────────────
// Action Card Widget  (unchanged from original — same navigation logic)
// ─────────────────────────────────────────────────────────────────────────────
class _ActionCardWidget extends StatefulWidget {
  final _ActionCard card;
  /// Refreshes the summary after a request was sent or withdrawn.
  final VoidCallback? onChanged;

  const _ActionCardWidget({required this.card, this.onChanged});

  @override
  State<_ActionCardWidget> createState() => _ActionCardWidgetState();
}

class _ActionCardWidgetState extends State<_ActionCardWidget> {
  bool _newPressed     = false;
  bool _historyPressed = false;

  static Color get _primary => AppColors.cyan;
  static Color get _cardBg => AppColors.cardBg;
  static Color get _borderColor => AppColors.divider;
  static Color get _historyPres => AppColors.cyanMid;
  static Color get _pendingBg => AppColors.warningBg;
  static Color get _pendingText => AppColors.warning;

  void _openHistory(BuildContext context) {
    final card = widget.card;
    Widget screen;
    if (card.title == 'Leaves' || card.title == 'Half Day') {
      // v10.10 (run 1, R4): the Half Day card's history lists half days only
      screen = LeaveHistoryScreen(halfDayOnly: card.title == 'Half Day');
    } else if (card.title == 'Loan / Advance') {
      screen = const LoanHistoryScreen();
    } else if (card.title == 'Expense Claim') {
      screen = const ExpenseHistoryScreen();
    } else if (card.title == 'Complaint') {
      screen = const ComplaintScreen();     // v10.5 (audit MEDIUM): the History button did nothing
    } else if (card.title == 'Suggestion') {
      screen = const SuggestionScreen(history: true);   // v10.10 (run 1, R7): my suggestions, not the form
    } else {
      return;
    }
    Navigator.push(
      context,
      PageRouteBuilder(
        pageBuilder: (_, __, ___) => screen,
        transitionsBuilder: (_, animation, __, child) {
          return SlideTransition(
            position: Tween<Offset>(
              begin: const Offset(1.0, 0.0),
              end: Offset.zero,
            ).chain(CurveTween(curve: Curves.easeOutCubic)).animate(animation),
            child: child,
          );
        },
        transitionDuration: const Duration(milliseconds: 300),
      ),
    ).then((_) => widget.onChanged?.call());
  }

  @override
  Widget build(BuildContext context) {
    final card = widget.card;

    return Container(
      decoration: BoxDecoration(
        color: _cardBg,
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: _borderColor),
        boxShadow: AppColors.cardShadow,
      ),
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 52,
                height: 52,
                decoration: BoxDecoration(
                  gradient: AppColors.primaryButtonGradient,
                  borderRadius: BorderRadius.circular(18),
                  boxShadow: [
                    BoxShadow(
                      color: AppColors.bannerMid.withOpacity(0.28),
                      blurRadius: 14,
                      spreadRadius: -6,
                      offset: const Offset(0, 8),
                    ),
                  ],
                ),
                child: Icon(card.icon, size: 23, color: AppColors.textOnDark),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      card.title,
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w800,
                        color: AppColors.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      card.subtitle,
                      style: TextStyle(
                        fontSize: 12.5,
                        color: AppColors.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
              // Owner (17 Oct): not loaded yet — a quiet sync mark, never "Could not load"
              if (card.loadFailed)
                Icon(Icons.cloud_sync_outlined, size: 16, color: AppColors.textMuted)
              else if (card.pendingCount > 0) ...[
                Container(
                  padding:
                  const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                  decoration: BoxDecoration(
                    color: _pendingBg,
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Text(
                    '${card.pendingCount} Pending',
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w700,
                      color: _pendingText,
                    ),
                  ),
                ),
              ],
            ],
          ),
          const SizedBox(height: 14),
          Row(
            children: [
              // New Request button
              Expanded(
                flex: 6,
                child: GestureDetector(
                  onTapDown: (_) {
                    AppFeedback.play(FeedbackKind.selection);
                    setState(() => _newPressed = true);
                  },
                  onTapUp: (_) => setState(() => _newPressed = false),
                  onTapCancel: () => setState(() => _newPressed = false),
                  onTap: () {
                    // Phase 1 (17 Oct audit): NavGuard — a double tap opened two forms (null = ignored tap)
                    if (card.title == 'Leaves' || card.title == 'Half Day') {
                      NavGuard.push<bool>(
                        context,
                        (_) => LeaveScreen(
                          isHalfDayMode: card.title == 'Half Day',
                        ),
                      )?.then((sent) { if (sent == true) widget.onChanged?.call(); });
                    } else if (card.title == 'Loan / Advance') {
                      NavGuard.push<bool>(context, (_) => const LoanAdvanceScreen())
                          ?.then((sent) { if (sent == true) widget.onChanged?.call(); });
                    }
                    else if (card.title == 'Expense Claim') {        // ← ADD THIS
                      NavGuard.push<bool>(context, (_) => const ExpenseClaimScreen())
                          ?.then((sent) { if (sent == true) widget.onChanged?.call(); });
                    } else if (card.title == 'Suggestion') {
                      // Audit (15 Oct): refresh once it was sent
                      NavGuard.push(context, (_) => const SuggestionScreen(), key: 'NewSuggestion')
                          ?.then((_) => widget.onChanged?.call());
                    } else if (card.title == 'Complaint') {
                      // v10.10 (run 1, R1): New Request opens the form (it opened the list)
                      NavGuard.push(context, (_) => const NewComplaintScreen())
                          ?.then((_) => widget.onChanged?.call());
                    }
                  },
                  child: AnimatedContainer(
                    duration: const Duration(milliseconds: 100),
                    height: 44,
                    decoration: BoxDecoration(
                      gradient: _newPressed
                          ? null
                          : AppColors.primaryButtonGradient,
                      color: _newPressed ? _primary.withOpacity(0.80) : null,
                      borderRadius: BorderRadius.circular(999),
                      boxShadow: _newPressed
                          ? []
                          : [
                        BoxShadow(
                          color: AppColors.bannerEnd.withOpacity(0.3),
                          blurRadius: 12,
                          offset: const Offset(0, 4),
                        )
                      ],
                    ),
                    child: const Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Icon(Icons.add_rounded,
                            color: AppColors.textOnDark, size: 18),
                        SizedBox(width: 6),
                        Text(
                          'New Request',
                          style: TextStyle(
                            color: AppColors.textOnDark,
                            fontSize: 14,
                            fontWeight: FontWeight.w700,
                            letterSpacing: 0.1,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 10),
              // History button
              Expanded(
                flex: 4,
                child: GestureDetector(
                  onTapDown: (_) {
                    AppFeedback.play(FeedbackKind.selection);
                    setState(() => _historyPressed = true);
                  },
                  onTapUp: (_) => setState(() => _historyPressed = false),
                  onTapCancel: () =>
                      setState(() => _historyPressed = false),
                  onTap: () => _openHistory(context),
                  child: AnimatedContainer(
                    duration: const Duration(milliseconds: 100),
                    height: 44,
                    decoration: BoxDecoration(
                      color: _historyPressed ? _historyPres : AppColors.tealDarkLt,
                      borderRadius: BorderRadius.circular(999),
                      border: Border.all(color: _borderColor),
                    ),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Icon(Icons.history_rounded,
                            color: AppColors.mintText, size: 18),
                        const SizedBox(width: 6),
                        Text(
                          'History',
                          style: TextStyle(
                            color: AppColors.mintText,
                            fontSize: 14,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}