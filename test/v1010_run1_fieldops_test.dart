import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:GPS_Workforce_Monitor/Screens/FieldOps/fo_stock_widgets.dart';
import 'package:GPS_Workforce_Monitor/Screens/FieldOps/fo_widgets.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_field_ops.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_fo_stock.dart';

// Test run 1 (10 Oct 2026) — Field Operations fixes.
void main() {
  group('#11 offline copies are refreshed after a sign-in', () {
    final now = DateTime.utc(2026, 10, 10, 7);
    test('nobody signed in: nothing to download', () {
      expect(WfFieldOps.warmDue(null, null, now), isFalse);
    });
    test('never downloaded, or another employee: due', () {
      expect(WfFieldOps.warmDue(null, 'EMP-1', now), isTrue);
      expect(WfFieldOps.warmDue('EMP-2|${now.toIso8601String()}', 'EMP-1', now), isTrue);
      expect(WfFieldOps.warmDue('garbage', 'EMP-1', now), isTrue);
    });
    test('the same employee: again only after the time limit', () {
      final last = 'EMP-1|${now.subtract(const Duration(hours: 1)).toIso8601String()}';
      expect(WfFieldOps.warmDue(last, 'EMP-1', now), isFalse);
      expect(WfFieldOps.warmDue(last, 'EMP-1', now.add(const Duration(hours: 2))), isTrue);
    });
  });

  group('#9 visit evidence belongs to the GPS fix, not to Save', () {
    test('elapsedMs moves back by the age of the fix; anchor kept', () {
      final e = {'bootId': 7, 'elapsedMs': 100000, 'anchor': {'serverTime': 'x', 'elapsedMs': 50000, 'bootId': 7}};
      final out = WfFieldOps.evidenceAged(e, const Duration(seconds: 30));
      expect(out['elapsedMs'], 70000);
      expect(out['bootId'], 7);
      expect(out['anchor'], e['anchor']);
    });
    test('a fresh fix (or a clock that went back) changes nothing; never below 0', () {
      final e = {'bootId': 1, 'elapsedMs': 1000};
      expect(WfFieldOps.evidenceAged(e, Duration.zero), e);
      expect(WfFieldOps.evidenceAged(e, const Duration(seconds: -5)), e);
      expect(WfFieldOps.evidenceAged(e, const Duration(seconds: 5))['elapsedMs'], 0);
    });
  });

  group('WF #10 stock receive has a time', () {
    test('recordedAt is sent with the stable clientRef', () {
      final b = WfFoStock.receiveBody('doc-1', DateTime.utc(2026, 10, 10, 6, 20));
      // 26 Oct: the server takes only a UUID; the same doc always gives the same ref
      expect(b['clientRef'], matches(RegExp(r'^[0-9a-f]{8}-[0-9a-f]{4}-5[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$')));
      expect(b['clientRef'], WfFoStock.receiveBody('doc-1', DateTime.utc(2026, 10, 11))['clientRef']);
      expect(b['clientRef'], isNot(WfFoStock.receiveRef('doc-2')));
      expect(b['recordedAt'], startsWith('2026-10-10T06:20:00'));
    });
  });

  group('F11 units and prices', () {
    test('plural units', () {
      expect(FoQty.qtyUnit(20, 'Piece'), '20 Pieces');
      expect(FoQty.qtyUnit(1, 'Piece'), '1 Piece');
      expect(FoQty.qtyUnit(0, 'Piece'), '0 Pieces');
      expect(FoQty.qtyUnit(2, 'Box'), '2 Boxes');
      expect(FoQty.qtyUnit(3, 'Battery'), '3 Batteries');
      expect(FoQty.qtyUnit(5, 'PCS'), '5 PCS');
      expect(FoQty.qtyUnit(5, 'Kg'), '5 Kg');
      expect(FoQty.qtyUnit(5, 'Bags'), '5 Bags');
    });
    test('price text names the currency when known', () {
      expect(foPriceText(15, 'Piece', 'PKR'), 'Rs. 15 per Piece');
      expect(foPriceText(15, 'Piece', null), '15 per Piece');
    });
    test('the catalogue currency, else the last one seen', () async {
      expect(WfFoStock.currency({'currency': 'PKR'}), 'PKR');
    });
  });

  group('F6 a return never goes above the stock held', () {
    const piece = FoUnit(null, 'Piece', 1);
    const carton = FoUnit('c', 'Carton', 24);
    FoLine l(double q, [FoUnit u = piece]) => FoLine(productId: 'p', productName: 'Beleni', unit: u, qty: q);
    test('up to the balance is fine', () {
      expect(foOverHeldError(l(20), 20, 'Piece'), isNull);
      expect(foOverHeldError(l(20), null, 'Piece'), isNull);   // not a return
    });
    test('above it is refused with what is held', () {
      expect(foOverHeldError(l(999), 20, 'Piece'), 'You hold only 20 Pieces.');
      expect(foOverHeldError(l(1, carton), 20, 'Piece'), 'You hold only 20 Pieces.');
      expect(foOverHeldError(l(1), 0, 'Piece'), 'You hold none of this product.');
    });
  });

  group('#19 today\'s position', () {
    test('snake_case rows and other lists are read and merged by product', () {
      final rows = WfFoStock.positionRows({
        'position': [
          {'productId': 'b', 'productName': 'Beleni', 'opening': '20', 'delivered': '0', 'closing': '20'},
        ],
        'todayPosition': {
          'items': [
            {'product_id': 'r', 'product_name': 'Roxie', 'issued_base': '10', 'delivered_base': '10', 'closing': '0'},
            {'product_id': 'b', 'transfer_in': '0'},
          ],
        },
      });
      expect(rows.length, 2);
      expect(rows[0]['productName'], 'Beleni');
      expect(rows[0]['transferIn'], '0');
      expect(rows[1]['productName'], 'Roxie');
      expect(rows[1]['issued'], '10');
      expect(rows[1]['delivered'], '10');
      expect(WfFoStock.position({'position': rows}).length, 2);
    });
    test('no position: empty', () {
      expect(WfFoStock.positionRows({}), isEmpty);
    });
  });

  group('F10 / F12 map and distances', () {
    test('allowed distance is explained the same way everywhere', () {
      expect(foAllowedText(100, 30, 19), 'shop 100 m + GPS 19 m = 119 m');
      expect(foAllowedText(100, 30, 45), 'shop 100 m + GPS 30 m = 130 m');
      expect(foAllowedText(100, 30, null), 'shop 100 m + GPS 30 m = 130 m');
    });
    test('pins at the same place are stepped apart', () {
      final steps = foPinSteps([(32.5014, 74.4978), (32.50141, 74.49781), (32.6, 74.6), (32.50142, 74.4978)]);
      expect(steps, [0, 1, 0, 2]);
    });
  });

  group('F2 the main button is off while a sheet is open and just after', () {
    testWidgets('sheetBusy until the settle time has passed', (tester) async {
      final key = GlobalKey<_ProbeState>();
      await tester.pumpWidget(MaterialApp(home: _Probe(key: key)));
      final s = key.currentState!;
      expect(s.sheetBusy, isFalse);
      final done = s.guardSheet<int>(() => showModalBottomSheet<int>(
          context: s.context, builder: (c) => TextButton(onPressed: () => Navigator.pop(c, 1), child: const Text('Add'))));
      await tester.pumpAndSettle();
      expect(s.sheetBusy, isTrue);
      await tester.tap(find.text('Add'));
      await tester.pumpAndSettle();
      expect(await done, 1);
      expect(s.sheetBusy, isTrue);   // the second tap of a double tap still finds it off
      await tester.pump(FoSheetGuard.settle);
      expect(s.sheetBusy, isFalse);
    });
  });

  group('F2 the quantity sheet answers once', () {
    testWidgets('a double tap on Add returns one line and closes once', (tester) async {
      final results = <FoLine?>[];
      await tester.pumpWidget(MaterialApp(home: Builder(builder: (context) => Scaffold(
        body: Center(child: TextButton(
          onPressed: () async => results.add(await foEditLine(context, productId: 'p', productName: 'Beleni',
              units: const [FoUnit(null, 'Piece', 1)])),
          child: const Text('open'),
        )),
      ))));
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField).first, '10');
      await tester.tap(find.text('Add'));
      await tester.tap(find.text('Add'), warnIfMissed: false);
      await tester.pumpAndSettle();
      expect(results.length, 1);
      expect(results.single?.qty, 10);
      expect(find.text('open'), findsOneWidget);   // the screen under the sheet is still there
    });
  });
}

class _Probe extends StatefulWidget {
  const _Probe({super.key});
  @override
  State<_Probe> createState() => _ProbeState();
}

class _ProbeState extends State<_Probe> with FoSheetGuard {
  @override
  Widget build(BuildContext context) => const Scaffold(body: SizedBox());
}
