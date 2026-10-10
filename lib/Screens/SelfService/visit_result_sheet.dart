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

/// v10.11 (run 1 SC8): where a visit's day is against today — -1 past, 0 today, 1 future
/// (null day = today: the server decides).
int visitDayRelation(DateTime? day, DateTime now) {
  if (day == null) return 0;
  final d = DateTime(day.year, day.month, day.day), t = DateTime(now.year, now.month, now.day);
  return d.isBefore(t) ? -1 : d.isAfter(t) ? 1 : 0;
}

/// v10.11 (run 1 SC8): POST /visits/:id/result 'done' is taken only on the visit's day. The
/// server's 409 codes in plain words (null for any other code).
String? visitRefusalText(String code) => switch (code) {
      'VISIT_NOT_YET' => 'This visit is for a later day. You can mark it done only on its day.',
      'VISIT_DAY_PASSED' => "This visit's day has passed, so it can't be marked done. Report it as not done or rescheduled.",
      'VISIT_CANCELLED' => 'This visit was cancelled by your office.',
      _ => null,
    };

/// Returns {outcome, reason, notes, photos: [base64 JPEG…]} or null when cancelled.
/// v10.11 (run 1 SC8): [allowDone] false (a past visit) offers only Not done / Rescheduled.
Future<Map<String, dynamic>?> showVisitResultSheet(BuildContext context, String placeName, {bool allowDone = true}) {
  return showModalBottomSheet<Map<String, dynamic>>(
    context: context,
    isScrollControlled: true,
    builder: (c) => Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.of(c).viewInsets.bottom),
      child: _VisitResultForm(placeName: placeName, allowDone: allowDone),
    ),
  );
}

class _VisitResultForm extends StatefulWidget {
  final String placeName;
  final bool allowDone;
  const _VisitResultForm({required this.placeName, this.allowDone = true});
  @override
  State<_VisitResultForm> createState() => _VisitResultFormState();
}

class _VisitResultFormState extends State<_VisitResultForm> {
  late String _outcome = widget.allowDone ? 'done' : 'not_done';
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
              segments: [for (final e in kVisitOutcomes.entries) if (widget.allowDone || e.key != 'done') ButtonSegment(value: e.key, label: Text(e.value))],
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
