// v10.10 (spec X2): "Keep the app running" — brand-specific steps so the phone does not stop
// tracking. v10.12 (P1 keep running): every brand family has steps (generic fallback), shown on
// Settings and Device Health, and once after the first sign-in on aggressive brands. "Mark as
// done" is stored per device.
import 'dart:io';

import 'package:android_intent_plus/android_intent.dart';
import 'package:device_info_plus/device_info_plus.dart';
import 'package:flutter/material.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../AppColors.dart';
import 'app_ui.dart';

const String prefKeepRunningConfirmed = 'wf_keep_running_confirmed';
/// v10.12 (P1 keep running): "Mark as done" is per device — the phone's build fingerprint is
/// stored, so a backup restored on a new phone does not count as done there.
const String prefKeepRunningDevice = 'wf_keep_running_device';
/// v10.12 (P1 keep running): the one-time guide after the first sign-in has been shown.
const String prefKeepRunningPrompted = 'wf_keep_running_prompted';

/// v10.12 (P1 keep running): pure — is the guide marked done on the phone [deviceKey]?
bool keepRunningDoneOn(String deviceKey, {String? storedDevice, bool legacyDone = false}) =>
    storedDevice == null ? legacyDone : storedDevice == deviceKey;

String _deviceKey(AndroidDeviceInfo i) =>
    i.fingerprint.isNotEmpty ? i.fingerprint : '${i.manufacturer}|${i.model}|${i.id}';

class KeepRunningStep {
  final String en;
  /// Urdu line; empty = English only.
  final String ur;
  const KeepRunningStep(this.en, [this.ur = '']);
}

/// v10.12 (P1 keep running): phone families with their own background rules.
enum BrandFamily { transsion, samsung, xiaomi, oppo, vivo, huawei, pixel, motorola, generic }

/// v10.12 (P1 keep running): Build.MANUFACTURER / Build.BRAND → family. Unknown (DCODE, Nokia,
/// Lenovo …) = generic.
BrandFamily brandFamily(String manufacturer, String brand) {
  final m = '${manufacturer.toLowerCase()} ${brand.toLowerCase()}';
  bool has(List<String> k) => k.any(m.contains);
  if (has(['infinix', 'tecno', 'itel', 'transsion'])) return BrandFamily.transsion;
  if (has(['xiaomi', 'redmi', 'poco'])) return BrandFamily.xiaomi;
  if (has(['oppo', 'realme', 'oneplus'])) return BrandFamily.oppo;
  if (has(['vivo', 'iqoo'])) return BrandFamily.vivo;
  if (has(['huawei', 'honor'])) return BrandFamily.huawei;
  if (has(['samsung'])) return BrandFamily.samsung;
  if (has(['google', 'pixel'])) return BrandFamily.pixel;
  if (has(['motorola', 'moto'])) return BrandFamily.motorola;
  return BrandFamily.generic;
}

/// v10.12 (P1 keep running): families known to stop background apps on their own — the guide
/// is shown once after the first sign-in only on these.
bool isAggressiveBrand(BrandFamily f) => const {
      BrandFamily.transsion, BrandFamily.samsung, BrandFamily.xiaomi,
      BrandFamily.oppo, BrandFamily.vivo, BrandFamily.huawei,
    }.contains(f);

class KeepRunningGuide {
  KeepRunningGuide._();

  /// Brand label + steps for [manufacturer]/[brand]. Every phone gets steps (v10.12: generic
  /// phones get the stock Android ones).
  static (String, List<KeepRunningStep>)? stepsFor(String manufacturer, String brand) =>
      stepsForFamily(brandFamily(manufacturer, brand));

  static (String, List<KeepRunningStep>) stepsForFamily(BrandFamily f) {
    switch (f) {
      case BrandFamily.xiaomi:
        return ('Xiaomi / Redmi / POCO', const [
          KeepRunningStep('Tap "Open settings" → Autostart → turn ON for this app.', 'سیٹنگز کھولیں ← آٹو اسٹارٹ ← آن کریں۔'),
          KeepRunningStep('App info → Battery saver → choose "No restrictions".', 'بیٹری سیور ← "کوئی پابندی نہیں" منتخب کریں۔'),
          KeepRunningStep('Open Recent apps, long-press (or pull down) this app and tap the lock.', 'حالیہ ایپس میں ایپ کو نیچے کھینچ کر لاک کریں۔'),
        ]);
      case BrandFamily.oppo:
        return ('Oppo / Realme / OnePlus', const [
          KeepRunningStep('Tap "Open settings" → turn ON "Allow auto launch" (or "Auto startup").', '"آٹو لانچ کی اجازت" آن کریں۔'),
          KeepRunningStep('App info → Battery usage → turn ON "Allow background activity".', 'سیٹنگز کھولیں ← بیٹری استعمال ← بیک گراؤنڈ سرگرمی کی اجازت دیں۔'),
          KeepRunningStep('In Recent apps, tap the menu on this app and choose Lock.', 'حالیہ ایپس میں ایپ کے مینو سے لاک منتخب کریں۔'),
        ]);
      case BrandFamily.vivo:
        return ('Vivo / iQOO', const [
          KeepRunningStep('Settings → Battery → Background power consumption: allow "High background power usage" for this app.', 'سیٹنگز کھولیں ← بیٹری ← بیک گراؤنڈ میں زیادہ بجلی کی اجازت دیں۔'),
          KeepRunningStep('Tap "Open settings" (i Manager → App manager → Autostart) → turn ON.', 'آئی مینیجر ← ایپ مینیجر ← آٹو اسٹارٹ ← آن کریں۔'),
          KeepRunningStep('In Recent apps, pull this app down to lock it.', 'حالیہ ایپس میں ایپ کو نیچے کھینچ کر لاک کریں۔'),
        ]);
      case BrandFamily.transsion:
        return ('Tecno / Infinix / itel', const [
          KeepRunningStep('Tap "Open settings" (Phone Master → Auto-start management) → allow this app.', 'فون ماسٹر ← آٹو اسٹارٹ مینجمنٹ ← اس ایپ کی اجازت دیں۔'),
          KeepRunningStep('App info → Battery → choose "Unrestricted" (turn OFF power saving for this app).', 'سیٹنگز کھولیں ← بیٹری ← اس ایپ کے لیے پاور سیونگ بند کریں۔'),
          KeepRunningStep('Phone Master → turn OFF any "auto clean" / "background app cleaning" for this app.', 'فون ماسٹر میں اس ایپ کے لیے "آٹو کلین" / "بیک گراؤنڈ ایپ کلیننگ" بند کریں۔'),
          KeepRunningStep('In Recent apps, pull this app down (or tap its menu) to lock it.', 'حالیہ ایپس میں ایپ کو لاک کریں۔'),
        ]);
      case BrandFamily.samsung:
        return ('Samsung', const [
          KeepRunningStep('App info → Battery → choose "Unrestricted".', 'سیٹنگز کھولیں ← بیٹری ← "غیر محدود" منتخب کریں۔'),
          KeepRunningStep('Settings → Battery (Device care) → Background usage limits → add this app to "Never sleeping apps".', 'ڈیوائس کیئر ← بیٹری ← بیک گراؤنڈ حدود: یہ ایپ "کبھی نہ سونے والی ایپس" میں شامل کریں۔'),
          KeepRunningStep('On the same page, make sure it is not in "Sleeping" or "Deep sleeping apps".', 'اسی صفحے پر دیکھیں کہ یہ ایپ "سونے والی" یا "گہری نیند والی ایپس" میں نہ ہو۔'),
        ]);
      case BrandFamily.huawei:
        return ('Huawei / Honor', const [
          KeepRunningStep('Tap "Open settings" → App launch → find this app and turn OFF "Manage automatically".', 'سیٹنگز کھولیں ← ایپ لانچ ← یہ ایپ تلاش کر کے "خودکار انتظام" بند کریں۔'),
          KeepRunningStep('In the window that opens, turn ON Auto-launch, Secondary launch and Run in background.', 'کھلنے والی ونڈو میں آٹو لانچ، سیکنڈری لانچ اور بیک گراؤنڈ میں چلنا آن کریں۔'),
          KeepRunningStep('In Recent apps, pull this app down to lock it.', 'حالیہ ایپس میں ایپ کو نیچے کھینچ کر لاک کریں۔'),
        ]);
      case BrandFamily.pixel:
        return ('Pixel', const [
          KeepRunningStep('App info → App battery usage → choose "Unrestricted".', 'ایپ کی معلومات ← ایپ بیٹری استعمال ← "غیر محدود" منتخب کریں۔'),
        ]);
      case BrandFamily.motorola:
        return ('Motorola', const [
          KeepRunningStep('App info → Battery → choose "Unrestricted".', 'ایپ کی معلومات ← بیٹری ← "غیر محدود" منتخب کریں۔'),
          KeepRunningStep('Turn ON "Allow background usage" if your phone shows it.', 'اگر فون میں دکھائی دے تو "بیک گراؤنڈ استعمال کی اجازت" آن کریں۔'),
        ]);
      case BrandFamily.generic:
        return ('Android', const [
          KeepRunningStep('App info → Battery → choose "Unrestricted" (or "Don\'t optimise" / "No restrictions").', 'ایپ کی معلومات ← بیٹری ← "غیر محدود" (یا "آپٹیمائز نہ کریں") منتخب کریں۔'),
          KeepRunningStep('If your phone has an "Auto-start" or "Phone manager" app, allow this app there.', 'اگر فون میں "آٹو اسٹارٹ" یا "فون مینیجر" ایپ ہو تو وہاں اس ایپ کی اجازت دیں۔'),
          KeepRunningStep('If Recent apps lets you lock an app, lock this one.', 'اگر حالیہ ایپس میں ایپ لاک ہو سکتی ہو تو اس ایپ کو لاک کریں۔'),
        ]);
    }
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
    if (brandFamily(manufacturer, brand) == BrandFamily.samsung) return const []; // App info is the place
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
    if (has(['huawei', 'honor'])) {
      return const [
        ('com.huawei.systemmanager', 'com.huawei.systemmanager.startupmgr.ui.StartupNormalAppListActivity'),
        ('com.huawei.systemmanager', 'com.huawei.systemmanager.optimize.process.ProtectActivity'),
        ('com.hihonor.systemmanager', 'com.hihonor.systemmanager.startupmgr.ui.StartupNormalAppListActivity'),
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
  /// v10.12 (P1 keep running): extra "Turn off battery optimisation" button (Device Health).
  final Future<void> Function()? onBatteryFix;
  /// Called after "Mark as done" (the one-time sheet closes).
  final VoidCallback? onDone;
  const KeepRunningSection({super.key, this.onBatteryFix, this.onDone});

  @override
  State<KeepRunningSection> createState() => _KeepRunningSectionState();
}

class _KeepRunningSectionState extends State<KeepRunningSection> {
  (String, List<KeepRunningStep>)? _guide;
  List<(String, String)> _autoStart = const [];
  int _sdk = 0;
  bool _confirmed = false;
  String _device = '';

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
        _device = _deviceKey(info);
        _confirmed = keepRunningDoneOn(_device,
            storedDevice: prefs.getString(prefKeepRunningDevice),
            legacyDone: prefs.getBool(prefKeepRunningConfirmed) ?? false);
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
    try {
      // v10.12 (P1 keep running): the app's own App info page (battery is one tap from there)
      const details = AndroidIntent(
        action: 'android.settings.APPLICATION_DETAILS_SETTINGS',
        data: 'package:com.metaxperts.GPS_Workforce_Monitor',
      );
      if (await details.canResolveActivity() == true) {
        await details.launch();
        return;
      }
    } catch (_) {}
    try {
      await openAppSettings();
    } catch (_) {}
  }

  Future<void> _confirm() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(prefKeepRunningConfirmed, true);
    await prefs.setString(prefKeepRunningDevice, _device);
    if (mounted) setState(() => _confirmed = true);
    widget.onDone?.call();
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
            Expanded(child: Text('Keep tracking running', style: AppUi.title.copyWith(fontSize: 15, fontWeight: FontWeight.w800))),
            if (_confirmed) const StatusChip(label: 'Done', tone: ChipTone.success),
          ]),
          const SizedBox(height: 2),
          Align(
            alignment: Alignment.centerRight,
            child: Text('ایپ کو چلتا رکھیں', textDirection: TextDirection.rtl,
                style: TextStyle(fontSize: 12.5, color: AppColors.textSecondary)),
          ),
          const SizedBox(height: 6),
          Text('Your ${g.$1} phone may stop tracking when the app is in the background. Do these steps once:',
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
                    if (_steps(g)[i].ur.isNotEmpty)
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
          if (widget.onBatteryFix != null) ...[
            const SizedBox(height: 8),
            AppButton(
              label: 'Turn off battery optimisation',
              icon: Icons.battery_charging_full_rounded,
              kind: AppButtonKind.secondary,
              height: 46,
              onPressed: () => widget.onBatteryFix!(),
            ),
          ],
          const SizedBox(height: 8),
          AppButton(
            label: _confirmed ? 'Done' : 'Mark as done',
            icon: Icons.check_rounded,
            height: 46,
            onPressed: _confirmed ? null : _confirm,
          ),
        ]),
      ),
    );
  }
}

/// v10.12 (P1 keep running): once per install, after the first sign-in, on aggressive brands
/// only — shows the guide in a sheet. [busy] = another dialog/screen is on top; then try later.
Future<void> maybeShowKeepRunningOnce(BuildContext context, {required bool Function() busy}) async {
  if (!Platform.isAndroid) return;
  try {
    final prefs = await SharedPreferences.getInstance();
    if (prefs.getBool(prefKeepRunningPrompted) ?? false) return;
    final info = await DeviceInfoPlugin().androidInfo;
    if (!isAggressiveBrand(brandFamily(info.manufacturer, info.brand)) ||
        keepRunningDoneOn(_deviceKey(info),
            storedDevice: prefs.getString(prefKeepRunningDevice),
            legacyDone: prefs.getBool(prefKeepRunningConfirmed) ?? false)) {
      await prefs.setBool(prefKeepRunningPrompted, true);
      return;
    }
    for (var i = 0; i < 8 && busy(); i++) {
      await Future.delayed(const Duration(seconds: 15));
    }
    if (!context.mounted || busy()) return; // next app start tries again
    await prefs.setBool(prefKeepRunningPrompted, true);
    if (!context.mounted) return;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: AppColors.surface,
      builder: (ctx) => SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            KeepRunningSection(onDone: () => Navigator.of(ctx).maybePop()),
            TextButton(onPressed: () => Navigator.of(ctx).pop(), child: const Text('Later')),
          ]),
        ),
      ),
    );
  } catch (_) {}
}


/// Build 94 (prod vivo: the phone kills the app minutes after clock-in). Asked at most once per
/// phone at clock-in: an aggressive brand, guide not marked done, and the phone still holds the
/// app back (battery optimisation on / background restricted). Never blocks the clock-in.
const String prefKeepRunningClockInAsked = 'wf_keep_running_clockin_asked';

bool keepRunningAtClockIn({required bool aggressive, required bool done, required bool? backgroundAllowed, required bool asked}) =>
    aggressive && !done && backgroundAllowed == false && !asked;

Future<void> maybeShowKeepRunningAtClockIn(BuildContext? context, bool? backgroundAllowed) async {
  if (!Platform.isAndroid || context == null) return;
  try {
    final prefs = await SharedPreferences.getInstance();
    final info = await DeviceInfoPlugin().androidInfo;
    final show = keepRunningAtClockIn(
      aggressive: isAggressiveBrand(brandFamily(info.manufacturer, info.brand)),
      done: keepRunningDoneOn(_deviceKey(info),
          storedDevice: prefs.getString(prefKeepRunningDevice),
          legacyDone: prefs.getBool(prefKeepRunningConfirmed) ?? false),
      backgroundAllowed: backgroundAllowed,
      asked: prefs.getBool(prefKeepRunningClockInAsked) ?? false,
    );
    if (!show) return;
    await prefs.setBool(prefKeepRunningClockInAsked, true);
    await prefs.setBool(prefKeepRunningPrompted, false);
    if (!context.mounted) return;
    await maybeShowKeepRunningOnce(context, busy: () => false);
  } catch (_) {}
}
