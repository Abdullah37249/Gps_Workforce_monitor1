// owner (20 Oct): Settings > Send diagnostics — what is still unsent on this phone, in plain
// words, with "Copy summary" for support. No personal data (see WfDiagnostics).
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../AppColors.dart';
import '../Services/wf_diagnostics.dart';
import '../Services/wf_outbox.dart';
import '../ui/app_toast.dart';
import '../ui/app_ui.dart';

class DiagnosticsScreen extends StatefulWidget {
  const DiagnosticsScreen({super.key});

  @override
  State<DiagnosticsScreen> createState() => _DiagnosticsScreenState();
}

class _DiagnosticsScreenState extends State<DiagnosticsScreen> {
  DiagReport? _r;
  bool _sending = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final r = await WfDiagnostics.collect();
    if (mounted) setState(() => _r = r);
  }

  Future<void> _sendNow() async {
    setState(() => _sending = true);
    try { await WfOutbox.syncAll(); } catch (_) {}   // owner: never show raw errors
    await _load();
    // then the summary itself to Work-Force (POST /device/diagnostics); quiet when not possible
    final sent = await WfDiagnostics.upload(_r);
    if (!mounted) return;
    setState(() => _sending = false);
    AppToast.show(WfDiagnostics.sendText(sent),
        tone: sent == DiagSendResult.sent ? ToastTone.success : ToastTone.info);
  }

  Future<void> _copy() async {
    final r = _r;
    if (r == null) return;
    await Clipboard.setData(ClipboardData(text: WfDiagnostics.toText(r, DateTime.now())));
    AppToast.show('Summary copied. Paste it in a message to your manager or support.', tone: ToastTone.success);
  }

  @override
  Widget build(BuildContext context) {
    final r = _r;
    final now = DateTime.now();
    final ok = r != null && r.unsent == 0;
    return BannerScaffold(
      banner: const AppBanner(
        eyebrow: 'Support',
        title: 'Diagnostics',
        subtitle: 'What is still on this phone',
        leading: BannerBackButton(),
      ),
      onRefresh: _load,
      children: [
        if (r == null)
          const Padding(padding: EdgeInsets.all(32), child: Center(child: CircularProgressIndicator()))
        else ...[
          AppCard(
            color: ok ? AppColors.successBg : AppColors.warningBg,
            child: Row(children: [
              Icon(ok ? Icons.cloud_done_rounded : Icons.cloud_sync_rounded,
                  color: ok ? AppColors.success : AppColors.warning),
              const SizedBox(width: 10),
              Expanded(child: Text(WfDiagnostics.headline(r, now),
                  style: TextStyle(fontWeight: FontWeight.w800, color: ok ? AppColors.success : AppColors.warning))),
            ]),
          ),
          const SizedBox(height: 12),
          AppCard(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('Waiting to send', style: AppUi.title.copyWith(fontSize: 15, fontWeight: FontWeight.w800)),
              const SizedBox(height: 4),
              if (r.waiting.isEmpty)
                Text('Nothing is waiting.', style: TextStyle(fontSize: 12.5, color: AppColors.success)),
              for (final s in r.waiting)
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Text(WfDiagnostics.streamLine(s, now),
                      style: TextStyle(fontSize: 12.5, height: 1.4, color: AppColors.textPrimary)),
                ),
              if (r.refused > 0)
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Text('Not accepted by the server: ${r.refused}'
                      '${r.damaged > 0 ? ' (${r.damaged} damaged on the phone)' : ''}',
                      style: TextStyle(fontSize: 12.5, height: 1.4, color: AppColors.textSecondary)),
                ),
            ]),
          ),
          const SizedBox(height: 12),
          AppCard(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('This phone', style: AppUi.title.copyWith(fontSize: 15, fontWeight: FontWeight.w800)),
              _line('App version', '${r.version}${r.build.isEmpty ? '' : ' (${r.build})'}'),
              _line('Last sync', r.lastSync == null ? 'Not yet' : WfDiagnostics.ago(r.lastSync!, now)),
              _line('Battery', WfDiagnostics.batteryText(r)),
            ]),
          ),
          const SizedBox(height: 14),
          AppButton(
            label: _sending ? 'Sending…' : 'Send now',
            icon: Icons.sync_rounded,
            height: 48,
            onPressed: _sending ? null : _sendNow,
          ),
          const SizedBox(height: 8),
          AppButton(
            label: 'Copy summary',
            icon: Icons.copy_rounded,
            kind: AppButtonKind.secondary,
            height: 48,
            onPressed: _copy,
          ),
          const SizedBox(height: 8),
          Text('The summary has counts and times only — no locations, photos or passwords.',
              style: TextStyle(fontSize: 11.5, color: AppColors.textMuted)),
        ],
      ],
    );
  }

  // label above value, so long values wrap at 320 dp / large text
  Widget _line(String k, String v) => Padding(
        padding: const EdgeInsets.only(top: 6),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(k, style: TextStyle(fontSize: 11.5, color: AppColors.textSecondary)),
          Text(v, style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: AppColors.textPrimary)),
        ]),
      );
}
