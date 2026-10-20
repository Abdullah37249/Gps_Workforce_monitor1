// §33: the small amber "DEMO" pill (Arabic "تجريبي") shown while the company is a demo company.
import 'package:flutter/material.dart';

import '../Services/wf_company_demo.dart';
import '../Services/wf_travel.dart' show trT;

class DemoPill extends StatelessWidget {
  /// Shows the pill even without the stored flag (tests / a known company block).
  final bool? demo;
  const DemoPill({super.key, this.demo});

  @override
  Widget build(BuildContext context) {
    if (demo != null) return demo! ? const _Pill() : const SizedBox.shrink();
    WfCompanyDemo.ensureLoaded();
    return ValueListenableBuilder<bool>(
      valueListenable: WfCompanyDemo.isDemo,
      builder: (_, d, __) => d ? const _Pill() : const SizedBox.shrink(),
    );
  }
}

class _Pill extends StatelessWidget {
  const _Pill();
  @override
  Widget build(BuildContext context) {
    return Container(
      key: const ValueKey('demo_pill'),
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(
        color: const Color(0xFFFFF3D6),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: const Color(0xFFF2B33D)),
      ),
      child: Text(
        trT('DEMO', 'تجريبي'),
        maxLines: 1,
        style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: Color(0xFF8A5A00), letterSpacing: 0.4),
      ),
    );
  }
}
