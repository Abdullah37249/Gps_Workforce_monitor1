// Owner (21 Oct, Pixel): the beat plan on the Schedule tab and the default sale unit.
import 'package:flutter_test/flutter_test.dart';
import 'package:GPS_Workforce_Monitor/Screens/schedule_filter.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_fo_stock.dart';

void main() {
  group('beatPlanRows', () {
    final plan = {
      'date': '2026-10-21', 'off': null, 'planned': 2,
      'shops': [
        {'shop_id': 's1', 'code': 'SHP-0001', 'name': 'Shop A', 'latitude': 31.5, 'longitude': 74.3, 'beat_code': 'BT-001', 'beat_name': 'North', 'visited': true},
        {'shop_id': 's2', 'code': 'SHP-0002', 'name': 'Shop B', 'beat_code': 'BT-001', 'visited': false},
      ],
    };

    test('shops become Locations rows on the plan date', () {
      final rows = beatPlanRows(plan);
      expect(rows, hasLength(2));
      expect(rows.first['target'], 'beat');
      expect(rows.first['LOCATION_NAME'], 'Shop A');
      expect(rows.first['title'], 'BT-001 · North');
      expect(rows.first['_beat_visited'], isTrue);
      expect(rows.last['_beat_visited'], isFalse);
    });

    test('Daily filter shows them today', () {
      final today = DateTime(2026, 10, 21);
      expect(filterSchedule(beatPlanRows(plan), period: 'Daily', reference: today, today: today), hasLength(2));
      expect(filterSchedule(beatPlanRows(plan), period: 'Daily', reference: today, today: DateTime(2026, 10, 22)), isEmpty);
    });

    test('off day / no shops / null → none', () {
      expect(beatPlanRows(null), isEmpty);
      expect(beatPlanRows({'date': '2026-10-25', 'off': 'weekly_off', 'shops': []}), isEmpty);
      expect(beatPlanRows({'date': '', 'shops': plan['shops']}), isEmpty);
    });
  });

  group('defaultUnitOf', () {
    Map<String, dynamic> item([Map<String, dynamic> extra = const {}]) => {
          'id': 'p2', 'baseUnit': 'Piece', 'price': 10,
          'units': [{'id': 'u-ctn', 'name': 'Carton', 'size': 12}],
          ...extra,
        };

    test('no default named → base unit (as before)', () {
      final i = item();
      expect(WfFoStock.defaultUnitOf(i, WfFoStock.unitsOf(i))!.name, 'Piece');
    });

    test('defaultSaleUnitId / saleUnitId → Carton', () {
      for (final k in ['defaultSaleUnitId', 'saleUnitId', 'default_sale_unit_id']) {
        final i = item({k: 'u-ctn'});
        expect(WfFoStock.defaultUnitOf(i, WfFoStock.unitsOf(i))!.name, 'Carton', reason: k);
      }
    });

    test('units[].isDefaultSale / isDefault → Carton', () {
      for (final k in ['isDefaultSale', 'isDefault']) {
        final i = item({'units': [{'id': 'u-ctn', 'name': 'Carton', 'size': 12, k: true}]});
        expect(WfFoStock.defaultUnitOf(i, WfFoStock.unitsOf(i))!.name, 'Carton', reason: k);
      }
    });

    test('an unknown id falls back to the base unit; no units → null', () {
      final i = item({'defaultSaleUnitId': 'gone'});
      expect(WfFoStock.defaultUnitOf(i, WfFoStock.unitsOf(i))!.name, 'Piece');
      expect(WfFoStock.defaultUnitOf(i, const []), isNull);
    });
  });
}
