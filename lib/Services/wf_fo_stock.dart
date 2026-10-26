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
import 'package:uuid/uuid.dart';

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

  /// Pure (test run 1 F11): a unit name for [n] of it — "1 Piece", "20 Pieces", "2 Boxes".
  /// Codes in capitals (PCS, KG) and names that already end in s stay as they are.
  static String unit(num n, String name) {
    final u = name.trim();
    if (u.isEmpty || (n - 1).abs() < 1e-9) return u;
    final last = u.split(' ').last;
    if (last.length < 2 || last == last.toUpperCase() || RegExp(r'[sS.]$').hasMatch(last) || _abbr.contains(last.toLowerCase())) return u;
    if (RegExp(r'(x|ch|sh|z)$', caseSensitive: false).hasMatch(last)) return '${u}es';
    if (RegExp(r'[^aeiou]y$', caseSensitive: false).hasMatch(last)) return '${u.substring(0, u.length - 1)}ies';
    return '${u}s';
  }

  /// Measures written short: never given a plural ending.
  static const Set<String> _abbr = {'kg', 'g', 'gm', 'mg', 'l', 'ml', 'ltr', 'm', 'cm', 'mm', 'km', 'lb', 'oz', 'pc', 'dz', 'doz', 'ft', 'in', 'sqft', 'cft'};

  /// "20 Pieces", "1 Piece".
  static String qtyUnit(num n, String name) => '${text(n)} ${unit(n, name)}'.trim();

  /// "58 Pieces (2 Cartons + 10)" with the largest pack that fits; just "58 Pieces" when none does.
  static String packs(dynamic qtyBase, String baseUnit, List<FoUnit> units) {
    final q = parse(qtyBase) ?? 0;
    final head = qtyUnit(q, baseUnit);
    final packs = units.where((u) => u.id != null && u.size > 1).toList()..sort((a, b) => b.size.compareTo(a.size));
    final abs = q.abs();
    for (final u in packs) {
      if (abs < u.size) continue;
      final n = (abs / u.size + 1e-9).floor();
      final rest = abs - n * u.size;
      final restText = rest.abs() < 1e-9 ? '' : ' + ${text(rest)}';
      return '$head ($n ${unit(n, u.name)}$restText)';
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
  // Pixel offline test (21 Oct): order lines this phone has filled ({shopId, orderLineId, base, at, clientRef, queued})
  static const String _kFilled = 'wf_fo_filled_lines';

  // ── switches ──────────────────────────────────────────────────────────────

  static Future<bool> stockOn() => _flag('foStock', 'stock');
  static Future<bool> ordersOn() => _flag('foOrders', 'orders');

  static Future<bool> _flag(String cfgKey, String homeKey) async {
    final f = await WfFeatures.all();
    return flagOf(f, f.containsKey(cfgKey) ? null : await WfFieldOps.cachedHome(), cfgKey, homeKey);
  }

  /// Pure (26 Oct, stale-data audit): /config decides when it names the switch (a switch turned off
  /// there stayed on from an old saved home); the saved home only when /config does not have it.
  static bool flagOf(Map cfg, Map? home, String cfgKey, String homeKey) {
    if (cfg.containsKey(cfgKey)) return cfg[cfgKey] == true;
    final hf = home?['features'];
    return hf is Map && hf[homeKey] == true;
  }

  /// 26 Oct (stale-data audit): what this account left in memory — called at an account switch / sign-out.
  static void resetMemory() => _lastCurrency = null;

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
      // audit: the saved copy only when offline — a refusal (401/403/5xx) is shown, never hidden
      if (!WfFieldOps.isOffline(e)) rethrow;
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
  /// Today's movement per product. Test run 1 #19: read every shape the answer may use (a list,
  /// or {items|rows}; camelCase or snake_case keys), and never drop a product that moved today.
  static List<Map<String, dynamic>> position(Map<String, dynamic> s) => positionRows(s);

  /// Pure: the position rows with the keys the screen shows (opening, issued, returned, transferIn,
  /// transferOut, adjusted, delivered, closing), merged by product from `position` and
  /// `todayPosition` / `today_position` / `movements`.
  static List<Map<String, dynamic>> positionRows(Map<String, dynamic> s) {
    const alias = {
      'transfer_in': 'transferIn', 'transfer_out': 'transferOut',
      'opening_base': 'opening', 'issued_base': 'issued', 'returned_base': 'returned', 'adjusted_base': 'adjusted',
      'delivered_base': 'delivered', 'closing_base': 'closing', 'deliveredBase': 'delivered', 'issuedBase': 'issued',
      'product_id': 'productId', 'product_name': 'productName', 'base_unit': 'baseUnit',
    };
    final byProduct = <String, Map<String, dynamic>>{};
    final order = <String>[];
    for (final key in const ['position', 'todayPosition', 'today_position', 'movements']) {
      var v = s[key];
      if (v is Map) v = v['items'] ?? v['rows'];
      if (v is! List) continue;
      for (final e in v) {
        if (e is! Map) continue;
        final row = <String, dynamic>{};
        e.forEach((k, val) => row[alias['$k'] ?? '$k'] = val);
        final id = productId(row).isNotEmpty ? productId(row) : productName(row);
        if (id.isEmpty) continue;
        if (!byProduct.containsKey(id)) order.add(id);
        byProduct[id] = {...?byProduct[id], ...row};
      }
    }
    return [for (final id in order) byProduct[id]!];
  }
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
  /// Test run 1 (WF #10): `recordedAt` = the tap, so the trusted-time evidence has a time to check.
  static Future<FoResult> receive(String docId) => WfFieldOps.submitQueued(
      'fo_receive', '/field-ops/stock/docs/$docId/receive', receiveBody(docId, DateTime.now()), const [],
      label: 'Stock received');

  /// Pure: the body of a "Received" tap.
  /// 26 Oct (TAXJA1): the server takes only a UUID as clientRef ("receive-<docId>" got 400
  /// VALIDATION_FAILED). A v5 of the doc id stays stable, so every tap and retry of one doc
  /// sends the same ref (a second receive answers `duplicate`).
  static Map<String, dynamic> receiveBody(String docId, DateTime at) =>
      {'clientRef': receiveRef(docId), 'recordedAt': WfApi.utcIso(at)};

  /// Pure: the stable UUID clientRef of "Received" on [docId].
  static String receiveRef(String docId) => const Uuid().v5(Uuid.NAMESPACE_URL, 'wf:receive-$docId');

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

  /// Without [q] = every active product. 26 Oct (TAXJA1): always asked from the server when online;
  /// the saved copy is only for offline. It was reused all day, so products the office added after
  /// the first open of the day showed only when searched by name. [force] is kept for callers.
  static Future<Map<String, dynamic>> catalog({String? q, bool force = false}) async {
    final prefs = await SharedPreferences.getInstance();
    final today = WfFieldOps.day(DateTime.now());
    try {
      final j = _ok(await WfApi.get('/field-ops/catalog${q == null || q.isEmpty ? '' : '?q=${Uri.encodeQueryComponent(q)}'}'));
      // 26 Oct (stale-data audit): WfApi.get's kept copy (offline / 5xx) is not saved as today's; it says its prices' day
      if (j['_cached'] == true) return withPricesFrom(j, '${j['day'] ?? prefs.getString('${_kCatalog}_day') ?? ''}', today);
      await noteCurrency(j['currency'] ?? j['currencyCode']);   // 26 Oct: the office's currency now
      if (q == null || q.isEmpty) {
        await prefs.setString(_kCatalog, jsonEncode(j));
        await prefs.setString('${_kCatalog}_day', today);
      }
      return j;
    } catch (e) {
      if (!WfFieldOps.isOffline(e)) rethrow;   // audit: as stock()
      final raw = prefs.getString(_kCatalog);
      if (raw == null) rethrow;
      final j = Map<String, dynamic>.from(jsonDecode(raw) as Map);
      final t = (q ?? '').trim().toLowerCase();
      if (t.isNotEmpty) {
        j['items'] = [for (final i in _items(j)) if ('${i['name']} ${i['code'] ?? ''}'.toLowerCase().contains(t)) i];
      }
      return withPricesFrom({...j, '_cached': true}, '${j['day'] ?? prefs.getString('${_kCatalog}_day') ?? ''}', today);
    }
  }

  /// Pure: a saved catalogue copy names the day its prices are from when that is not [today].
  static Map<String, dynamic> withPricesFrom(Map<String, dynamic> j, String day, String today) =>
      {...j, if (day.isNotEmpty && day != today) '_pricesFrom': day};

  static List<Map<String, dynamic>> catalogItems(Map<String, dynamic> c) => _items(c);
  static bool showPrices(Map<String, dynamic> c) => c['showPrices'] == true;

  /// Test run 1 F11: the catalogue's currency ("PKR"); else the last one an order answer named.
  static String? currency(Map<String, dynamic>? c) {
    final v = c?['currency'] ?? c?['currencyCode'];
    return v == null || '$v'.trim().isEmpty ? _lastCurrency : '$v'.trim();
  }

  static String? _lastCurrency;
  static const String _kCurrency = 'wf_fo_currency';

  /// Remembers the currency of an order / stock answer (shown next to catalogue prices).
  static Future<void> noteCurrency(dynamic v) async {
    final c = v == null ? '' : '$v'.trim();
    if (c.isEmpty || c == _lastCurrency) return;
    _lastCurrency = c;
    try { await (await SharedPreferences.getInstance()).setString(_kCurrency, c); } catch (_) {}
  }

  /// The saved currency (after a restart).
  static Future<String?> savedCurrency() async {
    if (_lastCurrency != null) return _lastCurrency;
    try { _lastCurrency = (await SharedPreferences.getInstance()).getString(_kCurrency); } catch (_) {}
    if (_lastCurrency == null) {
      final raw = (await SharedPreferences.getInstance()).getString(_kCatalog);
      if (raw != null) {
        try { final c = jsonDecode(raw) as Map; if (c['currency'] != null) _lastCurrency = '${c['currency']}'; } catch (_) {}
      }
    }
    return _lastCurrency;
  }
  static double maxDiscount(Map<String, dynamic> c) => FoQty.parse(c['maxDiscountPct']) ?? 0;

  /// The units of a catalogue item, base unit first.
  static List<FoUnit> unitsOf(Map item) {
    final l = [for (final u in (item['units'] as List? ?? const [])) if (u is Map) FoUnit.fromJson(u)];
    if (!l.any((u) => u.id == null)) l.insert(0, FoUnit(null, '${item['baseUnit'] ?? item['base_unit'] ?? 'Unit'}', 1, price: FoQty.parse(item['price'])));
    l.sort((a, b) => a.size.compareTo(b.size));
    return l;
  }

  /// Owner (21 Oct, Pixel): the product's default sale unit (Carton for PRD-0002 / PRD-0003),
  /// preselected in the order / delivery sheet — it opened on the base unit. The catalogue key is
  /// not named in MOBILE_API yet, so the common shapes are read: item defaultSaleUnitId /
  /// default_sale_unit_id / saleUnitId / sale_unit_id / defaultUnitId (an id, or a unit name),
  /// then units[].isDefaultSale / is_default_sale / isDefault / is_default / default. None → [units].first.
  static FoUnit? defaultUnitOf(Map item, List<FoUnit> units) {
    if (units.isEmpty) return null;
    for (final k in const ['defaultSaleUnitId', 'default_sale_unit_id', 'saleUnitId', 'sale_unit_id', 'defaultUnitId', 'default_unit_id',
        'defaultSaleUnit', 'default_sale_unit']) {
      var v = item[k];
      if (v is Map) v = v['id'] ?? v['name'];
      final key = v?.toString().trim() ?? '';
      if (key.isEmpty) continue;
      for (final u in units) {
        if (u.id == key) return u;
      }
      for (final u in units) {
        if (u.name.toLowerCase() == key.toLowerCase()) return u;
      }
    }
    for (final u in (item['units'] as List? ?? const [])) {
      if (u is! Map) continue;
      if (!const ['isDefaultSale', 'is_default_sale', 'isDefault', 'is_default', 'default'].any((k) => u[k] == true)) continue;
      final id = u['id']?.toString();
      for (final x in units) {
        if (id != null ? x.id == id : x.name == '${u['name'] ?? u['unitName'] ?? ''}') return x;
      }
    }
    return units.first;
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
  /// Pixel offline test (21 Oct): offline the kept copy (WfReadCache) listed an order that was
  /// fully delivered that morning — the copy is now lowered by every line this phone filled after
  /// the copy was made, and by deliveries still waiting in the queue.
  static Future<List<Map<String, dynamic>>> openOrderLines(String shopId) async {
    final j = _ok(await WfApi.get('/field-ops/shops/$shopId/open-order-lines'));
    final cached = j['_cached'] == true;
    final all = await _filled();
    final waiting = all.any((e) => e['queued'] == true)
        ? {for (final q in await WfFieldOps.queuedItems()) '${(q['body'] as Map?)?['clientRef']}'}
        : const <String>{};
    final use = filledToApply(all, shopId: shopId, cachedAt: cached ? DateTime.tryParse('${j['_cachedAt']}') : null,
        cached: cached, waiting: waiting);
    if (!cached) {
      // a fresh reply already counts every sent delivery: only the queued ones are kept
      final keep = keepFilled(all, shopId: shopId, waiting: waiting, now: DateTime.now().toUtc());
      if (keep.length != all.length) await _saveFilled(keep);
    }
    return applyFilled(_items(j, 'orders'), use);
  }

  /// Pixel offline test (21 Oct): a delivery that fills order lines was sent ([queued] false) or
  /// saved for later ([queued] true) — the shop's open lines go down at once on this phone; online
  /// the kept copy is then asked again from the server.
  static Future<void> rememberFilled(String shopId, String clientRef, List<FoLine> lines, {required bool queued}) async {
    final at = DateTime.now().toUtc().toIso8601String();
    final add = [
      for (final l in lines)
        if (l.orderLineId != null && l.base > 0)
          {'shopId': shopId, 'orderLineId': l.orderLineId, 'base': l.base, 'at': at, 'clientRef': clientRef, 'queued': queued},
    ];
    if (add.isEmpty) return;
    try { await _saveFilled([...await _filled(), ...add]); } catch (_) {}
    if (!queued) {
      try { await openOrderLines(shopId); } catch (_) {}   // offline / refused: the lowered lines stay
    }
  }

  static Future<List<Map<String, dynamic>>> _filled() async {
    try {
      final l = (await SharedPreferences.getInstance()).getStringList(_kFilled) ?? const <String>[];
      return [for (final e in l) Map<String, dynamic>.from(jsonDecode(e) as Map)];
    } catch (_) {
      return [];
    }
  }

  static Future<void> _saveFilled(List<Map<String, dynamic>> l) async =>
      (await SharedPreferences.getInstance()).setStringList(_kFilled, [for (final e in l) jsonEncode(e)]);

  /// Pure (Pixel offline test, 21 Oct): the filled lines that still lower [shopId]'s open lines.
  /// A fresh reply ([cached] false) already counts every sent delivery → only those still in the
  /// queue ([waiting] clientRefs). A kept copy → also everything filled after [cachedAt] (the copy's
  /// time; unknown = all of them).
  static List<Map<String, dynamic>> filledToApply(List<Map<String, dynamic>> all,
      {required String shopId, required bool cached, DateTime? cachedAt, Set<String> waiting = const {}}) {
    return [
      for (final e in all)
        if ('${e['shopId']}' == shopId &&
            ((e['queued'] == true && waiting.contains('${e['clientRef']}')) ||
                (cached && (cachedAt == null || (DateTime.tryParse('${e['at']}')?.isAfter(cachedAt) ?? true)))))
          e,
    ];
  }

  /// Pure (Pixel offline test, 21 Oct): after a fresh reply for [shopId], only its queued fills
  /// stay; other shops' fills stay for two days (their kept copy may still be older).
  static List<Map<String, dynamic>> keepFilled(List<Map<String, dynamic>> all,
      {required String shopId, required Set<String> waiting, required DateTime now}) {
    return [
      for (final e in all)
        if (e['queued'] == true && waiting.contains('${e['clientRef']}'))
          e
        else if ('${e['shopId']}' != shopId &&
            now.difference(DateTime.tryParse('${e['at']}') ?? now) < const Duration(days: 2))
          e,
    ];
  }

  /// Pure (Pixel offline test, 21 Oct): [orders] with each line's openBase lowered by what was
  /// filled; a line with nothing left is dropped, and an order with no line left too — never more
  /// is offered than what is still open.
  static List<Map<String, dynamic>> applyFilled(List<Map<String, dynamic>> orders, List<Map<String, dynamic>> filled) {
    if (filled.isEmpty) return orders;
    final done = <String, double>{};
    for (final e in filled) {
      final id = '${e['orderLineId']}';
      done[id] = (done[id] ?? 0) + (FoQty.parse(e['base']) ?? 0);
    }
    final out = <Map<String, dynamic>>[];
    for (final o in orders) {
      final lines = <Map<String, dynamic>>[];
      for (final l in (o['lines'] as List? ?? const [])) {
        if (l is! Map) continue;
        final m = Map<String, dynamic>.from(l);
        final d = done['${m['orderLineId']}'];
        if (d == null) { lines.add(m); continue; }
        final left = (FoQty.parse(m['openBase']) ?? 0) - d;
        if (left > 1e-9) lines.add({...m, 'openBase': FoQty.text(left)});
      }
      if (lines.isNotEmpty) out.add({...o, 'lines': lines});
    }
    return out;
  }

  /// The shop's open orders, shown before booking a new one.
  static Future<List<Map<String, dynamic>>> shopOrders(String shopId) async =>
      _items(_ok(await WfApi.get('/field-ops/shops/$shopId/orders')));

  /// {counts, items[]} (snake_case items).
  static Future<Map<String, dynamic>> myOrders(DateTime from, DateTime to) async {
    final j = _ok(await WfApi.get('/field-ops/orders?from=${WfFieldOps.day(from)}&to=${WfFieldOps.day(to)}'));
    final first = _items(j).where((o) => o['currency'] != null).firstOrNull;
    if (first != null) await noteCurrency(first['currency']);
    return j;
  }
  static List<Map<String, dynamic>> orderItems(Map<String, dynamic> j) => _items(j);

  static Future<Map<String, dynamic>> order(String id) async {
    final j = _ok(await WfApi.get('/field-ops/orders/$id'));
    await noteCurrency(j['currency']);
    return j;
  }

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
    final top = e.data ?? const {};   // prod v1.9.0 (Work-Force 21 Oct): top level, balance "58.000"
    final det = top['details'] is Map ? top['details'] as Map : const {};
    return ((top['productId'] ?? det['productId'])?.toString(), (top['balance'] ?? det['balance'])?.toString());
  }

  /// §20.7: 403 FEATURE_NOT_ENTITLED — the company has no stock deliveries (hide the choice).
  static bool notEntitled(WfApiError e) => e.status == 403 && e.code == 'FEATURE_NOT_ENTITLED';

  /// Pure (§20.7): "You only have 12 Pieces of Tea 250g." (409 OVER_BALANCE, nothing stored).
  static String overBalanceText(String productName, String? balance, String baseUnit) {
    final b = FoQty.parse(balance) ?? 0;
    final name = productName.trim().isEmpty ? 'this product' : productName.trim();
    if (b <= 1e-9) return 'You have none of $name. Nothing was saved — change the quantity.';
    return 'You only have ${FoQty.qtyUnit(b, baseUnit)} of $name. Nothing was saved — change the quantity.';
  }

  static final RegExp _lineField = RegExp(r'(?:^|\.)lines\.(\d+)\.(\w+)$');

  /// Pure (§20.7 / §20.9): the line a 400 names (`delivery.lines.2.qty`, `lines.2.orderLineId`) →
  /// (index, field); null when the error is not about one line.
  static (int, String)? lineErrorOf(String? field) {
    final m = field == null ? null : _lineField.firstMatch(field.trim());
    if (m == null) return null;
    return (int.parse(m.group(1)!), m.group(2)!);
  }

  /// Pure: the plain words shown under a refused line (never the server's raw text).
  static String lineErrorText(String field, {double? maxDiscount}) => switch (field) {
        'qty' => 'More than is still open on the order, or not a valid quantity. Lower it.',
        'orderLineId' => 'This order is closed, not confirmed yet or for another shop. Remove the line.',
        'productId' => 'This product does not match the order line. Remove the line.',
        'discountPct' => maxDiscount != null && maxDiscount > 0
            ? 'Discount can be at most ${FoQty.text(maxDiscount)}%.' : 'Discounts are not allowed.',
        'unitId' => 'This unit is not available for the product. Choose another unit.',
        _ => 'Please check this line.',
      };

  /// Pure (§20.9): the line an open order line starts with — "Deliver" = what is still open, in the
  /// order's unit when it divides evenly, else in the base unit.
  static FoLine openOrderLine(Map l, List<FoUnit> units) {
    final open = FoQty.parse(l['openBase']) ?? 0;
    final base = units.firstWhere((u) => u.id == null, orElse: () => FoUnit(null, '${l['baseUnit'] ?? ''}', 1));
    var unit = base;
    final uid = l['unitId']?.toString();
    if (uid != null) {
      final ou = units.where((u) => u.id == uid).firstOrNull ?? FoUnit(uid, '${l['unitName'] ?? ''}', FoQty.parse(l['unitSize']) ?? 1);
      final n = ou.size > 0 ? open / ou.size : 0;
      if (ou.size > 0 && (n - n.roundToDouble()).abs() < 1e-9 && n > 0) unit = ou;
    }
    return FoLine(productId: '${l['productId']}', productName: '${l['productName'] ?? ''}', unit: unit,
        qty: double.parse((open / unit.size).toStringAsFixed(3)), orderLineId: '${l['orderLineId']}', openBase: open);
  }

  /// Pure (§20.7): the stock snapshot after a delivery the server accepted — each product's balance
  /// lowered by what was delivered (it may go negative; "My stock" shows it red).
  static Map<String, dynamic> afterDelivery(Map<String, dynamic> stock, List<FoLine> lines) {
    final need = <String, double>{};
    for (final l in lines) {
      need[l.productId] = (need[l.productId] ?? 0) + l.base;
    }
    final rows = <Map<String, dynamic>>[];
    for (final b in balances(stock)) {
      final id = productId(b);
      final n = need.remove(id);
      rows.add(n == null ? b : {...b, 'balance': FoQty.text(balanceOf(b) - n)});
    }
    for (final e in need.entries) {
      final l = lines.firstWhere((x) => x.productId == e.key);
      rows.add({'productId': e.key, 'productName': l.productName, 'balance': FoQty.text(-e.value)});
    }
    return {...stock, 'balances': rows, if (rows.any((r) => balanceOf(r) < -1e-9)) 'negative': true};
  }

  /// After a delivery was sent: the saved "My stock" is lowered at once, then asked again from the server.
  static Future<void> deliverySent(List<FoLine> lines) async {
    try {
      final s = await cachedStock();
      if (s != null) {
        await (await SharedPreferences.getInstance()).setString(_kStock, jsonEncode(afterDelivery(s, lines)));
      }
    } catch (_) {}
    try { await stock(); } catch (_) {}   // offline / refused: the lowered copy stays
  }

  /// Pure (§20.7): the delivery part of a visits row — {code, status, total, overBalance} from
  /// `delivery` or the flat delivery_* fields; null for an "Only visit".
  static Map<String, dynamic>? rowDelivery(Map v) {
    final d = v['delivery'];
    if (d is Map) {
      // prod v1.9.0: GET /visits/:id sends the delivery snake_case (over_balance); total is a string or null
      return {'code': d['code'], 'status': d['status'], 'total': d['total'], 'overBalance': d['overBalance'] == true || d['over_balance'] == true,
        // the list row's `lines` is the line COUNT (server, 20 Oct); a detail may carry the array
        'lines': d['lines'] is List ? (d['lines'] as List).length : d['lines'] is num ? (d['lines'] as num).toInt() : null};
    }
    if (v['delivery_code'] != null) {
      return {'code': v['delivery_code'], 'status': v['delivery_status'], 'total': v['delivery_total'], 'overBalance': v['over_balance'] == true};
    }
    return null;
  }

  /// Pure (§20.9): an open order line's price per BASE unit and its discount — unitPrice is for the
  /// order's unit (unitSize base units). Null when prices are hidden.
  static (double, double)? orderLinePrice(Map l) {
    final p = FoQty.parse(l['unitPrice']);
    if (p == null) return null;
    final size = FoQty.parse(l['unitSize']) ?? 1;
    return (size > 0 ? p / size : p, FoQty.parse(l['discountPct']) ?? 0);
  }

  /// Pure (§20.7): the phone's ESTIMATE of a delivery's total — extras at the unit's list price less
  /// their discount, order lines at the order's price ([orderPrices] by orderLineId). Null when any
  /// line has no price (the server's total is the truth either way).
  static double? estimateTotal(List<FoLine> lines, Map<String, (double, double)> orderPrices) {
    if (lines.isEmpty) return null;
    var t = 0.0;
    for (final l in lines) {
      if (l.orderLineId != null) {
        final op = orderPrices[l.orderLineId];
        if (op == null) return null;
        t += l.base * op.$1 * (1 - op.$2 / 100);
      } else {
        final p = l.unit.price;
        if (p == null) return null;
        t += l.qty * p * (1 - (l.discountPct ?? 0) / 100);
      }
    }
    return double.parse(t.toStringAsFixed(2));
  }

  /// Pure. prod v1.9.0 (Work-Force 21 Oct): a re-send of the same clientRef answers replay:true
  /// (the first send was stored) — a success, not a duplicate; it has no allowed_m.
  static bool isReplay(Map? reply) => reply?['replay'] == true;

  /// Pure: "Only visit" / "Stock delivery".
  static String kindLabel(dynamic kind) => kind == 'stock_delivery' ? 'Stock delivery' : 'Only visit';
}
