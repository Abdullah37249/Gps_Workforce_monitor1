// MOBILE_API §30.4: first sign-in set-up — no clock-in until the server says the phone is ready.
import 'package:flutter/material.dart';
import 'package:permission_handler/permission_handler.dart';

import '../AppColors.dart';
import '../Services/wf_setup.dart';
import '../ui/app_ui.dart';

class SetupScreen extends StatefulWidget {
  const SetupScreen({super.key});

  /// Opens the screen; true when the phone is ready afterwards.
  static Future<bool> open(BuildContext context) async {
    await Navigator.of(context).push(MaterialPageRoute(builder: (_) => const SetupScreen()));
    return !await WfSetup.required();
  }

  @override
  State<SetupScreen> createState() => _SetupScreenState();
}

class _SetupScreenState extends State<SetupScreen> with WidgetsBindingObserver {
  SetupResult? _result;
  bool _checking = false;
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    WfSetup.last().then((r) { if (mounted && r != null) setState(() => _result = r); });
    _check();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  // back from the phone settings → check again ("whenever a check changes")
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _check();
  }

  Future<void> _check() async {
    if (_checking) return;
    setState(() { _checking = true; _failed = false; });
    final r = await WfSetup.check();
    if (!mounted) return;
    setState(() {
      _checking = false;
      _failed = r == null;
      if (r != null) _result = r;
    });
    if (r?.ready == true && mounted) Navigator.of(context).maybePop();
  }

  @override
  Widget build(BuildContext context) {
    final r = _result;
    return BannerScaffold(
      banner: const AppBanner(
        eyebrow: 'Set-up',
        title: 'Get ready to clock in',
        subtitle: 'The server checks this phone once after sign-in',
        leading: BannerBackButton(),
      ),
      onRefresh: _check,
      children: [
        AppCard(
          color: r?.ready == true ? AppColors.successBg : AppColors.warningBg,
          child: Row(children: [
            Icon(r?.ready == true ? Icons.verified_rounded : Icons.pending_actions_rounded,
                color: r?.ready == true ? AppColors.success : AppColors.warning),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                _checking
                    ? 'Checking with the server…'
                    : _failed
                        ? 'Could not reach the server. Connect to the internet and check again.'
                        : r == null
                            ? 'Not checked yet'
                            : r.ready
                                ? 'This phone is ready. You can clock in.'
                                : 'Fix the items below to clock in.',
                style: const TextStyle(fontWeight: FontWeight.w800),
              ),
            ),
          ]),
        ),
        if (r != null)
          for (final c in r.checks) ...[const SizedBox(height: 10), _checkCard(c)],
        const SizedBox(height: 16),
        Row(children: [
          Expanded(
            child: AppButton(
              label: 'Open phone settings',
              kind: AppButtonKind.secondary,
              height: 48,
              onPressed: () => openAppSettings(),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: AppButton(
              label: _checking ? 'Checking…' : 'Check again',
              height: 48,
              onPressed: _checking ? null : _check,
            ),
          ),
        ]),
      ],
    );
  }

  Widget _checkCard(SetupCheck c) {
    final tone = c.ok ? ChipTone.success : (c.required ? ChipTone.danger : ChipTone.warning);
    return AppCard(
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Icon(c.ok ? Icons.check_circle_rounded : Icons.error_outline_rounded,
              size: 20, color: c.ok ? AppColors.success : (c.required ? AppColors.error : AppColors.warning)),
          const SizedBox(width: 8),
          Expanded(child: Text(c.text, style: const TextStyle(fontWeight: FontWeight.w700))),
          StatusChip(label: c.ok ? 'OK' : (c.required ? 'Needed' : 'Advised'), tone: tone),
        ]),
        if (!c.ok && c.fix.isNotEmpty) ...[
          const SizedBox(height: 6),
          Text(c.fix, style: TextStyle(fontSize: 12.5, color: AppColors.textSecondary)),
        ],
      ]),
    );
  }
}
