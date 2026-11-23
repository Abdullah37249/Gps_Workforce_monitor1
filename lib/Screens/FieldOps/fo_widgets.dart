// ═══════════════════════════════════════════════════════════════════════════
// fo_widgets.dart — shared pieces of the Field Operations screens (v10.0, D-98)
//   camera-only photo strip, GPS fix, date range without future dates, flag chips,
//   distance text, list names in Arabic when the app runs in Arabic.
// ═══════════════════════════════════════════════════════════════════════════
import 'dart:async';

import '../../Services/wf_location_settings.dart';
import 'package:flutter/material.dart';
import 'package:geolocator/geolocator.dart';
import 'package:get/get.dart';
import 'package:image_picker/image_picker.dart';

import '../../AppColors.dart';
import '../../Services/wf_api.dart';
import '../../Services/wf_field_ops.dart';
import '../../ui/app_ui.dart';
import '../../ui/app_date_fmt.dart';
import '../SelfService/self_service_ui.dart' show errorText, isPassingProblem;

/// The name of a list item / shop in the app's language (Arabic name when there is one).
String foName(Map? m) {
  if (m == null) return '';
  final ar = Get.locale?.languageCode == 'ar';
  final a = (m['nameAr'] ?? m['name_ar'])?.toString();
  return ar && a != null && a.isNotEmpty ? a : '${m['name'] ?? ''}';
}

String foDistance(dynamic m) {
  final d = (m is num) ? m.toDouble() : double.tryParse('${m ?? ''}');
  if (d == null) return '–';
  return d >= 1000 ? '${(d / 1000).toStringAsFixed(1)} km' : '${d.round()} m';
}

// v10.10: the app-wide formats (AppDateFmt) — Field Ops, Help Desk and Timekeeper all use these
String foDay(DateTime d) => AppDateFmt.date(d);
String foWhen(dynamic iso) => AppDateFmt.fromIso(iso);

/// A GPS fix for a shop or a visit: high accuracy, mock flag, at most ~20 s.
class FoFix {
  final double lat, lng, accuracy;
  final bool mock;
  final DateTime at;
  const FoFix(this.lat, this.lng, this.accuracy, this.mock, this.at);

  static Future<FoFix> take() async {
    var perm = await Geolocator.checkPermission();
    if (perm == LocationPermission.denied) perm = await Geolocator.requestPermission();
    if (perm == LocationPermission.denied || perm == LocationPermission.deniedForever) {
      throw const FoFixError('Allow location access to use Field Operations.');
    }
    if (!await Geolocator.isLocationServiceEnabled()) throw const FoFixError('Turn on location (GPS) and try again.');
    try {
      final p = await Geolocator.getCurrentPosition(
        locationSettings: await WfLocationSettings.get(accuracy: LocationAccuracy.best, timeLimit: const Duration(seconds: 20)),
      );
      return FoFix(p.latitude, p.longitude, p.accuracy, p.isMocked, p.timestamp);   // v10.5: the fix's own time
    } on TimeoutException {
      // v10.5 (audit MEDIUM): an old position is never used as "here now" — at most 2 minutes old,
      // and sent with its own time
      final p = await Geolocator.getLastKnownPosition();
      if (p == null || DateTime.now().difference(p.timestamp) > const Duration(minutes: 2)) {
        throw const FoFixError('No current GPS position yet. Move to an open place and try again.');
      }
      return FoFix(p.latitude, p.longitude, p.accuracy, p.isMocked, p.timestamp);
    }
  }
}

/// Plain words for a failed GPS fix (audit 16 Oct: never a raw platform message).
String fixErrorText(Object e) => e is FoFixError ? e.message : 'Location not available — turn on GPS and try again.';

class FoFixError implements Exception {
  final String message;
  const FoFixError(this.message);
  @override
  String toString() => message;
}

/// Owner (17 Oct): a view with nothing on screen whose load failed — never an error.
/// A passing problem (offline, timeout, server down / busy) → [AppNoDataYet]; a refusal
/// (not in the plan, not available) → a neutral note with the server's words.
/// Used by the Field Ops, Fleet and Help Desk screens.
class FoNoData extends StatelessWidget {
  final Object? error;
  final String what;
  final VoidCallback? onRefresh;
  const FoNoData({super.key, this.error, required this.what, this.onRefresh});

  @override
  Widget build(BuildContext context) {
    final e = error;
    if (e is WfApiError && !isPassingProblem(e)) {
      return AppEmptyState(icon: Icons.info_outline_rounded, title: 'Not available', message: errorText(e));
    }
    return AppNoDataYet(what: what, onRefresh: onRefresh);
  }
}

/// Build 96 (LABLI1, owner 22 Nov): a list still loading after [foSlowAfter] — prod 20 Nov: My shops
/// sat on its loading boxes ("0 / 0 / 0") on a dead 4.5G link. Loading goes on in the background.
const foSlowAfter = Duration(seconds: 10);

class FoCantReach extends StatelessWidget {
  final VoidCallback onRetry;
  const FoCantReach({super.key, required this.onRetry});
  @override
  Widget build(BuildContext context) => AppEmptyState(
        icon: Icons.cloud_off_rounded,
        title: 'Can’t reach Work-Force',
        message: 'Still trying. What you saved on this phone is sent automatically.',
        actionLabel: 'Try again',
        actionIcon: Icons.refresh_rounded,
        onAction: onRetry,
      );
}

/// Coloured chips for the server's flagLabels (outside radius, mock GPS, photo used before, …).
class FoFlagChips extends StatelessWidget {
  final List flags;
  const FoFlagChips(this.flags, {super.key});
  @override
  Widget build(BuildContext context) {
    if (flags.isEmpty) return const SizedBox.shrink();
    return Wrap(spacing: 6, runSpacing: 6, children: [
      for (final f in flags) StatusChip(label: '$f', tone: ChipTone.warning, icon: Icons.flag_rounded),
    ]);
  }
}

/// Camera-only photos (no gallery, D-98): thumbnails, remove, "Take photo" until [max].
class FoPhotoStrip extends StatelessWidget {
  final List<FoPhoto> photos;
  final int max;
  final String label;
  final VoidCallback onChanged;
  final FoFix? Function()? fix;
  const FoPhotoStrip({super.key, required this.photos, required this.max, required this.onChanged, this.label = 'Take photo', this.fix});

  Future<void> _take() async {
    final x = await ImagePicker().pickImage(source: ImageSource.camera, imageQuality: 60, maxWidth: 1280, maxHeight: 1280);
    if (x == null) return;
    final f = fix?.call();
    photos.add(FoPhoto(await x.readAsBytes(), DateTime.now(), lat: f?.lat, lng: f?.lng));
    onChanged();
  }

  @override
  Widget build(BuildContext context) {
    return Wrap(spacing: 8, runSpacing: 8, children: [
      for (var i = 0; i < photos.length; i++)
        Stack(children: [
          ClipRRect(borderRadius: BorderRadius.circular(10),
              child: Image.memory(photos[i].bytes, width: 76, height: 76, fit: BoxFit.cover)),
          Positioned(right: 2, top: 2, child: GestureDetector(
            onTap: () { photos.removeAt(i); onChanged(); },
            child: const CircleAvatar(radius: 11, backgroundColor: Colors.black54, child: Icon(Icons.close, size: 13, color: Colors.white)),
          )),
        ]),
      if (photos.length < max)
        InkWell(
          onTap: _take,
          borderRadius: BorderRadius.circular(10),
          child: Container(
            width: 76, height: 76,
            decoration: BoxDecoration(color: AppColors.tealSurface, border: Border.all(color: AppColors.tealTint), borderRadius: BorderRadius.circular(10)),
            child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
              Icon(Icons.photo_camera_rounded, color: AppColors.tealLight),
              const SizedBox(height: 4),
              Text(label, textAlign: TextAlign.center, style: TextStyle(fontSize: 10.5, fontWeight: FontWeight.w700, color: AppColors.tealLight)),
            ]),
          ),
        ),
    ]);
  }
}

/// From / To pickers: no future dates (D-98); From ≤ To.
class FoDateRange extends StatelessWidget {
  final DateTime from, to;
  final void Function(DateTime from, DateTime to) onChanged;
  const FoDateRange({super.key, required this.from, required this.to, required this.onChanged});

  Future<void> _pick(BuildContext context, bool isFrom) async {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final d = await showDatePicker(
      context: context,
      initialDate: isFrom ? from : to,
      firstDate: isFrom ? DateTime(today.year - 1) : from,
      lastDate: isFrom ? to : today,
    );
    if (d == null) return;
    isFrom ? onChanged(d, to) : onChanged(from, d);
  }

  @override
  Widget build(BuildContext context) {
    Widget box(String label, DateTime d, bool isFrom) => Expanded(
          child: AppCard(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            onTap: () => _pick(context, isFrom),
            child: Row(children: [
              Icon(Icons.calendar_today_rounded, size: 16, color: AppColors.tealLight),
              const SizedBox(width: 8),
              Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(label, style: AppUi.overline),
                Text(foDay(d), style: AppUi.title.copyWith(fontSize: 13.5)),
              ])),
            ]),
          ),
        );
    return Row(children: [box('FROM', from, true), const SizedBox(width: 10), box('TO', to, false)]);
  }
}

/// Build 96 (LABLI1): quick ranges above the date boxes — prod 21 Nov: "nothing from 19 Nov shows"
/// while the list sat on today and earlier days were only behind the date boxes.
const foQuickLabels = ['Today', 'Yesterday', 'Last 7 days'];

/// Pure: the range of quick chip [i] (0 today, 1 yesterday, 2 the last 7 days) for [today].
(DateTime, DateTime) foQuickRange(int i, DateTime today) {
  final t = DateTime(today.year, today.month, today.day);
  return switch (i) {
    1 => (t.subtract(const Duration(days: 1)), t.subtract(const Duration(days: 1))),
    2 => (t.subtract(const Duration(days: 6)), t),
    _ => (t, t),
  };
}

/// Pure: which quick chip [from]–[to] is (-1 = a range picked in the boxes).
int foQuickIndex(DateTime from, DateTime to, DateTime today) {
  bool same(DateTime a, DateTime b) => a.year == b.year && a.month == b.month && a.day == b.day;
  for (var i = 0; i < foQuickLabels.length; i++) {
    final (f, t) = foQuickRange(i, today);
    if (same(f, from) && same(t, to)) return i;
  }
  return -1;
}

// v10.5 (audit MEDIUM): the company's date from the hub (not the phone's);
// 26 Oct (stale-data audit): the phone's once it is later (app left open overnight)
DateTime foToday() => WfFieldOps.todayOf(WfFieldOps.companyToday, DateTime.now());

/// 1 → 1st, 2 → 2nd, 11 → 11th …
String ordinal(int n) {
  if (n % 100 >= 11 && n % 100 <= 13) return '${n}th';
  return switch (n % 10) { 1 => '${n}st', 2 => '${n}nd', 3 => '${n}rd', _ => '${n}th' };
}

/// Shown under the map: tiles paint over it once they arrive (visual only).
class FoMapLoadingUnderlay extends StatelessWidget {
  const FoMapLoadingUnderlay({super.key});
  @override
  Widget build(BuildContext context) => Container(
        color: AppColors.neutralBg,
        alignment: Alignment.center,
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          SizedBox(width: 26, height: 26, child: CircularProgressIndicator(strokeWidth: 2.6, color: AppColors.tealLight)),
          const SizedBox(height: 10),
          Text('Loading map…', style: AppUi.caption.copyWith(fontWeight: FontWeight.w700, color: AppColors.textSecondary)),
        ]),
      );
}

// ── Test run 1 (10 Oct 2026) ────────────────────────────────────────────────

/// G3: Back on a Field Operations form with something typed or photographed asks first
/// (Keep editing / Discard). A save that ends with Navigator.pop is not held back.
class FoLeaveGuard extends StatefulWidget {
  final bool Function() isDirty;
  final Widget child;
  /// Text fields of the form: typing in them is seen at once (no rebuild of the form needed).
  final List<Listenable> fields;
  const FoLeaveGuard({super.key, required this.isDirty, required this.child, this.fields = const []});
  @override
  State<FoLeaveGuard> createState() => _FoLeaveGuardState();
}

class _FoLeaveGuardState extends State<FoLeaveGuard> {
  bool _asking = false, _leaving = false;

  @override
  Widget build(BuildContext context) {
    if (widget.fields.isEmpty) return _scope(context);
    return ListenableBuilder(listenable: Listenable.merge(widget.fields), builder: (c, _) => _scope(c));
  }

  Widget _scope(BuildContext context) {
    return PopScope<Object?>(
      canPop: _leaving || !widget.isDirty(),
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop || _asking) return;
        _asking = true;
        final go = await showDialog<bool>(
          context: context,
          barrierDismissible: false,   // a second tap of a double tap must not answer
          builder: (c) => AlertDialog(
            title: const Text('Discard what you entered?'),
            content: Text('This is not saved yet. If you leave now, what you entered and the photos you took are lost.', style: AppUi.caption),
            actions: [
              Row(children: [
                Expanded(child: AppButton(label: 'Keep editing', kind: AppButtonKind.secondary, height: 46, onPressed: () => Navigator.pop(c, false))),
                const SizedBox(width: 10),
                Expanded(child: AppButton(label: 'Discard', kind: AppButtonKind.danger, height: 46, onPressed: () => Navigator.pop(c, true))),
              ]),
            ],
          ),
        );
        _asking = false;
        if (go != true || !mounted) return;
        setState(() => _leaving = true);
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) Navigator.of(context).pop();
        });
      },
      child: widget.child,
    );
  }
}

/// F2: a bottom sheet (product, quantity, purpose) is open or has just closed. While true the
/// form's main button (Book order / Save visit / Send request) does nothing: the second tap of a
/// double tap on the sheet's "Add" falls through the closing sheet onto that button.
mixin FoSheetGuard<T extends StatefulWidget> on State<T> {
  bool _sheetBusy = false;
  Timer? _sheetTimer;

  /// How long after a sheet closes the main button stays off (a double tap is < 500 ms).
  static const Duration settle = Duration(milliseconds: 700);

  bool get sheetBusy => _sheetBusy;

  Future<R?> guardSheet<R>(Future<R?> Function() open) async {
    _sheetTimer?.cancel();
    if (mounted) setState(() => _sheetBusy = true);
    try {
      return await open();
    } finally {
      _sheetTimer = Timer(settle, () { if (mounted) setState(() => _sheetBusy = false); });
    }
  }

  @override
  void dispose() {
    _sheetTimer?.cancel();
    super.dispose();
  }
}

/// F9: scrolls the widget with [key] into view (an error under the fold or behind the button).
/// A list builds only what is near the screen: when [key] is not built yet, the list that holds
/// [anchor] (any widget of the form that is built) first jumps to its end ([atEnd]) or start.
void foScrollTo(GlobalKey key, {GlobalKey? anchor, bool atEnd = true}) {
  void show() {
    final c = key.currentContext;
    if (c == null || !c.mounted) return;
    Scrollable.ensureVisible(c, duration: const Duration(milliseconds: 350), curve: Curves.easeOut, alignment: 0.3);
  }
  WidgetsBinding.instance.addPostFrameCallback((_) {
    if (key.currentContext != null) return show();
    final a = anchor?.currentContext;
    final pos = a == null || !a.mounted ? null : Scrollable.maybeOf(a)?.position;
    if (pos == null) return;
    pos.jumpTo(atEnd ? pos.maxScrollExtent : pos.minScrollExtent);
    WidgetsBinding.instance.addPostFrameCallback((_) => show());
  });
}

/// F5: the result of a booking / visit, with its code — stays until the employee taps Done
/// (never closed by a tap outside it).
Future<void> foResultDialog(BuildContext context, {required bool queued, required String title, required String code, String? detail}) {
  return showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (c) => AppDialog(
      icon: queued ? Icons.schedule_send_rounded : Icons.check_circle_rounded,
      tone: queued ? ChipTone.info : ChipTone.success,
      title: queued ? 'Saved on this phone' : title,
      message: [
        if (queued) 'It is saved and will be sent automatically.' else if (code.isNotEmpty) code,
        if (detail != null && detail.isNotEmpty) detail,
      ].join('\n'),
      actions: [AppButton(label: 'Done', onPressed: () => Navigator.pop(c))],
    ),
  );
}

/// Build 97 (A16 23 Nov, with the Production Server, fo-visits.service.js:71): the distance the
/// server allows a visit from — the shop's radius plus the smaller of the tolerance and this fix's
/// accuracy; without a fix the best case, radius + tolerance. The shop list said "allowed 130 m"
/// while the visit form (and the server) used 112 m for the same shop.
double foAllowedMetres(double radius, double tolerance, double? accuracy) =>
    radius + (accuracy == null ? tolerance : (accuracy < tolerance ? accuracy : tolerance));

/// Build 97 (pure): a shop-list row's allowed distance — from radius_m and allowed_m (= radius +
/// tolerance) with this fix's [accuracy]; allowed_m / radius_m as sent when one is missing.
double? foListAllowed(Map<String, dynamic> s, double? accuracy) {
  final radius = (s['radius_m'] as num?)?.toDouble();
  final best = (s['allowed_m'] as num?)?.toDouble();
  if (radius == null || best == null) return best ?? radius;
  final tol = best - radius;
  return foAllowedMetres(radius, tol < 0 ? 0 : tol, accuracy);
}

/// Build 97 (pure): the words when a visit is outside the allowed distance in refuse mode — the
/// server's own sentence (409 OUTSIDE_SHOP_RADIUS), from the phone's numbers.
String foOutsideText(double distance, double allowed) =>
    'You are ${foDistance(distance)} from the shop; visits are allowed within ${foDistance(allowed)}.';

/// F10: the distance a visit may be logged from — "100 m + GPS 19 m = 119 m" (radius plus the
/// smaller of the company's tolerance and the GPS accuracy, the server's rule).
String foAllowedText(double radius, double tolerance, double? accuracy) {
  final extra = accuracy == null ? tolerance : (accuracy < tolerance ? accuracy : tolerance);
  return 'shop ${foDistance(radius)} + GPS ${foDistance(extra)} = ${foDistance(radius + extra)}';
}

/// F12 (pure): for each point, how many earlier points lie within [nearM] metres — the map
/// shifts a pin by that many steps so pins at the same place do not hide each other.
List<int> foPinSteps(List<(double, double)> pts, {double nearM = 25}) {
  final out = <int>[];
  for (var i = 0; i < pts.length; i++) {
    var n = 0;
    for (var j = 0; j < i; j++) {
      if (WfFieldOps.distanceM(pts[i].$1, pts[i].$2, pts[j].$1, pts[j].$2) <= nearM) n++;
    }
    out.add(n);
  }
  return out;
}

/// 29 Oct (Infinix offline test): records of [kind] saved offline, as "<name> · waiting to be sent"
/// cards above a list. Before, a lead / contact / ticket made offline showed nowhere until it was
/// sent, so it read as lost. Reloads when the queue count changes.
class FoQueuedCards extends StatefulWidget {
  final String kind;
  final String nameKey;
  final String fallback;
  const FoQueuedCards({super.key, required this.kind, required this.nameKey, required this.fallback});
  @override
  State<FoQueuedCards> createState() => _FoQueuedCardsState();
}

class _FoQueuedCardsState extends State<FoQueuedCards> {
  List<Map<String, dynamic>> _items = const [];

  @override
  void initState() {
    super.initState();
    WfFieldOps.queued.addListener(_load);
    _load();
  }

  @override
  void dispose() {
    WfFieldOps.queued.removeListener(_load);
    super.dispose();
  }

  Future<void> _load() async {
    final q = (await WfFieldOps.queuedItems()).where((e) => e['kind'] == widget.kind).toList();
    if (mounted) setState(() => _items = q);
  }

  @override
  Widget build(BuildContext context) => Column(children: [
        for (final q in _items)
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: AppCard(child: Row(children: [
              IconTile(icon: Icons.schedule_send_rounded, color: AppColors.tealLight, background: AppColors.tealDarkLt, size: 36),
              const SizedBox(width: 10),
              Expanded(child: Text('${(q['body'] as Map?)?[widget.nameKey] ?? widget.fallback} · waiting to be sent',
                  style: AppUi.body.copyWith(fontSize: 13))),
            ])),
          ),
      ]);
}
