// v10.10 (spec X2): "Keep the app running" — brand-specific steps so the phone does not stop
// tracking. Brands that need nothing show nothing. "I've done this" stores
// `wf_keep_running_confirmed` (sent later in the health report).
import 'dart:io';

import 'package:android_intent_plus/android_intent.dart';
import 'package:device_info_plus/device_info_plus.dart';
import 'package:flutter/material.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../AppColors.dart';
import 'app_ui.dart';

const String prefKeepRunningConfirmed = 'wf_keep_running_confirmed';

class KeepRunningStep {
  final String en;
  final String ur;
  const KeepRunningStep(this.en, this.ur);
}

class KeepRunningGuide {
  KeepRunningGuide._();

  /// Brand label + steps for [manufacturer]/[brand], or null when nothing is needed.
  static (String, List<KeepRunningStep>)? stepsFor(String manufacturer, String brand) {
    final m = '${manufacturer.toLowerCase()} ${brand.toLowerCase()}';
    bool has(List<String> k) => k.any(m.contains);
    if (has(['xiaomi', 'redmi', 'poco'])) {
      return ('Xiaomi / Redmi / Poco', const [
        KeepRunningStep('Open settings → Autostart → turn ON.', 'سیٹنگز کھولیں ← آٹو اسٹارٹ ← آن کریں۔'),
        KeepRunningStep('Battery saver → choose "No restrictions".', 'بیٹری سیور ← "کوئی پابندی نہیں" منتخب کریں۔'),
        KeepRunningStep('In Recent apps, pull the app down and tap the lock.', 'حالیہ ایپس میں ایپ کو نیچے کھینچ کر لاک کریں۔'),
      ]);
    }
    if (has(['oppo', 'realme', 'oneplus'])) {
      return ('Oppo / Realme', const [
        KeepRunningStep('Open settings → Battery usage → allow background activity.', 'سیٹنگز کھولیں ← بیٹری استعمال ← بیک گراؤنڈ سرگرمی کی اجازت دیں۔'),
        KeepRunningStep('Turn ON "Allow auto launch".', '"آٹو لانچ کی اجازت" آن کریں۔'),
        KeepRunningStep('In Recent apps, tap the menu on the app and choose Lock.', 'حالیہ ایپس میں ایپ کے مینو سے لاک منتخب کریں۔'),
      ]);
    }
    if (has(['vivo', 'iqoo'])) {
      return ('Vivo / iQOO', const [
        KeepRunningStep('Open settings → Battery → allow high background power use.', 'سیٹنگز کھولیں ← بیٹری ← بیک گراؤنڈ میں زیادہ بجلی کی اجازت دیں۔'),
        KeepRunningStep('i Manager → App manager → Autostart → turn ON.', 'آئی مینیجر ← ایپ مینیجر ← آٹو اسٹارٹ ← آن کریں۔'),
        KeepRunningStep('In Recent apps, pull the app down to lock it.', 'حالیہ ایپس میں ایپ کو نیچے کھینچ کر لاک کریں۔'),
      ]);
    }
    if (has(['infinix', 'tecno', 'itel', 'transsion'])) {
      return ('Infinix / Tecno / itel', const [
        KeepRunningStep('Open settings → Battery → turn OFF power saving for this app.', 'سیٹنگز کھولیں ← بیٹری ← اس ایپ کے لیے پاور سیونگ بند کریں۔'),
        KeepRunningStep('Phone Master → Auto-start management → allow this app.', 'فون ماسٹر ← آٹو اسٹارٹ مینجمنٹ ← اس ایپ کی اجازت دیں۔'),
        KeepRunningStep('In Recent apps, lock the app.', 'حالیہ ایپس میں ایپ کو لاک کریں۔'),
      ]);
    }
    if (has(['samsung'])) {
      return ('Samsung', const [
        KeepRunningStep('Open settings → Battery → choose "Unrestricted".', 'سیٹنگز کھولیں ← بیٹری ← "غیر محدود" منتخب کریں۔'),
        KeepRunningStep('Device care → Battery → Background limits: remove this app from "Sleeping apps".', 'ڈیوائس کیئر ← بیٹری ← بیک گراؤنڈ حدود: "سوئی ہوئی ایپس" سے یہ ایپ نکال دیں۔'),
      ]);
    }
    return null;
  }

  /// v10.10 (run 1, G8): Android 12+ "Pause app activity if unused" also stops the app (every brand).
  static const KeepRunningStep pauseIfUnused = KeepRunningStep(
    'Settings → Apps → this app: turn OFF "Pause app activity if unused" (or "Remove permissions if app is unused").',
    'سیٹنگز ← ایپس ← یہ ایپ: "استعمال نہ ہونے پر ایپ کی سرگرمی روکیں" بند کریں۔',
  );

  /// v10.10 (run 1, G8): the brand's own auto-start screens (package, activity), most likely first;
  /// empty = none known. Each is tried in turn (it is checked first, so a screen this model does
  /// not have is skipped), then the plain App info page. Every package here is listed under
  /// `<queries>` in AndroidManifest.xml — without that Android 11+ hides it and the check fails.
  static List<(String, String)> autoStartScreens(String manufacturer, String brand) {
    final m = '${manufacturer.toLowerCase()} ${brand.toLowerCase()}';
    bool has(List<String> k) => k.any(m.contains);
    if (has(['infinix', 'tecno', 'itel', 'transsion'])) {
      return const [
        ('com.transsion.phonemaster', 'com.cyin.himgr.autostart.AutoStartActivity'),
      ];
    }
    if (has(['xiaomi', 'redmi', 'poco'])) {
      return const [
        ('com.miui.securitycenter', 'com.miui.permcenter.autostart.AutoStartManagementActivity'),
      ];
    }
    if (has(['oppo', 'realme', 'oneplus'])) {
      return const [
        ('com.coloros.safecenter', 'com.coloros.safecenter.permission.startup.StartupAppListActivity'),
        ('com.coloros.safecenter', 'com.coloros.safecenter.startupapp.StartupAppListActivity'),
        ('com.oplus.safecenter', 'com.oplus.safecenter.permission.startup.StartupAppListActivity'),
        ('com.oppo.safe', 'com.oppo.safe.permission.startup.StartupAppListActivity'),
        ('com.oneplus.security', 'com.oneplus.security.chainlaunch.view.ChainLaunchAppListActivity'),
      ];
    }
    if (has(['vivo', 'iqoo'])) {
      return const [
        ('com.iqoo.secure', 'com.iqoo.secure.ui.phoneoptimize.AddWhiteListActivity'),
        ('com.iqoo.secure', 'com.iqoo.secure.ui.phoneoptimize.BgStartUpManager'),
        ('com.vivo.permissionmanager', 'com.vivo.permissionmanager.activity.BgStartUpManagerActivity'),
      ];
    }
    return const [];
  }

  /// The first of [autoStartScreens], or null.
  static (String, String)? autoStartScreen(String manufacturer, String brand) {
    final l = autoStartScreens(manufacturer, brand);
    return l.isEmpty ? null : l.first;
  }
}

class KeepRunningSection extends StatefulWidget {
  const KeepRunningSection({super.key});

  @override
  State<KeepRunningSection> createState() => _KeepRunningSectionState();
}

class _KeepRunningSectionState extends State<KeepRunningSection> {
  (String, List<KeepRunningStep>)? _guide;
  List<(String, String)> _autoStart = const [];
  int _sdk = 0;
  bool _confirmed = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    if (!Platform.isAndroid) return;
    try {
      final info = await DeviceInfoPlugin().androidInfo;
      final prefs = await SharedPreferences.getInstance();
      if (!mounted) return;
      setState(() {
        _guide = KeepRunningGuide.stepsFor(info.manufacturer, info.brand);
        _autoStart = KeepRunningGuide.autoStartScreens(info.manufacturer, info.brand);
        _sdk = info.version.sdkInt;
        _confirmed = prefs.getBool(prefKeepRunningConfirmed) ?? false;
      });
    } catch (_) {}
  }

  /// The brand's auto-start screen when this phone has it, otherwise App info.
  Future<void> _openSettings() async {
    for (final a in _autoStart) {
      try {
        final intent = AndroidIntent(componentName: a.$2, package: a.$1);
        if (await intent.canResolveActivity() == true) {
          await intent.launch();
          return;
        }
      } catch (_) {/* not on this model (or not opened to other apps): the next one */}
    }
    await openAppSettings();
  }

  Future<void> _confirm() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(prefKeepRunningConfirmed, true);
    if (mounted) setState(() => _confirmed = true);
  }

  List<KeepRunningStep> _steps((String, List<KeepRunningStep>) g) =>
      [...g.$2, if (_sdk >= 31) KeepRunningGuide.pauseIfUnused];

  @override
  Widget build(BuildContext context) {
    final g = _guide;
    if (g == null) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: AppCard(
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Row(children: [
            Icon(Icons.bolt_rounded, size: 20, color: AppColors.tealLight),
            const SizedBox(width: 8),
            Expanded(child: Text('Keep the app running', style: AppUi.title.copyWith(fontSize: 15, fontWeight: FontWeight.w800))),
            if (_confirmed) const StatusChip(label: 'Done', tone: ChipTone.success),
          ]),
          const SizedBox(height: 2),
          Align(
            alignment: Alignment.centerRight,
            child: Text('ایپ کو چلتا رکھیں', textDirection: TextDirection.rtl,
                style: TextStyle(fontSize: 12.5, color: AppColors.textSecondary)),
          ),
          const SizedBox(height: 6),
          Text('Your ${g.$1} phone may stop tracking in the background. Please do these steps:',
              style: TextStyle(fontSize: 12.5, height: 1.4, color: AppColors.textSecondary)),
          for (var i = 0; i < _steps(g).length; i++)
            Padding(
              padding: const EdgeInsets.only(top: 10),
              child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('${i + 1}.', style: TextStyle(fontWeight: FontWeight.w800, color: AppColors.tealLight)),
                const SizedBox(width: 8),
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                    Text(_steps(g)[i].en, style: TextStyle(fontSize: 13, height: 1.35, color: AppColors.textPrimary)),
                    Text(_steps(g)[i].ur, textDirection: TextDirection.rtl,
                        style: TextStyle(fontSize: 12.5, height: 1.5, color: AppColors.textSecondary)),
                  ]),
                ),
              ]),
            ),
          const SizedBox(height: 14),
          // v10.10 (run 1, G8): one button per line — side by side "Open settings" was cut to
          // "Open setti…" even at the default text size
          AppButton(
            label: 'Open settings',
            icon: Icons.open_in_new_rounded,
            kind: AppButtonKind.secondary,
            height: 46,
            onPressed: _openSettings,
          ),
          const SizedBox(height: 8),
          AppButton(
            label: _confirmed ? 'Done' : "I've done this",
            icon: Icons.check_rounded,
            height: 46,
            onPressed: _confirmed ? null : _confirm,
          ),
        ]),
      ),
    );
  }
}
