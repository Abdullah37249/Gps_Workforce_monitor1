

import '../Services/wf_day_breaks.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../AppColors.dart';
import '../ViewModels/break_viewmodel.dart';
import '../ViewModels/short_break_viewmodel.dart';
import '../Models/short_break_model.dart';
import '../Repositories/short_break_repository.dart';
import 'HomeScreenComponents/app_bottom_navbar.dart';
import 'HomeScreenComponents/navbar.dart';
import 'HomeScreenComponents/sidebar_drawer.dart';

import '../ui/app_ui.dart';
// ── Break tab index in AppBottomNavBar._allTabs ───────────────────────────────
const int _kBreaksTabIndex = 5;

class BreaksScreen extends StatefulWidget {
  final int    currentIndex;
  final int    chatBadgeCount;
  final ValueChanged<int> onNavTap;

  const BreaksScreen({
    super.key,
    this.currentIndex    = _kBreaksTabIndex,
    this.chatBadgeCount  = 0,
    required this.onNavTap,
  });

  @override
  State<BreaksScreen> createState() => _BreaksScreenState();
}

class _BreaksScreenState extends State<BreaksScreen>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {

  late final TabController _tabController;
  late final BreakViewModel _breakVM;
  late final ShortBreakViewModel _shortBreakVM;
  final GlobalKey<ScaffoldState> _scaffoldKey = GlobalKey<ScaffoldState>();

  // ── User data ──────────────────────────────────────────────────────────────
  String _empName = 'Employee';
  String _empInitials = '??';

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: 2, vsync: this);
    _breakVM = Get.put(BreakViewModel());
    _shortBreakVM = Get.put(ShortBreakViewModel());

    _loadUserData();

    // Fetch short break policies on init
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _shortBreakVM.fetchBreakPolicy();
      _refreshBreakState();
    });
    WidgetsBinding.instance.addObserver(this);

    SystemChrome.setSystemUIOverlayStyle(const SystemUiOverlayStyle(
      statusBarColor:           Colors.transparent,
      statusBarIconBrightness:  Brightness.light,
    ));
  }

  Future<void> _loadUserData() async {
    final prefs = await SharedPreferences.getInstance();
    final name = prefs.getString('userName') ?? 'Employee';
    if (!mounted) return;   // v10.5: the screen may be closed by now
    setState(() {
      _empName = name;
      _empInitials = _getInitials(name);
    });
  }

  String _getInitials(String name) {
    if (name.isEmpty) return '??';
    final parts = name.trim().split(RegExp(r'\s+'));
    if (parts.length >= 2) {
      return '${parts[0][0]}${parts[1][0]}'.toUpperCase();
    }
    return name[0].toUpperCase();
  }

  /// Run 1 (#18, B4): a break ended elsewhere (expired while the app was in the
  /// background, a clock-out) is closed on screen; the clocked-in state is re-read.
  void _refreshBreakState() {
    _shortBreakVM.syncWithBreakQueue();
    _shortBreakVM.refreshClockedIn();
    _breakVM.refreshAvailability();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _refreshBreakState();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _tabController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      key: _scaffoldKey,
      backgroundColor: AppColors.surface,
      // ── Top navbar (same as home) ──────────────────────────────────────
      appBar: Navbar(
        title: 'Breaks',
        eyebrow: 'Workday',
        subtitle: 'Lunch and short breaks',
        userName: _empName,
        userInitials: _empInitials,
        lastSync: 'Just now',
        scaffoldKey: _scaffoldKey,
      ),
      drawer: const AppDrawer(),
      // ── Body: tab bar view ──────────────────────────────────────────────
      body: Column(
        children: [
          // ── Tab Bar (in header area) ────────────────────────────────────
          _buildTabBar(),
          // ── Tab Bar View ─────────────────────────────────────────────────
          Expanded(
            child: TabBarView(
              controller: _tabController,
              children: [
                _LunchBreakTab(vm: _breakVM),
                _ShortBreaksTab(vm: _shortBreakVM),
              ],
            ),
          ),
        ],
      ),
      // ── Bottom navbar ────────────────────────────────────────────────────
      bottomNavigationBar: AppBottomNavBar(
        currentIndex:   widget.currentIndex,
        chatBadgeCount: widget.chatBadgeCount,
        onTap:          widget.onNavTap,
      ),
    );
  }

  // ══════════════════════════════════════════════════════════════════════════
  // TAB BAR — same style as Breaks app bar but embedded
  // ══════════════════════════════════════════════════════════════════════════
  Widget _buildTabBar() {
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
      decoration: BoxDecoration(
        color: AppColors.surface,
      ),
      child: Container(
        height: 46,
        decoration: BoxDecoration(
          color: AppColors.cardBg,
          borderRadius: BorderRadius.circular(999),
          border: Border.all(color: AppColors.divider),
          boxShadow: AppColors.cardShadow,
        ),
        child: TabBar(
          controller: _tabController,
          indicator: BoxDecoration(
            gradient: AppColors.brandGradient,
            borderRadius: BorderRadius.circular(999),
            boxShadow: [
              BoxShadow(
                color: AppColors.bannerEnd.withOpacity(0.25),
                blurRadius: 8,
                offset: const Offset(0, 2),
              ),
            ],
          ),
          indicatorSize: TabBarIndicatorSize.tab,
          indicatorPadding: const EdgeInsets.symmetric(
              horizontal: 2, vertical: 3),
          labelColor: Colors.white,
          unselectedLabelColor: AppColors.textSecondary,
          labelStyle: const TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.w700,
            letterSpacing: 0.2,
          ),
          unselectedLabelStyle: const TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.w500,
          ),
          dividerColor: Colors.transparent,
          splashFactory: NoSplash.splashFactory,
          overlayColor: MaterialStateProperty.all(Colors.transparent),
          tabs: const [
            Tab(
              // owner (17 Oct): shrinks on a narrow phone instead of overflowing
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.restaurant_rounded, size: 16),
                    SizedBox(width: 6),
                    Text('Lunch Break'),
                  ],
                ),
              ),
            ),
            Tab(
              // owner (17 Oct): shrinks on a narrow phone instead of overflowing
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.coffee_rounded, size: 16),
                    SizedBox(width: 6),
                    Text('Short Breaks'),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ══════════════════════════════════════════════════════════════════════════════
// LUNCH BREAK TAB — full inline UI using BreakViewModel
// ══════════════════════════════════════════════════════════════════════════════
class _LunchBreakTab extends StatelessWidget {
  final BreakViewModel vm;
  const _LunchBreakTab({required this.vm});


  // ── Calculate allowed duration from "12:00 PM - 3:00 PM" type string ──────
  String _calculateAllowedDuration(String scheduleInfo) {
    if (scheduleInfo == 'Loading...' ||
        scheduleInfo.contains('Error') ||
        scheduleInfo.contains('not found')) {
      return '-- : --';
    }

    try {
      final parts = scheduleInfo.split(RegExp(r'-|–|to'));
      if (parts.length != 2) return scheduleInfo;

      final start = _parseTime(parts[0].trim());
      final end   = _parseTime(parts[1].trim());
      if (start == null || end == null) return scheduleInfo;

      var startMinutes = start.hour * 60 + start.minute;
      var endMinutes   = end.hour * 60 + end.minute;
      if (endMinutes <= startMinutes) endMinutes += 24 * 60; // overnight safety

      final diff  = endMinutes - startMinutes;
      final hours = diff ~/ 60;
      final mins  = diff % 60;

      if (hours > 0 && mins > 0) return '$hours hr $mins min';
      if (hours > 0) return '$hours ${hours == 1 ? 'hour' : 'hours'}';
      return '$mins minutes';
    } catch (_) {
      return scheduleInfo;
    }
  }

  TimeOfDay? _parseTime(String raw) {
    final cleaned = raw.toUpperCase().replaceAll(RegExp(r'\s+'), ' ').trim();
    final match = RegExp(r'^(\d{1,2}):(\d{2})\s*(AM|PM)$').firstMatch(cleaned);
    if (match == null) return null;

    int hour = int.parse(match.group(1)!);
    final minute = int.parse(match.group(2)!);
    final period = match.group(3)!;

    if (period == 'PM' && hour != 12) hour += 12;
    if (period == 'AM' && hour == 12) hour = 0;

    return TimeOfDay(hour: hour, minute: minute);
  }

  @override
  Widget build(BuildContext context) {
    return Obx(() {
      final isOnBreak     = vm.isOnBreak.value;
      final isLoading     = vm.isLoading.value;
      final scheduleInfo  = vm.scheduledBreakInfo.value;
      final breakElapsed  = vm.breakElapsed.value;
      final todayBreaks   = vm.todayBreaks;

      return RefreshIndicator(
        color: AppColors.cyan,
        backgroundColor: AppColors.cardBg,
        onRefresh: vm.fetchScheduledBreakTime,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 40),
          children: [
            // ── Today's Break Summary card ─────────────────────────────
            // Run 2 (F45): short breaks count too (the card showed 0 after two short breaks)
            Obx(() {
              final sb = Get.find<ShortBreakViewModel>();
              return _SummaryCard(
                isOnBreak:    isOnBreak,
                breakElapsed: breakElapsed,
                lunchTaken:   vm.lunchTakenToday,   // build 97 (A16 23 Nov)
                todayCount:   todayBreaks.length + sb.todayShortCount.value,
                totalMinutes: todayBreaks.fold<int>(0, (s, b) => s + (b.durationMinutes ?? 0)) +
                    sb.todayShortSeconds.value ~/ 60,
              );
            }),
            const SizedBox(height: 16),

            // ── Schedule info card ─────────────────────────────────────
            _InfoCard(
              icon: Icons.info_outline_rounded,
              // build 99 (iPhone test 23 Nov): in overtime, the shift's overtime break and its rule
              title: vm.overtimeBreak.value != null
                  ? WfDayBreaks.overtimeBreakText(vm.overtimeBreak.value!)
                  : 'Use this when you go for your daily lunch break. '
                      'The app records break out and return time.',
              color: AppColors.textSecondary,
            ),
            const SizedBox(height: 16),

            // ── Allowed window row ─────────────────────────────────────
            // Row(children: [
            //   Expanded(
            //     child: _DetailTile(
            //       label: 'ALLOWED LUNCH WINDOW',
            //       value: scheduleInfo == 'Loading...' ||
            //           scheduleInfo.contains('Error') ||
            //           scheduleInfo.contains('not found')
            //           ? '-- : --'
            //           : scheduleInfo,
            //     ),
            //   ),
            //   const SizedBox(width: 12),
            //   const Expanded(
            //     child: _DetailTile(
            //       label: 'ALLOWED DURATION',
            //       value: '60 minutes',
            //       valueColor: AppColors.cyan,
            //     ),
            //   ),
            // ]),
            // ── Allowed window row ─────────────────────────────────────
            Row(children: [
              Expanded(
                child: _DetailTile(
                  label: vm.overtimeBreak.value != null ? 'OVERTIME BREAK' : 'ALLOWED LUNCH WINDOW',   // build 99
                  value: scheduleInfo == 'Loading...' ||
                      scheduleInfo.contains('Error') ||
                      scheduleInfo.contains('not found')
                      ? '-- : --'
                      : scheduleInfo,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: _DetailTile(
                  label: 'ALLOWED DURATION',
                  // E2E 21 Nov: an any-time lunch has no window to measure — its own minutes
                  // Build 97 (A16 23 Nov): a lunch with a window too — its 30 minutes, not the window's 40
                  value: (vm.lunchMinutes.value ?? vm.anyTimeMinutes.value) != null
                      ? '${vm.lunchMinutes.value ?? vm.anyTimeMinutes.value} minutes'
                      : _calculateAllowedDuration(scheduleInfo),
                  valueColor: AppColors.cyan,
                ),
              ),
            ]),
            const SizedBox(height: 16),

            // ── Timer display ──────────────────────────────────────────
            _LunchTimerCard(
              isOnBreak:    isOnBreak,
              breakElapsed: breakElapsed,
              activeBreak:  vm.activeBreak.value,
              taken:        vm.lunchTakenToday,   // build 97: "Lunch taken", not "Not started"
              overtime:     vm.overtimeBreak.value != null,   // build 99: "On overtime break", not "On lunch break"
            ),
            const SizedBox(height: 16),

            // ── Break Out / Return row ─────────────────────────────────
            Row(children: [
              Expanded(
                child: _DetailTile(
                  label: 'BREAK OUT TIME',
                  value: vm.activeBreak.value?.startTime ??
                      (todayBreaks.isNotEmpty
                          ? todayBreaks.last.startTime
                          : '-- : --'),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: _DetailTile(
                  label: 'RETURN FROM BREAK',
                  value: (vm.activeBreak.value?.endTime?.isNotEmpty == true)
                      ? vm.activeBreak.value!.endTime!
                      : (todayBreaks.isNotEmpty &&
                      todayBreaks.last.endTime != null &&
                      todayBreaks.last.endTime!.isNotEmpty)
                      ? todayBreaks.last.endTime!
                      : '-- : --',
                ),
              ),
            ]),
            const SizedBox(height: 24),

            // ── Start / End buttons ────────────────────────────────────
            Row(children: [
              // Start Lunch Break
              Expanded(
                child: _ActionButton(
                  label:   vm.overtimeBreak.value != null ? 'Start Overtime Break' : 'Start Lunch Break',   // build 99
                  icon:    Icons.play_arrow_rounded,
                  enabled: !isOnBreak && !isLoading,
                  // Run 1 (B4): looks disabled when it cannot start now; a tap still says why
                  dimmed:  !vm.canStartNow.value,
                  onTap:   () => vm.startBreak(),
                  gradient: AppColors.primaryButtonGradient,
                ),
              ),
              const SizedBox(width: 12),
              // End Lunch Break
              Expanded(
                child: _ActionButton(
                  label:   vm.overtimeBreak.value != null ? 'End Overtime Break' : 'End Lunch Break',   // build 99
                  icon:    Icons.stop_rounded,
                  enabled: isOnBreak && !isLoading,
                  onTap:   () => vm.endBreak(),
                  gradient: isOnBreak
                      ? const LinearGradient(
                    colors: [Color(0xFFB42318), Color(0xFF9C2A1F)],
                  )
                      : LinearGradient(colors: [
                    AppColors.textSecondary.withOpacity(0.3),
                    AppColors.textSecondary.withOpacity(0.2),
                  ]),
                ),
              ),
            ]),

            if (isLoading) ...[
              const SizedBox(height: 20),
              Center(
                child: CircularProgressIndicator(
                    color: AppColors.cyan, strokeWidth: 2.5),
              ),
            ],
          ],
        ),
      );
    });
  }
}

// ── Summary card ───────────────────────────────────────────────────────────────
class _SummaryCard extends StatelessWidget {
  final bool   isOnBreak;
  final String breakElapsed;
  final int    todayCount;
  final int    totalMinutes;
  final bool   lunchTaken;

  const _SummaryCard({
    required this.isOnBreak,
    required this.breakElapsed,
    required this.todayCount,
    required this.totalMinutes,
    this.lunchTaken = false,
  });


  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        gradient: AppColors.brandGradient,
        borderRadius: BorderRadius.circular(24),
        boxShadow: [
          BoxShadow(
            color: AppColors.tealDark.withOpacity(0.30), // UI (15 Oct): AppColors
            blurRadius: 24,
            spreadRadius: -10,
            offset: const Offset(0, 12),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Row(children: [
            Icon(Icons.wb_sunny_rounded,
                color: Colors.white, size: 16),
            SizedBox(width: 6),
            Text(
              "Today's Break Summary",
              style: TextStyle(
                color: Colors.white,
                fontSize: 13,
                fontWeight: FontWeight.w700,
                letterSpacing: 0.2,
              ),
            ),
          ]),
          const SizedBox(height: 14),
          Row(children: [
            Expanded(
              child: _SummaryTile(
                label: 'LUNCH STATUS',
                // build 97 (A16 23 Nov): said "Not Started" beside "Lunch taken" after the day's lunch
                value: isOnBreak ? 'On Break' : lunchTaken ? 'Taken' : 'Not Started',
                valueColor: isOnBreak
                    ? const Color(0xFFFCD34D)
                    : Colors.white,
              ),
            ),
            Expanded(
              child: Obx(() => _SummaryTile(   // v10.5 (audit LOW): the real short-break state
                label: 'SHORT BREAK',
                value: Get.find<ShortBreakViewModel>().isOnShortBreak.value
                    ? 'On Break'
                    : (Get.find<ShortBreakViewModel>().todayShortCount.value > 0
                        ? '${Get.find<ShortBreakViewModel>().todayShortCount.value} taken'
                        : 'Not Started'),
                valueColor: Get.find<ShortBreakViewModel>().isOnShortBreak.value ? const Color(0xFFFCD34D) : Colors.white,
              )),
            ),
          ]),
          const SizedBox(height: 10),
          Row(children: [
            Expanded(
              child: _SummaryTile(
                label: 'TOTAL BREAKS',
                value: '$todayCount',
                valueColor: Colors.white,
              ),
            ),
            Expanded(
              child: _SummaryTile(
                label: "TODAY'S TOTAL BREAK TIME",
                value: isOnBreak
                    ? breakElapsed
                    : '$totalMinutes min',
                valueColor: Colors.white,
              ),
            ),
          ]),
        ],
      ),
    );
  }
}

class _SummaryTile extends StatelessWidget {
  final String label;
  final String value;
  final Color  valueColor;

  const _SummaryTile({
    required this.label,
    required this.value,
    required this.valueColor,
  });

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: TextStyle(
            color: Colors.white.withOpacity(0.60),
            fontSize: 9,
            fontWeight: FontWeight.w600,
            letterSpacing: 0.5,
          ),
        ),
        const SizedBox(height: 3),
        Text(
          value,
          style: TextStyle(
            color: valueColor,
            fontSize: 16,
            fontWeight: FontWeight.w600,
          ),
        ),
      ],
    );
  }
}

// ── Lunch timer card ─────────────────────────────────────────────────────────
class _LunchTimerCard extends StatelessWidget {
  final bool        isOnBreak;
  final String      breakElapsed;
  final dynamic     activeBreak;
  final bool        taken;
  final bool        overtime;   // build 99: the overtime break uses this card

  const _LunchTimerCard({
    required this.isOnBreak,
    required this.breakElapsed,
    required this.activeBreak,
    this.taken = false,
    this.overtime = false,
  });

  @override
  Widget build(BuildContext context) {
    // Approved light clock-card style (same as the Home clock card)
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(vertical: 20, horizontal: 16),
      decoration: BoxDecoration(
        gradient: isOnBreak
            ? LinearGradient(
                colors: [AppColors.warningBg.withOpacity(AppColors.isDark ? 0.55 : 0.45), AppColors.cardBg],
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
              )
            : null,
        color: AppColors.cardBg,
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: AppColors.divider),
        boxShadow: [
          BoxShadow(
            color: AppColors.bannerMid.withOpacity(0.18),
            blurRadius: 40,
            spreadRadius: -26,
            offset: const Offset(0, 18),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                height: 28,
                padding: const EdgeInsets.symmetric(horizontal: 11),
                decoration: BoxDecoration(
                  color: isOnBreak ? AppColors.warningBg : AppColors.neutralBg,
                  borderRadius: BorderRadius.circular(999),
                ),
                child: Row(mainAxisSize: MainAxisSize.min, children: [
                  Container(
                    width: 8, height: 8,
                    decoration: BoxDecoration(
                      color: isOnBreak ? AppColors.warning : AppColors.textMuted,
                      shape: BoxShape.circle,
                    ),
                  ),
                  const SizedBox(width: 7),
                  Text(
                    overtime
                        ? (isOnBreak ? 'On overtime break' : taken ? 'Overtime break taken' : 'Not started')
                        : (isOnBreak ? 'On lunch break' : taken ? 'Lunch taken' : 'Not started'),
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                      color: isOnBreak ? AppColors.warning : AppColors.textSecondary,
                    ),
                  ),
                ]),
              ),
            ],
          ),
          const SizedBox(height: 14),
          Text(
            isOnBreak ? 'Time on break' : overtime ? 'Break timer' : 'Lunch timer',
            style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: AppColors.textSecondary),
          ),
          Text(
            isOnBreak ? breakElapsed : '00:00:00',
            style: TextStyle(
              color: isOnBreak ? AppColors.textPrimary : AppColors.textMuted,
              fontSize: 44,
              fontWeight: FontWeight.w300,
              fontFeatures: const [FontFeature.tabularFigures()],
              letterSpacing: -1,
            ),
          ),
          if (isOnBreak) ...[
            const SizedBox(height: 4),
            Text(
              'Break in progress',
              style: TextStyle(color: AppColors.warning, fontSize: 12, fontWeight: FontWeight.w600),
            ),
          ],
        ],
      ),
    );
  }
}

// ── Detail tile ──────────────────────────────────────────────────────────────
class _DetailTile extends StatelessWidget {
  final String label;
  final String value;
  final Color? valueColor;

  const _DetailTile({
    required this.label,
    required this.value,
    this.valueColor,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: AppColors.cardBg,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: AppColors.divider),
        boxShadow: AppColors.cardShadow,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            style: TextStyle(
              color: AppColors.textSecondary.withOpacity(0.65),
              fontSize: 9,
              fontWeight: FontWeight.w600,
              letterSpacing: 0.5,
            ),
          ),
          const SizedBox(height: 5),
          Text(
            value,
            style: TextStyle(
              color: valueColor ?? AppColors.textPrimary,
              fontSize: 14,
              fontWeight: FontWeight.w700,
            ),
          ),
        ],
      ),
    );
  }
}

// ── Info card ─────────────────────────────────────────────────────────────────
class _InfoCard extends StatelessWidget {
  final IconData icon;
  final String   title;
  final Color    color;

  const _InfoCard({
    required this.icon,
    required this.title,
    required this.color,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: AppColors.tealSurface,
        borderRadius: BorderRadius.circular(16),
      ),
      child: Row(children: [
        Icon(icon, size: 16, color: AppColors.tealLight),
        const SizedBox(width: 10),
        Expanded(
          child: Text(
            title,
            style: TextStyle(
              color: color.withOpacity(0.75),
              fontSize: 12,
              fontStyle: FontStyle.italic,
              height: 1.5,
            ),
          ),
        ),
      ]),
    );
  }
}

// ── Action button ─────────────────────────────────────────────────────────────
class _ActionButton extends StatelessWidget {
  final String        label;
  final IconData      icon;
  final bool          enabled;   // the look (false = outlined, muted)
  final VoidCallback? onTap;
  final Gradient      gradient;
  /// Run 1 (B4): shown like a disabled button but still tappable (the tap explains why).
  final bool          dimmed;

  const _ActionButton({
    required this.label,
    required this.icon,
    required bool enabled,
    required this.onTap,
    required this.gradient,
    this.dimmed = false,
  }) : _tappable = enabled, enabled = enabled && !dimmed;

  final bool _tappable;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: _tappable ? onTap : null,
      child: AnimatedOpacity(
        duration: const Duration(milliseconds: 200),
        opacity: 1.0,
        child: Container(
          // v10.10: grows for large text instead of cutting the label
          constraints: const BoxConstraints(minHeight: 52),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          // Disabled: soft outlined pill (was a washed-out gradient that looked broken)
          decoration: BoxDecoration(
            gradient: enabled ? gradient : null,
            color: enabled ? null : AppColors.cardBg,
            border: enabled ? null : Border.all(color: AppColors.divider, width: 1.4),
            borderRadius: BorderRadius.circular(999),
            boxShadow: enabled
                ? [
              BoxShadow(
                color: Colors.black.withOpacity(0.18),
                blurRadius: 10,
                offset: const Offset(0, 4),
              ),
            ]
                : [],
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(icon, color: enabled ? Colors.white : AppColors.textMuted, size: 18),
              const SizedBox(width: 6),
              Flexible(
                child: Text(
                  label,
                  style: TextStyle(
                    color:      enabled ? Colors.white : AppColors.textMuted,
                    fontSize:   13,
                    fontWeight: FontWeight.w700,
                  ),
                  maxLines: 2,
                  textAlign: TextAlign.center,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}


// ══════════════════════════════════════════════════════════════════════════════
// SHORT BREAKS TAB — INLINE (no separate screen navigation)
// ══════════════════════════════════════════════════════════════════════════════
class _ShortBreaksTab extends StatelessWidget {
  final ShortBreakViewModel vm;
  const _ShortBreaksTab({required this.vm});

  @override
  Widget build(BuildContext context) {
    return Obx(() {
      // ── Loading ─────────────────────────────────────────────────────────
      if (vm.isLoading.value) {
        return Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              CircularProgressIndicator(color: AppColors.cyan, strokeWidth: 2.5),
              const SizedBox(height: 16),
              Text('Loading break policy…',
                  style: TextStyle(color: AppColors.textSecondary, fontSize: 14)),
            ],
          ),
        );
      }

      // ── Empty / disabled ─────────────────────────────────────────────────
      if (vm.breakPolicies.isEmpty) {
        return Center(
          child: Padding(
            padding: const EdgeInsets.all(32),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 80, height: 80,
                  decoration: BoxDecoration(
                    color: AppColors.textSecondary.withOpacity(0.08),
                    shape: BoxShape.circle,
                  ),
                  child: Icon(Icons.no_food_outlined,
                      size: 38, color: AppColors.textSecondary.withOpacity(0.45)),
                ),
                const SizedBox(height: 20),
                Text(
                  'No short breaks',
                  style: TextStyle(
                    color: AppColors.textPrimary,
                    fontSize: 18,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 10),
                Text(
                  vm.statusMessage.value.isNotEmpty
                      ? vm.statusMessage.value
                      : "No short breaks in your company's break policy.",
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    color: AppColors.textSecondary,
                    fontSize: 13.5,
                    height: 1.6,
                  ),
                ),
                // Run 1 (B6): Retry only when loading failed — not when the policy has no short breaks
                if (!ShortBreakRepository.lastLoadOk) ...[
                  const SizedBox(height: 28),
                  _RefreshButton(vm: vm),
                ],
              ],
            ),
          ),
        );
      }

      // ── If currently on short break → show active view ────────────────
      if (vm.isOnShortBreak.value) {
        return _ActiveShortBreakView(vm: vm);
      }

      // ── Break cards ──────────────────────────────────────────────────────
      return RefreshIndicator(
        color: AppColors.cyan,
        backgroundColor: AppColors.cardBg,
        onRefresh: vm.fetchBreakPolicy,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 40),
          children: [
            // Status message
            if (vm.statusMessage.value.isNotEmpty) ...[
              _StatusBanner(message: vm.statusMessage.value, isSuccess: true),
              const SizedBox(height: 16),
            ],

            // Section label
            Row(children: [
              Container(
                width: 30, height: 30,
                decoration: BoxDecoration(
                  gradient: AppColors.brandGradient,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: const Icon(Icons.coffee_rounded, size: 16, color: Colors.white),
              ),
              const SizedBox(width: 10),
              Text('Available Breaks',
                  style: TextStyle(
                    color: AppColors.textPrimary,
                    fontSize: 15,
                    fontWeight: FontWeight.w800,
                    letterSpacing: -0.2,
                  )),
            ]),
            const SizedBox(height: 16),

            // Break type cards
            ...vm.breakPolicies.map((b) => _ShortBreakCard(
              breakModel: b,
              vm: vm,
            )),
          ],
        ),
      );
    });
  }
}

// ══════════════════════════════════════════════════════════════════════════════
// SHORT BREAK CARD
// ══════════════════════════════════════════════════════════════════════════════
class _ShortBreakCard extends StatelessWidget {
  final ShortBreakModel      breakModel;
  final ShortBreakViewModel  vm;
  const _ShortBreakCard({required this.breakModel, required this.vm});

  /// Run 1 (B2): a double tap opened two stacked "Start break?" dialogs; one at a time now.
  static bool _opening = false;

  @override
  Widget build(BuildContext context) {
    final exhausted = !breakModel.canTakeBreak;
    final color = exhausted
        ? AppColors.textSecondary
        : _colorForBreakType(breakModel.breakType);

    return Obx(() {
      final loading = vm.isEndingBreak.value;
      // Run 1 (B4): the Start pill looks disabled when not clocked in (a tap still says why)
      final startDim = exhausted || !vm.clockedIn.value;
      return Padding(
        padding: const EdgeInsets.only(bottom: 14),
        child: GestureDetector(
          onTap: exhausted || loading
              ? null
              : () => _onStartTap(context),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 250),
            padding: const EdgeInsets.all(18),
            decoration: BoxDecoration(
              color: exhausted
                  ? AppColors.cardBg.withOpacity(0.7)
                  : AppColors.cardBg,
              borderRadius: BorderRadius.circular(24),
              border: Border.all(
                color: AppColors.divider,
                width: 1,
              ),
              boxShadow: [
                BoxShadow(
                  color: exhausted
                      ? Colors.black.withOpacity(0.03)
                      : AppColors.bannerMid.withOpacity(0.08),
                  blurRadius: 14,
                  offset: const Offset(0, 5),
                ),
              ],
            ),
            child: Row(
              children: [
                // Icon box
                Container(
                  width: 54, height: 54,
                  decoration: BoxDecoration(
                    gradient: exhausted ? null : AppColors.primaryButtonGradient,
                    color: exhausted ? AppColors.neutralBg : null,
                    borderRadius: BorderRadius.circular(18),
                    boxShadow: exhausted
                        ? null
                        : [
                            BoxShadow(
                              color: AppColors.bannerEnd.withOpacity(0.28),
                              blurRadius: 14,
                              spreadRadius: -6,
                              offset: const Offset(0, 8),
                            ),
                          ],
                  ),
                  child: Icon(
                    _iconForBreakType(breakModel.breakType),
                    size: 26,
                    color: exhausted ? AppColors.textSecondary.withOpacity(0.5) : Colors.white,
                  ),
                ),
                const SizedBox(width: 16),

                // Info
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        breakModel.breakType,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w700,
                          color: exhausted
                              ? AppColors.textSecondary
                              : AppColors.textPrimary,
                        ),
                      ),
                      const SizedBox(height: 6),
                      // owner (17 Oct): the chips wrap on a narrow card (were 35 px under the Start button)
                      Wrap(spacing: 8, runSpacing: 6, children: [
                        _InfoChip(
                          icon: Icons.timer_outlined,
                          label: breakModel.durationLabel,
                          color: color,
                          dim: exhausted,
                        ),
                        _InfoChip(
                          icon: Icons.repeat_rounded,
                          label: breakModel.displayCount,
                          color: exhausted ? AppColors.error : color,
                          dim: exhausted,
                        ),
                        // Work-Force (28 Oct, §6): extra minutes count off worked hours (display only)
                        if (breakModel.deductExcess)
                          _InfoChip(
                            icon: Icons.remove_circle_outline_rounded,
                            label: 'Extra time deducted',
                            color: AppColors.warning,
                            dim: exhausted,
                          ),
                      ]),
                    ],
                  ),
                ),

                // CTA
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
                  decoration: BoxDecoration(
                    color: startDim ? AppColors.divider.withOpacity(0.5) : null,
                    gradient: startDim ? null : AppColors.primaryButtonGradient,
                    borderRadius: BorderRadius.circular(999),
                    border: startDim ? Border.all(color: AppColors.divider) : null,
                  ),
                  child: Text(
                    exhausted ? 'Limit\nReached'
                        : vm.startingType.value == breakModel.breakType ? 'Starting…' : 'Start',   // E2E 21 Nov
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                      color: startDim
                          ? AppColors.textSecondary.withOpacity(0.5)
                          : Colors.white,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    });
  }

  /// Run 1 (B2/B5): the start rules are checked first (no dialog when the break cannot
  /// start), and only one dialog can be open.
  Future<void> _onStartTap(BuildContext context) async {
    if (_opening) return;
    _opening = true;
    try {
      if (!await vm.canStart(breakModel)) return;
      if (!context.mounted) return;
      await _showConfirmDialog(context);
    } finally {
      _opening = false;
    }
  }

  // ── Confirm dialog ─────────────────────────────────────────────────────────
  Future<void> _showConfirmDialog(BuildContext context) {
    return showDialog(
      context: context,
      barrierDismissible: true,
      builder: (ctx) => AppDialog(
        icon: _iconForBreakType(breakModel.breakType),
        title: 'Start break?',
        message: 'Do you want to avail this break?\n'
            '${breakModel.breakType} • ${breakModel.durationLabel}',
        actions: [
          AppButton(
            label: 'No',
            kind: AppButtonKind.secondary,
            height: 48,
            onPressed: () => Navigator.of(ctx).pop(),
          ),
          AppButton(
            label: 'Start Break',
            height: 48,
            onPressed: () {
              Navigator.of(ctx).pop();
              vm.startBreak(breakModel);
            },
          ),
        ],
      ),
    );
  }

  Color _colorForBreakType(String type) {
    final t = type.toLowerCase();
    if (t.contains('smoke')) return AppColors.warning; // UI (15 Oct): theme amber (was #FCD34D, unreadable on light cards)
    if (t.contains('tea'))   return AppColors.greenTeal;
    // Run 1 (B4): Prayer was grey (textSecondary), which read as "disabled" next to the
    // green Tea chips — it now uses the default colour
    return AppColors.cyan;
  }

  IconData _iconForBreakType(String type) {
    final t = type.toLowerCase();
    if (t.contains('smoke'))  return Icons.smoking_rooms_rounded;
    if (t.contains('tea'))    return Icons.emoji_food_beverage_rounded;
    if (t.contains('prayer')) return Icons.self_improvement_rounded;
    return Icons.free_breakfast_rounded;
  }
}

// ══════════════════════════════════════════════════════════════════════════════
// ACTIVE SHORT BREAK VIEW — shown while break is running
// ══════════════════════════════════════════════════════════════════════════════
class _ActiveShortBreakView extends StatelessWidget {
  final ShortBreakViewModel vm;
  const _ActiveShortBreakView({required this.vm});

  @override
  Widget build(BuildContext context) {
    return Obx(() {
      final isEnding = vm.isEndingBreak.value;

      return Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(24, 24, 24, 40),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              // ── Break type pill ─────────────────────────────────────────
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 8),
                decoration: BoxDecoration(
                  // UI (15 Oct): theme warning colours (light + dark)
                  color: AppColors.warningBg,
                  borderRadius: BorderRadius.circular(30),
                  border: Border.all(color: AppColors.warning.withOpacity(0.3)),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.coffee_rounded,
                        size: 16, color: AppColors.warning),
                    const SizedBox(width: 8),
                    Text(
                      vm.activeBreakType.value,
                      style: TextStyle(
                        color: AppColors.warning,
                        fontWeight: FontWeight.w700,
                        fontSize: 14,
                        letterSpacing: 0.3,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 32),

              // ── Big countdown ring ──────────────────────────────────────
              _ShortTimerRing(timerDisplay: vm.timerDisplay.value),
              const SizedBox(height: 10),

              Text(
                'Time remaining',
                style: TextStyle(
                  color: AppColors.textSecondary.withOpacity(0.7),
                  fontSize: 13,
                  fontWeight: FontWeight.w500,
                ),
              ),
              const SizedBox(height: 8),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.schedule_rounded,
                      size: 14, color: AppColors.textSecondary),
                  const SizedBox(width: 5),
                  Obx(() => Text(
                    'Elapsed: ${vm.elapsedDisplay.value}',
                    style: TextStyle(
                      color: AppColors.textSecondary,
                      fontSize: 13,
                      fontWeight: FontWeight.w500,
                    ),
                  )),
                ],
              ),
              const SizedBox(height: 36),

              // ── Info card ───────────────────────────────────────────────
              Container(
                padding: const EdgeInsets.all(18),
                decoration: BoxDecoration(
                  color: AppColors.cardBg,
                  borderRadius: BorderRadius.circular(24),
                  border: Border.all(
                      color: AppColors.warning.withOpacity(0.25)),
                  boxShadow: [
                    BoxShadow(
                      color: AppColors.warning.withOpacity(0.08),
                      blurRadius: 16,
                      offset: const Offset(0, 4),
                    ),
                  ],
                ),
                child: Row(
                  children: [
                    Container(
                      width: 44, height: 44,
                      decoration: BoxDecoration(
                        color: AppColors.warning.withOpacity(0.12),
                        borderRadius: BorderRadius.circular(14),
                      ),
                      child: Icon(Icons.info_outline_rounded,
                          color: AppColors.warning, size: 22),
                    ),
                    const SizedBox(width: 14),
                    Expanded(
                      // Run 2 retest (F70): once time is up this line says so ("please end your
                      // break …") instead of a second banner that pushed End below the screen
                      child: Text(
                        vm.statusMessage.value.isNotEmpty
                            ? vm.statusMessage.value
                            : 'Your short break is active. Return within the allotted time.',
                        style: TextStyle(
                          color: AppColors.textSecondary,
                          fontSize: 13,
                          height: 1.55,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 32),

              // ── End Break button ────────────────────────────────────────
              SizedBox(
                width: double.infinity,
                height: 56,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: isEnding
                        ? LinearGradient(colors: [
                      AppColors.textSecondary.withOpacity(0.3),
                      AppColors.textSecondary.withOpacity(0.2),
                    ])
                        : const LinearGradient(colors: [
                      Color(0xFFB42318),
                      Color(0xFF9C2A1F),
                    ]),
                    borderRadius: BorderRadius.circular(999),
                    boxShadow: isEnding
                        ? []
                        : [
                      BoxShadow(
                        color: AppColors.error.withOpacity(0.4),
                        blurRadius: 18,
                        offset: const Offset(0, 6),
                      ),
                    ],
                  ),
                  child: TextButton.icon(
                    onPressed: isEnding ? null : () => vm.endBreak(),
                    icon: isEnding
                        ? const SizedBox(
                      width: 20, height: 20,
                      child: CircularProgressIndicator(
                          strokeWidth: 2, color: Colors.white70),
                    )
                        : const Icon(Icons.stop_circle_outlined,
                        color: Colors.white, size: 22),
                    label: Text(
                      isEnding ? 'Ending break…' : 'End Short Break',
                      style: TextStyle(
                        color: isEnding ? Colors.white54 : Colors.white,
                        fontWeight: FontWeight.w700,
                        fontSize: 15.5,
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      );
    });
  }
}

// ── Short Timer Ring ─────────────────────────────────────────────────────────
class _ShortTimerRing extends StatelessWidget {
  final String timerDisplay;
  const _ShortTimerRing({required this.timerDisplay});

  @override
  Widget build(BuildContext context) {
    final color = AppColors.warning; // UI (15 Oct): readable in light and dark
    return Container(
      width: 180, height: 180,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        gradient: RadialGradient(colors: [
          color.withOpacity(0.08),
          Colors.transparent,
        ]),
        border: Border.all(color: color.withOpacity(0.3), width: 2),
        boxShadow: [
          BoxShadow(
            color: color.withOpacity(0.2),
            blurRadius: 40,
            spreadRadius: 5,
          ),
        ],
      ),
      alignment: Alignment.center,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            timerDisplay,
            style: TextStyle(
              color: color,
              fontSize: 42,
              fontWeight: FontWeight.w800,
              fontFamily: 'monospace',
              letterSpacing: 2,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            'MM : SS',
            style: TextStyle(
              color: AppColors.textSecondary.withOpacity(0.5),
              fontSize: 11,
              letterSpacing: 3,
              fontWeight: FontWeight.w500,
            ),
          ),
        ],
      ),
    );
  }
}

// ── Small chips ───────────────────────────────────────────────────────────────
class _InfoChip extends StatelessWidget {
  final IconData  icon;
  final String    label;
  final Color     color;
  final bool      dim;
  const _InfoChip({
    required this.icon,
    required this.label,
    required this.color,
    this.dim = false,
  });

  @override
  Widget build(BuildContext context) {
    final c = dim ? color.withOpacity(0.4) : color;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: c.withOpacity(0.08),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: c.withOpacity(0.2)),
      ),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        Icon(icon, size: 11, color: c),
        const SizedBox(width: 4),
        Text(label,
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w600,
              color: c,
            )),
      ]),
    );
  }
}

// ── Status banner ─────────────────────────────────────────────────────────────
class _StatusBanner extends StatelessWidget {
  final String message;
  final bool   isSuccess;
  const _StatusBanner({required this.message, this.isSuccess = false});

  @override
  Widget build(BuildContext context) {
    final color = isSuccess ? AppColors.greenTeal : AppColors.warning;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      decoration: BoxDecoration(
        color: color.withOpacity(0.08),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: color.withOpacity(0.25)),
      ),
      child: Row(children: [
        Icon(
          isSuccess ? Icons.check_circle_outline_rounded : Icons.info_outline_rounded,
          size: 18, color: color,
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Text(message,
              style: TextStyle(
                color: color,
                fontSize: 13,
                fontWeight: FontWeight.w500,
                height: 1.4,
              )),
        ),
      ]),
    );
  }
}

// ── Refresh button ────────────────────────────────────────────────────────────
class _RefreshButton extends StatelessWidget {
  final ShortBreakViewModel vm;
  const _RefreshButton({required this.vm});

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: vm.fetchBreakPolicy,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 12),
        decoration: BoxDecoration(
          gradient: AppColors.brandGradient,
          borderRadius: BorderRadius.circular(30),
          boxShadow: [
            BoxShadow(
              color: AppColors.cyan.withOpacity(0.35),
              blurRadius: 14,
              offset: const Offset(0, 5),
            ),
          ],
        ),
        child: const Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.refresh_rounded, color: Colors.white, size: 18),
            SizedBox(width: 8),
            Text(
              'Retry',
              style: TextStyle(
                color: Colors.white,
                fontWeight: FontWeight.w700,
                fontSize: 14,
              ),
            ),
          ],
        ),
      ),
    );
  }
}