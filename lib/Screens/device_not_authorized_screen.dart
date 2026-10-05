// ═══════════════════════════════════════════════════════════════════════════
// device_not_authorized_screen.dart — sign-in refused for this phone (v7)
//
// The server authorizes phones per employee (owner 2026-09-30): the first phone
// is authorized by itself; another phone is refused (DEVICE_NOT_AUTHORIZED)
// until the Tenant Admin authorizes it on the employee's App tab in the portal,
// or stays refused when the admin rejected it (DEVICE_REJECTED). The same
// phone always signs in again (after a sign-out or a reinstall).
// ═══════════════════════════════════════════════════════════════════════════
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../AppColors.dart';
import '../Services/device_info_service.dart';
import '../ui/app_ui.dart';

class DeviceNotAuthorizedScreen extends StatefulWidget {
  final String message;
  final bool rejected;
  const DeviceNotAuthorizedScreen({super.key, required this.message, this.rejected = false});

  @override
  State<DeviceNotAuthorizedScreen> createState() => _DeviceNotAuthorizedScreenState();
}

class _DeviceNotAuthorizedScreenState extends State<DeviceNotAuthorizedScreen> {
  Map<String, dynamic>? _id;

  @override
  void initState() {
    super.initState();
    DeviceInfoService.identity().then((v) { if (mounted) setState(() => _id = v); });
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
      bottomBar: AppBottomBar(child: AppButton(label: 'Back to sign-in', icon: Icons.login_rounded, onPressed: () => Navigator.pop(context))),
      children: [
        AppInfoBanner(icon: widget.rejected ? Icons.block_rounded : Icons.phonelink_lock_rounded, message: widget.message,
            tone: widget.rejected ? InfoTone.danger : InfoTone.warning),
        AppCard(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('What to do', style: AppUi.title),
            const SizedBox(height: 8),
            Text(
              widget.rejected
                  ? 'Your administrator rejected this phone for your account. Sign in on your authorized phone, or ask your administrator to allow this one.'
                  : 'Your account can be used only on the phones your company authorized. Your administrator has already been told that you tried this phone: '
                      'once they authorize it (HR & Payroll → Employee → App tab), come back and sign in again.',
              style: AppUi.body.copyWith(height: 1.4),
            ),
          ]),
        ),
        AppCard(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('This phone', style: AppUi.title),
            const SizedBox(height: 8),
            _row('Phone', phone.isEmpty ? 'Unknown' : phone),
            _row('Android', id == null ? '…' : 'Android ${id['osVersion'] ?? ''} (SDK ${id['sdkInt'] ?? '–'})'),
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
