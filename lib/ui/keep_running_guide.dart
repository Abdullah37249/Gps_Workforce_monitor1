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

  /// v10.10 (run 1, G8): the brand's own auto-start screen (package, activity), tried before the
  /// plain App info page; null = none known. Opening it can fail (another phone model): then App info.
  static (String, String)? autoStartScreen(String manufacturer, String brand) {
    final m = '${manufacturer.toLowerCase()} ${brand.toLowerCase()}';
    bool has(List<String> k) => k.any(m.contains);
    if (has(['infinix', 'tecno', 'itel', 'transsion'])) return ('com.transsion.phonemaster', 'com.cyin.himgr.autostart.AutoStartActivity');
    if (has(['xiaomi', 'redmi', 'poco'])) return ('com.miui.securitycenter', 'com.miui.permcenter.autostart.AutoStartManagementActivity');
    if (has(['oppo', 'realme', 'oneplus'])) return ('com.coloros.safecenter', 'com.coloros.safecenter.startupapp.StartupAppListActivity');
    if (has(['vivo', 'iqoo'])) return ('com.iqoo.secure', 'com.iqoo.secure.ui.phoneoptimize.AddWhiteListActivity');
    return null;
  }
}

class KeepRunningSection extends StatefulWidget {
  const KeepRunningSection({super.key});

  @override
  State<KeepRunningSection> createState() => _KeepRunningSectionState();
}

class _KeepRunningSectionState extends State<KeepRunningSection> {
  (String, List<KeepRunningStep>)? _guide;
  (String, String)? _autoStart;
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
        _autoStart = KeepRunningGuide.autoStartScreen(info.manufacturer, info.brand);
        _sdk = info.version.sdkInt;
        _confirmed = prefs.getBool(prefKeepRunningConfirmed) ?? false;
      });
    } catch (_) {}
  }

  /// The brand's auto-start screen when this phone has it, otherwise App info.
  Future<void> _openSettings() async {
    final a = _autoStart;
    if (a != null) {
      try {
        final intent = AndroidIntent(componentName: a.$2, package: a.$1);
        if (await intent.canResolveActivity() == true) {
          await intent.launch();
          return;
        }
      } catch (_) {/* not on this model: App info below */}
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
          Row(children: [
            Expanded(
              child: AppButton(
                label: 'Open settings',
                icon: Icons.open_in_new_rounded,
                kind: AppButtonKind.secondary,
                height: 46,
                onPressed: _openSettings,
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: AppButton(
                label: _confirmed ? 'Done' : "I've done this",
                icon: Icons.check_rounded,
                height: 46,
                onPressed: _confirmed ? null : _confirm,
              ),
            ),
          ]),
        ]),
      ),
    );
  }
}
