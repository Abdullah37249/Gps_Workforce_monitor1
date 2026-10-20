import 'package:flutter_test/flutter_test.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_api.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_fo_stock.dart';

// §20.7 visit type + stock deliveries, §20.9 deliveries that fill orders.
void main() {
  const piece = FoUnit(null, 'Piece', 1, price: 10);
  const carton = FoUnit('u-ctn', 'Carton', 24, price: 200);
  final units = [piece, carton];

  group('visit body', () {
    test('only visit sends kind only_visit, no delivery', () {
      expect(WfFoStock.deliveryFields(delivery: false, lines: const []), {'kind': 'only_visit'});
    });
    test('delivery carries lines, orderLineId and the offline reason', () {
      final b = WfFoStock.deliveryFields(delivery: true, receiverName: ' Ali ', note: '', overBalanceReason: 'stock in van',
          lines: [FoLine(productId: 'p', productName: 'P', unit: carton, qty: 1.5, orderLineId: 'ol1', openBase: 48)]);
      expect(b['kind'], 'stock_delivery');
      expect(b['delivery'], {'receiverName': 'Ali', 'overBalanceReason': 'stock in van',
        'lines': [{'productId': 'p', 'unitId': 'u-ctn', 'qty': '1.5', 'orderLineId': 'ol1'}]});
    });
  });

  group('errors', () {
    test('line field parsed', () {
      expect(WfFoStock.lineErrorOf('delivery.lines.2.qty'), (2, 'qty'));
      expect(WfFoStock.lineErrorOf('lines.0.orderLineId'), (0, 'orderLineId'));
      expect(WfFoStock.lineErrorOf('delivery.overBalanceReason'), isNull);
      expect(WfFoStock.lineErrorOf(null), isNull);
    });
    test('friendly line texts, never raw', () {
      expect(WfFoStock.lineErrorText('discountPct', maxDiscount: 5), 'Discount can be at most 5%.');
      expect(WfFoStock.lineErrorText('productId'), contains('does not match'));
      expect(WfFoStock.lineErrorText('weird'), 'Please check this line.');
    });
    test('over balance words', () {
      expect(WfFoStock.overBalanceText('Tea', '12.000', 'Piece'), startsWith('You only have 12 Pieces of Tea.'));
      expect(WfFoStock.overBalanceText('Tea', '0', 'Piece'), startsWith('You have none of Tea.'));
    });
    test('feature not entitled', () {
      expect(WfFoStock.notEntitled(const WfApiError(403, 'FEATURE_NOT_ENTITLED', '')), isTrue);
      expect(WfFoStock.notEntitled(const WfApiError(403, 'FORBIDDEN', '')), isFalse);
    });
  });

  group('open order lines', () {
    test('Deliver defaults to the open qty in the order unit when it divides', () {
      final l = WfFoStock.openOrderLine({'orderLineId': 'ol', 'productId': 'p', 'productName': 'P', 'unitId': 'u-ctn',
        'unitSize': '24', 'openBase': '48.000'}, units);
      expect(l.unit.id, 'u-ctn');
      expect(l.qty, 2);
      expect(l.orderLineId, 'ol');
      expect(FoLedger.fitsOrderLine(l), isTrue);
    });
    test('otherwise in the base unit', () {
      final l = WfFoStock.openOrderLine({'orderLineId': 'ol', 'productId': 'p', 'unitId': 'u-ctn', 'unitSize': '24', 'openBase': '30'}, units);
      expect(l.unit.id, isNull);
      expect(l.qty, 30);
    });
  });

  group('estimate', () {
    test('extras at list price less discount, order lines at the order price per base', () {
      final t = WfFoStock.estimateTotal([
        FoLine(productId: 'p', productName: 'P', unit: piece, qty: 3, discountPct: 10),
        FoLine(productId: 'p', productName: 'P', unit: piece, qty: 12, orderLineId: 'ol', openBase: 24),
      ], {'ol': WfFoStock.orderLinePrice({'unitPrice': '240', 'unitSize': '24', 'discountPct': '50'})!});
      expect(t, 27 + 60);
    });
    test('null when a price is missing', () {
      expect(WfFoStock.estimateTotal([FoLine(productId: 'p', productName: 'P', unit: const FoUnit(null, 'Pc', 1), qty: 1)], {}), isNull);
    });
  });

  group('my stock after a delivery', () {
    test('lowered, may go negative, flagged', () {
      final s = WfFoStock.afterDelivery({'balances': [{'productId': 'p', 'balance': '10.000'}, {'productId': 'q', 'balance': '5'}]},
          [FoLine(productId: 'p', productName: 'P', unit: carton, qty: 1), FoLine(productId: 'r', productName: 'R', unit: piece, qty: 2)]);
      final b = {for (final r in WfFoStock.balances(s)) WfFoStock.productId(r): WfFoStock.balanceOf(r)};
      expect(b, {'p': -14, 'q': 5, 'r': -2});
      expect(s['negative'], isTrue);
    });
  });

  group('visits rows', () {
    test('delivery from nested or flat fields', () {
      expect(WfFoStock.rowDelivery({'kind': 'stock_delivery', 'delivery': {'code': 'DLV-000001', 'status': 'cancelled', 'total': null, 'lines': [{}]}}),
          {'code': 'DLV-000001', 'status': 'cancelled', 'total': null, 'overBalance': false, 'lines': 1});
      expect(WfFoStock.rowDelivery({'delivery_code': 'DLV-2'})?['code'], 'DLV-2');
      expect(WfFoStock.rowDelivery({'kind': 'only_visit'}), isNull);
      // server 20 Oct: the list row's `lines` is a count, not an array
      expect(WfFoStock.rowDelivery({'delivery': {'code': 'DLV-3', 'status': 'valid', 'lines': 2}})?['lines'], 2);
      expect(WfFoStock.kindLabel('stock_delivery'), 'Stock delivery');
      expect(WfFoStock.kindLabel(null), 'Only visit');
    });
  });
}
