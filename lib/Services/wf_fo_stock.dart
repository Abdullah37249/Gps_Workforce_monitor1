// ═════════════════════════════════════════════════════════════════════════════
// WfFoStock — Field Operations stock with employees, deliveries and order booking
// (v10.10, D-115 / D-116, MOBILE_API.md §20.6–20.9)
//
//   Switches   /config.features.foStock · foOrders (also /field-ops/home features.stock / orders)
//   Stock      GET  /field-ops/stock                     balances, today's position, toReceive
//              POST /field-ops/stock/docs/:id/receive    issued stock is "in transit" until received
//              GET  /field-ops/stock/docs(/:id)          my documents (SI / SR / ST / SA)
//              POST /field-ops/stock/returns             return request (409 OVER_BALANCE)
//              POST /field-ops/stock/docs/:id/withdraw   withdraw a return while requested
//   Catalogue  GET  /field-ops/catalog?q                 units[] (id null = base), prices, maxDiscountPct
//   Delivery   POST /field-ops/visits  kind stock_delivery + delivery{lines[…, orderLineId?]}
//              GET  /field-ops/shops/:id/open-order-lines  confirmed orders' open lines (§20.9)
//   Orders     POST /field-ops/orders · GET /field-ops/orders(/:id) · POST /orders/:id/withdraw
//              GET  /field-ops/shops/:id/orders           the shop's open orders before booking
//
// Quantities are text decimals in the product's base unit ("58.000"). Offline, the phone keeps
// a ledger: the last stock snapshot minus deliveries still waiting in the queue; a line that
// takes that balance below zero needs a reason (overBalanceReason, D-115).
// ═════════════════════════════════════════════════════════════════════════════
import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import 'wf_api.dart';
import 'wf_field_ops.dart';

/// A unit of a product: [id] null = the base unit; [size] = how many base units it holds.
class FoUnit {
  final String? id;
  final String name;
  final double size;
  final double? price;
  const FoUnit(this.id, this.name, this.size, {this.price});

  static FoUnit fromJson(Map m) => FoUnit(m['id']?.toString(), '${m['name'] ?? m['unitName'] ?? ''}',
      FoQty.parse(m['size'] ?? m['unitSize']) ?? 1, price: FoQty.parse(m['price']));
}

/// One line the employee is entering (delivery, order or return).
class FoLine {
  final String productId;
  final String productName;
  final FoUnit unit;
  double qty;
  double? discountPct;
  /// §20.9: the confirmed order line this delivery line fills.
  final String? orderLineId;
  /// For an order line: what is still open, in base units.
  final double? openBase;
  String? note;
  FoLine({required this.productId, required this.productName, required this.unit, required this.qty,
      this.discountPct, this.orderLineId, this.openBase, this.note});

  double get base => qty * unit.size;

  Map<String, dynamic> toJson({bool withDiscount = true}) => {
        'productId': productId,
        if (unit.id != null) 'unitId': unit.id,
        'qty': FoQty.text(qty),
        if (withDiscount && discountPct != null && discountPct! > 0 && orderLineId == null) 'discountPct': discountPct,
        if (orderLineId != null) 'orderLineId': orderLineId,
        if (note != null && note!.trim().isNotEmpty) 'note': note!.trim(),
      };
}

/// Quantity text helpers (pure).
class FoQty {
  FoQty._();

  static double? parse(dynamic v) => v is num ? v.toDouble() : double.tryParse('${v ?? ''}'.trim());

  /// "58.000" → "58", "2.500" → "2.5".
  static String text(num v) {
    var s = v.toStringAsFixed(3);
    if (s.contains('.')) s = s.replaceFirst(RegExp(r'\.?0+$'), '');
    return s == '-0' ? '0' : s;
  }

  /// "58 Piece (2 Carton + 10)" with the largest pack that fits; just "58 Piece" when none does.
  static String packs(dynamic qtyBase, String baseUnit, List<FoUnit> units) {
    final q = parse(qtyBase) ?? 0;
    final head = '${text(q)} $baseUnit'.trim();
    final packs = units.where((u) => u.id != null && u.size > 1).toList()..sort((a, b) => b.size.compareTo(a.size));
    final abs = q.abs();
    for (final u in packs) {
      if (abs < u.size) continue;
      final n = (abs / u.size + 1e-9).floor();
      final rest = abs - n * u.size;
      final restText = rest.abs() < 1e-9 ? '' : ' + ${text(rest)}';
      return '$head ($n ${u.name}$restText)';
    }
    return head;
  }
}

/// Over-balance check for an offline delivery (pure): which products would go below zero.
class FoLedger {
  FoLedger._();

  /// [balance] = snapshot minus unsent deliveries (base units, by productId); [lines] = this delivery.
  /// Returns productId → the balance that is short (negative after this delivery).
  static Map<String, double> shortfall(Map<String, double> balance, List<FoLine> lines) {
    final need = <String, double>{};
    for (final l in lines) {
      need[l.productId] = (need[l.productId] ?? 0) + l.base;
    }
    final out = <String, double>{};
    need.forEach((p, n) {
      final left = (balance[p] ?? 0) - n;
      if (left < -1e-9) out[p] = left;
    });
    return out;
  }

  /// Subtracts pending deliveries [pending] ({productId, base}) from [snapshot].
  static Map<String, double> apply(Map<String, double> snapshot, Iterable<Map<String, dynamic>> pending) {
    final out = Map<String, double>.from(snapshot);
    for (final e in pending) {
      final p = '${e['productId']}';
      out[p] = (out[p] ?? 0) - (FoQty.parse(e['base']) ?? 0);
    }
    return out;
  }

  /// §20.9: a line may fill an order line only up to what is open (base units).
  static bool fitsOrderLine(FoLine l) => l.openBase == null || l.base <= l.openBase! + 1e-9;
}

class WfFoStock {
  WfFoStock._();

  static const String _kStock = 'wf_fo_stock';
  static const String _kCatalog = 'wf_fo_catalog';
  static const String _kPending = 'wf_fo_stock_pending';

  // ── switches ──────────────────────────────────────────────────────────────

  static Future<bool> stockOn() => _flag('foStock', 'stock');
  static Future<bool> ordersOn() => _flag('foOrders', 'orders');

  static Future<bool> _flag(String cfgKey, String homeKey) async {
    final f = await WfFeatures.all();
    if (f[cfgKey] == true) return true;
    final h = await WfFieldOps.cachedHome();
    final hf = h?['features'];
    return hf is Map && hf[homeKey] == true;
  }

  static Map<String, dynamic> _ok(dynamic r) => WfFieldOps.decode(r);
  static List<Map<String, dynamic>> _items(Map<String, dynamic> j, [String key = 'items']) {
    final v = j[key];
    return v is List ? [for (final e in v) if (e is Map) Map<String, dynamic>.from(e)] : const [];
  }

  // ── stock ─────────────────────────────────────────────────────────────────

  /// GET /field-ops/stock; offline → the saved copy with `_cached: true`.
  static Future<Map<String, dynamic>> stock() async {
    final prefs = await SharedPreferences.getInstance();
    try {
      final j = _ok(await WfApi.get('/field-ops/stock'));
      await prefs.setString(_kStock, jsonEncode(j));
      return j;
    } catch (e) {
      final raw = prefs.getString(_kStock);
      if (raw == null) rethrow;
      return {...Map<String, dynamic>.from(jsonDecode(raw) as Map), '_cached': true};
    }
  }

  static Future<Map<String, dynamic>?> cachedStock() async {
    final raw = (await SharedPreferences.getInstance()).getString(_kStock);
    if (raw == null) return null;
    try { return Map<String, dynamic>.from(jsonDecode(raw) as Map); } catch (_) { return null; }
  }

  static List<Map<String, dynamic>> balances(Map<String, dynamic> s) => _items(s, 'balances');
  static List<Map<String, dynamic>> position(Map<String, dynamic> s) => _items(s, 'position');
  static List<Map<String, dynamic>> toReceive(Map<String, dynamic> s) => _items(s, 'toReceive');

  static String productId(Map m) => '${m['productId'] ?? m['product_id'] ?? ''}';
  static String productName(Map m) => '${m['productName'] ?? m['product_name'] ?? ''}';
  static String baseUnit(Map m) => '${m['baseUnit'] ?? m['base_unit'] ?? ''}';
  static double balanceOf(Map m) => FoQty.parse(m['balance']) ?? 0;

  /// The ledger: snapshot balances minus deliveries still waiting on this phone.
  static Future<Map<String, double>> offlineBalance() async {
    final s = await cachedStock();
    final snap = <String, double>{
      for (final b in s == null ? const <Map<String, dynamic>>[] : balances(s)) productId(b): balanceOf(b),
    };
    return FoLedger.apply(snap, await _pendingDeliveries());
  }

  /// Deliveries saved offline and still in the queue ({clientRef, productId, base}).
  static Future<List<Map<String, dynamic>>> _pendingDeliveries() async {
    final prefs = await SharedPreferences.getInstance();
    final all = [for (final e in prefs.getStringList(_kPending) ?? const <String>[]) Map<String, dynamic>.from(jsonDecode(e) as Map)];
    final waiting = {for (final q in await WfFieldOps.queuedItems()) '${(q['body'] as Map?)?['clientRef']}'};
    final keep = all.where((e) => waiting.contains('${e['clientRef']}')).toList();
    if (keep.length != all.length) await prefs.setStringList(_kPending, [for (final e in keep) jsonEncode(e)]);
    return keep;
  }

  /// Remembered after a delivery was queued (the ledger subtracts it until it is sent).
  static Future<void> rememberQueuedDelivery(String clientRef, List<FoLine> lines) async {
    final prefs = await SharedPreferences.getInstance();
    final l = prefs.getStringList(_kPending) ?? <String>[];
    for (final x in lines) {
      l.add(jsonEncode({'clientRef': clientRef, 'productId': x.productId, 'base': x.base}));
    }
    await prefs.setStringList(_kPending, l);
  }

  /// Received (no body). Works offline through the queue; captured at a sign-out (§20.6).
  static Future<FoResult> receive(String docId) => WfFieldOps.submitQueued(
      'fo_receive', '/field-ops/stock/docs/$docId/receive', {'clientRef': 'receive-$docId'}, const [],
      label: 'Stock received');

  static Future<List<Map<String, dynamic>>> docs(DateTime from, DateTime to) async =>
      _items(_ok(await WfApi.get('/field-ops/stock/docs?from=${WfFieldOps.day(from)}&to=${WfFieldOps.day(to)}')));

  static Future<Map<String, dynamic>> doc(String id) async => _ok(await WfApi.get('/field-ops/stock/docs/$id'));

  /// Return request; online refusals (409 OVER_BALANCE) are thrown, offline it waits in the queue.
  static Future<FoResult> requestReturn(List<FoLine> lines, {String? note}) => WfFieldOps.submitQueued(
        'fo_return', '/field-ops/stock/returns',
        {'clientRef': WfApi.newRef(), 'recordedAt': WfApi.utcIso(DateTime.now()),
          if (note != null && note.trim().isNotEmpty) 'note': note.trim(),
          'lines': [for (final l in lines) l.toJson(withDiscount: false)]},
        const [], label: 'Stock return');

  /// Units of a balance row: units[{name,size}] largest first (no ids).
  static List<FoUnit> unitsOfBalance(Map b) =>
      [for (final u in (b['units'] as List? ?? const [])) if (u is Map) FoUnit('${u['name']}', '${u['name']}', FoQty.parse(u['size']) ?? 1)];

  static Future<Map<String, dynamic>> withdrawDoc(String id, String reason) async =>
      _ok(await WfApi.post('/field-ops/stock/docs/$id/withdraw', {'reason': reason}));

  // ── catalogue (cached for offline) ────────────────────────────────────────

  /// Without [q] = every active product (cached, refreshed once a day: prices are for `day`).
  static Future<Map<String, dynamic>> catalog({String? q, bool force = false}) async {
    final prefs = await SharedPreferences.getInstance();
    final today = WfFieldOps.day(DateTime.now());
    if ((q == null || q.isEmpty) && !force) {
      final raw = prefs.getString(_kCatalog);
      if (raw != null && prefs.getString('${_kCatalog}_day') == today) {
        try { return Map<String, dynamic>.from(jsonDecode(raw) as Map); } catch (_) {}
      }
    }
    try {
      final j = _ok(await WfApi.get('/field-ops/catalog${q == null || q.isEmpty ? '' : '?q=${Uri.encodeQueryComponent(q)}'}'));
      if (q == null || q.isEmpty) {
        await prefs.setString(_kCatalog, jsonEncode(j));
        await prefs.setString('${_kCatalog}_day', today);
      }
      return j;
    } catch (e) {
      final raw = prefs.getString(_kCatalog);
      if (raw == null) rethrow;
      final j = Map<String, dynamic>.from(jsonDecode(raw) as Map);
      final t = (q ?? '').trim().toLowerCase();
      if (t.isNotEmpty) {
        j['items'] = [for (final i in _items(j)) if ('${i['name']} ${i['code'] ?? ''}'.toLowerCase().contains(t)) i];
      }
      final day = '${j['day'] ?? prefs.getString('${_kCatalog}_day') ?? ''}';
      return {...j, '_cached': true, if (day.isNotEmpty && day != today) '_pricesFrom': day};
    }
  }

  static List<Map<String, dynamic>> catalogItems(Map<String, dynamic> c) => _items(c);
  static bool showPrices(Map<String, dynamic> c) => c['showPrices'] == true;
  static double maxDiscount(Map<String, dynamic> c) => FoQty.parse(c['maxDiscountPct']) ?? 0;

  /// The units of a catalogue item, base unit first.
  static List<FoUnit> unitsOf(Map item) {
    final l = [for (final u in (item['units'] as List? ?? const [])) if (u is Map) FoUnit.fromJson(u)];
    if (!l.any((u) => u.id == null)) l.insert(0, FoUnit(null, '${item['baseUnit'] ?? item['base_unit'] ?? 'Unit'}', 1, price: FoQty.parse(item['price'])));
    l.sort((a, b) => a.size.compareTo(b.size));
    return l;
  }

  /// Units of [productId] from the saved catalogue (for "2 Carton + 10").
  static Future<List<FoUnit>> savedUnits(String productId) async {
    final raw = (await SharedPreferences.getInstance()).getString(_kCatalog);
    if (raw == null) return const [];
    try {
      for (final i in _items(Map<String, dynamic>.from(jsonDecode(raw) as Map))) {
        if ('${i['id']}' == productId) return unitsOf(i);
      }
    } catch (_) {}
    return const [];
  }

  /// The company's discount limit from the saved catalogue (0 = no discounts).
  static Future<double> savedMaxDiscount() async {
    final raw = (await SharedPreferences.getInstance()).getString(_kCatalog);
    if (raw == null) return 0;
    try { return maxDiscount(Map<String, dynamic>.from(jsonDecode(raw) as Map)); } catch (_) { return 0; }
  }

  static Future<bool> savedShowPrices() async {
    final raw = (await SharedPreferences.getInstance()).getString(_kCatalog);
    if (raw == null) return false;
    try { return showPrices(Map<String, dynamic>.from(jsonDecode(raw) as Map)); } catch (_) { return false; }
  }

  static Future<Map<String, List<FoUnit>>> savedUnitsAll() async {
    final raw = (await SharedPreferences.getInstance()).getString(_kCatalog);
    if (raw == null) return const {};
    try {
      return {for (final i in _items(Map<String, dynamic>.from(jsonDecode(raw) as Map))) '${i['id']}': unitsOf(i)};
    } catch (_) {
      return const {};
    }
  }

  // ── orders ────────────────────────────────────────────────────────────────

  /// §20.9: the shop's confirmed orders with open lines (oldest first); offline → empty.
  static Future<List<Map<String, dynamic>>> openOrderLines(String shopId) async =>
      _items(_ok(await WfApi.get('/field-ops/shops/$shopId/open-order-lines')), 'orders');

  /// The shop's open orders, shown before booking a new one.
  static Future<List<Map<String, dynamic>>> shopOrders(String shopId) async =>
      _items(_ok(await WfApi.get('/field-ops/shops/$shopId/orders')));

  /// {counts, items[]} (snake_case items).
  static Future<Map<String, dynamic>> myOrders(DateTime from, DateTime to) async =>
      _ok(await WfApi.get('/field-ops/orders?from=${WfFieldOps.day(from)}&to=${WfFieldOps.day(to)}'));
  static List<Map<String, dynamic>> orderItems(Map<String, dynamic> j) => _items(j);

  static Future<Map<String, dynamic>> order(String id) async => _ok(await WfApi.get('/field-ops/orders/$id'));

  static Future<Map<String, dynamic>> withdrawOrder(String id, String reason) async =>
      _ok(await WfApi.post('/field-ops/orders/$id/withdraw', {'reason': reason}));

  /// The body of an order (pure; [visitId] may be `{ref:<visit clientRef>}` for a visit made offline).
  static Map<String, dynamic> orderBody({required String clientRef, required String shopId, String? visitId,
      DateTime? wantedDate, String? note, required List<FoLine> lines, DateTime? recordedAt}) => {
        'clientRef': clientRef,
        'recordedAt': WfApi.utcIso(recordedAt ?? DateTime.now()),
        'shopId': shopId,
        if (visitId != null) 'visitId': visitId,
        if (wantedDate != null) 'wantedDate': WfFieldOps.day(wantedDate),
        if (note != null && note.trim().isNotEmpty) 'note': note.trim(),
        'lines': [for (final l in lines) l.toJson()],
      };

  /// Books an order (queued when offline or when its visit is still waiting on this phone).
  static Future<FoResult> bookOrder(Map<String, dynamic> body) => WfFieldOps.submitQueued(
      'fo_order', '/field-ops/orders', body, const [],
      label: 'Order', afterQueued: WfFieldOps.hasBodyRef(body));

  /// The delivery part of a visit body (pure). Without the stock feature no `kind` is sent.
  static Map<String, dynamic> deliveryFields({required bool delivery, String? receiverName, String? note,
      String? overBalanceReason, required List<FoLine> lines}) {
    if (!delivery) return {'kind': 'only_visit'};
    return {
      'kind': 'stock_delivery',
      'delivery': {
        if (receiverName != null && receiverName.trim().isNotEmpty) 'receiverName': receiverName.trim(),
        if (note != null && note.trim().isNotEmpty) 'note': note.trim(),
        if (overBalanceReason != null && overBalanceReason.trim().isNotEmpty) 'overBalanceReason': overBalanceReason.trim(),
        'lines': [for (final l in lines) l.toJson()],
      },
    };
  }

  /// 409 OVER_BALANCE {productId, balance} from an online refusal (top level or under details).
  static (String?, String?) overBalanceOf(WfApiError e) {
    final d = e.data ?? const {};   // top level (§20.6)
    return (d['productId']?.toString(), d['balance']?.toString());
  }
}
