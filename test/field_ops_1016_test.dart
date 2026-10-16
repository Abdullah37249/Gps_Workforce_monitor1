// Field Ops (16 Oct): plan map road route helpers and order remaining maths.
import 'package:GPS_Workforce_Monitor/Services/wf_api.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_field_ops.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('FoPlanRoute', () {
    test('caps points at 27 keeping route order', () {
      final pts = [for (var i = 0; i < 40; i++) [i.toDouble(), 0.0]];
      final c = FoPlanRoute.capPoints(pts);
      expect(c.length, 27);
      expect(c.first[0], 0);
      expect(c.last[0], 26);
      expect(FoPlanRoute.capPoints(pts.sublist(0, 3)).length, 3);
    });
    test('key changes with order', () {
      expect(FoPlanRoute.key([[1, 2], [3, 4]]), isNot(FoPlanRoute.key([[3, 4], [1, 2]])));
      expect(FoPlanRoute.key([[1, 2], [3, 4]]), FoPlanRoute.key([[1, 2], [3, 4]]));
    });
    test('straight line when no geometry', () {
      expect(FoPlanRoute.useStraightLine(null), isTrue);
      expect(FoPlanRoute.useStraightLine(const WfRoute([[1, 2]], 0, 0)), isTrue);
      expect(FoPlanRoute.useStraightLine(const WfRoute([[1, 2], [3, 4]], 0, 0)), isFalse);
    });
    test('estimate label shows only what the reply has', () {
      expect(FoPlanRoute.estimateLabel(12400, 2100), '≈ 12.4 km · about 35 min (estimate)');
      expect(FoPlanRoute.estimateLabel(12400, 0), '≈ 12.4 km (estimate)');
      expect(FoPlanRoute.estimateLabel(0, 4500), 'about 1 h 15 min (estimate)');
      expect(FoPlanRoute.estimateLabel(0, 0), isNull);
      expect(FoPlanRoute.unavailableLabel, 'Route unavailable – straight line');
    });
  });

  group('FoOrderMath', () {
    test('remaining = qty_base − delivered_base', () {
      expect(FoOrderMath.remaining({'qty_base': '24.000', 'delivered_base': '10'}), 14);
      expect(FoOrderMath.remaining({'qty_base': 24}), 24);
      expect(FoOrderMath.remaining({'qty_base': 5, 'delivered_base': 8}), 0);
      expect(FoOrderMath.remaining({}), isNull);
    });
    test('cancelled fulfilment', () {
      expect(FoOrderMath.isCancelled({'cancelled_at': '2026-10-15T10:00:00Z'}), isTrue);
      expect(FoOrderMath.isCancelled({'cancelled_at': null}), isFalse);
      expect(FoOrderMath.isCancelled({}), isFalse);
    });
  });
}
