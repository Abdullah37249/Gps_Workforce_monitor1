import 'dart:io';
// ═══════════════════════════════════════════════════════════════════════════
// SettingsScreen — opened from the side menu.
//   Appearance  : theme (System / Light / Dark), text size
//   Permissions : live status of location, notifications, battery; opens the
//                 matching phone settings
//   Data        : sync now (existing sync dialog), clear image cache
//   About       : app version, company, employee code
// Settings only — attendance, tracking and sync behaviour are unchanged.
// ═══════════════════════════════════════════════════════════════════════════
import '../ui/demo_pill.dart';
import 'package:flutter/material.dart';
import 'package:geolocator/geolocator.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../AppColors.dart';
import '../Database/util.dart' show emp_id;
import '../Services/theme_controller.dart';
import '../constants.dart';
import '../ui/app_feedback.dart';
import '../ui/app_toast.dart';
import '../ui/app_ui.dart';
import '../ui/privacy_link.dart';
import '../ui/keep_running_guide.dart'; // v10.10 (spec X2)
import 'sync_details_screen.dart'; // v10.10 (spec V1)
import 'diagnostics_screen.dart'; // owner (20 Oct)
import '../Services/attendance_sync_service.dart';
import '../Services/wf_outbox.dart';
import '../Services/wf_consent.dart';
import '../Services/wf_privacy.dart';
import '../Services/wf_wipe.dart';
import '../ui/app_date_fmt.dart';
import '../ui/sync_streams.dart';

class SettingsScreen extends StatefulWidget {
  /// Pure (build 98): the Location row from the location and "all the time" permissions.
  static LocationRow locationRow(PermissionStatus? location, PermissionStatus? always) {
    if (location == null) return (status: 'Needed for clock-in and route tracking', good: null, pill: null, whileUsingOnly: false);
    if (!location.isGranted && !location.isLimited) {
      return (status: 'Needed for clock-in and route tracking', good: false, pill: 'Fix', whileUsingOnly: false);
    }
    if (always != null && !always.isGranted) {
      return (status: 'Only while using the app — choose "Allow all the time" so your route is recorded with the screen off',
          good: false, pill: 'Fix', whileUsingOnly: true);
    }
    return (status: 'Needed for clock-in and route tracking', good: true, pill: 'Allowed', whileUsingOnly: false);
  }

  const SettingsScreen({super.key});

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

/// Build 98 (phone test 23 Nov): the Location row said "Allowed" with only "while using the app" —
/// tracking needs "Allow all the time" to record with the screen off (Android 10+; older phones
/// report "always" with the location permission itself).
typedef LocationRow = ({String status, bool? good, String? pill, bool whileUsingOnly});

class _SettingsScreenState extends State<SettingsScreen> with WidgetsBindingObserver {
  String _version = '';
  String _company = '';
  String _name = '';
  String _role = '';
  PermissionStatus? _location;
  PermissionStatus? _locationAlways;   // build 98: "Allow all the time" (what tracking needs)
  PermissionStatus? _notifications;
  PermissionStatus? _battery;
  bool _syncing = false;
  String? _syncResult;
  bool _syncAllSent = false;
  bool _withdrawing = false;   // owner (19 Oct, MASVS privacy)
  bool _vibration = AppFeedback.vibration;
  bool _sounds = AppFeedback.sounds;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _load();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  // Back from the phone's settings → show the new status.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _loadPermissions();
  }

  Future<void> _load() async {
    await AppFeedback.load();
    if (mounted) setState(() { _vibration = AppFeedback.vibration; _sounds = AppFeedback.sounds; });
    try {
      final info = await PackageInfo.fromPlatform();
      final prefs = await SharedPreferences.getInstance();
      if (!mounted) return;
      setState(() {
        _version = '${info.version} (${info.buildNumber})';
        final name = (prefs.getString(prefCompanyName) ?? '').trim();
        _company = name.isNotEmpty ? name : (prefs.getString(prefCompanyCode) ?? '');
        _name = (prefs.getString('userName') ?? '').trim();
        _role = (prefs.getString('designation') ?? '').trim();
      });
    } catch (_) {}
    await _loadPermissions();
  }

  /// Run 1 (S11): every queue of the app once (WfOutbox.syncAll — the queues' own send code,
  /// each guarded against a second run), then the figures of Sync details.
  Future<void> _syncNow() async {
    if (_syncing) return;
    if (!await AttendanceSyncService.instance.isOnline()) {
      AppToast.show('No internet. Everything stays saved on this phone and is sent when you are back online.',
          title: 'Not sent', tone: ToastTone.warning);
      return;
    }
    if (!mounted) return;
    setState(() => _syncing = true);
    int before = 0, after = 0, refused = 0;
    String? why;   // Audit (15 Oct): the actual reason, not only "N still waiting"
    try {
      before = SettingsSync.waiting(await SyncStreams.load());
      await WfOutbox.syncAll();
      final streams = await SyncStreams.load();
      after = SettingsSync.waiting(streams);
      refused = streams.fold<int>(0, (a, x) => a + x.refused) + await SyncStreams.refusedCount();
      for (final x in streams) {
        if (!x.allSent && x.lastErrorPlain != null) {
          why = '${x.title}: ${x.lastErrorPlain}';
          break;
        }
      }
    } catch (e) {
      after = before;
      why = plainError('$e');
    }
    if (!mounted) return;
    final base = SettingsSync.result(before: before, after: after, refused: refused);
    final text = why == null || (after == 0 && refused == 0) ? base : '$base\n$why';
    setState(() {
      _syncing = false;
      _syncAllSent = after == 0 && refused == 0;
      _syncResult = '$text · ${AppDateFmt.time(DateTime.now())}';
    });
    AppToast.show(text, title: 'Sync', tone: _syncAllSent ? ToastTone.success : ToastTone.warning);
  }

  Future<void> _loadPermissions() async {
    try {
      final l = await Permission.location.status;
      PermissionStatus? a;
      try { a = await Permission.locationAlways.status; } catch (_) {}
      final n = await Permission.notification.status;
      final b = await Permission.ignoreBatteryOptimizations.status;
      if (!mounted) return;
      setState(() {
        _location = l;
        _locationAlways = a;
        _notifications = n;
        _battery = b;
      });
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    final tc = ThemeController.instance;
    return BannerScaffold(
      banner: const AppBanner(
        eyebrow: 'My account',
        title: 'Settings',
        subtitle: 'Look, permissions, app info',   // owner (17 Oct): fits a narrow phone
        leading: BannerBackButton(),
      ),
      children: [
        _profileCard(),

        // ── Appearance ─────────────────────────────────────────────────────
        _section('Appearance', Icons.palette_rounded, [
          _label('Theme'),
          const SizedBox(height: 10),
          ValueListenableBuilder<AppThemeChoice>(
            valueListenable: tc.choice,
            builder: (_, c, __) => Row(children: [
              for (final v in AppThemeChoice.values) ...[
                if (v != AppThemeChoice.values.first) const SizedBox(width: 10),
                Expanded(child: _themeCard(v, selected: c == v, onTap: () => tc.setChoice(v))),
              ],
            ]),
          ),
          const SizedBox(height: 18),
          _label('Text size'),
          const SizedBox(height: 10),
          ValueListenableBuilder<double>(
            valueListenable: tc.textScale,
            builder: (_, v, __) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              _segmented<double>(
                values: const [1.0, 1.12, 1.25],
                selected: v,
                icon: (_) => Icons.text_fields_rounded,
                label: (x) => x == 1.0 ? 'Default' : (x == 1.12 ? 'Large' : 'Larger'),
                onTap: (x) => tc.setTextScale(x),
              ),
              const SizedBox(height: 10),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                decoration: BoxDecoration(color: AppColors.tileBg, borderRadius: BorderRadius.circular(16)),
                child: Row(children: [
                  Text('Aa', style: TextStyle(fontSize: 22, fontWeight: FontWeight.w800, color: AppColors.tealLight)),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text('This is how text looks across the app.',
                        style: TextStyle(fontSize: 13.5, height: 1.35, color: AppColors.textPrimary)),
                  ),
                ]),
              ),
            ]),
          ),
        ]),

        // ── Feedback (v10.10, audit weeks 3–4) ─────────────────────────────
        _section('Feedback', Icons.vibration_rounded, [
          _switchTile(
            icon: Icons.vibration_rounded,
            title: 'Vibration',
            status: 'A short vibration on taps, success and errors',
            value: _vibration,
            onChanged: (v) async {
              await AppFeedback.setVibration(v);
              if (mounted) setState(() => _vibration = v);
            },
          ),
          _divider(),
          _switchTile(
            icon: Icons.music_note_rounded,
            title: 'Sounds',
            status: 'Soft tones for success, warnings and errors. Silent when the phone is on silent or vibrate.',
            value: _sounds,
            onChanged: (v) async {
              await AppFeedback.setSounds(v);
              if (mounted) setState(() => _sounds = v);
            },
          ),
        ]),

        // ── Permissions & device ───────────────────────────────────────────
        _section('Permissions & device', Icons.verified_user_rounded, [
          Builder(builder: (_) {
            final row = SettingsScreen.locationRow(_location, _locationAlways);
            return _tile(
              icon: Icons.location_on_rounded,
              title: 'Location',
              status: row.status,
              good: row.good,
              pill: row.pill,
              onTap: row.whileUsingOnly
                  ? () async {
                      // build 98: straight to "Allow all the time" (Android 11+ opens the app's page)
                      try {
                        final r = await Permission.locationAlways.request();
                        if (!r.isGranted) await openAppSettings();
                      } catch (_) {}
                      await _loadPermissions();
                    }
                  : () => Geolocator.openLocationSettings(),
            );
          }),
          _divider(),
          _tile(
            icon: Icons.notifications_active_rounded,
            title: 'Notifications',
            status: 'Reminders, approvals and messages',
            good: _notifications?.isGranted,
            pill: _pillText(_notifications),
            onTap: () => openAppSettings(),
          ),
          // 22 Oct (iPhone): battery optimization is an Android setting — not shown on iOS
          if (Platform.isAndroid) _divider(),
          if (Platform.isAndroid) _tile(
            icon: Icons.battery_charging_full_rounded,
            title: 'Battery optimization',
            status: _battery == null
                ? '…'
                : (_battery!.isGranted ? 'Off · the app keeps running in the background' : 'On · Android may stop tracking'),
            good: _battery?.isGranted,
            pill: _battery == null ? null : (_battery!.isGranted ? 'Good' : 'Fix'),
            onTap: () => openAppSettings(),
          ),
          _divider(),
          _tile(
            icon: Icons.settings_applications_rounded,
            title: 'All app permissions',
            status: 'Open the phone\'s settings for this app',
            onTap: () => openAppSettings(),
          ),
        ]),

        // v10.10 (spec X2): brand-specific "Keep the app running" steps (hidden when not needed)
        const KeepRunningSection(),

        // ── Data ───────────────────────────────────────────────────────────
        _section('Data', Icons.cloud_sync_rounded, [
          // Run 1 (S11): sends every queue (attendance, points, events, photos, breaks, field work …)
          // and says what is left. It only opened the attendance sheet, so nothing showed that the
          // other queues were sent.
          _tile(
            icon: Icons.sync_rounded,
            title: 'Sync now',
            status: _syncing ? 'Sending everything saved on this phone…' : (_syncResult ?? 'Send everything saved on this phone'),
            good: _syncing || _syncResult == null ? null : _syncAllSent,
            busy: _syncing,
            onTap: _syncing ? null : _syncNow,
          ),
          _divider(),
          // v10.10 (spec V1): per-stream sync view
          _tile(
            icon: Icons.fact_check_outlined,
            title: 'Sync details',
            status: 'What is still waiting, and why',
            onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const SyncDetailsScreen())),
          ),
          _divider(),
          // owner (20 Oct): what is unsent, in plain words, with a summary for support
          _tile(
            icon: Icons.support_agent_rounded,
            title: 'Send diagnostics',
            status: 'What is still on this phone, for support',
            onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const DiagnosticsScreen())),
          ),
          _divider(),
          _tile(
            icon: Icons.cleaning_services_rounded,
            title: 'Clear image cache',
            status: 'Frees memory used by photos in the app',
            onTap: () {
              PaintingBinding.instance.imageCache.clear();
              PaintingBinding.instance.imageCache.clearLiveImages();
              AppToast.show('Image cache cleared', tone: ToastTone.success);
            },
          ),
        ]),

        // ── Privacy ────────────────────────────────────────────────────────
        // owner (19 Oct, MASVS privacy): withdraw consent, and how to get or delete your data
        _section('Privacy', Icons.privacy_tip_outlined, [
          _tile(
            icon: Icons.person_off_outlined,
            title: 'Withdraw consent',
            status: _withdrawing ? 'Sending what is waiting, then signing out…' : 'Stop tracking and sign out on this phone',
            busy: _withdrawing,
            onTap: _withdrawing ? null : _withdrawConsent,
          ),
          _divider(),
          _tile(
            icon: Icons.folder_shared_outlined,
            title: 'Request my data or deletion',
            status: 'Get a copy of your records, or ask to delete them',
            onTap: _dataRequest,
          ),
        ]),

        // ── About ──────────────────────────────────────────────────────────
        _section('About', Icons.info_outline_rounded, [
          _info('App version', _version.isEmpty ? '…' : _version),
          _divider(),
          _info('Company', _company.isEmpty ? '—' : _company),
          _divider(),
          _info('Employee code', emp_id.isEmpty ? '—' : emp_id),
        ]),
        // Phase 0 (17 Oct audit, Play policy): the privacy policy, when its address is known
        const Center(child: PrivacyPolicyLink()),
        Padding(
          padding: const EdgeInsets.only(top: 4, bottom: 8),
          child: Text('GPS WorkForce Monitor${_version.isEmpty ? '' : ' · v$_version'}',
              textAlign: TextAlign.center, style: TextStyle(fontSize: 11.5, color: AppColors.textMuted)),
        ),
      ],
    );
  }

  // ── Privacy (owner, 19 Oct, MASVS privacy) ─────────────────────────────
  Future<bool?> _privacyDialog({required IconData icon, required String title, required String text,
      List<Widget> extra = const [], required List<Widget> actions}) {
    return showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          IconTile(icon: icon, size: 56),
          const SizedBox(height: 12),
          Text(title),
        ]),
        // scrolls on a small phone / large text instead of overflowing
        content: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(text),
            ...extra,
          ]),
        ),
        actions: actions,
      ),
    );
  }

  /// Asks, then: sends what is waiting, tells the server (best-effort, works offline) and signs
  /// out on this phone. Records still unsent are kept and sent after the sign-out.
  Future<void> _withdrawConsent() async {
    final ok = await _privacyDialog(
      icon: Icons.person_off_outlined,
      title: 'Withdraw consent?',
      text: '• Tracking stops on this phone.\n'
          '• You will be signed out on this phone.\n'
          '• Records not yet sent are still sent.\n'
          '• You cannot clock in until you accept the notice again at your next sign-in.',
      actions: [
        Builder(builder: (ctx) => Row(children: [
              Expanded(child: AppButton(label: 'Cancel', kind: AppButtonKind.secondary, height: 48, onPressed: () => Navigator.of(ctx).pop(false))),
              const SizedBox(width: 10),
              Expanded(child: AppButton(label: 'Withdraw', kind: AppButtonKind.danger, height: 48, onPressed: () => Navigator.of(ctx).pop(true))),
            ])),
      ],
    );
    if (ok != true || !mounted) return;
    setState(() => _withdrawing = true);
    await WfConsent.withdraw();
    await WfWipe.signOutAndWipe(
        message: 'You withdrew your consent, so you were signed out on this phone.', tellServer: true, askUnsent: false);
    if (mounted) setState(() => _withdrawing = false);
  }

  /// Your company holds the records: a copy or a deletion is asked from HR (no app endpoint).
  Future<void> _dataRequest() async {
    final link = await WfPrivacy.url();
    if (!mounted) return;
    await _privacyDialog(
      icon: Icons.folder_shared_outlined,
      title: 'Your data',
      text: 'Your company holds your work records. To get a copy or ask for deletion, contact your HR.',
      extra: [
        if (link != null) ...[
          const SizedBox(height: 8),
          TextButton.icon(
            onPressed: WfPrivacy.open,
            icon: Icon(Icons.privacy_tip_outlined, size: 16, color: AppColors.tealLight),
            label: Text('Privacy policy', style: TextStyle(fontWeight: FontWeight.w600, color: AppColors.tealLight)),
          ),
        ],
      ],
      actions: [
        Builder(builder: (ctx) => AppButton(label: 'OK', height: 48, onPressed: () => Navigator.of(ctx).pop())),
      ],
    );
  }

  // ── Profile header ─────────────────────────────────────────────────────
  Widget _profileCard() {
    final display = _name.isNotEmpty ? _name : 'Employee';
    final parts = display.split(RegExp(r'\s+')).where((e) => e.isNotEmpty).toList();
    final initials = parts.length >= 2
        ? '${parts[0][0]}${parts[1][0]}'.toUpperCase()
        : (display.length >= 2 ? display.substring(0, 2) : display).toUpperCase();
    final sub = [if (emp_id.isNotEmpty) emp_id, if (_role.isNotEmpty) _role].join(' · ');
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        gradient: AppColors.brandGradient,
        borderRadius: BorderRadius.circular(24),
        boxShadow: AppUi.liftShadow,
      ),
      child: Row(children: [
        Container(
          width: 52,
          height: 52,
          padding: const EdgeInsets.all(2),
          decoration: const BoxDecoration(
            shape: BoxShape.circle,
            gradient: LinearGradient(colors: [AppColors.bannerEyebrow, AppColors.tealLighter]),
          ),
          child: Container(
            alignment: Alignment.center,
            decoration: const BoxDecoration(shape: BoxShape.circle, color: AppColors.bannerMid),
            child: Text(initials,
                style: const TextStyle(color: AppColors.textOnDark, fontSize: 17, fontWeight: FontWeight.w800)),
          ),
        ),
        const SizedBox(width: 14),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(display,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(color: AppColors.textOnDark, fontSize: 17, fontWeight: FontWeight.w800)),
            if (sub.isNotEmpty) ...[
              const SizedBox(height: 2),
              Text(sub,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: AppColors.textOnDark.withOpacity(0.78), fontSize: 12.5)),
            ],
            if (_company.isNotEmpty) ...[
              const SizedBox(height: 8),
              // §33: the amber DEMO pill next to the company (only for a demo company)
              Wrap(spacing: 6, runSpacing: 6, crossAxisAlignment: WrapCrossAlignment.center, children: [
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                decoration: BoxDecoration(
                  color: AppColors.textOnDark.withOpacity(0.12),
                  borderRadius: BorderRadius.circular(999),
                  border: Border.all(color: AppColors.textOnDark.withOpacity(0.18)),
                ),
                child: Text(_company,
                    style: const TextStyle(color: AppColors.textOnDark, fontSize: 11.5, fontWeight: FontWeight.w700)),
              ),
              const DemoPill(),
              ]),
            ],
          ]),
        ),
      ]),
    );
  }

  // ── Theme preview card (mini screen) ───────────────────────────────────
  Widget _themeCard(AppThemeChoice v, {required bool selected, required VoidCallback onTap}) {
    Widget mini(bool dark) {
      final bg = dark ? const Color(0xFF0E1715) : const Color(0xFFF4F6F5);
      final card = dark ? const Color(0xFF17221F) : AppColors.textOnDark;
      final line = dark ? const Color(0xFF33433E) : const Color(0xFFD5DDDA);
      return Container(
        color: bg,
        child: Column(children: [
          Container(height: 16, decoration: const BoxDecoration(gradient: AppColors.brandGradient)),
          Padding(
            padding: const EdgeInsets.all(6),
            child: Container(
              padding: const EdgeInsets.all(5),
              decoration: BoxDecoration(color: card, borderRadius: BorderRadius.circular(6)),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Container(height: 4, width: 28, color: line),
                const SizedBox(height: 3),
                Container(height: 4, width: 18, color: line),
              ]),
            ),
          ),
        ]),
      );
    }

    return GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 200),
        padding: const EdgeInsets.all(6),
        decoration: BoxDecoration(
          color: AppColors.tileBg,
          borderRadius: BorderRadius.circular(18),
          border: Border.all(color: selected ? AppColors.tealLight : AppColors.divider, width: selected ? 2 : 1),
        ),
        child: Column(children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(12),
            child: SizedBox(
              height: 62,
              child: v == AppThemeChoice.system
                  ? Row(children: [Expanded(child: mini(false)), Expanded(child: mini(true))])
                  : mini(v == AppThemeChoice.dark),
            ),
          ),
          const SizedBox(height: 8),
          Row(mainAxisAlignment: MainAxisAlignment.center, children: [
            Icon(selected ? Icons.check_circle_rounded : Icons.circle_outlined,
                size: 15, color: selected ? AppColors.tealLight : AppColors.textMuted),
            const SizedBox(width: 5),
            // owner (17 Oct): fits any width / text size — shrinks instead of overflowing
            Flexible(
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(ThemeController.label(v),
                    maxLines: 1,
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w700,
                      color: selected ? AppColors.textPrimary : AppColors.textSecondary,
                    )),
              ),
            ),
          ]),
          const SizedBox(height: 2),
        ]),
      ),
    );
  }

  String? _pillText(PermissionStatus? s) {
    if (s == null) return null;
    if (s.isGranted) return 'Allowed';
    if (s.isLimited) return 'Limited';
    return 'Fix';
  }

  // ── Pieces ─────────────────────────────────────────────────────────────

  Widget _section(String title, IconData icon, List<Widget> children) {
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 14, 14, 12),
      decoration: BoxDecoration(
        color: AppColors.cardBg,
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: AppColors.divider),
        boxShadow: AppColors.cardShadow,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(children: [
            Container(
              width: 30,
              height: 30,
              decoration: BoxDecoration(gradient: AppColors.primaryButtonGradient, borderRadius: BorderRadius.circular(10)),
              child: Icon(icon, size: 16, color: AppColors.textOnDark),
            ),
            const SizedBox(width: 10),
            Text(title,
                style: TextStyle(fontSize: 15, fontWeight: FontWeight.w800, letterSpacing: -0.2, color: AppColors.textPrimary)),
          ]),
          const SizedBox(height: 12),
          ...children,
        ],
      ),
    );
  }

  Widget _label(String t) => Text(t.toUpperCase(),
      style: TextStyle(fontSize: 10.5, fontWeight: FontWeight.w800, letterSpacing: 1.0, color: AppColors.textSecondary));

  Widget _segmented<T>({
    required List<T> values,
    required T selected,
    required IconData Function(T) icon,
    required String Function(T) label,
    required ValueChanged<T> onTap,
  }) {
    return Container(
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: AppColors.neutralBg,
        borderRadius: BorderRadius.circular(999),
      ),
      child: Row(children: [
        for (final v in values)
          Expanded(
            child: GestureDetector(
              onTap: () => onTap(v),
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 200),
                height: 40,
                decoration: BoxDecoration(
                  gradient: v == selected ? AppColors.primaryButtonGradient : null,
                  borderRadius: BorderRadius.circular(999),
                ),
                child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                  Icon(icon(v), size: 16, color: v == selected ? AppColors.textOnDark : AppColors.textSecondary),
                  const SizedBox(width: 6),
                  Flexible(
                    child: Text(label(v),
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w700,
                          color: v == selected ? AppColors.textOnDark : AppColors.textSecondary,
                        )),
                  ),
                ]),
              ),
            ),
          ),
      ]),
    );
  }

  Widget _switchTile({
    required IconData icon,
    required String title,
    required String status,
    required bool value,
    required ValueChanged<bool> onChanged,
  }) {
    return MergeSemantics(
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Row(children: [
          Container(
            width: 38,
            height: 38,
            decoration: BoxDecoration(color: AppColors.tealSurface, borderRadius: BorderRadius.circular(12)),
            child: Icon(icon, size: 19, color: AppColors.tealLight),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(title, style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700, color: AppColors.textPrimary)),
              const SizedBox(height: 2),
              Text(status, style: TextStyle(fontSize: 11.5, height: 1.3, color: AppColors.textSecondary)),
            ]),
          ),
          // v10.10 (run 1, G11): white thumb on the teal track when ON (activeColor painted the thumb
          // teal too, so ON looked like a solid green pill)
          Switch(
            value: value,
            onChanged: onChanged,
            activeTrackColor: AppColors.tealLight,
            thumbColor: const WidgetStatePropertyAll(AppColors.textOnDark),
          ),
        ]),
      ),
    );
  }

  Widget _tile({
    required IconData icon,
    required String title,
    required String status,
    bool? good,
    String? pill,
    bool busy = false,
    VoidCallback? onTap,
  }) {
    final Color tint = good == null ? AppColors.tealSurface : (good ? AppColors.successBg : AppColors.errorBg);
    final Color fg = good == null ? AppColors.tealLight : (good ? AppColors.success : AppColors.error);
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(14),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 9),
        child: Row(children: [
          Container(
            width: 38,
            height: 38,
            decoration: BoxDecoration(color: tint, borderRadius: BorderRadius.circular(12)),
            child: busy
                ? Padding(padding: const EdgeInsets.all(10), child: CircularProgressIndicator(strokeWidth: 2, color: fg))
                : Icon(icon, size: 19, color: fg),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(title, style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700, color: AppColors.textPrimary)),
              const SizedBox(height: 2),
              Text(status,
                  style: TextStyle(fontSize: 11.5, height: 1.3, color: AppColors.textSecondary)),
            ]),
          ),
          if (pill != null) ...[
            const SizedBox(width: 8),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
              decoration: BoxDecoration(
                color: (good ?? false) ? AppColors.successBg : AppColors.errorBg,
                borderRadius: BorderRadius.circular(999),
              ),
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                Container(
                  width: 6,
                  height: 6,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: (good ?? false) ? AppColors.success : AppColors.error,
                  ),
                ),
                const SizedBox(width: 5),
                Text(pill,
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w800,
                      color: (good ?? false) ? AppColors.success : AppColors.error,
                    )),
              ]),
            ),
          ],
          const SizedBox(width: 4),
          Icon(Icons.chevron_right_rounded, size: 20, color: AppColors.textMuted),
        ]),
      ),
    );
  }

  Widget _info(String k, String v) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 10),
        child: Row(children: [
          Expanded(child: Text(k, style: TextStyle(fontSize: 13, color: AppColors.textSecondary))),
          Text(v, style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700, color: AppColors.textPrimary)),
        ]),
      );

  Widget _divider() => Padding(
        padding: const EdgeInsets.only(left: 50),
        child: Container(height: 1, color: AppColors.divider),
      );
}

/// Run 1 (S11): the result line of Settings > Sync now (pure, tested).
class SettingsSync {
  SettingsSync._();

  static int waiting(List<SyncStream> streams) => streams.fold<int>(0, (a, s) => a + s.waiting);

  static String result({required int before, required int after, required int refused}) {
    final sent = before > after ? before - after : 0;
    final sentText = sent == 0 ? '' : 'Sent $sent record${sent == 1 ? '' : 's'}. ';
    if (after == 0 && refused == 0) return '${sentText}Everything is on the server.';
    if (after == 0) {
      return '${sentText}Nothing is waiting. $refused record${refused == 1 ? ' was' : 's were'} not accepted — see Sync details.';
    }
    return '$sentText$after record${after == 1 ? ' is' : 's are'} still waiting — see Sync details.';
  }
}
