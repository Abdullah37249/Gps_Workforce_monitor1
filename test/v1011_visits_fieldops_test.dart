// v10.11 (run 1 F3/F7/SC8): My stock day table, visit detail, visit day rules.
import 'package:flutter_test/flutter_test.dart';
import 'package:GPS_Workforce_Monitor/Screens/SelfService/visit_result_sheet.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_api.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_field_ops.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_fo_stock.dart';

void main() {
  test('F3: a product at 0 stays in the day table (position, not balances)', () {
    final rows = WfFoStock.position({
      'balances': [{'productId': 'a', 'productName': 'Tea', 'balance': 5}],
      'position': [
        {'productId': 'a', 'productName': 'Tea', 'opening': 5, 'issued': 0, 'delivered': 0, 'closing': 5},
        {'productId': 'r', 'productName': 'Roxie', 'opening': 0, 'issued': 10, 'delivered': 10, 'closing': 0},
      ],
    });
    expect(rows.map((r) => r['productName']), ['Tea', 'Roxie']);
  });

  test('F7: photo url on our server', () {
    expect(WfFieldOps.photoUrl('/field-ops/visits/1/photos/f', 'https://x/api'), 'https://x/api/field-ops/visits/1/photos/f');
    expect(WfFieldOps.photoUrl('https://y/p', 'https://x'), 'https://y/p');
  });

  test('SC8: day relation and messages', () {
    final now = DateTime(2026, 10, 10, 15);
    expect(visitDayRelation(DateTime(2026, 10, 9), now), -1);
    expect(visitDayRelation(DateTime(2026, 10, 10), now), 0);
    expect(visitDayRelation(DateTime(2026, 10, 11), now), 1);
    expect(visitDayRelation(null, now), 0);
    for (final c in ['VISIT_NOT_YET', 'VISIT_DAY_PASSED', 'VISIT_CANCELLED']) {
      expect(visitRefusalText(c), isNotNull);
      // final refusals: dropped from the queue, never retried
      expect(WfApi.outcomeOf(409, '{"code":"$c"}'), 'refused');
    }
    expect(visitRefusalText('X'), isNull);
  });
}
