import 'package:flutter_test/flutter_test.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_api.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_field_ops.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_fo_stock.dart';

// v10.10 Field Operations stock, deliveries and orders (§20.6–20.9).
void main() {
  const piece = FoUnit(null, 'Piece', 1);
  const carton = FoUnit('u-ctn', 'Carton', 24);
  const box = FoUnit('u-box', 'Box', 6);
  final units = [piece, box, carton];

  group('quantity text', () {
    test('decimals trimmed', () {
      expect(FoQty.text(58), '58');
      expect(FoQty.text(2.5), '2.5');
      expect(FoQty.text(FoQty.parse('1.000')!), '1');
      expect(FoQty.text(FoQty.parse('0.125')!), '0.125');
    });

    test('largest pack first: 58 Pieces (2 Cartons + 10)', () {
      expect(FoQty.packs('58.000', 'Piece', units), '58 Pieces (2 Cartons + 10)');
    });

    test('exact packs have no remainder', () {
      expect(FoQty.packs('48', 'Piece', units), '48 Pieces (2 Cartons)');
    });

    test('below the largest pack uses the next one', () {
      expect(FoQty.packs('13', 'Piece', units), '13 Pieces (2 Boxes + 1)');
    });

    test('smaller than every pack, or no packs', () {
      expect(FoQty.packs('5', 'Piece', units), '5 Pieces');
      expect(FoQty.packs('500', 'Kg', const [FoUnit(null, 'Kg', 1)]), '500 Kg');
    });

    test('negative balance keeps its sign', () {
      expect(FoQty.packs('-30', 'Piece', units), '-30 Pieces (1 Carton + 6)');
    });
  });

  group('offline ledger', () {
    FoLine line(String p, double q, [FoUnit u = piece]) => FoLine(productId: p, productName: p, unit: u, qty: q);

    test('pending deliveries are taken off the snapshot', () {
      final b = FoLedger.apply({'a': 50, 'b': 10}, [
        {'productId': 'a', 'base': 24},
        {'productId': 'b', 'base': 10},
      ]);
      expect(b['a'], 26);
      expect(b['b'], 0);
    });

    test('a delivery within the balance has no shortfall', () {
      expect(FoLedger.shortfall({'a': 26}, [line('a', 1, carton)]), isEmpty);
    });

    test('two lines of the same product add up', () {
      final s = FoLedger.shortfall({'a': 30}, [line('a', 1, carton), line('a', 7)]);
      expect(s['a'], -1);
    });

    test('a product not held at all is short', () {
      expect(FoLedger.shortfall({}, [line('x', 2)]), {'x': -2});
    });
  });

  group('order line fill (§20.9)', () {
    test('any unit of the product, up to what is open', () {
      final ok = FoLine(productId: 'a', productName: 'A', unit: carton, qty: 1, orderLineId: 'ol1', openBase: 24);
      final over = FoLine(productId: 'a', productName: 'A', unit: carton, qty: 2, orderLineId: 'ol1', openBase: 30);
      expect(FoLedger.fitsOrderLine(ok), isTrue);
      expect(FoLedger.fitsOrderLine(over), isFalse);
    });

    test('an extra line has no limit', () {
      expect(FoLedger.fitsOrderLine(FoLine(productId: 'a', productName: 'A', unit: piece, qty: 999)), isTrue);
    });
  });

  group('request bodies', () {
    test('order line sends orderLineId and no discount (the order price is used)', () {
      final j = FoLine(productId: 'a', productName: 'A', unit: carton, qty: 2, discountPct: 5, orderLineId: 'ol1', openBase: 48).toJson();
      expect(j, {'productId': 'a', 'unitId': 'u-ctn', 'qty': '2', 'orderLineId': 'ol1'});
    });

    test('extra line: base unit has no unitId, discount kept', () {
      final j = FoLine(productId: 'a', productName: 'A', unit: piece, qty: 2.5, discountPct: 3).toJson();
      expect(j, {'productId': 'a', 'qty': '2.5', 'discountPct': 3.0});
    });

    test('only a visit', () {
      expect(WfFoStock.deliveryFields(delivery: false, lines: const []), {'kind': 'only_visit'});
    });

    test('a delivery with an over-balance reason', () {
      final d = WfFoStock.deliveryFields(delivery: true, receiverName: ' Ali ', note: '', overBalanceReason: 'stock came today',
          lines: [FoLine(productId: 'a', productName: 'A', unit: piece, qty: 3)]);
      expect(d['kind'], 'stock_delivery');
      expect(d['delivery'], {
        'receiverName': 'Ali',
        'overBalanceReason': 'stock came today',
        'lines': [{'productId': 'a', 'qty': '3'}],
      });
    });

    test('an order booked after an offline visit names the visit by its clientRef', () {
      final b = WfFoStock.orderBody(clientRef: 'o1', shopId: 's1', visitId: WfFieldOps.refPath('v1'),
          wantedDate: DateTime(2026, 10, 12), note: ' ', recordedAt: DateTime.utc(2026, 10, 9, 8),
          lines: [FoLine(productId: 'a', productName: 'A', unit: box, qty: 1)]);
      expect(b, {
        'clientRef': 'o1',
        'recordedAt': '2026-10-09T08:00:00.000Z',
        'shopId': 's1',
        'visitId': '{ref:v1}',
        'wantedDate': '2026-10-12',
        'lines': [{'productId': 'a', 'unitId': 'u-box', 'qty': '1'}],
      });
      expect(WfFieldOps.hasBodyRef(b), isTrue);
      expect(WfFieldOps.swapBodyRefs(b, (r) => r == 'v1' ? 'visit-9' : null)!['visitId'], 'visit-9');
      expect(WfFieldOps.swapBodyRefs(b, (_) => null), isNull);   // waits while the visit is not sent
    });

    test('409 OVER_BALANCE names the product and balance', () {
      const e = WfApiError(409, 'OVER_BALANCE', 'Not enough stock', data: {'code': 'OVER_BALANCE', 'productId': 'a', 'balance': '4.000'});
      expect(WfFoStock.overBalanceOf(e), ('a', '4.000'));
      const e2 = WfApiError(409, 'OVER_BALANCE', 'x', data: {'productId': 'b', 'balance': '0', 'field': 'lines.0.qty'});
      expect(WfFoStock.overBalanceOf(e2), ('b', '0'));
    });
  });

  test('balance units {name,size} largest first give the pack text', () {
    final u = WfFoStock.unitsOfBalance({'units': [{'name': 'Carton', 'size': '24.000'}, {'name': 'Piece', 'size': '1.000'}]});
    expect(FoQty.packs('58.000', 'Piece', u), '58 Pieces (2 Cartons + 10)');
  });

  test('catalogue units: base unit added and sorted by size', () {
    final u = WfFoStock.unitsOf({'baseUnit': 'Piece', 'price': '10', 'units': [
      {'id': 'u-ctn', 'name': 'Carton', 'size': '24.000', 'price': '230'},
      {'id': 'u-box', 'name': 'Box', 'size': '6'},
    ]});
    expect([for (final x in u) x.name], ['Piece', 'Box', 'Carton']);
    expect(u.first.id, isNull);
    expect(u.last.size, 24);
    expect(u.last.price, 230);
    // the server's own units[0] base unit (id null, size "1") is not duplicated
    final v = WfFoStock.unitsOf({'units': [{'id': null, 'name': 'Piece', 'size': '1'}, {'id': 'c', 'name': 'Carton', 'size': '12'}]});
    expect([for (final x in v) x.name], ['Piece', 'Carton']);
  });
}
