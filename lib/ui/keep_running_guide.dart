// v10.10 (spec X2): "Keep the app running" — brand-specific steps so the phone does not stop
// tracking. Brands that need nothing show nothing. "I've done this" stores
// `wf_keep_running_confirmed` (sent later in the health report).
import 'dart:io';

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
}

class KeepRunningSection extends StatefulWidget {
  const KeepRunningSection({super.key});

  @override
  State<KeepRunningSection> createState() => _KeepRunningSectionState();
}

class _KeepRunningSectionState extends State<KeepRunningSection> {
  (String, List<KeepRunningStep>)? _guide;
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
        _confirmed = prefs.getBool(prefKeepRunningConfirmed) ?? false;
      });
    } catch (_) {}
  }

  Future<void> _confirm() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(prefKeepRunningConfirmed, true);
    if (mounted) setState(() => _confirmed = true);
  }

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
          for (var i = 0; i < g.$2.length; i++)
            Padding(
              padding: const EdgeInsets.only(top: 10),
              child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('${i + 1}.', style: TextStyle(fontWeight: FontWeight.w800, color: AppColors.tealLight)),
                const SizedBox(width: 8),
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                    Text(g.$2[i].en, style: TextStyle(fontSize: 13, height: 1.35, color: AppColors.textPrimary)),
                    Text(g.$2[i].ur, textDirection: TextDirection.rtl,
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
                onPressed: () => openAppSettings(),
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
