// ═══════════════════════════════════════════════════════════════════════════
// visit_result_sheet.dart — the result of a planned visit (v7)
//
// Asked when the employee completes a visit on the schedule screen, then sent
// to OUR server: POST /mobile/visits/:visitId/result {outcome done | not_done |
// rescheduled, reason (required unless done), notes, photoFileIds}. The photos
// go first to POST /mobile/files kind=visit_photo. HR sees the result on the
// Scheduler in the portal.
// ═══════════════════════════════════════════════════════════════════════════
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';

import '../../AppColors.dart';
import '../../ui/app_ui.dart';
import 'self_service_ui.dart';

const Map<String, String> kVisitOutcomes = {'done': 'Done', 'not_done': 'Not done', 'rescheduled': 'Rescheduled'};

/// Returns {outcome, reason, notes, photos: [base64 JPEG…]} or null when cancelled.
Future<Map<String, dynamic>?> showVisitResultSheet(BuildContext context, String placeName) {
  return showModalBottomSheet<Map<String, dynamic>>(
    context: context,
    isScrollControlled: true,
    builder: (c) => Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.of(c).viewInsets.bottom),
      child: _VisitResultForm(placeName: placeName),
    ),
  );
}

class _VisitResultForm extends StatefulWidget {
  final String placeName;
  const _VisitResultForm({required this.placeName});
  @override
  State<_VisitResultForm> createState() => _VisitResultFormState();
}

class _VisitResultFormState extends State<_VisitResultForm> {
  String _outcome = 'done';
  final _reason = TextEditingController();
  final _notes = TextEditingController();
  final List<String> _photos = [];   // base64 JPEG (kept with the queued action when offline)
  String? _error;

  @override
  void dispose() {
    _reason.dispose();
    _notes.dispose();
    super.dispose();
  }

  Future<void> _photo() async {
    final x = await ImagePicker().pickImage(source: ImageSource.camera, imageQuality: 60, maxWidth: 1280);
    if (x == null) return;
    final b = await x.readAsBytes();
    if (!mounted) return;   // v10.5: the screen may be closed by now
    setState(() => _photos.add(base64Encode(b)));
  }

  void _save() {
    if (_outcome != 'done' && _reason.text.trim().isEmpty) {
      setState(() => _error = 'Give the reason');
      return;
    }
    Navigator.pop(context, {
      'outcome': _outcome,
      'reason': _reason.text.trim(),
      'notes': _notes.text.trim(),
      'photos': _photos,
    });
  }

  @override
  Widget build(BuildContext context) => SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Text('Visit result', style: AppUi.title.copyWith(fontSize: 18, fontWeight: FontWeight.w800, letterSpacing: -0.2)),
            Text(widget.placeName, style: AppUi.caption),
            const SizedBox(height: 12),
            SegmentedButton<String>(
              segments: [for (final e in kVisitOutcomes.entries) ButtonSegment(value: e.key, label: Text(e.value))],
              selected: {_outcome},
              onSelectionChanged: (s) => setState(() { _outcome = s.first; _error = null; }),
            ),
            const SizedBox(height: 12),
            if (_outcome != 'done') ...[
              TextField(controller: _reason, maxLength: 300, decoration: fieldDecoration('Reason', helper: _error)),
              const SizedBox(height: 4),
            ],
            TextField(controller: _notes, maxLength: 2000, minLines: 2, maxLines: 5, decoration: fieldDecoration('Notes (optional)', hint: 'e.g. order taken, stock checked')),
            const SizedBox(height: 8),
            Wrap(spacing: 8, runSpacing: 8, children: [
              for (var i = 0; i < _photos.length; i++)
                Stack(children: [
                  ClipRRect(borderRadius: BorderRadius.circular(8),
                      child: Image.memory(base64Decode(_photos[i]), width: 64, height: 64, fit: BoxFit.cover)),
                  Positioned(right: 0, top: 0, child: GestureDetector(
                    onTap: () => setState(() => _photos.removeAt(i)),
                    child: const CircleAvatar(radius: 10, backgroundColor: Colors.black54, child: Icon(Icons.close, size: 12, color: Colors.white)),
                  )),
                ]),
              if (_photos.length < 5)
                InkWell(
                  onTap: _photo,
                  child: Container(width: 64, height: 64,
                      decoration: BoxDecoration(border: Border.all(color: AppColors.border), borderRadius: BorderRadius.circular(8)),
                      child: Icon(Icons.add_a_photo_rounded, color: AppColors.tealLight)),
                ),
            ]),
            const SizedBox(height: 14),
            AppButton(label: 'Save result', icon: Icons.check_rounded, onPressed: _save),
          ]),
        ),
      );
}
