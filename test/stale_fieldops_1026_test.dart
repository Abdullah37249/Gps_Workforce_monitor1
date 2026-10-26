// 26 Oct (stale-data audit): Field Operations — today's date, kept copies, feature switches.
import 'package:GPS_Workforce_Monitor/Services/wf_field_ops.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_fo_stock.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('WfFieldOps.todayOf', () {
    test('no company date → the phone date (no time)', () {
      expect(WfFieldOps.todayOf(null, DateTime(2026, 10, 26, 23, 59)), DateTime(2026, 10, 26));
    });
    test('same day → that day', () {
      expect(WfFieldOps.todayOf(DateTime(2026, 10, 26), DateTime(2026, 10, 26, 8)), DateTime(2026, 10, 26));
    });
    test('company ahead of the phone → the company date', () {
      expect(WfFieldOps.todayOf(DateTime(2026, 10, 27), DateTime(2026, 10, 26, 23)), DateTime(2026, 10, 27));
    });
    test('app open overnight: phone later than the company date → the phone date', () {
      expect(WfFieldOps.todayOf(DateTime(2026, 10, 25), DateTime(2026, 10, 26, 0, 5)), DateTime(2026, 10, 26));
    });
    test('company date with a time part is cut to the day', () {
      expect(WfFieldOps.todayOf(DateTime(2026, 10, 26, 18), DateTime(2026, 10, 26, 1)), DateTime(2026, 10, 26));
    });
  });

  group('kept copies', () {
    test('isCachedCopy only for _cached: true', () {
      expect(WfFieldOps.isCachedCopy({'_cached': true}), isTrue);
      expect(WfFieldOps.isCachedCopy({'_cached': 'true'}), isFalse);
      expect(WfFieldOps.isCachedCopy({}), isFalse);
    });
    test('planIsFor matches the day, also with a time part', () {
      expect(WfFieldOps.planIsFor({'date': '2026-10-26'}, '2026-10-26'), isTrue);
      expect(WfFieldOps.planIsFor({'date': '2026-10-26T00:00:00.000Z'}, '2026-10-26'), isTrue);
      expect(WfFieldOps.planIsFor({'date': '2026-10-25'}, '2026-10-26'), isFalse);
      expect(WfFieldOps.planIsFor({}, '2026-10-26'), isFalse);
    });
    test('withPricesFrom names an older day only', () {
      expect(WfFoStock.withPricesFrom({'a': 1}, '2026-10-25', '2026-10-26')['_pricesFrom'], '2026-10-25');
      expect(WfFoStock.withPricesFrom({'a': 1}, '2026-10-26', '2026-10-26').containsKey('_pricesFrom'), isFalse);
      expect(WfFoStock.withPricesFrom({'a': 1}, '', '2026-10-26').containsKey('_pricesFrom'), isFalse);
    });
    test('resetMemory clears the company date', () {
      WfFieldOps.companyToday = DateTime(2026, 10, 25);
      WfFieldOps.resetMemory();
      expect(WfFieldOps.companyToday, isNull);
    });
  });

  group('WfFoStock.flagOf', () {
    final homeOn = {'features': {'stock': true, 'orders': true}};
    test('/config on wins', () => expect(WfFoStock.flagOf({'foStock': true}, null, 'foStock', 'stock'), isTrue));
    test('/config off wins over an old saved home that says on', () {
      expect(WfFoStock.flagOf({'foStock': false}, homeOn, 'foStock', 'stock'), isFalse);
    });
    test('/config without the key → the saved home', () {
      expect(WfFoStock.flagOf({}, homeOn, 'foOrders', 'orders'), isTrue);
      expect(WfFoStock.flagOf({}, {'features': {'orders': false}}, 'foOrders', 'orders'), isFalse);
      expect(WfFoStock.flagOf({}, null, 'foOrders', 'orders'), isFalse);
    });
  });
}
