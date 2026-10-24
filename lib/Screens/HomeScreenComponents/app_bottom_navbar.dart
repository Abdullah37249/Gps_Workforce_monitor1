import 'dart:async';
import 'dart:io' show Platform;
import 'package:flutter/material.dart';
import '../Timekeeper/tk_hub_screen.dart';
import 'package:get/get.dart';
import '../../Services/wf_refresh.dart';
import '../actions_screen.dart';
import '../break_screen.dart';
import '../schedule_hub_screen.dart';
import '../../ViewModels/login_view_model.dart';
import '../task_screen.dart';
import '../Tasks/chats_screen.dart';
import '../../Services/wf_tasks.dart';
import '../company_screen.dart';
import '../live_location_screen.dart';
import '../Crm/crm_hub_screen.dart';
import '../HelpDesk/hd_hub_screen.dart';
import '../../Services/wf_helpdesk.dart';
import '../../Services/wf_api.dart' show WfFeatures;
import '../FieldOps/field_ops_hub_screen.dart';
import '../Fleet/fleet_hub_screen.dart';
import '../../ui/nav_guard.dart';
import '../../ui/app_feedback.dart';
import '../../AppColors.dart';
import '../../ui/app_ui.dart' show AppGrid;


// ═══════════════════════════════════════════════════════════════════════════
// app_bottom_navbar.dart  —  Style 3: Circle Bubble
//
// TimeKeeper tab shown only when LoginViewModel.isTimekeeper == true.
// ═══════════════════════════════════════════════════════════════════════════

/// Run 1 (G1, G9, C3): the "More" slot's name and badge (pure, tested).
class AppBottomNavBarLabels {
  /// Pure (prod, 20 Oct): is the "More" slot needed? More than 5 tabs, or any module that lives
  /// only in the More sheet (Help desk, Field Ops, Fleet) — then the 5th tab moves into More too.
  static bool needsMore(int tabCount, {required bool extraModules}) => tabCount > 5 || extraModules;

  AppBottomNavBarLabels._();

  /// Always "More" — never the name of the item last opened from it.
  static const String more = 'More';

  /// 17 Oct (owner's design): the More sheet's order; anything else follows in its own order.
  static const List<String> moreSheetOrder = ['Breaks', 'Help desk', 'CRM', 'TimeKeeper', 'Chats', 'Field Ops', 'Fleet'];

  /// Pure: the More sheet's tiles in [moreSheetOrder].
  static List<T> moreOrder<T>(List<MapEntry<String, T>> tiles) {
    int rank(String l) { final i = moreSheetOrder.indexOf(l); return i < 0 ? moreSheetOrder.length : i; }
    final sorted = [...tiles]..sort((a, b) => rank(a.key).compareTo(rank(b.key)));
    return [for (final t in sorted) t.value];
  }

  /// Pure (24 Oct, owner): the Live tab right after Home, so it is never pushed into "More".
  static List<T> liveSecond<T>(List<T> tabs, bool Function(T) isLive) {
    final live = tabs.where(isLive).toList();
    if (live.isEmpty || tabs.isEmpty) return tabs;
    final rest = tabs.where((t) => !isLive(t)).toList();
    return [if (rest.isNotEmpty) rest.first, ...live, ...rest.skip(1)];
  }

  /// Unread chats shown on the Chats tile and on "More" (one number for both).
  static int chatBadge(int unreadChats, int fallback) => unreadChats > 0 ? unreadChats : (fallback > 0 ? fallback : 0);

  /// "More" shows a badge only when an item inside the sheet (Chats) shows the same one.
  static int moreBadge({required bool overflowHasChats, required int unreadChats, required int fallback}) =>
      overflowHasChats ? chatBadge(unreadChats, fallback) : 0;
}

class AppBottomNavBar extends StatefulWidget {
  final int currentIndex;
  final int chatBadgeCount;
  final ValueChanged<int> onTap;

  const AppBottomNavBar({
    super.key,
    required this.currentIndex,
    required this.onTap,
    this.chatBadgeCount = 0,
  });

  @override
  State<AppBottomNavBar> createState() => _AppBottomNavBarState();
}

class _AppBottomNavBarState extends State<AppBottomNavBar>
    with TickerProviderStateMixin {

  // ── Design Tokens ──────────────────────────────────────────────────────
  // Dark floating bar — same teal gradient as the clock card.
  static const _activeBg   = Color(0xFFDDF0E9); // selected pill (clock-in button tone)
  static const _mutedIcon  = Color(0xB3FFFFFF); // white 70 %
  static const _activeIcon = Color(0xFF0B4F42);
  static const _activeLabel = Colors.white;

  bool _helpDeskOn = false;   // v10.10 (D-109)
  bool _fleetOn = false;      // Fleet §29
  bool _fieldOpsOn = false;   // v10.10: Field Operations was only reachable from the side menu
  bool _trackingOn = false;   // 24 Oct (owner): Live location tab on iPhone



  // ── All possible tabs ──────────────────────────────────────────────────
  // Index mapping:
  // 0: Home
  // 1: Actions
  // 2: Schedule
  // 3: Tasks
  // 4: Breaks
  // 5: Company
  // 6: CRM          (v10.8, D-104 — one hub; shown only when /config.features.crm)
  // 7: (retired: old CRM Visits — the slot keeps the indexes)
  // 8: (retired: old CRM Follow-ups)
  // 9: TimeKeeper (conditional)
  // 10: Add Shop    (conditional — company SHOP_VISIT flag)
  // 11: Shop Visit  (conditional — company SHOP_VISIT flag)
  // 12: Chats       (v8, D-90 — Task Manager; Tasks (3) and Chats shown only when /config.features.tasks)

  static const _allTabs = [
    _NavTab(icon: Icons.home_outlined,           activeIcon: Icons.home_rounded,        label: 'Home'),
    _NavTab(icon: Icons.bolt_outlined,           activeIcon: Icons.bolt_rounded,         label: 'Requests'),
    _NavTab(icon: Icons.calendar_month_outlined, activeIcon: Icons.calendar_month,       label: 'Schedule'),
    _NavTab(icon: Icons.checklist_outlined,      activeIcon: Icons.checklist_rounded,    label: 'Tasks',      isTasks: true),
    _NavTab(icon: Icons.coffee_outlined,         activeIcon: Icons.coffee_rounded,       label: 'Breaks'),
    _NavTab(icon: Icons.business_outlined,       activeIcon: Icons.business_rounded,     label: 'Company'),
    _NavTab(icon: Icons.handshake_outlined,      activeIcon: Icons.handshake_rounded,    label: 'CRM',        isCrm: true),
    _NavTab(icon: Icons.route_outlined,          activeIcon: Icons.route_rounded,        label: 'Visits',     isRetired: true),
    _NavTab(icon: Icons.event_repeat_outlined,   activeIcon: Icons.event_repeat_rounded, label: 'Follow-ups', isRetired: true),
    _NavTab(icon: Icons.timer_outlined,          activeIcon: Icons.timer_rounded,        label: 'TimeKeeper', isTimekeeper: true),
    _NavTab(icon: Icons.add_business_outlined,   activeIcon: Icons.add_business,         label: 'Add Shop',   isShopVisit: true),
    _NavTab(icon: Icons.storefront_outlined,     activeIcon: Icons.storefront,           label: 'Shop Visit', isShopVisit: true),
    _NavTab(icon: Icons.forum_outlined,          activeIcon: Icons.forum_rounded,        label: 'Chats',      hasChat: true, isTasks: true),
    // 13: Live location (24 Oct, owner: an important iPhone feature — second on the bar)
    _NavTab(icon: Icons.location_on_outlined,    activeIcon: Icons.location_on_rounded,  label: 'Live',       isLive: true),
  ];

  static const int _maxTabs = 14; // allocate controllers for all tabs

  late final List<AnimationController> _pressControllers;
  late final List<Animation<double>>   _pressAnimations;
  late final List<AnimationController> _bubbleControllers;

  // ── Scroll state ──────────────────────────────────────────────────────
  final ScrollController _scrollController = ScrollController();
  bool _canScrollLeft = false;
  bool _canScrollRight = false;

  @override
  void initState() {
    super.initState();
    // v10.10 (D-109): the "More" sheet has a Help Desk tile when /config.features.helpdesk
    _readModules();
    // prod (20 Oct): a module switched on / off by the company shows without restarting the app
    _modulesSub = WfRefresh.changes.listen((t) {
      if (WfRefresh.matches(t, const {'features', 'config'})) _readModules();
    });

    _pressControllers = List.generate(
      _maxTabs,
          (i) => AnimationController(
        vsync: this,
        duration: const Duration(milliseconds: 120),
        reverseDuration: const Duration(milliseconds: 200),
      ),
    );
    _pressAnimations = _pressControllers
        .map((c) => Tween<double>(begin: 1.0, end: 0.88)
        .animate(CurvedAnimation(parent: c, curve: Curves.easeOut)))
        .toList();

    _bubbleControllers = List.generate(
      _maxTabs,
          (i) => AnimationController(
        vsync: this,
        duration: const Duration(milliseconds: 300),
        value: i == widget.currentIndex ? 1.0 : 0.0,
      ),
    );

    _scrollController.addListener(_onScroll);
    // Evaluate the edge hints once the bar has laid out (presentation only)
    WidgetsBinding.instance.addPostFrameCallback((_) => _onScroll());
  }

  void _onScroll() {
    // v10.10 (crash reports): maxScrollExtent is null until the bar is laid out
    if (!mounted || !_scrollController.hasClients || _scrollController.positions.length != 1) return;
    final position = _scrollController.position;
    if (!position.hasContentDimensions || !position.hasPixels) return;
    final maxScroll = position.maxScrollExtent;
    final pixels = position.pixels;

    final canScrollLeft = maxScroll > 0 && pixels > 4;
    final canScrollRight = maxScroll > 0 && pixels < maxScroll - 4;

    if (canScrollLeft != _canScrollLeft || canScrollRight != _canScrollRight) {
      setState(() {
        _canScrollLeft = canScrollLeft;
        _canScrollRight = canScrollRight;
      });
    }
  }

  @override
  void didUpdateWidget(AppBottomNavBar old) {
    super.didUpdateWidget(old);
    if (old.currentIndex != widget.currentIndex) {
      _bubbleControllers[old.currentIndex].reverse();
      _bubbleControllers[widget.currentIndex].forward();
    }
  }

  StreamSubscription<Set<String>>? _modulesSub;

  void _readModules() {
    WfHelpDesk.enabled().then((on) { if (mounted && on != _helpDeskOn) setState(() => _helpDeskOn = on); }).catchError((_) {});
    WfFeatures.on('fieldOps').then((on) { if (mounted && on != _fieldOpsOn) setState(() => _fieldOpsOn = on); }).catchError((_) {});
    WfFeatures.on('fleet').then((on) { if (mounted && on != _fleetOn) setState(() => _fleetOn = on); }).catchError((_) {});
    if (Platform.isIOS) {
      WfFeatures.on('tracking').then((on) { if (mounted && on != _trackingOn) setState(() => _trackingOn = on); }).catchError((_) {});
    }
  }

  @override
  void dispose() {
    _modulesSub?.cancel();
    for (final c in _pressControllers) {
      c.dispose();
    }
    for (final c in _bubbleControllers) {
      c.dispose();
    }
    _scrollController.dispose();
    super.dispose();
  }

  /// Filter tabs:
  /// - hide TimeKeeper unless the logged-in user has the role.
  /// - hide CRM unless /config.features.crm (LoginViewModel.isCrmEnabled, v10.8 D-104).
  List<_NavTab> _visibleTabs(bool isTimekeeper, bool isCrmEnabled) =>
      AppBottomNavBarLabels.liveSecond(_allTabs
          .where((t) => !t.isLive || _trackingOn)   // iPhone + company tracking only
          .where((t) => !t.isTimekeeper || isTimekeeper)
          .where((t) => !t.isCrm || isCrmEnabled)
          .where((t) => !t.isRetired)   // v10.8: the old CRM Visits / Follow-ups slots (one CRM hub now)
          .where((t) => !t.isShopVisit)   // v10.5: the old Shop tabs are gone (Field Operations replaces them); the slots keep the indexes
          .where((t) => !t.isTasks || WfTasks.enabled.value)   // v8: Task Manager (read inside Obx)
          .toList(), (t) => t.isLive);

  // Tab → tab: replace the current tab screen instead of stacking it, so the
  // back button always returns to Home (one step) rather than walking back
  // through every tab visited. From Home (index 0) it is a normal push.
  void _openTab(BuildContext context, Route<dynamic> route) {
    if (widget.currentIndex != 0 && Navigator.of(context).canPop()) {
      Navigator.of(context).pushReplacement(route);
    } else {
      Navigator.of(context).push(route);
    }
  }

  void _handleTap(int visibleIndex, List<_NavTab> tabs) {
    final tab = tabs[visibleIndex];
    final allTabIndex = _allTabs.indexOf(tab);

    AppFeedback.play(FeedbackKind.selection);
    _pressControllers[allTabIndex].forward().then((_) {
      _pressControllers[allTabIndex].reverse();
    });

    // ── Actions tab (index 1) ─────────────────────────────────────────────
    if (allTabIndex == 1) {
      if (widget.currentIndex == 1) return;
      final navigator = Navigator.of(context, rootNavigator: true);
      _openTab(
        context,
        PageRouteBuilder(
          pageBuilder: (context, animation, secondaryAnimation) => ActionsScreen(
            currentIndex: 1,
            chatBadgeCount: widget.chatBadgeCount,
            onNavTap: (i) {
              if (navigator.canPop()) navigator.pop();
              widget.onTap(i);
            },
          ),
          transitionsBuilder: (context, animation, secondaryAnimation, child) {
            final fade = CurvedAnimation(parent: animation, curve: Curves.easeOut);
            final slide = Tween<Offset>(begin: const Offset(0.0, 0.018), end: Offset.zero)
                .animate(CurvedAnimation(parent: animation, curve: Curves.easeOutQuart));
            final scale = Tween<double>(begin: 0.97, end: 1.0)
                .animate(CurvedAnimation(parent: animation, curve: Curves.easeOutQuart));
            return FadeTransition(
              opacity: fade,
              child: ScaleTransition(
                scale: scale,
                alignment: Alignment.bottomCenter,
                child: SlideTransition(position: slide, child: child),
              ),
            );
          },
          transitionDuration: const Duration(milliseconds: 260),
        ),
      );
      return;
    }

    // ── Schedule tab (index 2) ────────────────────────────────────────────
    if (allTabIndex == 2) {
      if (widget.currentIndex == 2) return;
      final navigator = Navigator.of(context, rootNavigator: true);
      _openTab(
        context,
        PageRouteBuilder(
          pageBuilder: (context, animation, secondaryAnimation) => ScheduleHubScreen(
            currentIndex: 2,
            chatBadgeCount: widget.chatBadgeCount,
            onNavTap: (i) {
              if (navigator.canPop()) navigator.pop();
              widget.onTap(i);
            },
          ),
          transitionsBuilder: (context, animation, secondaryAnimation, child) {
            final fade = CurvedAnimation(parent: animation, curve: Curves.easeOut);
            final slide = Tween<Offset>(begin: const Offset(0.0, 0.018), end: Offset.zero)
                .animate(CurvedAnimation(parent: animation, curve: Curves.easeOutQuart));
            final scale = Tween<double>(begin: 0.97, end: 1.0)
                .animate(CurvedAnimation(parent: animation, curve: Curves.easeOutQuart));
            return FadeTransition(
              opacity: fade,
              child: ScaleTransition(
                scale: scale,
                alignment: Alignment.bottomCenter,
                child: SlideTransition(position: slide, child: child),
              ),
            );
          },
          transitionDuration: const Duration(milliseconds: 260),
        ),
      );
      return;
    }

    // ── Tasks tab (index 3) ───────────────────────────────────────────────
    if (allTabIndex == 3) {
      if (widget.currentIndex == 3) return;
      final navigator = Navigator.of(context, rootNavigator: true);
      _openTab(
        context,
        PageRouteBuilder(
          pageBuilder: (context, animation, secondaryAnimation) => TaskScreen(
            currentIndex: 3,
            chatBadgeCount: widget.chatBadgeCount,
            onNavTap: (i) {
              if (navigator.canPop()) navigator.pop();
              widget.onTap(i);
            },
          ),
          transitionsBuilder: (context, animation, secondaryAnimation, child) {
            final fade = CurvedAnimation(parent: animation, curve: Curves.easeOut);
            final scale = Tween<double>(begin: 0.97, end: 1.0)
                .animate(CurvedAnimation(parent: animation, curve: Curves.easeOutQuart));
            return FadeTransition(
              opacity: fade,
              child: ScaleTransition(
                scale: scale,
                alignment: Alignment.bottomCenter,
                child: child,
              ),
            );
          },
          transitionDuration: const Duration(milliseconds: 260),
        ),
      );
      return;
    }

    // ── Breaks tab (index 4) ──────────────────────────────────────────────
    if (allTabIndex == 4) {
      if (widget.currentIndex == 4) return;
      final navigator = Navigator.of(context, rootNavigator: true);
      _openTab(
        context,
        PageRouteBuilder(
          pageBuilder: (_, __, ___) => BreaksScreen(
            currentIndex: 4,
            chatBadgeCount: widget.chatBadgeCount,
            onNavTap: (i) {
              if (navigator.canPop()) navigator.pop();
              widget.onTap(i);
            },
          ),
          transitionsBuilder: (_, animation, __, child) {
            final fade = CurvedAnimation(parent: animation, curve: Curves.easeOut);
            final scale = Tween<double>(begin: 0.97, end: 1.0)
                .animate(CurvedAnimation(parent: animation, curve: Curves.easeOutQuart));
            return FadeTransition(
              opacity: fade,
              child: ScaleTransition(
                scale: scale,
                alignment: Alignment.bottomCenter,
                child: child,
              ),
            );
          },
          transitionDuration: const Duration(milliseconds: 260),
        ),
      );
      return;
    }

    // ── Company tab (index 5) ─────────────────────────────────────────────
    if (allTabIndex == 5) {
      if (widget.currentIndex == 5) return;
      final navigator = Navigator.of(context, rootNavigator: true);
      _openTab(
        context,
        PageRouteBuilder(
          pageBuilder: (context, animation, secondaryAnimation) => CompanyScreen(
            currentIndex: 5,
            chatBadgeCount: widget.chatBadgeCount,
            onNavTap: (i) {
              if (navigator.canPop()) navigator.pop();
              widget.onTap(i);
            },
          ),
          transitionsBuilder: (context, animation, secondaryAnimation, child) {
            final fade = CurvedAnimation(parent: animation, curve: Curves.easeOut);
            final slide = Tween<Offset>(begin: const Offset(0.0, 0.018), end: Offset.zero)
                .animate(CurvedAnimation(parent: animation, curve: Curves.easeOutQuart));
            final scale = Tween<double>(begin: 0.97, end: 1.0)
                .animate(CurvedAnimation(parent: animation, curve: Curves.easeOutQuart));
            return FadeTransition(
              opacity: fade,
              child: ScaleTransition(
                scale: scale,
                alignment: Alignment.bottomCenter,
                child: SlideTransition(position: slide, child: child),
              ),
            );
          },
          transitionDuration: const Duration(milliseconds: 260),
        ),
      );
      return;
    }

    // ── CRM tab (index 6, v10.8 D-104): the CRM hub ─────────────────────────
    if (allTabIndex == 6) {
      if (widget.currentIndex == 6) return;
      _openTab(context, MaterialPageRoute(builder: (_) => const CrmHubScreen()));
      return;
    }

    // ── TimeKeeper tab (index 9) ──────────────────────────────────────────
    if (tab.isTimekeeper) {
      if (widget.currentIndex == 9) return;

      _openTab(
        context,
        PageRouteBuilder(
          pageBuilder: (context, animation, secondaryAnimation) => const TkHubScreen(),   // v10.10 (D-117, §27): built on our server
          transitionsBuilder: (context, animation, secondaryAnimation, child) {
            final fade = CurvedAnimation(parent: animation, curve: Curves.easeOut);
            final slide = Tween<Offset>(begin: const Offset(0.0, 0.018), end: Offset.zero)
                .animate(CurvedAnimation(parent: animation, curve: Curves.easeOutQuart));
            final scale = Tween<double>(begin: 0.97, end: 1.0)
                .animate(CurvedAnimation(parent: animation, curve: Curves.easeOutQuart));
            return FadeTransition(
              opacity: fade,
              child: ScaleTransition(
                scale: scale,
                alignment: Alignment.bottomCenter,
                child: SlideTransition(position: slide, child: child),
              ),
            );
          },
          transitionDuration: const Duration(milliseconds: 260),
        ),
      );
      return;
    }

    // ── Chats tab (index 12, v8) ──────────────────────────────────────────
    if (allTabIndex == 12) {
      if (widget.currentIndex == 12) return;
      final navigator = Navigator.of(context, rootNavigator: true);
      _openTab(
        context,
        PageRouteBuilder(
          pageBuilder: (context, animation, secondaryAnimation) => ChatsScreen(
            currentIndex: 12,
            onNavTap: (i) {
              if (navigator.canPop()) navigator.pop();
              widget.onTap(i);
            },
          ),
          transitionsBuilder: (context, animation, secondaryAnimation, child) =>
              FadeTransition(opacity: CurvedAnimation(parent: animation, curve: Curves.easeOut), child: child),
          transitionDuration: const Duration(milliseconds: 220),
        ),
      );
      return;
    }
    // ── Live location tab (index 13, iPhone) ──────────────────────────────
    if (tab.isLive) {
      if (widget.currentIndex == 13) return;
      _openTab(context, MaterialPageRoute(builder: (_) => const LiveLocationScreen()));
      return;
    }
    // ── Default: Home tab (index 0) ──────────────────────────────────────
    widget.onTap(allTabIndex);
  }

  @override
  Widget build(BuildContext context) {
    final bottomPadding = MediaQuery.of(context).padding.bottom;
    final loginVM       = Get.find<LoginViewModel>();

    return Obx(() {
      final tabs = _visibleTabs(loginVM.isTimekeeper.value, loginVM.isCrmEnabled.value);
      // Up to 7 tabs fit on screen (labels scale down); more than that scroll as before.

      return Container(
        color: Colors.transparent,
        padding: EdgeInsets.fromLTRB(12, 6, 12, bottomPadding > 0 ? bottomPadding : 10),
        child: Container(
        decoration: BoxDecoration(
          gradient: const LinearGradient(
            colors: [Color(0xFF0B6B57), Color(0xFF0A5F4D), Color(0xFF083C32)],
            stops: [0.0, 0.5, 1.0],
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
          ),
          borderRadius: BorderRadius.circular(26),
          boxShadow: [
            BoxShadow(color: const Color(0xFF083C32).withOpacity(0.35), blurRadius: 22, spreadRadius: -8, offset: const Offset(0, 10)),
          ],
        ),
        clipBehavior: Clip.antiAlias,
        padding: const EdgeInsets.only(top: 9, bottom: 9),
        // Max 5 slots: when more tabs are visible, the first 4 stay and the rest
        // go into "More" (a sheet) — no scrolling, nothing cut at the edge.
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 6),
          child: Row(
            children: [
              // prod (20 Oct): Field Ops / Help desk / Fleet live only in "More" — with exactly 5 tabs
              // there was no More slot, so a company with Field Operations never saw it
              if (!AppBottomNavBarLabels.needsMore(tabs.length, extraModules: _helpDeskOn || _fieldOpsOn || _fleetOn))
                for (var i = 0; i < tabs.length; i++) Expanded(child: _buildTab(i, tabs))
              else ...[
                for (var i = 0; i < 4; i++) Expanded(child: _buildTab(i, tabs)),
                Expanded(child: _buildMoreSlot(tabs)),
              ],
            ],
          ),
        ),
        ),
      );
    });
  }

  // ── "More": the tabs that do not fit (presentation only — same taps) ──
  /// Run 1 (G1, C3): the slot is always called "More" with the grid icon. It used to take the
  /// name and icon of the last item opened from it (Breaks / Company / CRM / Chats), so "More"
  /// was hard to find and the unread-chats badge looked like a Company badge. It is highlighted
  /// while one of its items is open.
  static const String moreLabel = AppBottomNavBarLabels.more;

  int get _chatBadgeNow => AppBottomNavBarLabels.chatBadge(WfTasks.unreadChats.value, widget.chatBadgeCount);

  Widget _buildMoreSlot(List<_NavTab> tabs) {
    final overflow = tabs.sublist(4);
    final active = overflow.any((t) => _allTabs.indexOf(t) == widget.currentIndex);
    final badge = AppBottomNavBarLabels.moreBadge(
      overflowHasChats: overflow.any((t) => t.hasChat),
      unreadChats: WfTasks.unreadChats.value,
      fallback: widget.chatBadgeCount,
    );
    return _buildSlot(
      icon: Icons.grid_view_rounded,
      activeIcon: Icons.grid_view_rounded,
      label: moreLabel,
      semanticsLabel: badge > 0 ? '$moreLabel, $badge unread chat${badge == 1 ? '' : 's'}' : moreLabel,
      active: active,
      onTap: () => _openMoreSheet(tabs),
      pressIdx: null,
      badge: badge,
    );
  }

  void _openMoreSheet(List<_NavTab> tabs) {
    AppFeedback.play(FeedbackKind.selection);
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: AppColors.cardBg,   // 17 Oct (owner's design): light card, 3 columns
      // Run 1 (G9): built inside Obx so the Chats tile's badge is the live number — the one
      // on "More" — and not the value of the moment the sheet opened.
      builder: (sheetCtx) => Obx(() {
        final unread = _chatBadgeNow;
        final chatsInSheet = tabs.skip(4).any((t) => t.hasChat);
        return SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(4, 0, 4, 12),
                child: Row(children: [
                  Text(moreLabel, style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700, color: AppColors.textPrimary)),
                  if (chatsInSheet && unread > 0) ...[
                    const Spacer(),
                    Text('$unread unread chat${unread == 1 ? '' : 's'}',
                        style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: AppColors.error)),
                  ],
                ]),
              ),
              // Owner (17 Oct): rows as tall as their tiles' content on every phone (AppGrid)
              AppGrid(
                columns: 3,
                spacing: 6,
                runSpacing: 14,
                children: AppBottomNavBarLabels.moreOrder([
                  for (var i = 4; i < tabs.length; i++)
                    if (tabs[i].label != 'Company')
                      MapEntry(tabs[i].label, _moreTile(tabs[i], () {
                        Navigator.of(sheetCtx).pop();
                        _handleTap(i, tabs);
                      }, badge: tabs[i].hasChat ? unread : 0)),
                  if (_fieldOpsOn)
                    MapEntry('Field Ops', _moreTile(const _NavTab(icon: Icons.storefront_outlined, activeIcon: Icons.storefront_rounded, label: 'Field Ops'), () {
                      Navigator.of(sheetCtx).pop();
                      NavGuard.push(context, (_) => const FieldOpsHubScreen());
                    })),
                  if (_fleetOn)
                    MapEntry('Fleet', _moreTile(const _NavTab(icon: Icons.local_shipping_outlined, activeIcon: Icons.local_shipping_rounded, label: 'Fleet'), () {
                      Navigator.of(sheetCtx).pop();
                      NavGuard.push(context, (_) => const FleetHubScreen());
                    })),
                  if (_helpDeskOn)
                    MapEntry('Help desk', _moreTile(const _NavTab(icon: Icons.support_agent_outlined, activeIcon: Icons.support_agent_rounded, label: 'Help desk'), () {
                      Navigator.of(sheetCtx).pop();
                      NavGuard.push(context, (_) => const HdHubScreen());
                    })),
                ]),
              ),
            ],
          ),
        ),
      );
      }),
    );
  }


  /// 17 Oct (owner's design): a mint rounded icon square with the name under it; the open one is filled.
  Widget _moreTile(_NavTab tab, VoidCallback onTap, {int badge = 0}) {
    final active = _allTabs.indexOf(tab) == widget.currentIndex;
    return InkWell(
      borderRadius: BorderRadius.circular(16),
      onTap: onTap,
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Stack(clipBehavior: Clip.none, children: [
            Container(
              width: 58, height: 58,
              decoration: BoxDecoration(
                color: active ? AppColors.tealLight : AppColors.tealDarkLt,
                borderRadius: BorderRadius.circular(18),
              ),
              child: Icon(active ? tab.activeIcon : tab.icon, size: 26, color: active ? Colors.white : AppColors.tealLight),
            ),
            if (badge > 0) Positioned(top: -4, right: -6, child: _ChatBadge(count: badge)),
          ]),
          const SizedBox(height: 8),
          // owner (17 Oct): never "TimeKeep…" — the label shrinks to fit the tile
          FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(tab.label,
                maxLines: 1,
                style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: AppColors.textPrimary)),
          ),
        ],
      ),
    );
  }

  Widget _buildTab(int visibleIndex, List<_NavTab> tabs) {
    final tab         = tabs[visibleIndex];
    final allTabIndex = _allTabs.indexOf(tab);
    final isActive    = widget.currentIndex == allTabIndex;
    return _buildSlot(
      icon: tab.icon,
      activeIcon: tab.activeIcon,
      label: tab.label,
      active: isActive,
      onTap: () => _handleTap(visibleIndex, tabs),
      pressIdx: allTabIndex,
      // v8: the Chats tab shows the unread chat messages (WfTasks.unreadChats, refreshed by the heartbeat)
      badge: tab.hasChat ? _chatBadgeNow : 0,
    );
  }

  Widget _buildSlot({
    required IconData icon,
    required IconData activeIcon,
    required String label,
    required bool active,
    required VoidCallback onTap,
    required int? pressIdx,
    int badge = 0,
    String? semanticsLabel,
  }) {
    final content = GestureDetector(
      onTap: onTap,
      behavior: HitTestBehavior.opaque,
      child: Semantics(
        button: true,
        selected: active,
        label: semanticsLabel ?? label,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Stack(
              clipBehavior: Clip.none,
              alignment: Alignment.center,
              children: [
                AnimatedContainer(
                  duration: const Duration(milliseconds: 220),
                  curve: Curves.easeOutCubic,
                  width: active ? 44 : 36,
                  height: 32,
                  decoration: BoxDecoration(
                    color: active ? _activeBg : Colors.transparent,
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Icon(active ? activeIcon : icon, size: 22, color: active ? _activeIcon : _mutedIcon),
                ),
                if (badge > 0)
                  Positioned(top: -2, right: -2, child: _ChatBadge(count: badge)),
              ],
            ),
            const SizedBox(height: 4),
            AnimatedDefaultTextStyle(
              duration: const Duration(milliseconds: 200),
              style: TextStyle(
                fontSize: 10.5,
                fontWeight: active ? FontWeight.w800 : FontWeight.w600,
                color: active ? _activeLabel : _mutedIcon,
                height: 1.0,
              ),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 2),
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  // v10.10 (audit X): cap text scaling (e.g. 1.3) so labels shrink
                  // via FittedBox instead of overflowing/ellipsizing.
                  child: Text(label, textAlign: TextAlign.center, maxLines: 1,
                      textScaler: MediaQuery.textScalerOf(context).clamp(maxScaleFactor: 1.15)),
                ),
              ),
            ),
          ],
        ),
      ),
    );
    if (pressIdx == null) return content;
    return AnimatedBuilder(
      animation: _pressAnimations[pressIdx],
      builder: (context, child) => Transform.scale(scale: _pressAnimations[pressIdx].value, child: child),
      child: content,
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Chat Badge
// ─────────────────────────────────────────────────────────────────────────────
class _ChatBadge extends StatefulWidget {
  final int count;
  const _ChatBadge({required this.count});

  @override
  State<_ChatBadge> createState() => _ChatBadgeState();
}

class _ChatBadgeState extends State<_ChatBadge>
    with SingleTickerProviderStateMixin {
  late final AnimationController _pulseCtrl;
  late final Animation<double>   _pulse;

  @override
  void initState() {
    super.initState();
    _pulseCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1400),
    )..repeat(reverse: true);
    _pulse = Tween<double>(begin: 0.85, end: 1.15)
        .animate(CurvedAnimation(parent: _pulseCtrl, curve: Curves.easeInOut));
  }

  @override
  void dispose() {
    _pulseCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _pulse,
      builder: (_, __) => Transform.scale(
        scale: _pulse.value,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 3.5, vertical: 1.5),
          constraints: const BoxConstraints(minWidth: 15, minHeight: 15),
          decoration: BoxDecoration(
            color: const Color(0xFFB42318),
            borderRadius: BorderRadius.circular(8),
            boxShadow: [
              BoxShadow(
                color: const Color(0xFFB42318).withOpacity(0.4),
                blurRadius: 6,
                offset: const Offset(0, 2),
              ),
            ],
          ),
          child: Text(
            widget.count > 9 ? '9+' : '${widget.count}',
            style: const TextStyle(
              color: Colors.white,
              fontSize: 7,
              fontWeight: FontWeight.w800,
              height: 1.2,
            ),
            textAlign: TextAlign.center,
          ),
        ),
      ),
    );
  }
}

// ── Data model ────────────────────────────────────────────────────────────────
class _NavTab {
  final IconData icon;
  final IconData activeIcon;
  final String   label;
  final bool     hasChat;
  final bool     isTimekeeper;
  final bool     isCrm;
  final bool     isShopVisit;
  final bool     isTasks;
  final bool     isRetired;   // v10.8: a slot kept only so the indexes do not move
  final bool     isLive;      // 24 Oct: Live location (iPhone)

  const _NavTab({
    required this.icon,
    required this.activeIcon,
    required this.label,
    this.hasChat      = false,
    this.isTimekeeper = false,
    this.isCrm        = false,
    this.isShopVisit  = false,
    this.isTasks      = false,
    this.isRetired    = false,
    this.isLive       = false,
  });
}
