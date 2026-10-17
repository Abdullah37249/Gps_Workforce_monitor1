// Task Manager (v8): shared bits — task card, status / priority chips, dates.
import '../../ui/app_date_fmt.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../AppColors.dart';
import '../../Services/wf_tasks.dart';
import '../../ui/app_ui.dart';

ChipTone statusTone(Map<String, dynamic> t) {
  if (t['overdue'] == true) return ChipTone.danger;
  return switch ('${t['status']}') {
    'done' => ChipTone.success,
    'in_progress' => ChipTone.info,
    'on_hold' => ChipTone.warning,
    _ => ChipTone.neutral,
  };
}

Widget statusChip(Map<String, dynamic> t) => StatusChip(
      label: t['overdue'] == true ? '${kTaskStatus[t['status']] ?? t['status']} · Overdue' : '${kTaskStatus[t['status']] ?? t['status']}',
      tone: statusTone(t),
      icon: switch ('${t['status']}') {
        'done' => Icons.check_circle_rounded,
        'in_progress' => Icons.play_circle_fill_rounded,
        'on_hold' => Icons.pause_circle_filled_rounded,
        'cancelled' => Icons.cancel_rounded,
        _ => Icons.radio_button_unchecked_rounded,
      },
    );

Color priorityColor(String p) => switch (p) {
      'urgent' => AppColors.error,
      'high' => AppColors.warning,
      'medium' => AppColors.tealLight, // brand teal (was blue)
      _ => AppColors.textMuted,
    };

/// "Due 12 Oct, 5:00 PM" from the company-local "YYYY-MM-DDTHH:mm".
String dueText(dynamic local) {
  final s = '${local ?? ''}';
  final d = DateTime.tryParse(s.length >= 16 ? s.substring(0, 16) : s);
  return d == null ? '' : AppDateFmt.dateTime(d);
}

class TaskCard extends StatelessWidget {
  final Map<String, dynamic> task;
  final VoidCallback onTap;
  const TaskCard({super.key, required this.task, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final t = task;
    final p = '${t['priority']}';
    final people = (t['assignees'] as List? ?? const []).map((a) => '${(a as Map)['name']}').join(', ');
    final total = int.tryParse('${t['checklist_total'] ?? 0}') ?? 0;
    return AppCard(
      onTap: onTap,
      borderColor: t['overdue'] == true ? AppColors.error.withOpacity(0.35) : null,
      padding: EdgeInsets.zero,
      child: IntrinsicHeight(
        child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Container(width: 4, decoration: BoxDecoration(color: priorityColor(p), borderRadius: const BorderRadius.horizontal(left: Radius.circular(AppUi.rCard)))),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 12, 14, 12),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                // v10.11 (run 1 TK2): at a larger text size the status chip moves under the
                // code instead of overflowing the card ("RIGHT OVERFLOWED BY 31 PIXELS")
                Wrap(
                  alignment: WrapAlignment.spaceBetween,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  spacing: 8,
                  runSpacing: 6,
                  children: [
                    Row(mainAxisSize: MainAxisSize.min, children: [
                      Flexible(child: Text('${t['code']}', style: AppUi.mono, maxLines: 1, overflow: TextOverflow.ellipsis)),
                      const SizedBox(width: 8),
                      Flexible(child: Text(kTaskPriority[p] ?? p, maxLines: 1, overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700, color: priorityColor(p)))),
                    ]),
                    FittedBox(fit: BoxFit.scaleDown, child: statusChip(t)),
                  ],
                ),
                const SizedBox(height: 6),
                Text('${t['title']}', style: AppUi.title.copyWith(fontSize: 15)),
                // v9.2 (D-92): a group appears once — everyone's progress plus my own part
                if (t['is_group'] == true) ...[
                  const SizedBox(height: 6),
                  _groupLine(t),
                ],
                const SizedBox(height: 6),
                Wrap(spacing: 12, runSpacing: 4, children: [
                  _meta(Icons.event_rounded, dueText(t['due_local']), t['overdue'] == true ? AppColors.error : null),
                  if (people.isNotEmpty) _meta(t['shared'] == true ? Icons.groups_rounded : Icons.person_rounded, people, null),
                  if (total > 0) _meta(Icons.checklist_rounded, '${t['checklist_done']}/$total', null),
                  if (t['project_code'] != null) _meta(Icons.folder_rounded, '${t['project_code']}', null),
                  // v9 (D-91)
                  if ((int.tryParse('${t['subtask_total'] ?? 0}') ?? 0) > 0 && t['is_group'] != true)
                    _meta(t['is_group'] == true ? Icons.groups_rounded : Icons.account_tree_rounded,
                        '${t['is_group'] == true ? 'People' : 'Subtasks'} ${t['subtask_done'] ?? 0}/${t['subtask_total']} done', null),
                  if (t['milestone_code'] != null) _meta(Icons.flag_rounded, '${t['milestone_code']}', null),
                  if ((int.tryParse('${t['watchers'] ?? 0}') ?? 0) > 0) _meta(Icons.visibility_rounded, '${t['watchers']}', null),
                  if (t['parent_code'] != null) _meta(t['parent_is_group'] == true ? Icons.groups_rounded : Icons.subdirectory_arrow_right_rounded,
                      t['parent_is_group'] == true ? 'group ${t['parent_code']}' : 'of ${t['parent_code']}', null),
                ]),
                if ((int.tryParse('${t['blocked_by_open'] ?? 0}') ?? 0) > 0) ...[
                  const SizedBox(height: 6),
                  const StatusChip(label: 'Blocked', tone: ChipTone.danger, icon: Icons.block_rounded),
                ],
              ]),
            ),
          ),
        ]),
      ),
    );
  }

  Widget _groupLine(Map<String, dynamic> t) {
    final total = int.tryParse('${t['subtask_total'] ?? 0}') ?? 0, done = int.tryParse('${t['subtask_done'] ?? 0}') ?? 0;
    final mine = t['my_assignment'] is Map ? Map<String, dynamic>.from(t['my_assignment'] as Map) : null;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Row(children: [
        Icon(Icons.groups_rounded, size: 15, color: AppColors.tealLight),
        const SizedBox(width: 4),
        Expanded(child: Text('Group task · $total people · $done done', maxLines: 2, overflow: TextOverflow.ellipsis, style: AppUi.caption.copyWith(fontWeight: FontWeight.w700))),
        if (mine != null)
          Flexible(child: Text('You: ${kTaskStatus['${mine['status']}'] ?? mine['status']}', maxLines: 1, overflow: TextOverflow.ellipsis,
              style: AppUi.caption.copyWith(color: AppColors.tealLight, fontWeight: FontWeight.w700))),
      ]),
      const SizedBox(height: 4),
      LinearProgressIndicator(value: total == 0 ? 0 : done / total, minHeight: 4, color: AppColors.tealLight, backgroundColor: AppColors.tealSurface),
    ]);
  }

  Widget _meta(IconData i, String text, Color? c) => Row(mainAxisSize: MainAxisSize.min, children: [
        Icon(i, size: 14, color: c ?? AppColors.textMuted),
        const SizedBox(width: 4),
        Flexible(child: Text(text, style: AppUi.caption.copyWith(color: c), overflow: TextOverflow.ellipsis)),
      ]);
}

/// Asks for a short text (hold / cancel reason, checklist item …); null = cancelled.
Future<String?> askText(BuildContext context, {required String title, String hint = '', bool required = true}) async {
  final c = TextEditingController();
  String? problem;   // v10.11 (run 1 TK20): a too-short reason says so instead of a silent no-op
  final out = await showDialog<String>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, set) => AlertDialog(
        title: Text(title),
        content: TextField(
          controller: c, autofocus: true, maxLines: 3, minLines: 1,
          onChanged: (_) {
            if (problem != null) set(() => problem = null);
          },
          decoration: InputDecoration(hintText: hint, errorText: problem),
        ),
        actions: [
          TextButton(style: _popCancel, onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(
            style: _popPrimary,
            onPressed: () {
              if (required && c.text.trim().length < 2) {
                set(() => problem = 'Write at least 2 characters.');
                return;
              }
              Navigator.pop(ctx, c.text.trim());
            },
            child: const Text('OK'),
          ),
        ],
      ),
    ),
  );
  // v10.10 (audit M15): dispose the per-call controller once the dialog has
  // closed (delayed past its exit animation, which still builds the TextField).
  Future.delayed(const Duration(milliseconds: 500), c.dispose);
  return out;
}


// ── Pop-up style (shared look for every dialog in the app) ──────────────────
final ButtonStyle _popCancel = TextButton.styleFrom(
  foregroundColor: AppColors.textPrimary,
  minimumSize: const Size(96, 48),
  padding: const EdgeInsets.symmetric(horizontal: 20),
  shape: StadiumBorder(side: BorderSide(color: AppColors.border)),
  textStyle: const TextStyle(fontSize: 14.5, fontWeight: FontWeight.w700),
);
final ButtonStyle _popPrimary = FilledButton.styleFrom(
  backgroundColor: AppColors.tealLight,
  foregroundColor: Colors.white,
  minimumSize: const Size(110, 48),
  padding: const EdgeInsets.symmetric(horizontal: 22),
  shape: const StadiumBorder(),
  textStyle: const TextStyle(fontSize: 14.5, fontWeight: FontWeight.w700),
);

// Audit (15 Oct): a saved (offline) copy says so — "Offline copy — last updated <time>".
class OfflineCopyNote extends StatelessWidget {
  final Map<String, dynamic>? data;
  const OfflineCopyNote(this.data, {super.key});

  static bool isOffline(Map<String, dynamic>? d) => d?['_cached'] == true;

  @override
  Widget build(BuildContext context) {
    if (!isOffline(data)) return const SizedBox.shrink();
    final at = DateTime.tryParse('${data?['_savedAt'] ?? ''}')?.toLocal();
    final when = at == null ? '' : ' — last updated ${DateFormat('d MMM, h:mm a').format(at)}';
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Row(children: [
        Icon(Icons.cloud_off_rounded, size: 16, color: AppColors.textMuted),
        const SizedBox(width: 6),
        Expanded(child: Text('Offline copy$when', style: AppUi.caption)),
      ]),
    );
  }
}

// Audit (15 Oct): a small inline note instead of a silently empty section.
// Owner (17 Oct): never an error — a quiet "shows when connected" note, not "Could not load".
Widget loadFailedNote(String what) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Text('${what.isEmpty ? '' : what[0].toUpperCase()}${what.length > 1 ? what.substring(1) : ''} will show here as soon as the phone is connected.',
          style: AppUi.caption.copyWith(color: AppColors.textMuted)),
    );
