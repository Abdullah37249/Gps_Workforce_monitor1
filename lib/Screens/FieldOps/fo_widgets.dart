// ═══════════════════════════════════════════════════════════════════════════
// fo_widgets.dart — shared pieces of the Field Operations screens (v10.0, D-98)
//   camera-only photo strip, GPS fix, date range without future dates, flag chips,
//   distance text, list names in Arabic when the app runs in Arabic.
// ═══════════════════════════════════════════════════════════════════════════
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:geolocator/geolocator.dart';
import 'package:get/get.dart';
import 'package:image_picker/image_picker.dart';
import 'package:intl/intl.dart';

import '../../AppColors.dart';
import '../../Services/wf_field_ops.dart';
import '../../ui/app_ui.dart';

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

String foDay(DateTime d) => DateFormat('d MMM yyyy').format(d);
String foWhen(dynamic iso) {
  final d = DateTime.tryParse('${iso ?? ''}');
  return d == null ? '' : DateFormat('d MMM, h:mm a').format(d.toLocal());
}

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
        locationSettings: const LocationSettings(accuracy: LocationAccuracy.best, timeLimit: Duration(seconds: 20)),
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

class FoFixError implements Exception {
  final String message;
  const FoFixError(this.message);
  @override
  String toString() => message;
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

DateTime foToday() {
  // v10.5 (audit MEDIUM): the company's date from the hub (not the phone's)
  final c = WfFieldOps.companyToday;
  if (c != null) return DateTime(c.year, c.month, c.day);
  final n = DateTime.now();
  return DateTime(n.year, n.month, n.day);
}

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
