// ═════════════════════════════════════════════════════════════════════════════
// WfModules — module switches from /config.features (v8.1, owner 2026-09-30:
// "hide until built"). v10.8: CRM is built (Screens/Crm, D-104) and opens when
// features.crm is on; Shops (replaced by Field Operations) and TimeKeeper (wagers)
// are still not built on our server.
//
//   • Shown ONLY when /config.features.shops / .crm / .timekeeper is true.
//     Nothing else (old company flags, the old employee "timekeeper" column)
//     switches them on any more.
//   • v10.10 (D-117): TimeKeeper is built on our server (MOBILE_API §27,
//     Screens/Timekeeper); features.timekeeper = the company has the module AND
//     this employee is a timekeeper today.
// ═════════════════════════════════════════════════════════════════════════════
import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../AppColors.dart';
import '../ViewModels/login_view_model.dart';
import '../constants.dart';
import 'wf_api.dart';
import '../ui/app_ui.dart';

class WfModules {
  WfModules._();

  static const String crm = 'crm';
  static const String timekeeper = 'timekeeper';

  /// Old next-phase base. Not a host: `http` refuses this scheme locally.
  static const String noServer = 'module-not-enabled://this-app-version';

  /// Called whenever /config is read (WfConfig.applyToLegacyPrefs).
  static Future<void> apply(Map features) async {
    final prefs = await SharedPreferences.getInstance();
    // Contract (15 Oct): features.shops is dead on the server — no shops switch any more.
    // Contract (15 Oct): ONE Timekeeper switch for the bottom bar and the side menu — the plan's
    // features.timekeeper AND not answered NOT_TIMEKEEPER since (wf_tk_off, WfTimekeeper).
    final crmOn = features[crm] == true;
    final tkOn = features[timekeeper] == true && !(prefs.getBool('wf_tk_off') ?? false);
    await prefs.remove('is_shop_visit_enabled');
    await prefs.setBool('is_crm_enabled', crmOn);
    await prefs.setBool(prefIsTimekeeper, tkOn);
    if (Get.isRegistered<LoginViewModel>()) {
      final vm = Get.find<LoginViewModel>();
      vm.isCrmEnabled.value = crmOn;
      vm.isTimekeeper.value = tkOn;
    }
  }

  /// Contract (15 Oct): re-applies the saved /config features (after the Timekeeper role changed).
  static Future<void> refresh() async => apply(await WfFeatures.all());

  /// The one CRM / Timekeeper switches (LoginViewModel, kept by [apply]) — bottom bar and side menu.
  static bool get crmOn => Get.isRegistered<LoginViewModel>() && Get.find<LoginViewModel>().isCrmEnabled.value;
  static bool get timekeeperOn => Get.isRegistered<LoginViewModel>() && Get.find<LoginViewModel>().isTimekeeper.value;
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
