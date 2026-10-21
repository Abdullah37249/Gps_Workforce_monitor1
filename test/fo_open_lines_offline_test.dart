import 'package:flutter_test/flutter_test.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_fo_stock.dart';

// Pixel offline test (21 Oct): offline the kept open order lines showed an order delivered that morning.
void main() {
  final orders = [
    {'id': 'o2', 'code': 'ORD-000002', 'lines': [
      {'orderLineId': 'mango', 'productName': 'Mango Juice', 'openBase': '72'},
      {'orderLineId': 'tea', 'productName': 'Premium Tea', 'openBase': '12'},
    ]},
    {'id': 'o3', 'code': 'ORD-000003', 'lines': [{'orderLineId': 'water', 'openBase': '10'}]},
  ];
  Map<String, dynamic> fill(String line, num base, String at, {String shop = 's1', String ref = 'r1', bool queued = false}) =>
      {'shopId': shop, 'orderLineId': line, 'base': base, 'at': at, 'clientRef': ref, 'queued': queued};

  group('applyFilled', () {
    test('fully delivered order is dropped', () {
      final r = WfFoStock.applyFilled(orders, [fill('mango', 72, 'x'), fill('tea', 12, 'x')]);
      expect(r.map((o) => o['code']), ['ORD-000003']);
    });
    test('partly delivered line shows only what is left', () {
      final r = WfFoStock.applyFilled(orders, [fill('mango', 30, 'x'), fill('mango', 2, 'x')]);
      expect((r.first['lines'] as List).first['openBase'], '40');
      expect((r.first['lines'] as List).length, 2);
    });
    test('over-filled line never goes negative — dropped', () {
      final r = WfFoStock.applyFilled(orders, [fill('water', 15, 'x')]);
      expect(r.map((o) => o['code']), ['ORD-000002']);
    });
    test('nothing filled → unchanged', () {
      expect(WfFoStock.applyFilled(orders, const []), orders);
    });
  });

  group('filledToApply', () {
    final at = DateTime.utc(2026, 10, 21, 10);
    final before = fill('mango', 72, '2026-10-21T09:00:00.000Z');
    final after = fill('tea', 12, '2026-10-21T11:00:00.000Z');
    final queued = fill('water', 5, '2026-10-21T09:00:00.000Z', ref: 'q1', queued: true);
    final other = fill('x', 1, '2026-10-21T11:00:00.000Z', shop: 's2');
    final all = [before, after, queued, other];
    test('kept copy: fills after the copy and queued ones, this shop only', () {
      expect(WfFoStock.filledToApply(all, shopId: 's1', cached: true, cachedAt: at, waiting: {'q1'}), [after, queued]);
    });
    test('kept copy without a time: every fill of the shop', () {
      expect(WfFoStock.filledToApply(all, shopId: 's1', cached: true, waiting: const {}), [before, after, queued]);
    });
    test('fresh reply: only fills still in the queue', () {
      expect(WfFoStock.filledToApply(all, shopId: 's1', cached: false, waiting: {'q1'}), [queued]);
      expect(WfFoStock.filledToApply(all, shopId: 's1', cached: false, waiting: const {}), isEmpty);
    });
  });

  group('keepFilled', () {
    test('fresh reply drops the shop\'s sent fills, keeps queued and recent other shops', () {
      final now = DateTime.utc(2026, 10, 21, 12);
      final sent = fill('mango', 72, '2026-10-21T09:00:00.000Z');
      final q = fill('tea', 1, '2026-10-21T09:00:00.000Z', ref: 'q1', queued: true);
      final recent = fill('x', 1, '2026-10-21T09:00:00.000Z', shop: 's2');
      final old = fill('y', 1, '2026-10-18T09:00:00.000Z', shop: 's2');
      expect(WfFoStock.keepFilled([sent, q, recent, old], shopId: 's1', waiting: {'q1'}, now: now), [q, recent]);
    });
  });
}
