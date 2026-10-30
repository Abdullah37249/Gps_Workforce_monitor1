// Work-Force (28 Oct, §11): /config.update — "please update by …" on Home until requiredBy.
// After requiredBy the server answers 426 and the blocking update screen takes over.
import 'package:GPS_Workforce_Monitor/ui/app_date_fmt.dart';
import 'package:flutter/material.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:url_launcher/url_launcher.dart';

import '../Services/update_check_service.dart';
import '../Services/wf_api.dart';
import '../Services/wf_refresh.dart';
import 'app_ui.dart';

class UpdateNoticeBanner extends StatefulWidget {
  const UpdateNoticeBanner({super.key});
  @override
  State<UpdateNoticeBanner> createState() => _UpdateNoticeBannerState();
}

class _UpdateNoticeBannerState extends State<UpdateNoticeBanner> with WfRefreshOnChange<UpdateNoticeBanner> {
  ({String message, DateTime? requiredBy})? _n;
  String? _maintenance;   // MOBILE_API §6: /config.maintenance (a notice; the app keeps working)

  @override
  Set<String> get refreshTopics => const {'config'};
  @override
  void onServerChange() => Future.delayed(const Duration(seconds: 3), _load);   // after /config is re-read

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    Map<String, dynamic>? cfg;
    int? build;
    try { cfg = await WfConfig.cached(); } catch (_) {}
    try { build = int.tryParse((await PackageInfo.fromPlatform()).buildNumber); } catch (_) {}
    final n = WfAppVersion.notice(cfg, DateTime.now(), currentBuild: build);
    final m = WfAppVersion.maintenance(cfg, DateTime.now());
    if (mounted) setState(() { _n = n; _maintenance = m; });
  }

  @override
  Widget build(BuildContext context) {
    final n = _n;
    final m = _maintenance;
    final notice = m == null
        ? null
        : Padding(padding: const EdgeInsets.only(bottom: 12), child: AppInfoBanner(icon: Icons.construction_rounded, message: m));
    if (n == null) return notice ?? const SizedBox.shrink();
    final by = n.requiredBy == null ? '' : ' Update by ${AppDateFmt.dateTime(n.requiredBy!)}.';
    final update = Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: AppInfoBanner(
        icon: Icons.system_update_alt_rounded,
        tone: InfoTone.warning,
        message: '${n.message}$by',
        actionLabel: 'Update',
        onAction: () async {
          try {
            final uri = Uri.parse(UpdateCheckService.playStoreUrlOr(await WfAppVersion.storeUrl()));
            await launchUrl(uri, mode: LaunchMode.externalApplication);
          } catch (_) {}
        },
      ),
    );
    return notice == null ? update : Column(mainAxisSize: MainAxisSize.min, children: [notice, update]);
  }
}
