// §7 earlyOut (D-107 C): the sheet shown when the employee clocks out before the shift end.
// "You are leaving N min early", a reason (from /config earlyOutReasons, Arabic name in Arabic)
// and a note (≤ 200 characters, required when the reason needsText). Returns the earlyOut body
// block, or null when cancelled (no clock-out). Built to fit 320 dp at text scale 1.3: the reasons
// wrap, the buttons are stacked full width and the sheet scrolls above the keyboard.
import 'package:flutter/material.dart';

import '../../AppColors.dart';
import '../../Services/wf_early_out.dart';
import '../../Services/wf_travel.dart' show trT;
import '../../ui/app_ui.dart' show AppButton, AppButtonKind;

class EarlyOutSheet extends StatefulWidget {
  final int minutesEarly;
  final List<EarlyOutReason> reasons;
  final int? approvalMinutes;
  const EarlyOutSheet({super.key, required this.minutesEarly, required this.reasons, this.approvalMinutes});

  /// Shows the sheet; the earlyOut block, or null when cancelled.
  static Future<Map<String, dynamic>?> show(BuildContext context,
      {required int minutesEarly, required List<EarlyOutReason> reasons, int? approvalMinutes}) {
    return showModalBottomSheet<Map<String, dynamic>>(
      context: context,
      isScrollControlled: true,
      isDismissible: false,
      enableDrag: false,
      backgroundColor: Theme.of(context).colorScheme.surface,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (_) => EarlyOutSheet(minutesEarly: minutesEarly, reasons: reasons, approvalMinutes: approvalMinutes),
    );
  }

  @override
  State<EarlyOutSheet> createState() => _EarlyOutSheetState();
}

class _EarlyOutSheetState extends State<EarlyOutSheet> {
  EarlyOutReason? _reason;
  final TextEditingController _text = TextEditingController();

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  bool get _ok => _reason != null && WfEarlyOut.textOk(_reason!, _text.text);

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final n = widget.minutesEarly;
    final approval = widget.approvalMinutes;
    final needsApproval = approval != null && approval >= 0 && n > approval;
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.of(context).viewInsets.bottom),
      child: SafeArea(
        top: false,
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(children: [
                Icon(Icons.access_time_rounded, color: AppColors.tealLight),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    trT('You are leaving ${earlyOutAmount(n)} early', 'أنت تغادر قبل $n دقيقة من نهاية الوردية'),
                    style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700),
                  ),
                ),
              ]),
              if (needsApproval) ...[
                const SizedBox(height: 6),
                Text(trT('Your manager will be asked to approve it.', 'سيُطلب من مديرك الموافقة عليها.'),
                    style: theme.textTheme.bodySmall),
              ],
              const SizedBox(height: 14),
              Text(trT('Reason', 'السبب'), style: theme.textTheme.labelLarge),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final r in widget.reasons)
                    ChoiceChip(
                      key: ValueKey('early_out_${r.code}'),
                      label: Text(r.label(), softWrap: true),
                      selected: _reason?.code == r.code,
                      onSelected: (_) => setState(() => _reason = r),
                    ),
                ],
              ),
              const SizedBox(height: 14),
              TextField(
                key: const ValueKey('early_out_text'),
                controller: _text,
                maxLength: WfEarlyOut.maxTextLength,
                minLines: 2,
                maxLines: 4,
                onChanged: (_) => setState(() {}),
                decoration: InputDecoration(
                  labelText: (_reason?.needsText ?? false)
                      ? trT('Note (required)', 'ملاحظة (مطلوبة)')
                      : trT('Note (optional)', 'ملاحظة (اختيارية)'),
                  border: const OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 8),
              AppButton(
                key: const ValueKey('early_out_go'),
                label: trT('Clock out', 'تسجيل الانصراف'),
                kind: AppButtonKind.danger,
                height: 48,
                onPressed: _ok
                    ? () => Navigator.of(context).pop(WfEarlyOut.body(
                        minutesEarly: n, reasonCode: _reason!.code, reasonText: _text.text))
                    : null,
              ),
              const SizedBox(height: 10),
              AppButton(
                key: const ValueKey('early_out_cancel'),
                label: trT('Cancel', 'إلغاء'),
                kind: AppButtonKind.secondary,
                height: 48,
                onPressed: () => Navigator.of(context).pop(),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// "45 min" / "2 h 29 m" (Infinix offline test, 30 Oct: "149 min early" beside "Shift left 2 h 28 m").
String earlyOutAmount(int n) => n < 60 ? '$n min' : (n % 60 == 0 ? '${n ~/ 60} h' : '${n ~/ 60} h ${n % 60} m');
