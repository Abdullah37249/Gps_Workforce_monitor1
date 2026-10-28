// ═════════════════════════════════════════════════════════════════════════════
// WfStoreUpdate — forced update from the App Store (iPhone; Android's WfPlayUpdate, owner 28 Oct)
//
// "Whenever a new version is available in the store and an employee is using an outdated version,
// the app must force them to update before they can continue." iOS has no in-app update API: on every
// open and return the app asks the App Store (iTunes lookup by bundle id) for the published
// version; a newer one than this app's → only the update screen ([WfUpdateGate]) until updated.
// The App Store version is the app's version name (8.6.0), so an iOS release must raise it.
// Not in the App Store yet, no answer, or offline: nothing happens; the server's minimum build
// (426 / app.minimumBuild) still applies.
// ═════════════════════════════════════════════════════════════════════════════
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:package_info_plus/package_info_plus.dart';
import 'package:url_launcher/url_launcher.dart';

import '../AppColors.dart';
import '../ui/app_ui.dart';
import 'update_check_service.dart';

class WfStoreUpdate {
  WfStoreUpdate._();

  /// True while the App Store has a newer version than this one: the app is blocked.
  static final ValueNotifier<bool> blocked = ValueNotifier<bool>(false);
  static String? _storeUrl;
  static AppLifecycleListener? _life;
  static Future<void>? _checking;

  /// Pure: [store] newer than [current] ("8.7.0" vs "8.6.0"; missing parts count as 0).
  static bool isNewer(String store, String current) {
    List<int> parts(String v) => v.split('.').map((p) => int.tryParse(RegExp(r'\d+').stringMatch(p) ?? '') ?? 0).toList();
    final a = parts(store), b = parts(current);
    for (var i = 0; i < (a.length > b.length ? a.length : b.length); i++) {
      final x = i < a.length ? a[i] : 0, y = i < b.length ? b[i] : 0;
      if (x != y) return x > y;
    }
    return false;
  }

  static void start() {
    if (!Platform.isIOS || kDebugMode) return;
    _life ??= AppLifecycleListener(onResume: () => unawaited(check()));
    unawaited(check());
  }

  static Future<void> check() => _checking ??= _check().whenComplete(() => _checking = null);

  static Future<void> _check() async {
    try {
      final info = await PackageInfo.fromPlatform();
      for (final country in const ['pk', '']) {
        final uri = Uri.https('itunes.apple.com', '/lookup', {'bundleId': info.packageName, if (country.isNotEmpty) 'country': country});
        final r = await http.get(uri).timeout(const Duration(seconds: 15));
        if (r.statusCode != 200) continue;
        final results = (jsonDecode(r.body) as Map)['results'];
        if (results is! List || results.isEmpty) continue;
        final app = results.first as Map;
        _storeUrl = app['trackViewUrl'] as String?;
        blocked.value = isNewer('${app['version'] ?? ''}', info.version);
        return;
      }
    } catch (e) {
      debugPrint('⚠️ [store-update] check failed: ${e.runtimeType}');
    }
  }

  /// The App Store page of the app.
  static Future<void> update() async {
    try {
      final uri = Uri.parse(UpdateCheckService.playStoreUrlOr(_storeUrl));
      await launchUrl(uri, mode: LaunchMode.externalApplication);
    } catch (_) {}
  }
}

/// Over every screen (MaterialApp.builder): only the update screen while [WfStoreUpdate.blocked].
class WfUpdateGate extends StatelessWidget {
  final Widget child;
  const WfUpdateGate({super.key, required this.child});

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<bool>(
        valueListenable: WfStoreUpdate.blocked,
        builder: (context, blocked, _) => Stack(children: [
          child,
          if (blocked) const Positioned.fill(child: _UpdateScreen()),
        ]),
      );
}

class _UpdateScreen extends StatefulWidget {
  const _UpdateScreen();
  @override
  State<_UpdateScreen> createState() => _UpdateScreenState();
}

class _UpdateScreenState extends State<_UpdateScreen> {
  bool _busy = false;

  @override
  Widget build(BuildContext context) => PopScope(
        canPop: false,
        child: Material(
          color: AppColors.surface,
          child: SafeArea(
            child: Center(
              child: SingleChildScrollView(
                padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 32),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 420),
                  child: Column(mainAxisSize: MainAxisSize.min, children: [
                    Icon(Icons.system_update_alt_rounded, size: 56, color: AppColors.primaryMid),
                    const SizedBox(height: 16),
                    Text('Update required', textAlign: TextAlign.center,
                        style: TextStyle(fontSize: 22, fontWeight: FontWeight.w700, color: AppColors.textPrimary)),
                    const SizedBox(height: 8),
                    Text('A new version of the app is available. Please update to continue. Your saved data stays on the phone.',
                        textAlign: TextAlign.center, style: TextStyle(fontSize: 15, color: AppColors.textSecondary)),
                    const SizedBox(height: 24),
                    SizedBox(
                      width: double.infinity,
                      child: AppButton(
                        label: 'Update Now',
                        icon: Icons.open_in_new_rounded,
                        loading: _busy,
                        onPressed: _busy
                            ? null
                            : () async {
                                setState(() => _busy = true);
                                await WfStoreUpdate.update();
                                if (mounted) setState(() => _busy = false);
                              },
                      ),
                    ),
                  ]),
                ),
              ),
            ),
          ),
        ),
      );
}
