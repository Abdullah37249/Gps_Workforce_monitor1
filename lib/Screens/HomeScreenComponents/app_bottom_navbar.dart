import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';
import '../ShopsVisits/add_shop_screen.dart';
import '../ShopsVisits/shop_visit_screen.dart';
import '../TimeKeeper/time_keeper.dart';
import '../Visit List/customer_list_screen.dart';
import '../actions_screen.dart';
import '../break_screen.dart';
import '../schedule_hub_screen.dart';
import '../../ViewModels/login_view_model.dart';
import '../task_screen.dart';
import '../company_screen.dart';
import '../Visit List/visits_list_screen.dart';
import '../Visit List/followups_list_screen.dart';


// ═══════════════════════════════════════════════════════════════════════════
// app_bottom_navbar.dart  —  Style 3: Circle Bubble
//
// TimeKeeper tab shown only when LoginViewModel.isTimekeeper == true.
// ═══════════════════════════════════════════════════════════════════════════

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
  static const _bgColor    = Colors.white;
  static const _activeBg   = Color(0xFFDDF0E9); // selected pill
  static const _mutedIcon  = Color(0xFF5B6B66);
  static const _activeIcon = Color(0xFF0B4F42);



  // ── All possible tabs ──────────────────────────────────────────────────
  // Index mapping:
  // 0: Home
  // 1: Actions
  // 2: Schedule
  // 3: Tasks
  // 4: Breaks
  // 5: Company
  // 6: Customers    ← NEW
  // 7: Visits
  // 8: Follow-ups
  // 9: TimeKeeper (conditional)
  // 10: Add Shop    (conditional — company SHOP_VISIT flag)
  // 11: Shop Visit  (conditional — company SHOP_VISIT flag)

  static const _allTabs = [
    _NavTab(icon: Icons.home_outlined,           activeIcon: Icons.home_rounded,        label: 'Home'),
    _NavTab(icon: Icons.bolt_outlined,           activeIcon: Icons.bolt_rounded,         label: 'Requests'),
    _NavTab(icon: Icons.calendar_month_outlined, activeIcon: Icons.calendar_month,       label: 'Schedule'),
    _NavTab(icon: Icons.checklist_outlined,      activeIcon: Icons.checklist_rounded,    label: 'Tasks'),
    _NavTab(icon: Icons.coffee_outlined,         activeIcon: Icons.coffee_rounded,       label: 'Breaks'),
    _NavTab(icon: Icons.business_outlined,       activeIcon: Icons.business_rounded,     label: 'Company'),
    _NavTab(icon: Icons.people_outline,          activeIcon: Icons.people,               label: 'Customers',  isCrm: true),
    _NavTab(icon: Icons.route_outlined,          activeIcon: Icons.route_rounded,        label: 'Visits',     isCrm: true),
    _NavTab(icon: Icons.event_repeat_outlined,   activeIcon: Icons.event_repeat_rounded, label: 'Follow-ups', isCrm: true),
    _NavTab(icon: Icons.timer_outlined,          activeIcon: Icons.timer_rounded,        label: 'TimeKeeper', isTimekeeper: true),
    _NavTab(icon: Icons.add_business_outlined,   activeIcon: Icons.add_business,         label: 'Add Shop',   isShopVisit: true),
    _NavTab(icon: Icons.storefront_outlined,     activeIcon: Icons.storefront,           label: 'Shop Visit', isShopVisit: true),
  ];

  static const int _maxTabs = 12; // allocate controllers for all tabs

  late final List<AnimationController> _pressControllers;
  late final List<Animation<double>>   _pressAnimations;
  late final List<AnimationController> _bubbleControllers;
  late final List<Animation<double>>   _bubbleAnimations;

  // ── Scroll state ──────────────────────────────────────────────────────
  final ScrollController _scrollController = ScrollController();
  bool _canScrollLeft = false;
  bool _canScrollRight = false;

  @override
  void initState() {
    super.initState();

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
    _bubbleAnimations = _bubbleControllers
        .map((c) => CurvedAnimation(
      parent: c,
      curve: Curves.easeOutBack,
      reverseCurve: Curves.easeInCubic,
    ))
        .toList();

    _scrollController.addListener(_onScroll);
    // Evaluate the edge hints once the bar has laid out (presentation only)
    WidgetsBinding.instance.addPostFrameCallback((_) => _onScroll());
  }

  void _onScroll() {
    if (!_scrollController.hasClients) return;
    final position = _scrollController.position;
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

  @override
  void dispose() {
    for (final c in _pressControllers) c.dispose();
    for (final c in _bubbleControllers) c.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  /// Filter tabs:
  /// - hide TimeKeeper unless the logged-in user has the role.
  /// - hide Customers/Visits/Follow-ups unless the company's CRM flag is 'Y'
  ///   (company_screen se related, LoginViewModel.isCrmEnabled).
  /// - hide Add Shop / Shop Visit unless the company's SHOP_VISIT flag is 'Y'
  ///   (LoginViewModel.isShopVisitEnabled).
  List<_NavTab> _visibleTabs(bool isTimekeeper, bool isCrmEnabled, bool isShopVisitEnabled) =>
      _allTabs
          .where((t) => !t.isTimekeeper || isTimekeeper)
          .where((t) => !t.isCrm || isCrmEnabled)
          .where((t) => !t.isShopVisit || isShopVisitEnabled)
          .toList();

  void _handleTap(int visibleIndex, List<_NavTab> tabs) {
    final tab = tabs[visibleIndex];
    final allTabIndex = _allTabs.indexOf(tab);

    HapticFeedback.lightImpact();
    _pressControllers[allTabIndex].forward().then((_) {
      _pressControllers[allTabIndex].reverse();
    });

    // ── Actions tab (index 1) ─────────────────────────────────────────────
    if (allTabIndex == 1) {
      if (widget.currentIndex == 1) return;
      final navigator = Navigator.of(context, rootNavigator: true);
      Navigator.push(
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
      Navigator.push(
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
      Navigator.push(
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
      Navigator.push(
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
      Navigator.push(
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

    // ── Customers tab (index 6) ────────────────────────────────────────────
    if (allTabIndex == 6) {
      if (widget.currentIndex == 6) return;
      final navigator = Navigator.of(context, rootNavigator: true);
      Navigator.push(
        context,
        PageRouteBuilder(
          pageBuilder: (context, animation, secondaryAnimation) => CustomersListScreen(
            currentIndex: 6,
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

    // ── Visits tab (index 7) ──────────────────────────────────────────────
    if (allTabIndex == 7) {
      if (widget.currentIndex == 7) return;
      final navigator = Navigator.of(context, rootNavigator: true);
      Navigator.push(
        context,
        PageRouteBuilder(
          pageBuilder: (context, animation, secondaryAnimation) => VisitsListScreen(
            currentIndex: 7,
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

    // ── Follow-ups tab (index 8) ────────────────────────────────────────────
    if (allTabIndex == 8) {
      if (widget.currentIndex == 8) return;
      final navigator = Navigator.of(context, rootNavigator: true);
      Navigator.push(
        context,
        PageRouteBuilder(
          pageBuilder: (context, animation, secondaryAnimation) => FollowupsListScreen(
            currentIndex: 8,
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

    // ── TimeKeeper tab (index 9) ──────────────────────────────────────────
    if (tab.isTimekeeper) {
      if (widget.currentIndex == 9) return;
      final navigator = Navigator.of(context, rootNavigator: true);
      Navigator.push(
        context,
        PageRouteBuilder(
          pageBuilder: (context, animation, secondaryAnimation) => TimekeeperScreen(
            currentIndex: 9,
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

    // ── Add Shop tab (index 10) ───────────────────────────────────────────
    if (allTabIndex == 10) {
      if (widget.currentIndex == 10) return;
      final navigator = Navigator.of(context, rootNavigator: true);
      Navigator.push(
        context,
        PageRouteBuilder(
          pageBuilder: (context, animation, secondaryAnimation) => AddShopScreen(
            currentIndex: 10,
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

    // ── Shop Visit tab (index 11) ─────────────────────────────────────────
    if (allTabIndex == 11) {
      if (widget.currentIndex == 11) return;
      final navigator = Navigator.of(context, rootNavigator: true);
      Navigator.push(
        context,
        PageRouteBuilder(
          pageBuilder: (context, animation, secondaryAnimation) => ShopVisitScreen(
            currentIndex: 11,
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

    // ── Default: Home tab (index 0) ──────────────────────────────────────
    widget.onTap(allTabIndex);
  }

  @override
  Widget build(BuildContext context) {
    final bottomPadding = MediaQuery.of(context).padding.bottom;
    final loginVM       = Get.find<LoginViewModel>();

    return Obx(() {
      final tabs = _visibleTabs(loginVM.isTimekeeper.value, loginVM.isCrmEnabled.value, loginVM.isShopVisitEnabled.value);
      final double slotWidth = tabs.length <= 5
          ? (MediaQuery.of(context).size.width - 16) / tabs.length
          : 74;

      return Container(
        decoration: BoxDecoration(
          color: _bgColor,
          border: const Border(top: BorderSide(color: Color(0xFFE3E8E6))),
          boxShadow: [BoxShadow(color: Colors.black.withOpacity(0.04), blurRadius: 20, offset: const Offset(0, -6))],
        ),
        padding: EdgeInsets.only(top: 8, bottom: bottomPadding > 0 ? bottomPadding : 10),
        child: Stack(
          children: [
            // Full tab bar — all visible tabs, horizontally scrollable when there are many
            SingleChildScrollView(
              controller: _scrollController,
              scrollDirection: Axis.horizontal,
              physics: const BouncingScrollPhysics(),
              padding: const EdgeInsets.symmetric(horizontal: 8),
              child: Row(
                children: [
                  for (var i = 0; i < tabs.length; i++)
                    SizedBox(width: slotWidth, child: _buildTab(i, tabs)),
                ],
              ),
            ),
            // Soft edge hints when more tabs are available
            if (tabs.length > 5 && _canScrollLeft)
              Positioned(
                left: 0, top: 0, bottom: 0,
                child: IgnorePointer(
                  child: Container(
                    width: 28,
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.centerLeft, end: Alignment.centerRight,
                        colors: [_bgColor, _bgColor.withOpacity(0)],
                      ),
                    ),
                    alignment: Alignment.center,
                    child: const Icon(Icons.chevron_left_rounded, size: 18, color: _mutedIcon),
                  ),
                ),
              ),
            if (tabs.length > 5 && _canScrollRight)
              Positioned(
                right: 0, top: 0, bottom: 0,
                child: IgnorePointer(
                  child: Container(
                    width: 28,
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.centerRight, end: Alignment.centerLeft,
                        colors: [_bgColor, _bgColor.withOpacity(0)],
                      ),
                    ),
                    alignment: Alignment.center,
                    child: const Icon(Icons.chevron_right_rounded, size: 18, color: _mutedIcon),
                  ),
                ),
              ),
          ],
        ),
      );
    });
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
      badge: (tab.hasChat && widget.chatBadgeCount > 0) ? widget.chatBadgeCount : 0,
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
  }) {
    final content = GestureDetector(
      onTap: onTap,
      behavior: HitTestBehavior.opaque,
      child: Semantics(
        button: true,
        selected: active,
        label: label,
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
                  width: active ? 56 : 44,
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
                fontSize: 11,
                fontWeight: active ? FontWeight.w800 : FontWeight.w600,
                color: active ? _activeIcon : _mutedIcon,
                height: 1.0,
              ),
              child: Text(label, textAlign: TextAlign.center, maxLines: 1, overflow: TextOverflow.ellipsis),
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

  const _NavTab({
    required this.icon,
    required this.activeIcon,
    required this.label,
    this.hasChat      = false,
    this.isTimekeeper = false,
    this.isCrm        = false,
    this.isShopVisit  = false,
  });
}
