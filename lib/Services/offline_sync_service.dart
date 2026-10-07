import 'dart:async';
import 'dart:convert';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:sqflite/sqflite.dart';
import 'package:path/path.dart';

/// Result of a submit attempt.
/// - [online]  : POST succeeded (saved on server).
/// - [offline] : No/failed connection → saved to LOCAL DB, will sync later.
/// - [failed]  : Server reached but rejected the request (e.g. 400 bad data).
enum SyncResult { online, offline, failed }

/// Self-contained offline queue for Add Shop / Shop Visit.
///
/// Behaviour:
///   • On submit → tries to POST. If it succeeds → [SyncResult.online].
///     If there is no internet (timeout / socket error) or the server is
///     down (5xx) → the payload is saved to a local SQLite queue and
///     [SyncResult.offline] is returned.
///   • Call [sync] (e.g. when a screen opens) to flush any pending rows to
///     the server; each row is deleted once it posts successfully.
///
/// Uses its OWN sqlite database (`offline_queue.db`) so it never touches the
/// app's main DBHelper database.
class OfflineSync {
  OfflineSync._();
  static final OfflineSync instance = OfflineSync._();

  static const String _dbName = 'offline_queue.db';
  static const String _addShopTable = 'pending_add_shop';
  static const String _shopVisitTable = 'pending_shop_visit';
  static const String _visitStockTable = 'pending_visit_stock';
  static const Duration _timeout = Duration(seconds: 25);

  // ⚠️ SET THIS: ORDS POST endpoint for the REJECTED shops table.
  // Every shop marked "rejected" during sync is posted here exactly once
  // (original Add Shop payload + reject_reason + rejected_at + status).
  static const String _rejectedShopPostUrl =
      'http://oracle.metaxperts.net/ords/gps_workforce/gpsrejectedshop/post/';
  // Optional: same for rejected visits. Leave empty to skip.
  static const String _rejectedVisitPostUrl = '';

  Database? _db;
  bool _syncing = false;
  StreamSubscription<List<ConnectivityResult>>? _connSub;

  /// Flushes the queue as soon as internet comes back (call once at startup).
  void startConnectivityListener() {
    _connSub?.cancel();
    _connSub = Connectivity().onConnectivityChanged.listen((results) {
      if (results.any((r) => r != ConnectivityResult.none)) {
        debugPrint('🌐 [OFFLINE-SYNC] Connectivity restored — syncing queue');
        sync();
      }
    });
  }

  Future<Database> get _database async {
    if (_db != null) return _db!;
    final path = join(await getDatabasesPath(), _dbName);
    _db = await openDatabase(
      path,
      version: 4, // v2: status + reason; v3: rejected_posted; v4: visit stock queue
      onCreate: (db, version) async {
        for (final t in [_addShopTable, _shopVisitTable, _visitStockTable]) {
          await _createQueueTable(db, t);
        }
      },
      onUpgrade: (db, oldV, newV) async {
        if (oldV < 2) {
          for (final t in [_addShopTable, _shopVisitTable]) {
            try {
              await db.execute(
                  "ALTER TABLE $t ADD COLUMN status TEXT DEFAULT 'pending'");
            } catch (_) {}
            try {
              await db.execute('ALTER TABLE $t ADD COLUMN reason TEXT');
            } catch (_) {}
          }
        }
        if (oldV < 3) {
          for (final t in [_addShopTable, _shopVisitTable]) {
            try {
              await db.execute('ALTER TABLE $t ADD COLUMN rejected_at TEXT');
            } catch (_) {}
            try {
              await db.execute(
                  'ALTER TABLE $t ADD COLUMN rejected_posted INTEGER DEFAULT 0');
            } catch (_) {}
          }
        }
        if (oldV < 4) {
          await _createQueueTable(db, _visitStockTable);
        }
      },
    );
    return _db!;
  }

  static Future<void> _createQueueTable(Database db, String t) => db.execute('''
        CREATE TABLE IF NOT EXISTS $t(
          id INTEGER PRIMARY KEY AUTOINCREMENT,
          url TEXT NOT NULL,
          payload TEXT NOT NULL,
          created_at TEXT,
          status TEXT DEFAULT 'pending',
          reason TEXT,
          rejected_at TEXT,
          rejected_posted INTEGER DEFAULT 0
        )
      ''');

  // ── Public submit APIs ────────────────────────────────────────────────────

  Future<SyncResult> submitAddShop(Map<String, dynamic> body, String url) =>
      _submit(_addShopTable, url, body);

  Future<SyncResult> submitShopVisit(Map<String, dynamic> body, String url) =>
      _submit(_shopVisitTable, url, body);

  /// Stock entered during a shop visit (GPS_SHOP_VISIT_STOCK). The server
  /// ignores repeats of the same visit_uuid, so retries never duplicate rows.
  /// [queueOnly] skips the network attempt (used when the visit itself was
  /// just saved offline, so the user isn't kept waiting for another timeout).
  Future<SyncResult> submitVisitStock(Map<String, dynamic> body, String url,
      {bool queueOnly = false}) async {
    if (!queueOnly) return _submit(_visitStockTable, url, body);
    await _queue(_visitStockTable, url, jsonEncode(body));
    return SyncResult.offline;
  }

  // ── Core submit (POST first, queue on failure) ────────────────────────────

  Future<SyncResult> _submit(
      String table, String url, Map<String, dynamic> body) async {
    final payload = jsonEncode(body);
    try {
      final res = await http
          .post(
        Uri.parse(url),
        headers: {'Content-Type': 'application/json'},
        body: payload,
      )
          .timeout(_timeout);

      debugPrint('📤 [OFFLINE-SYNC] $table POST ${res.statusCode}: ${res.body}');

      if (res.statusCode == 200 || res.statusCode == 201) {
        return SyncResult.online;
      }
      // Server reached but rejected a well-formed request → real error.
      if (res.statusCode >= 400 && res.statusCode < 500) {
        return SyncResult.failed;
      }
      // Server error (5xx) → keep it locally and retry later.
      await _queue(table, url, payload);
      return SyncResult.offline;
    } catch (e) {
      // Timeout / no internet / socket error → save offline.
      debugPrint('📥 [OFFLINE-SYNC] $table saved offline ($e)');
      await _queue(table, url, payload);
      return SyncResult.offline;
    }
  }

  Future<void> _queue(String table, String url, String payload) async {
    final db = await _database;
    await db.insert(table, {
      'url': url,
      'payload': payload,
      'created_at': DateTime.now().toIso8601String(),
    });
  }

  // ── Flush pending rows to the server ──────────────────────────────────────

  /// Tries to post every pending row. Safe to call anytime (e.g. screen init).
  /// Stops early if the device is still offline (rows are kept for next time).
  Future<void> sync() async {
    if (_syncing) return;
    _syncing = true;
    try {
      final db = await _database;
      for (final table in [_addShopTable, _shopVisitTable, _visitStockTable]) {
        final rows = await db.query(table,
            where: "status = 'pending' OR status IS NULL", orderBy: 'id ASC');
        List<Map<String, dynamic>>? serverShops; // loaded once per sync
        for (final row in rows) {
          final id = row['id'];
          final url = row['url'] as String;
          final payload = row['payload'] as String;
          try {
            // Duplicate check for offline-added shops (same rules as the
            // Add Shop screen: CNIC / contact / shop name). If it already
            // exists on the server → mark REJECTED instead of posting.
            if (table == _addShopTable) {
              final body = jsonDecode(payload);
              if (body is Map) {
                final company = (body['company_code'] ?? '').toString();
                serverShops ??= await _fetchServerShops(company);
                final why = _duplicateReason(
                    body.map((k, v) => MapEntry(k.toString(), v)),
                    serverShops);
                if (why != null) {
                  await _markRejected(db, table, id, why);
                  continue;
                }
              }
            }

            final res = await http
                .post(
              Uri.parse(url),
              headers: {'Content-Type': 'application/json'},
              body: payload,
            )
                .timeout(_timeout);

            if (res.statusCode == 200 || res.statusCode == 201) {
              await db.delete(table, where: 'id = ?', whereArgs: [id]);
            } else if (res.statusCode >= 400 && res.statusCode < 500) {
              // Permanently rejected by server → keep the row marked REJECTED
              // so History can show it (it will not be retried).
              await _markRejected(db, table, id,
                  'Server rejected (${res.statusCode}): ${_short(res.body)}');
            } else {
              return; // 5xx → stop, retry whole batch later
            }
          } catch (_) {
            return; // still offline → stop
          }
        }
      }
      // Report rejected records to their own server table (once each).
      await _postRejected(db);
    } finally {
      _syncing = false;
    }
  }

  // ── Post rejected rows to the REJECTED API (auto, once per row) ───────────
  Future<void> _postRejected(Database db) async {
    final targets = <String, String>{
      _addShopTable: _rejectedShopPostUrl,
      _shopVisitTable: _rejectedVisitPostUrl,
    };
    for (final entry in targets.entries) {
      final table = entry.key;
      final url = entry.value;
      if (url.isEmpty) continue;
      final rows = await db.query(
        table,
        where: "status = 'rejected' AND (rejected_posted IS NULL OR rejected_posted = 0)",
        orderBy: 'id ASC',
      );
      for (final row in rows) {
        final id = row['id'];
        Map<String, dynamic> body = {};
        try {
          final d = jsonDecode(row['payload'] as String);
          if (d is Map) body = d.map((k, v) => MapEntry(k.toString(), v));
        } catch (_) {}
        // Photos are NOT sent to the rejected API.
        body.remove('shop_photo');
        body.remove('shopkeeper_photo');
        body.remove('visit_photo');
        body.remove('visit_photo2');
        body['status'] = 'REJECTED';
        body['reject_reason'] = (row['reason'] ?? '').toString();
        body['rejected_at'] = (row['rejected_at'] ??
            row['created_at'] ??
            DateTime.now().toIso8601String())
            .toString();
        body['queued_at'] = (row['created_at'] ?? '').toString();
        try {
          final res = await http
              .post(Uri.parse(url),
              headers: {'Content-Type': 'application/json'},
              body: jsonEncode(body))
              .timeout(_timeout);
          debugPrint('📤 [OFFLINE-SYNC] REJECTED $table #$id POST ${res.statusCode}: ${_short(res.body)}');
          if (res.statusCode == 200 || res.statusCode == 201) {
            await db.update(table, {'rejected_posted': 1},
                where: 'id = ?', whereArgs: [id]);
          } else if (res.statusCode >= 400 && res.statusCode < 500) {
            // Bad request → don't retry forever; keep local record visible.
            await db.update(table, {'rejected_posted': 1},
                where: 'id = ?', whereArgs: [id]);
          } else {
            return; // 5xx → retry next sync
          }
        } catch (_) {
          return; // offline → retry next sync
        }
      }
    }
  }

  // ── Pending count (for optional UI indicator) ─────────────────────────────

  Future<int> pendingCount() async {
    try {
      final db = await _database;
      const w = "WHERE status = 'pending' OR status IS NULL";
      final a = Sqflite.firstIntValue(
          await db.rawQuery('SELECT COUNT(*) FROM $_addShopTable $w')) ??
          0;
      final v = Sqflite.firstIntValue(
          await db.rawQuery('SELECT COUNT(*) FROM $_shopVisitTable $w')) ??
          0;
      final st = Sqflite.firstIntValue(
          await db.rawQuery('SELECT COUNT(*) FROM $_visitStockTable $w')) ??
          0;
      return a + v + st;
    } catch (_) {
      return 0;
    }
  }

  // ── Local queue readers (used by the History screens) ─────────────────────
  // Each returned map: {id, status ('pending' | 'rejected'), reason,
  // created_at, payload (decoded Map)}. Nothing is modified.

  Future<List<Map<String, dynamic>>> localAddShops() => _localRows(_addShopTable);
  Future<List<Map<String, dynamic>>> localShopVisits() => _localRows(_shopVisitTable);
  Future<List<Map<String, dynamic>>> localVisitStocks() => _localRows(_visitStockTable);

  Future<List<Map<String, dynamic>>> _localRows(String table) async {
    try {
      final db = await _database;
      final rows = await db.query(table, orderBy: 'id DESC');
      return rows.map((r) {
        Map<String, dynamic> payload = {};
        try {
          final d = jsonDecode(r['payload'] as String);
          if (d is Map) payload = d.map((k, v) => MapEntry(k.toString(), v));
        } catch (_) {}
        return <String, dynamic>{
          'id': r['id'],
          'status': (r['status'] ?? 'pending').toString(),
          'reason': r['reason'],
          'rejected_at': r['rejected_at'],
          'reported': (r['rejected_posted'] ?? 0) == 1,
          'created_at': r['created_at'],
          'payload': payload,
        };
      }).toList();
    } catch (_) {
      return [];
    }
  }

  /// Remove a local queue row (e.g. user dismisses a rejected record).
  Future<void> removeLocalAddShop(int id) => _remove(_addShopTable, id);
  Future<void> removeLocalShopVisit(int id) => _remove(_shopVisitTable, id);

  Future<void> _remove(String table, int id) async {
    try {
      final db = await _database;
      await db.delete(table, where: 'id = ?', whereArgs: [id]);
    } catch (_) {}
  }

  // ── Internal helpers (rejected / duplicate) ───────────────────────────────

  Future<void> _markRejected(
      Database db, String table, Object? id, String reason) async {
    await db.update(
      table,
      {
        'status': 'rejected',
        'reason': reason,
        'rejected_at': DateTime.now().toIso8601String(),
        'rejected_posted': 0,
      },
      where: 'id = ?',
      whereArgs: [id],
    );
    debugPrint('⛔ [OFFLINE-SYNC] $table #$id rejected: $reason');
  }

  static String _short(String s) =>
      s.length > 160 ? '${s.substring(0, 160)}…' : s;

  static const String _shopsGetBase =
      'http://oracle.metaxperts.net/ords/gps_workforce/gpsaddshop/shops';

  /// GET all shops of a company (follows ORDS "next" pagination).
  /// Returns an empty list on any failure (then no duplicate check is done).
  Future<List<Map<String, dynamic>>> _fetchServerShops(String company) async {
    final out = <Map<String, dynamic>>[];
    if (company.isEmpty) return out;
    try {
      String? next =
          '$_shopsGetBase?company_code=${Uri.encodeQueryComponent(company)}';
      var pages = 0;
      while (next != null && pages < 50) {
        pages++;
        final res = await http
            .get(Uri.parse(next), headers: {'Content-Type': 'application/json'})
            .timeout(_timeout);
        if (res.statusCode != 200) break;
        final body = jsonDecode(res.body);
        final List list = (body is Map && body['items'] is List)
            ? body['items'] as List
            : (body is Map && body['data'] is List)
            ? body['data'] as List
            : (body is List ? body : const []);
        for (final e in list) {
          if (e is Map) out.add(e.map((k, v) => MapEntry(k.toString(), v)));
        }
        next = null;
        if (body is Map && body['links'] is List) {
          for (final l in (body['links'] as List)) {
            if (l is Map && l['rel'] == 'next' && l['href'] != null) {
              next = l['href'].toString();
              break;
            }
          }
        }
      }
    } catch (_) {}
    return out;
  }

  static String _norm(dynamic v) =>
      (v ?? '').toString().trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ');
  static String _digits(dynamic v) =>
      (v ?? '').toString().replaceAll(RegExp(r'[^0-9]'), '');
  static dynamic _get(Map<String, dynamic> m, String key) {
    final k = key.toLowerCase();
    for (final e in m.entries) {
      if (e.key.toLowerCase() == k) return e.value;
    }
    return null;
  }

  /// Same three rules as AddShopScreen._findDuplicateShop.
  static String? _duplicateReason(
      Map<String, dynamic> body, List<Map<String, dynamic>> shops) {
    if (shops.isEmpty) return null;
    final name = _norm(body['shop_name']);
    final contact = _digits(body['contact_number']);
    final cnic = _digits(body['cnic']);
    for (final s in shops) {
      if (cnic.isNotEmpty && _digits(_get(s, 'cnic')) == cnic) {
        return 'Duplicate CNIC — already registered for '
            '"${_get(s, 'shop_name') ?? 'Shop'}"';
      }
      if (contact.isNotEmpty && _digits(_get(s, 'contact_number')) == contact) {
        return 'Duplicate contact number — already used by '
            '"${_get(s, 'shop_name') ?? 'Shop'}"';
      }
      if (name.isNotEmpty && _norm(_get(s, 'shop_name')) == name) {
        return 'Duplicate shop name — already registered in '
            '${_get(s, 'city') ?? '—'}';
      }
    }
    return null;
  }
}
