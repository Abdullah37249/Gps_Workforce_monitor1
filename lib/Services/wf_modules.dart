// ═════════════════════════════════════════════════════════════════════════════
// WfModules — module switches from /config.features (v8.1, owner 2026-09-30:
// "hide until built"). v10.8: CRM is built (Screens/Crm, D-104) and opens when
// features.crm is on; Shops (replaced by Field Operations) and TimeKeeper (wagers)
// are still not built on our server.
//
//   • Shown ONLY when /config.features.shops / .crm / .timekeeper is true.
//     Nothing else (old company flags, the old employee "timekeeper" column)
//     switches them on any more.
//   • TimeKeeper has no server yet: even when its flag is true the
//     screens show "This module is not enabled for your company yet" and make
//     no network call. Their old URLs point at [noServer], a scheme the HTTP
//     client refuses on the phone, so nothing can leave the phone for them.
// ═════════════════════════════════════════════════════════════════════════════
import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../AppColors.dart';
import '../ViewModels/login_view_model.dart';
import '../constants.dart';
import '../ui/app_ui.dart';

class WfModules {
  WfModules._();

  static const String shops = 'shops';
  static const String crm = 'crm';
  static const String timekeeper = 'timekeeper';

  /// Old next-phase base. Not a host: `http` refuses this scheme locally.
  static const String noServer = 'module-not-enabled://this-app-version';

  /// Called whenever /config is read (WfConfig.applyToLegacyPrefs).
  static Future<void> apply(Map features) async {
    final prefs = await SharedPreferences.getInstance();
    final crmOn = features[crm] == true, shopsOn = features[shops] == true, tkOn = features[timekeeper] == true;
    await prefs.setBool('is_crm_enabled', crmOn);
    await prefs.setBool('is_shop_visit_enabled', shopsOn);
    await prefs.setBool(prefIsTimekeeper, tkOn);
    if (Get.isRegistered<LoginViewModel>()) {
      final vm = Get.find<LoginViewModel>();
      vm.isCrmEnabled.value = crmOn;
      vm.isShopVisitEnabled.value = shopsOn;
      vm.isTimekeeper.value = tkOn;
    }
  }
}

/// What every hidden module screen shows (also if one is reached some other way).
class ModuleNotEnabledScreen extends StatelessWidget {
  final String title;
  const ModuleNotEnabledScreen({super.key, required this.title});

  @override
  Widget build(BuildContext context) {
    return BannerScaffold(
      banner: AppBanner(eyebrow: 'Module', title: title, leading: Navigator.of(context).canPop() ? const BannerBackButton() : null),
      children: [
        const AppEmptyState(
          icon: Icons.lock_outline_rounded,
          title: 'Not enabled yet',
          message: 'This module is not enabled for your company yet.',
        ),
        const SizedBox(height: 4),
        Text('Your company administrator will let you know when it is available.', textAlign: TextAlign.center, style: TextStyle(color: AppColors.textMuted)),
      ],
    );
  }
}
