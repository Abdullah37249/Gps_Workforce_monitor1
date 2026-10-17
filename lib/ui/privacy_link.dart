// Phase 0 (17 Oct audit, Play policy): "Privacy policy" link — shown only when an address is
// known (WfPrivacy); otherwise nothing is drawn.
import 'package:flutter/material.dart';

import '../AppColors.dart';
import '../Services/wf_privacy.dart';

class PrivacyPolicyLink extends StatelessWidget {
  const PrivacyPolicyLink({super.key});

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<String?>(
      future: WfPrivacy.url(),
      builder: (_, snap) {
        if (snap.data == null) return const SizedBox.shrink();
        return TextButton.icon(
          onPressed: WfPrivacy.open,
          icon: Icon(Icons.privacy_tip_outlined, size: 16, color: AppColors.tealLight),
          label: Text('Privacy policy',
              style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: AppColors.tealLight)),
        );
      },
    );
  }
}
