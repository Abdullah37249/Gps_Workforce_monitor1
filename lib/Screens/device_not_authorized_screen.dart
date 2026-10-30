// ═══════════════════════════════════════════════════════════════════════════
// device_not_authorized_screen.dart — sign-in refused for this phone (v7)
//
// The server authorizes phones per employee (owner 2026-09-30): the first phone
// is authorized by itself; another phone is refused (DEVICE_NOT_AUTHORIZED)
// until the Tenant Admin authorizes it on the employee's App tab in the portal,
// or stays refused when the admin rejected it (DEVICE_REJECTED). The same
// phone always signs in again (after a sign-out or a reinstall).
// ═══════════════════════════════════════════════════════════════════════════
import 'dart:io' show Platform;
import 'dart:async';

import 'package:GPS_Workforce_Monitor/ui/app_date_fmt.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../AppColors.dart';
import '../Services/device_info_service.dart';
import '../ui/app_ui.dart';

class DeviceNotAuthorizedScreen extends StatefulWidget {
  final String message;
  final bool rejected;
  /// 28 Oct (Work-Force §5): signs in again; true = approved. Null = no re-check (rejected).
  final Future<bool> Function()? recheck;
  const DeviceNotAuthorizedScreen({super.key, required this.message, this.rejected = false, this.recheck});

  /// Re-checked once a minute while open, for at most 30 minutes, and on every return to the app.
  static const Duration every = Duration(minutes: 1);
  static const int maxChecks = 30;

  @override
  State<DeviceNotAuthorizedScreen> createState() => _DeviceNotAuthorizedScreenState();
}

class _DeviceNotAuthorizedScreenState extends State<DeviceNotAuthorizedScreen> {
  Map<String, dynamic>? _id;
  Timer? _timer;
  AppLifecycleListener? _life;
  int _checks = 0;
  bool _checking = false;
  DateTime? _lastCheck;

  @override
  void initState() {
    super.initState();
    DeviceInfoService.identity().then((v) { if (mounted) setState(() => _id = v); });
    if (widget.recheck != null) {
      _timer = Timer.periodic(DeviceNotAuthorizedScreen.every, (_) => _check());
      _life = AppLifecycleListener(onResume: _check);
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    _life?.dispose();
    super.dispose();
  }

  Future<void> _check() async {
    final f = widget.recheck;
    if (f == null || _checking || !mounted) return;
    if (_checks >= DeviceNotAuthorizedScreen.maxChecks) {
      _timer?.cancel();
      return;
    }
    _checks++;
    setState(() => _checking = true);
    var ok = false;
    try { ok = await f(); } catch (_) {}
    if (!mounted) return;
    setState(() {
      _checking = false;
      _lastCheck = DateTime.now();
    });
    if (ok) Navigator.of(context).pop(true);   // approved: the sign-in screen finishes signing in
  }

  @override
  Widget build(BuildContext context) {
    final id = _id;
    final phone = id == null ? '…' : '${id['manufacturer'] ?? id['brand'] ?? ''} ${id['model'] ?? ''}'.trim();
    return BannerScaffold(
      banner: AppBanner(
        eyebrow: 'Sign-in',
        title: widget.rejected ? 'Phone not allowed' : 'Phone not authorized',
        subtitle: widget.rejected ? 'Use your authorized phone' : 'Ask your administrator to authorize this phone',
        leading: const BannerBackButton(),
      ),
      bottomBar: AppBottomBar(child: widget.recheck == null
          ? AppButton(label: 'Back to sign-in', icon: Icons.login_rounded, onPressed: () => Navigator.pop(context))
          : Row(children: [
              Expanded(child: AppButton(label: 'Back', kind: AppButtonKind.secondary, onPressed: () => Navigator.pop(context))),
              const SizedBox(width: 12),
              Expanded(child: AppButton(label: 'Check now', icon: Icons.refresh_rounded, loading: _checking,
                  onPressed: _checking ? null : () { _checks = 0; _check(); })),
            ])),
      children: [
        AppInfoBanner(icon: widget.rejected ? Icons.block_rounded : Icons.phonelink_lock_rounded, message: widget.message,
            tone: widget.rejected ? InfoTone.danger : InfoTone.warning),
        if (widget.recheck != null)
          AppInfoBanner(
            icon: Icons.hourglass_top_rounded,
            message: _checks >= DeviceNotAuthorizedScreen.maxChecks
                ? 'Not authorized yet. Tap Check now once your administrator has authorized this phone.'
                : 'Waiting for your administrator. This screen checks again every minute and signs you in by itself once the phone is authorized.'
                    '${_lastCheck == null ? '' : ' Last checked ${AppDateFmt.time(_lastCheck!)}.'}',
          ),
        AppCard(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('What to do', style: AppUi.title),
            const SizedBox(height: 8),
            Text(
              widget.rejected
                  ? 'Your administrator rejected this phone for your account. Sign in on your authorized phone, or ask your administrator to allow this one.'
                  : 'Your account can be used only on the phones your company authorized. Your administrator has already been told that you tried this phone: '
                      'once they authorize it (HR & Payroll → Employee → App tab), you are signed in here.',
              style: AppUi.body.copyWith(height: 1.4),
            ),
          ]),
        ),
        AppCard(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('This phone', style: AppUi.title),
            const SizedBox(height: 8),
            _row('Phone', phone.isEmpty ? 'Unknown' : phone),
            // iPhone test (30 Oct): an iPhone showed "Android … (SDK –)"
            Platform.isIOS
                ? _row('iOS', id == null ? '…' : 'iOS ${id['osVersion'] ?? ''}')
                : _row('Android', id == null ? '…' : 'Android ${id['osVersion'] ?? ''} (SDK ${id['sdkInt'] ?? '–'})'),
            _row('Device ID', '${id?['deviceId'] ?? 'not available'}', copy: true),
          ]),
        ),
      ],
    );
  }

  Widget _row(String label, String value, {bool copy = false}) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 5),
        child: Row(children: [
          SizedBox(width: 90, child: Text(label, style: AppUi.caption)),
          Expanded(child: SelectableText(value, style: AppUi.mono.copyWith(fontSize: 13))),
          if (copy)
            IconButton(
              tooltip: 'Copy',
              icon: Icon(Icons.copy_rounded, size: 18, color: AppColors.tealLight),
              onPressed: () => Clipboard.setData(ClipboardData(text: value)),
            ),
        ]),
      );
}
