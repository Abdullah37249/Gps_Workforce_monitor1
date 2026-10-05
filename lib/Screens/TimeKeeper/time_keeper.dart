//
// import 'package:GPS_Workforce_Monitor/Screens/TimeKeeper/wagers_terminate_screen.dart';
// import 'package:GPS_Workforce_Monitor/Screens/TimeKeeper/wagers_leave_screen.dart'; // Add this import
// import 'package:flutter/material.dart';
// import 'package:flutter/services.dart';
// import 'package:get/get.dart';
// import '../../ViewModels/login_view_model.dart';
// import '../HomeScreenComponents/navbar.dart';
// import '../HomeScreenComponents/sidebar_drawer.dart';
// import 'wagers_register_screen.dart';
// import 'wagers_detail_screen.dart';
// import 'wagers_attendance_screen.dart';
// import '../HomeScreenComponents/app_bottom_navbar.dart';
//
// // ═══════════════════════════════════════════════════════════════════════════════
// // timekeeper_screen.dart
// // ═══════════════════════════════════════════════════════════════════════════════
//
// class TimekeeperScreen extends StatefulWidget {
//   final int currentIndex;
//   final int chatBadgeCount;
//   final ValueChanged<int> onNavTap;
//
//   const TimekeeperScreen({
//     super.key,
//     this.currentIndex = 7,
//     this.chatBadgeCount = 0,
//     required this.onNavTap,
//   });
//
//   @override
//   State<TimekeeperScreen> createState() => _TimekeeperScreenState();
// }
//
// class _TimekeeperScreenState extends State<TimekeeperScreen> {
//   final GlobalKey<ScaffoldState> _scaffoldKey = GlobalKey<ScaffoldState>();
//
//   static const _bg       = Color(0xFFF4F6F5);
//   static const _textMuted = Color(0xFF5B6B66);
//
//   static const _actions = [
//     _QuickAction(
//       label:    'Wagers Register',
//       subtitle: 'Enroll new wager',
//       icon:     Icons.person_add_alt_1_rounded,
//       color:    Color(0xFF0B6B57),
//       accent:   Color(0xFFE1F2EC),
//       route:    '/timekeeperRegister',
//     ),
//     _QuickAction(
//       label:    'Wagers Attendance',
//       subtitle: 'Mark daily attendance',
//       icon:     Icons.fact_check_rounded,
//       color:    Color(0xFF1C43A8),
//       accent:   Color(0xFFF4F6F5),
//       route:    '/timekeeperAttendance',
//     ),
//     _QuickAction(
//       label:    'Wagers Leave',
//       subtitle: 'Submit leave request',  // 👈 Added
//       icon:     Icons.beach_access_rounded,
//       color:    Color(0xFF1C43A8),
//       accent:   Color(0xFFF4F6F5),
//       route:    '/timekeeperLeave',
//     ),
//     _QuickAction(
//       label:    'Wagers Terminate',
//       subtitle: 'Terminate Wagers',
//       icon:     Icons.event_busy_rounded,
//       color:    Color(0xFFB45309),
//       accent:   Color(0xFFFDF8EF),
//       route:    '/timekeeperTerminate',
//     ),
//     _QuickAction(
//       label:    'Wagers Detail',
//       subtitle: 'View wagers detail',
//       icon:     Icons.bar_chart_rounded,
//       color:    Color(0xFF93C5FD),
//       accent:   Color(0xFFF4F6F5),
//       route:    '/timekeeperReports',
//     ),
//   ];
//
//   @override
//   Widget build(BuildContext context) {
//     final loginVM = Get.find<LoginViewModel>();
//     final name    = loginVM.currentUser.value?.emp_name ?? 'Timekeeper';
//
//     final parts    = name.trim().split(' ');
//     final initials = parts.length >= 2
//         ? '${parts[0][0]}${parts[1][0]}'.toUpperCase()
//         : name.isNotEmpty ? name[0].toUpperCase() : 'TK';
//
//     return Scaffold(
//       key:             _scaffoldKey,
//       backgroundColor: _bg,
//       appBar: Navbar(
//         userName:     name,
//         userInitials: initials,
//         scaffoldKey:  _scaffoldKey,
//       ),
//       drawer: AppDrawer(),
//       body: Padding(
//         padding: const EdgeInsets.fromLTRB(16, 20, 16, 16),
//         child: Column(
//           crossAxisAlignment: CrossAxisAlignment.start,
//           children: [
//             const Text(
//               'QUICK ACTIONS',
//               style: TextStyle(
//                 fontSize:      12,
//                 fontWeight:    FontWeight.w600,
//                 color:         _textMuted,
//                 letterSpacing: 1.0,
//               ),
//             ),
//             const SizedBox(height: 14),
//             ...List.generate(
//               _actions.length,
//                   (i) => Padding(
//                 padding: EdgeInsets.only(
//                   bottom: i < _actions.length - 1 ? 12 : 0,
//                 ),
//                 child: _ActionCard(action: _actions[i]),
//               ),
//             ),
//           ],
//         ),
//       ),
//       bottomNavigationBar: AppBottomNavBar(
//         currentIndex:   widget.currentIndex,
//         chatBadgeCount: widget.chatBadgeCount,
//         onTap:          widget.onNavTap,
//       ),
//     );
//   }
// }
//
// // ─────────────────────────────────────────────────────────────────────────────
// // Action Card
// // ─────────────────────────────────────────────────────────────────────────────
// class _ActionCard extends StatefulWidget {
//   final _QuickAction action;
//   const _ActionCard({required this.action});
//
//   @override
//   State<_ActionCard> createState() => _ActionCardState();
// }
//
// class _ActionCardState extends State<_ActionCard>
//     with SingleTickerProviderStateMixin {
//   late final AnimationController _ctrl;
//   late final Animation<double>   _scale;
//
//   @override
//   void initState() {
//     super.initState();
//     _ctrl = AnimationController(
//       vsync:           this,
//       duration:        const Duration(milliseconds: 100),
//       reverseDuration: const Duration(milliseconds: 200),
//     );
//     _scale = Tween<double>(begin: 1.0, end: 0.97)
//         .animate(CurvedAnimation(parent: _ctrl, curve: Curves.easeOut));
//   }
//
//   @override
//   void dispose() {
//     _ctrl.dispose();
//     super.dispose();
//   }
//
//   void _onTap() {
//     HapticFeedback.lightImpact();
//     _ctrl.forward().then((_) => _ctrl.reverse());
//
//     if (widget.action.route == '/timekeeperRegister') {
//       Get.to(() => const WagersRegisterScreen());
//     } else if (widget.action.route == '/timekeeperAttendance') {
//       Get.to(() => const WagersAttendanceScreen());
//     } else if (widget.action.route == '/timekeeperLeave') {
//       Get.snackbar('Wager leave', 'Wager leave moves to the new server in the next phase.', snackPosition: SnackPosition.BOTTOM); // hidden until stage 3 (owner, 2026-09-30)  // 👈 Added
//     } else if (widget.action.route == '/timekeeperReports') {
//       Get.to(() => const WagersDetailScreen());
//     } else if (widget.action.route == '/timekeeperTerminate') {
//       Get.to(() => const WagersTerminateScreen());
//     }
//   }
//
//   @override
//   Widget build(BuildContext context) {
//     final a = widget.action;
//
//     return AnimatedBuilder(
//       animation: _scale,
//       builder: (_, child) => Transform.scale(scale: _scale.value, child: child),
//       child: GestureDetector(
//         onTap:       _onTap,
//         onTapDown:   (_) => _ctrl.forward(),
//         onTapCancel: ()  => _ctrl.reverse(),
//         behavior:    HitTestBehavior.opaque,
//         child: Container(
//           padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
//           decoration: BoxDecoration(
//             color:        Colors.white,
//             borderRadius: BorderRadius.circular(16),
//             boxShadow: [
//               BoxShadow(
//                 color:        a.color.withOpacity(0.07),
//                 blurRadius:   16,
//                 spreadRadius: 0,
//                 offset:       const Offset(0, 4),
//               ),
//               BoxShadow(
//                 color:      Colors.black.withOpacity(0.03),
//                 blurRadius: 6,
//                 offset:     const Offset(0, 2),
//               ),
//             ],
//           ),
//           child: Row(
//             children: [
//               Container(
//                 width:  48,
//                 height: 48,
//                 decoration: BoxDecoration(
//                   color:        a.accent,
//                   borderRadius: BorderRadius.circular(13),
//                 ),
//                 child: Icon(a.icon, color: a.color, size: 24),
//               ),
//               const SizedBox(width: 16),
//               Expanded(
//                 child: Column(
//                   crossAxisAlignment: CrossAxisAlignment.start,
//                   mainAxisSize:       MainAxisSize.min,
//                   children: [
//                     Text(
//                       a.label,
//                       style: const TextStyle(
//                         fontSize:   15,
//                         fontWeight: FontWeight.w700,
//                         color:      Color(0xFF0F1F1B),
//                         height:     1.2,
//                       ),
//                     ),
//                     const SizedBox(height: 3),
//                     Text(
//                       a.subtitle,
//                       style: const TextStyle(
//                         fontSize:   12,
//                         fontWeight: FontWeight.w400,
//                         color:      Color(0xFF5B6B66),
//                       ),
//                     ),
//                   ],
//                 ),
//               ),
//               const SizedBox(width: 8),
//               Container(
//                 width:  32,
//                 height: 32,
//                 decoration: BoxDecoration(
//                   color:        a.accent,
//                   borderRadius: BorderRadius.circular(9),
//                 ),
//                 child: Icon(
//                   Icons.arrow_forward_ios_rounded,
//                   color: a.color,
//                   size:  14,
//                 ),
//               ),
//             ],
//           ),
//         ),
//       ),
//     );
//   }
// }
//
// // ─────────────────────────────────────────────────────────────────────────────
// // Data model
// // ─────────────────────────────────────────────────────────────────────────────
// class _QuickAction {
//   final String   label;
//   final String   subtitle;
//   final IconData icon;
//   final Color    color;
//   final Color    accent;
//   final String   route;
//
//   const _QuickAction({
//     required this.label,
//     required this.subtitle,
//     required this.icon,
//     required this.color,
//     required this.accent,
//     required this.route,
//   });
// }


import 'package:GPS_Workforce_Monitor/Screens/TimeKeeper/reports/wagers_leave_report_screen.dart';
import 'package:GPS_Workforce_Monitor/Screens/TimeKeeper/wagers_terminate_screen.dart';
import 'package:GPS_Workforce_Monitor/Screens/TimeKeeper/wagers_leave_screen.dart';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';
import '../../ViewModels/login_view_model.dart';
import '../HomeScreenComponents/navbar.dart';
import '../HomeScreenComponents/sidebar_drawer.dart';
import 'wagers_register_screen.dart';
import 'wagers_detail_screen.dart';
import 'wagers_attendance_screen.dart';
import '../HomeScreenComponents/app_bottom_navbar.dart';

import '../../ui/app_toast.dart';
// ═══════════════════════════════════════════════════════════════════════════════
// timekeeper_screen.dart
// ═══════════════════════════════════════════════════════════════════════════════

class TimekeeperScreen extends StatefulWidget {
  final int currentIndex;
  final int chatBadgeCount;
  final ValueChanged<int> onNavTap;

  const TimekeeperScreen({
    super.key,
    this.currentIndex = 7,
    this.chatBadgeCount = 0,
    required this.onNavTap,
  });

  @override
  State<TimekeeperScreen> createState() => _TimekeeperScreenState();
}

class _TimekeeperScreenState extends State<TimekeeperScreen> {
  final GlobalKey<ScaffoldState> _scaffoldKey = GlobalKey<ScaffoldState>();

  static const _bg        = Color(0xFFF4F6F5);
  static const _textMuted = Color(0xFF5B6B66);

  static const _actions = [
    _QuickAction(
      label:    'Register wager',
      subtitle: 'Enroll new wager',
      icon:     Icons.person_add_alt_1_rounded,
      color:    Color(0xFF0B6B57),
      accent:   Color(0xFFE1F2EC),
      route:    '/timekeeperRegister',
    ),
    _QuickAction(
      label:    'Wagers attendance',
      subtitle: 'Mark daily attendance',
      icon:     Icons.fact_check_rounded,
      color:    Color(0xFF1C43A8),
      accent:   Color(0xFFF4F6F5),
      route:    '/timekeeperAttendance',
    ),
    _QuickAction(
      label:    'Wager leave',
      subtitle: 'Submit leave request',
      icon:     Icons.beach_access_rounded,
      color:    Color(0xFF1C43A8),
      accent:   Color(0xFFF4F6F5),
      route:    '/timekeeperLeave',
    ),
    _QuickAction(
      label:    'Terminate wager',
      subtitle: 'Terminate Wagers',
      icon:     Icons.event_busy_rounded,
      color:    Color(0xFFB45309),
      accent:   Color(0xFFFDF8EF),
      route:    '/timekeeperTerminate',
    ),
  ];

  static const _reportActions = [
    _QuickAction(
      label:    'Wagers detail',
      subtitle: 'View wagers detail',
      icon:     Icons.bar_chart_rounded,
      color:    Color(0xFF93C5FD),
      accent:   Color(0xFFF4F6F5),
      route:    '/timekeeperReports',
    ),
    _QuickAction(
      label:    'Leave report',
      subtitle: 'View all leave requests',
      icon:     Icons.assessment_rounded,
      color:    Color(0xFFB42318),
      accent:   Color(0xFFF4F6F5),
      route:    '/timekeeperLeaveReport',
    ),
  ];

  @override
  Widget build(BuildContext context) {
    final loginVM = Get.find<LoginViewModel>();
    final name    = loginVM.currentUser.value?.emp_name ?? 'Timekeeper';

    final parts    = name.trim().split(' ');
    final initials = parts.length >= 2
        ? '${parts[0][0]}${parts[1][0]}'.toUpperCase()
        : name.isNotEmpty ? name[0].toUpperCase() : 'TK';

    return Scaffold(
      key:             _scaffoldKey,
      backgroundColor: _bg,
      appBar: Navbar(
        title: 'TimeKeeper',
        eyebrow: 'TimeKeeper',
        subtitle: 'Manage daily-wage workers',
        userName:     name,
        userInitials: initials,
        scaffoldKey:  _scaffoldKey,
      ),
      drawer: AppDrawer(),
      body: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(16, 20, 16, 16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'QUICK ACTIONS',
              style: TextStyle(
                fontSize:      12,
                fontWeight:    FontWeight.w700,
                color:         _textMuted,
                letterSpacing: 1.2,
              ),
            ),
            const SizedBox(height: 16),
            GridView.count(
              crossAxisCount:        2,
              shrinkWrap:            true,
              physics:               const NeverScrollableScrollPhysics(),
              mainAxisSpacing:       12,
              crossAxisSpacing:      12,
              childAspectRatio:      1.05,
              children: _actions
                  .map((a) => _ActionBox(action: a))
                  .toList(),
            ),

            const SizedBox(height: 28),

            const Text(
              'REPORTS',
              style: TextStyle(
                fontSize:      12,
                fontWeight:    FontWeight.w700,
                color:         _textMuted,
                letterSpacing: 1.2,
              ),
            ),
            const SizedBox(height: 16),
            ...List.generate(
              _reportActions.length,
                  (i) => Padding(
                padding: EdgeInsets.only(
                  bottom: i < _reportActions.length - 1 ? 14 : 0,
                ),
                child: _ActionCard(action: _reportActions[i]),
              ),
            ),
          ],
        ),
      ),
      bottomNavigationBar: AppBottomNavBar(
        currentIndex:   widget.currentIndex,
        chatBadgeCount: widget.chatBadgeCount,
        onTap:          widget.onNavTap,
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Action Card
// ─────────────────────────────────────────────────────────────────────────────
class _ActionCard extends StatefulWidget {
  final _QuickAction action;
  const _ActionCard({required this.action});

  @override
  State<_ActionCard> createState() => _ActionCardState();
}

class _ActionCardState extends State<_ActionCard>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl;
  late final Animation<double>   _scale;

  @override
  void initState() {
    super.initState();
    _ctrl = AnimationController(
      vsync:           this,
      duration:        const Duration(milliseconds: 100),
      reverseDuration: const Duration(milliseconds: 200),
    );
    _scale = Tween<double>(begin: 1.0, end: 0.97)
        .animate(CurvedAnimation(parent: _ctrl, curve: Curves.easeOut));
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  void _onTap() {
    HapticFeedback.lightImpact();
    _ctrl.forward().then((_) => _ctrl.reverse());

    if (widget.action.route == '/timekeeperRegister') {
      Get.to(() => const WagersRegisterScreen());
    } else if (widget.action.route == '/timekeeperAttendance') {
      Get.to(() => const WagersAttendanceScreen());
    } else if (widget.action.route == '/timekeeperLeave') {
      AppToast.getSnackbar('Wager leave', 'Wager leave moves to the new server in the next phase.', snackPosition: SnackPosition.BOTTOM); // hidden until stage 3 (owner, 2026-09-30)
    } else if (widget.action.route == '/timekeeperReports') {
      Get.to(() => const WagersDetailScreen());
    } else if (widget.action.route == '/timekeeperTerminate') {
      Get.to(() => const WagersTerminateScreen());
    } else if (widget.action.route == '/timekeeperLeaveReport') {
      AppToast.getSnackbar('Wager leave', 'Wager leave moves to the new server in the next phase.', snackPosition: SnackPosition.BOTTOM); // hidden until stage 3 (owner, 2026-09-30)
    }
  }

  @override
  Widget build(BuildContext context) {
    final a = widget.action;

    return AnimatedBuilder(
      animation: _scale,
      builder: (_, child) => Transform.scale(scale: _scale.value, child: child),
      child: GestureDetector(
        onTap:       _onTap,
        onTapDown:   (_) => _ctrl.forward(),
        onTapCancel: ()  => _ctrl.reverse(),
        behavior:    HitTestBehavior.opaque,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
          decoration: BoxDecoration(
            color:        Colors.white,
            borderRadius: BorderRadius.circular(18),
            border:       Border.all(color: a.color.withOpacity(0.08), width: 1),
            boxShadow: [
              BoxShadow(
                color:        a.color.withOpacity(0.08),
                blurRadius:   18,
                spreadRadius: -2,
                offset:       const Offset(0, 6),
              ),
              BoxShadow(
                color:      Colors.black.withOpacity(0.02),
                blurRadius: 4,
                offset:     const Offset(0, 1),
              ),
            ],
          ),
          child: Row(
            children: [
              Container(
                width:  46,
                height: 46,
                decoration: BoxDecoration(
                  color:        a.accent,
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Icon(a.icon, color: a.color, size: 22),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize:       MainAxisSize.min,
                  children: [
                    Text(
                      a.label,
                      style: const TextStyle(
                        fontSize:   14.5,
                        fontWeight: FontWeight.w700,
                        color:      Color(0xFF0F1F1B),
                        height:     1.2,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      a.subtitle,
                      style: const TextStyle(
                        fontSize:   11.5,
                        fontWeight: FontWeight.w400,
                        color:      Color(0xFF5B6B66),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Container(
                width:  30,
                height: 30,
                decoration: BoxDecoration(
                  color:        a.accent,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Icon(
                  Icons.arrow_forward_ios_rounded,
                  color: a.color,
                  size:  13,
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
// Action Box (grid tile style, used for Quick Actions)
// ─────────────────────────────────────────────────────────────────────────────
class _ActionBox extends StatefulWidget {
  final _QuickAction action;
  const _ActionBox({required this.action});

  @override
  State<_ActionBox> createState() => _ActionBoxState();
}

class _ActionBoxState extends State<_ActionBox>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl;
  late final Animation<double>   _scale;

  @override
  void initState() {
    super.initState();
    _ctrl = AnimationController(
      vsync:           this,
      duration:        const Duration(milliseconds: 100),
      reverseDuration: const Duration(milliseconds: 200),
    );
    _scale = Tween<double>(begin: 1.0, end: 0.96)
        .animate(CurvedAnimation(parent: _ctrl, curve: Curves.easeOut));
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  void _onTap() {
    HapticFeedback.lightImpact();
    _ctrl.forward().then((_) => _ctrl.reverse());

    final route = widget.action.route;
    if (route == '/timekeeperRegister') {
      Get.to(() => const WagersRegisterScreen());
    } else if (route == '/timekeeperAttendance') {
      Get.to(() => const WagersAttendanceScreen());
    } else if (route == '/timekeeperLeave') {
      AppToast.getSnackbar('Wager leave', 'Wager leave moves to the new server in the next phase.', snackPosition: SnackPosition.BOTTOM); // hidden until stage 3 (owner, 2026-09-30)
    } else if (route == '/timekeeperReports') {
      Get.to(() => const WagersDetailScreen());
    } else if (route == '/timekeeperTerminate') {
      Get.to(() => const WagersTerminateScreen());
    } else if (route == '/timekeeperLeaveReport') {
      AppToast.getSnackbar('Wager leave', 'Wager leave moves to the new server in the next phase.', snackPosition: SnackPosition.BOTTOM); // hidden until stage 3 (owner, 2026-09-30)
    }
  }

  @override
  Widget build(BuildContext context) {
    final a = widget.action;

    return AnimatedBuilder(
      animation: _scale,
      builder: (_, child) => Transform.scale(scale: _scale.value, child: child),
      child: GestureDetector(
        onTap:       _onTap,
        onTapDown:   (_) => _ctrl.forward(),
        onTapCancel: ()  => _ctrl.reverse(),
        behavior:    HitTestBehavior.opaque,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 16),
          decoration: BoxDecoration(
            color:        Colors.white,
            borderRadius: BorderRadius.circular(18),
            border:       Border.all(color: a.color.withOpacity(0.08), width: 1),
            boxShadow: [
              BoxShadow(
                color:        a.color.withOpacity(0.08),
                blurRadius:   18,
                spreadRadius: -2,
                offset:       const Offset(0, 6),
              ),
              BoxShadow(
                color:      Colors.black.withOpacity(0.02),
                blurRadius: 4,
                offset:     const Offset(0, 1),
              ),
            ],
          ),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Container(
                width:  46,
                height: 46,
                decoration: BoxDecoration(
                  color:        a.accent,
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Icon(a.icon, color: a.color, size: 22),
              ),
              const SizedBox(height: 10),
              Text(
                a.label,
                textAlign: TextAlign.center,
                maxLines:  2,
                overflow:  TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize:   13.5,
                  fontWeight: FontWeight.w700,
                  color:      Color(0xFF0F1F1B),
                  height:     1.2,
                ),
              ),
              const SizedBox(height: 3),
              Text(
                a.subtitle,
                textAlign: TextAlign.center,
                maxLines:  2,
                overflow:  TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize:   11,
                  fontWeight: FontWeight.w400,
                  color:      Color(0xFF5B6B66),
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
// Data model
// ─────────────────────────────────────────────────────────────────────────────
class _QuickAction {
  final String   label;
  final String   subtitle;
  final IconData icon;
  final Color    color;
  final Color    accent;
  final String   route;

  const _QuickAction({
    required this.label,
    required this.subtitle,
    required this.icon,
    required this.color,
    required this.accent,
    required this.route,
  });
}