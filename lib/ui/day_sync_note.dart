// Late-synced day note (Work-Force Dev, 5 Nov, MOBILE_API §18.12.1): the old status struck
// through (delayed), the server's label, and when the records arrived. Wraps on narrow phones.
import 'package:flutter/material.dart';

import '../AppColors.dart';
import '../Services/wf_day_status.dart';

class DaySyncNote extends StatelessWidget {
  final Map day;
  final String currentStatus;   // the status words shown on the card now
  const DaySyncNote({super.key, required this.day, required this.currentStatus});

  @override
  Widget build(BuildContext context) {
    final s = daySync(day);
    if (s == null) return const SizedBox.shrink();
    final small = TextStyle(fontSize: 12.5, color: AppColors.textSecondary);
    return Padding(
      padding: const EdgeInsets.only(top: 6),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        if (s.showsOriginal)
          Text.rich(TextSpan(style: small, children: [
            TextSpan(text: dayStatusName(s.originalStatus!),
                style: const TextStyle(decoration: TextDecoration.lineThrough)),
            TextSpan(text: '  →  $currentStatus', style: const TextStyle(fontWeight: FontWeight.w700)),
          ])),
        Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Padding(padding: const EdgeInsets.only(top: 1, right: 6),
              child: Icon(Icons.cloud_sync_outlined, size: 15, color: AppColors.warning)),
          Expanded(child: Text(s.label,
              style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: AppColors.warning))),
        ]),
        if (s.receivedLine != null) Text(s.receivedLine!, style: small),
      ]),
    );
  }
}
