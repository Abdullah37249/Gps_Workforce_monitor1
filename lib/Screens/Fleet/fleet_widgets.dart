// ═══════════════════════════════════════════════════════════════════════════
// fleet_widgets.dart — shared parts of the Fleet screens (Fleet §29)
//   photo strip (camera, compressed JPEG), checklist (ok / not ok + note), vehicle label,
//   location fix that never blocks a save, offline banner, result messages.
// ═══════════════════════════════════════════════════════════════════════════
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';

import '../../AppColors.dart';
import '../../Services/wf_api.dart';
import '../../Services/wf_field_ops.dart';
import '../../Services/wf_fleet.dart';
import '../../ui/app_ui.dart';
import '../FieldOps/fo_widgets.dart' show FoFix;
import '../SelfService/self_service_ui.dart';

const String fleetQueuedText = 'Saved on this phone — will be sent when online';

/// "CODE · PLATE · Name".
String fleetVehicleLabel(Map? v) {
  if (v == null) return '';
  final parts = [v['code'], v['plate'], v['name']].map((e) => '${e ?? ''}'.trim()).where((e) => e.isNotEmpty);
  return parts.join(' · ');
}

/// A GPS fix for the record, or null (never blocks a save; at most ~8 s).
Future<FoFix?> fleetFix() async {
  try {
    return await FoFix.take().timeout(const Duration(seconds: 8));
  } catch (_) {
    return null;
  }
}

/// Offline copy banner.
class FleetCachedBanner extends StatelessWidget {
  const FleetCachedBanner({super.key});
  @override
  Widget build(BuildContext context) => const AppInfoBanner(icon: Icons.cloud_off_rounded, tone: InfoTone.warning,
      message: 'Saved copy — you are offline. What you save now is sent when you are online.');
}

/// Camera photos, compressed to JPEG within [maxBytes]; thumbnails with remove, until [max].
class FleetPhotoStrip extends StatefulWidget {
  final List<FoPhoto> photos;
  final int max;
  final String label;
  final int maxBytes;
  final VoidCallback onChanged;
  const FleetPhotoStrip({super.key, required this.photos, required this.max, required this.onChanged,
      this.label = 'Take photo', this.maxBytes = WfFleet.photoMaxBytes});
  @override
  State<FleetPhotoStrip> createState() => _FleetPhotoStripState();
}

class _FleetPhotoStripState extends State<FleetPhotoStrip> {
  bool _busy = false;

  Future<void> _take() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final x = await ImagePicker().pickImage(source: ImageSource.camera, maxWidth: 1600, maxHeight: 1600, imageQuality: 85);
      if (x == null) return;
      final bytes = await WfFleet.compress(await x.readAsBytes(), maxBytes: widget.maxBytes);
      if (bytes.length > widget.maxBytes) {
        if (mounted) showError(context, const WfApiError(400, 'PHOTO_TOO_LARGE', 'This photo is too large — please take it again.'));
        return;
      }
      final f = await fleetFix();
      widget.photos.add(FoPhoto(bytes, DateTime.now(), lat: f?.lat, lng: f?.lng));
      widget.onChanged();
    } catch (e) {
      if (mounted) showError(context, e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = widget.photos;
    return Wrap(spacing: 8, runSpacing: 8, children: [
      for (var i = 0; i < p.length; i++)
        Stack(children: [
          ClipRRect(borderRadius: BorderRadius.circular(10), child: Image.memory(p[i].bytes, width: 76, height: 76, fit: BoxFit.cover)),
          Positioned(
            top: 2, right: 2,
            child: InkWell(
              onTap: () { p.removeAt(i); widget.onChanged(); },
              child: Container(
                decoration: BoxDecoration(color: AppColors.overlayDim, shape: BoxShape.circle),
                padding: const EdgeInsets.all(3),
                child: const Icon(Icons.close_rounded, size: 16, color: AppColors.textOnDark),
              ),
            ),
          ),
        ]),
      if (p.length < widget.max)
        InkWell(
          onTap: _take,
          borderRadius: BorderRadius.circular(10),
          child: Container(
            width: 76, height: 76,
            decoration: BoxDecoration(color: AppColors.tileBg, borderRadius: BorderRadius.circular(10), border: Border.all(color: AppColors.border)),
            child: _busy
                ? const Center(child: SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2)))
                : Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                    Icon(Icons.photo_camera_rounded, color: AppColors.tealLight),
                    const SizedBox(height: 2),
                    Text(widget.label, textAlign: TextAlign.center, style: AppUi.caption.copyWith(fontSize: 10.5)),
                  ]),
          ),
        ),
    ]);
  }
}

/// Checklist: each item OK / Not OK, with a note. [answers] itemId → ok; [notes] itemId → text.
class FleetChecklist extends StatelessWidget {
  final List<Map<String, dynamic>> items;
  final Map<String, bool?> answers;
  final Map<String, TextEditingController> notes;
  final Set<String> missing;
  final VoidCallback onChanged;
  const FleetChecklist({super.key, required this.items, required this.answers, required this.notes,
      required this.missing, required this.onChanged});

  @override
  Widget build(BuildContext context) {
    if (items.isEmpty) return Text('No checks for this step.', style: AppUi.caption);
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      for (final it in items) _row(context, it),
    ]);
  }

  Widget _row(BuildContext context, Map<String, dynamic> it) {
    final id = '${it['id']}';
    final a = answers[id];
    final note = notes.putIfAbsent(id, () => TextEditingController());
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('${it['label'] ?? ''}${it['required'] == true ? ' *' : ''}', style: AppUi.body),
        const SizedBox(height: 4),
        Wrap(spacing: 8, children: [
          ChoiceChip(label: const Text('OK'), selected: a == true, onSelected: (_) { answers[id] = true; onChanged(); }),
          ChoiceChip(label: const Text('Not OK'), selected: a == false, onSelected: (_) { answers[id] = false; onChanged(); }),
        ]),
        if (missing.contains(id))
          Text('Answer this check', style: AppUi.caption.copyWith(color: AppColors.error)),
        if (a == false)
          TextField(controller: note, maxLength: 500, decoration: fieldDecoration('Note')),
      ]),
    );
  }
}

/// The answers for the body: [{itemId, ok, note?}].
List<Map<String, dynamic>> fleetAnswers(Map<String, bool?> answers, Map<String, TextEditingController> notes) => [
      for (final e in answers.entries)
        if (e.value != null)
          {
            'itemId': e.key,
            'ok': e.value,
            if ((notes[e.key]?.text.trim() ?? '').isNotEmpty) 'note': notes[e.key]!.text.trim(),
          },
    ];

/// Fuel % slider with its value.
class FleetFuelSlider extends StatelessWidget {
  final double? value;
  final ValueChanged<double?> onChanged;
  const FleetFuelSlider({super.key, required this.value, required this.onChanged});
  @override
  Widget build(BuildContext context) {
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Row(children: [
        Expanded(child: Text('Fuel level', style: AppUi.caption)),
        Text(value == null ? 'Not set' : '${value!.round()}%', style: AppUi.title),
        if (value != null) IconButton(icon: const Icon(Icons.clear_rounded, size: 18), onPressed: () => onChanged(null)),
      ]),
      Slider(value: value ?? 50, min: 0, max: 100, divisions: 20, onChanged: (v) => onChanged(v)),
    ]);
  }
}

/// A small label: value row for cards.
class FleetKv extends StatelessWidget {
  final String k, v;
  const FleetKv(this.k, this.v, {super.key});
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 2),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          SizedBox(width: 110, child: Text(k, style: AppUi.caption)),
          Expanded(child: Text(v.isEmpty ? '—' : v, style: AppUi.body)),
        ]),
      );
}
