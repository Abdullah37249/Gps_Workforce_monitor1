import 'dart:convert';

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
  static const Duration _timeout = Duration(seconds: 25);

  Database? _db;
  bool _syncing = false;

  Future<Database> get _database async {
    if (_db != null) return _db!;
    final path = join(await getDatabasesPath(), _dbName);
    _db = await openDatabase(
      path,
      version: 1,
      onCreate: (db, version) async {
        for (final t in [_addShopTable, _shopVisitTable]) {
          await db.execute('''
            CREATE TABLE IF NOT EXISTS $t(
              id INTEGER PRIMARY KEY AUTOINCREMENT,
              url TEXT NOT NULL,
              payload TEXT NOT NULL,
              created_at TEXT
            )
          ''');
        }
      },
    );
    return _db!;
  }

  // ── Public submit APIs ────────────────────────────────────────────────────

  Future<SyncResult> submitAddShop(Map<String, dynamic> body, String url) =>
      _submit(_addShopTable, url, body);

  Future<SyncResult> submitShopVisit(Map<String, dynamic> body, String url) =>
      _submit(_shopVisitTable, url, body);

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
      for (final table in [_addShopTable, _shopVisitTable]) {
        final rows = await db.query(table, orderBy: 'id ASC');
        for (final row in rows) {
          final id = row['id'];
          final url = row['url'] as String;
          final payload = row['payload'] as String;
          try {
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
              // Permanently bad → drop it so it doesn't retry forever.
              await db.delete(table, where: 'id = ?', whereArgs: [id]);
            } else {
              return; // 5xx → stop, retry whole batch later
            }
          } catch (_) {
            return; // still offline → stop
          }
        }
      }
    } finally {
      _syncing = false;
    }
  }

  // ── Pending count (for optional UI indicator) ─────────────────────────────

  Future<int> pendingCount() async {
    try {
      final db = await _database;
      final a = Sqflite.firstIntValue(
          await db.rawQuery('SELECT COUNT(*) FROM $_addShopTable')) ??
          0;
      final v = Sqflite.firstIntValue(
          await db.rawQuery('SELECT COUNT(*) FROM $_shopVisitTable')) ??
          0;
      return a + v;
    } catch (_) {
      return 0;
    }
  }
}
