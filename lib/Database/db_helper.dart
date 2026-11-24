import 'dart:async';
import 'dart:convert';
import '../Services/wf_usage.dart';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';
// Security (15 Oct): SQLCipher build of sqflite — the local DB (locations, attendance, events) is encrypted.
import 'package:sqflite_sqlcipher/sqflite.dart';
import 'package:path/path.dart';
import 'package:path_provider/path_provider.dart' show getApplicationSupportDirectory;

import '../Services/wf_auth.dart' show WfAuth;
import '../Services/wf_evidence.dart' show WfEvidence;
import '../Services/wf_engine.dart' show WfEngine;
import '../Services/app_usage_service.dart';
import 'wf_timed_database.dart';
class DBHelper {

  static Database? _database;
  static String? _currentCompanyCode;

  static const String dbName             = "employee_portal.db";

  static const String attendanceTable    = "attendance_in";
  static const String attendanceOutTable = "attendance_out";
  static const String locationTable      = "location";
  static const String leaveTable         = "leave_application";
  static const String taskTable          = "tasks";
  static const String fakeGpsTable       = "fake_gps_logs";
  static const String locationTrackingTable = "location_tracking";
  static const String selfieLogTable     = "selfie_log";
  static const String batteryEventsTable = "battery_events";
  static const String powerOffEventsTable = "power_off_events";

  static const String _taskTableDDL = '''
    CREATE TABLE IF NOT EXISTS tasks(
      id               INTEGER,
      emp_id           INTEGER,
      emp_name         TEXT,
      task_title       TEXT,
      task_description TEXT,
      status           TEXT,
      priority         TEXT,
      due_date         TEXT,
      comments         TEXT,
      assigned_by      TEXT,
      created_at       TEXT    DEFAULT (datetime('now')),
      task_type        TEXT    DEFAULT 'SELF',
      company_code     TEXT
    )
  ''';

  // ── Company Code Helpers ───────────────────────────────────────────────────

  static void setCompanyCode(String companyCode) {
    _currentCompanyCode = companyCode;
    debugPrint('🏢 [DB] Company code set to: $companyCode');
  }

  static String? getCompanyCode() => _currentCompanyCode;

  // ── DB init ────────────────────────────────────────────────────────────────

  /// v9.3: close the open handle before the sign-out wipe deletes the file.
  static Future<void> closeForWipe() async {
    try { await _database?.close(); } catch (_) {}
    _database = null;
    _openedPlain = false;
    _dbKey = null;   // Security (15 Oct): the key is deleted by the wipe too
    _pointsHaveSpeedAccuracy = null;
  }

  /// 27 Oct (prod ERR-WUAZL7 / ERR-ZY39MJ, "database_closed N"): the database is one native
  /// instance per file, shared by every engine (UI + background service). When one engine closes it
  /// (sign-out / server-switch wipe), the others' handles fail on every use — forget ours so the next
  /// [database] call opens it again. Returns true when [error] was that.
  static bool forgetIfClosed(Object? error) {
    if (!'$error'.contains('database_closed')) return false;
    _database = null;
    _openedPlain = false;
    return true;
  }

  /// 28 Oct (prod ERR-843N9Z, "database is locked (code 5): retrycount exceeded"): the UI and the
  /// background engine share the file; one held the write lock too long. A locked read is skipped
  /// and retried on the next sync run — never a crash.
  /// Build 99 (prod 23 Nov stall): true after a call on the shared connection ran past its time limit —
  /// from then on this engine opens its own connection (singleInstance: false), never the stuck one.
  static bool _ownConnection = false;
  static int stuckCount = 0;
  static Duration openLimit = const Duration(seconds: 60);   // includes the one-time encryption step

  /// Build 99: a call ran past its time limit — drop this connection (not closed: closing would wait
  /// behind the stuck call too); the next [database] call opens a separate one.
  static void markStuck(String what) {
    stuckCount++;
    _ownConnection = true;
    _database = null;
    _opening = null;
    debugPrint('⚠️ [DB] $what ran past its time limit — opening a separate connection (stuck #$stuckCount)');
    WfUsage.note('db_stuck', outcome: what);
  }

  static bool isLocked(Object? error) {
    final s = '$error';
    return s.contains('database is locked') || s.contains('SQLITE_BUSY');
  }

  // ── Security (15 Oct): DB encryption key + one-time plain → encrypted migration ──
  /// Secure-storage key name of the DB passphrase (same store / options as WfAuth, like `wf_vault_key`).
  static const String dbKeyName = 'wf_db_key';
  static const _secure = FlutterSecureStorage(aOptions: AndroidOptions(encryptedSharedPreferences: true), iOptions: WfAuth.iosKeychain);
  static String? _dbKey;
  /// True while this isolate still uses the old unencrypted file (migration pending or failed).
  static bool _openedPlain = false;
  static Future<Database>? _opening;

  /// Security (15 Oct): deleted by the sign-out wipe together with the DB file.
  static Future<void> deleteDbKey() async {
    _dbKey = null;
    try { await _secure.delete(key: dbKeyName); } catch (_) {}
  }

  /// Reads the key; creates it only when the store answered "no key" (a read error throws,
  /// so a flaky Keystore never replaces a key an encrypted file still needs).
  static Future<String> _key({required bool create}) async {
    if (_dbKey != null) return _dbKey!;
    Object? lastErr;
    for (var i = 0; i < 3; i++) {
      try {
        var v = await _secure.read(key: dbKeyName);
        // Audit 23 Oct (CO-06): an Android Keystore hiccup can read null for a key that exists —
        // ask again (3 × 400 ms) before calling the key gone; iPhone unchanged (iosKeyLocked)
        if ((v == null || v.isEmpty) && !create && Platform.isAndroid) {
          for (var j = 0; j < 3 && (v == null || v.isEmpty); j++) {
            await Future.delayed(const Duration(milliseconds: 400));
            v = await _secure.read(key: dbKeyName);
          }
        }
        if (v != null && v.isNotEmpty) return _dbKey = v;
        if (!create) throw StateError('no DB key');
        final r = Random.secure();
        final k = base64UrlEncode(List<int>.generate(32, (_) => r.nextInt(256)));
        await _secure.write(key: dbKeyName, value: k);
        // read back: another isolate may have written its key first — use the stored one
        final back = await _secure.read(key: dbKeyName);
        return _dbKey = (back != null && back.isNotEmpty) ? back : k;
      } catch (e) {
        if (e is StateError) rethrow;
        lastErr = e;
        await Future.delayed(const Duration(milliseconds: 300));
      }
    }
    throw StateError('DB key unavailable: $lastErr');
  }

  /// A plain SQLite file starts with "SQLite format 3\0"; an SQLCipher file looks random.
  static Future<bool?> _isPlainFile(String path) async {
    final f = File(path);
    if (!await f.exists() || await f.length() == 0) return null;
    final raf = await f.open();
    try {
      final head = await raf.read(16);
      return head.length == 16 && utf8.decode(head.sublist(0, 15), allowMalformed: true) == 'SQLite format 3';
    } finally {
      await raf.close();
    }
  }

  static File _lockFile(String path) => File('$path.migrating');

  /// Waits while another isolate migrates the file (a stale lock older than 2 min is ignored).
  static Future<void> _waitForMigration(String path) async {
    final lock = _lockFile(path);
    for (var i = 0; i < 120 && lock.existsSync(); i++) {
      try {
        if (DateTime.now().difference(lock.lastModifiedSync()).inMinutes >= 2) return;
      } catch (_) { return; }
      await Future.delayed(const Duration(milliseconds: 500));
    }
  }

  /// Copies the plain DB into an encrypted one, checks every table's row count, then swaps the
  /// files. Returns false (plain file untouched) on any failure — retried on the next start.
  static Future<bool> _migrateToEncrypted(String path, String key) async {
    final lock = _lockFile(path);
    try {
      await lock.create(exclusive: true);   // only one isolate migrates
    } catch (_) {
      try {
        if (DateTime.now().difference(lock.lastModifiedSync()).inMinutes < 2) return false;
        await lock.delete();
        await lock.create(exclusive: true);
      } catch (_) { return false; }
    }
    final tmp = '$path.enc-tmp';
    try {
      await _deleteFileSet(tmp);
      final esc = key.replaceAll("'", "''");
      final counts = <String, int>{};
      final plain = await openDatabase(path, password: null, singleInstance: false);
      try {
        final ver = Sqflite.firstIntValue(await plain.rawQuery('PRAGMA user_version')) ?? 0;
        for (final r in await plain.rawQuery(
            "SELECT name FROM sqlite_master WHERE type='table' AND name NOT LIKE 'sqlite_%'")) {
          final t = r['name'] as String;
          counts[t] = Sqflite.firstIntValue(await plain.rawQuery('SELECT COUNT(*) FROM "$t"')) ?? 0;
        }
        await plain.execute("ATTACH DATABASE '${tmp.replaceAll("'", "''")}' AS enc KEY '$esc'");
        await plain.rawQuery("SELECT sqlcipher_export('enc')");
        await plain.execute('PRAGMA enc.user_version = $ver');
        await plain.execute('DETACH DATABASE enc');
      } finally {
        await plain.close();
      }
      // verify: same tables, same row counts, readable with the key
      final enc = await openDatabase(tmp, password: key, singleInstance: false);
      try {
        for (final e in counts.entries) {
          final n = Sqflite.firstIntValue(await enc.rawQuery('SELECT COUNT(*) FROM "${e.key}"')) ?? -1;
          if (n != e.value) throw StateError('count mismatch in ${e.key}: ${e.value} → $n');
        }
      } finally {
        await enc.close();
      }
      // swap: plain → .plain-bak, encrypted → path, then drop the backup
      final bak = '$path.plain-bak';
      await _deleteFileSet(bak);
      await File(path).rename(bak);
      try {
        await File(tmp).rename(path);
      } catch (e) {
        await File(bak).rename(path);   // put the plain file back
        rethrow;
      }
      for (final s in ['-journal', '-wal', '-shm']) {
        final f = File('$path$s');
        if (await f.exists()) await f.delete();
      }
      await _deleteFileSet(bak);
      debugPrint('🔐 [DB] migrated to encrypted DB (${counts.length} tables)');
      return true;
    } catch (e) {
      debugPrint('⚠️ [DB] encryption migration failed, keeping plain DB: $e');
      try { await _deleteFileSet(tmp); } catch (_) {}
      return false;
    } finally {
      try { await lock.delete(); } catch (_) {}
    }
  }

  static Future<void> _deleteFileSet(String p) async {
    for (final s in ['', '-journal', '-wal', '-shm']) {
      final f = File('$p$s');
      if (await f.exists()) await f.delete();
    }
  }

  Future<Database> get database async {
    // Security (15 Oct): an isolate still on the plain file re-opens once another isolate migrated it.
    if (_database != null && _openedPlain) {
      final path = join(await getDatabasesPath(), dbName);
      if (_lockFile(path).existsSync()) await _waitForMigration(path);
      if (await _isPlainFile(path) == false) {
        try { await _database!.close(); } catch (_) {}
        _database = null;
        _openedPlain = false;
      }
    }
    if (_database != null) return _database!;
    final f = _opening ??= _initDB();
    try {
      // build 99: opening has a time limit too (it waits behind a stuck call on the shared connection)
      final db = await f.timeout(openLimit, onTimeout: () {
        if (identical(_opening, f)) markStuck('open');
        throw TimeoutException('database open took longer than ${openLimit.inSeconds} s');
      });
      _database = db;
      WfUsage.note('db_open');   // Phase D (28 Oct)
    } catch (e) {
      WfUsage.note('db_open', outcome: 'fail');
      rethrow;
    } finally {
      if (identical(_opening, f)) _opening = null;
    }
    return _database!;
  }

  Future<Database> _initDB() async {
    String path = join(await getDatabasesPath(), dbName);
    // Security (15 Oct): encrypted with a random key from secure storage; an old plain file is
    // migrated once (on failure the plain file is kept and used, and the migration retried next start).
    await _waitForMigration(path);
    String? password;
    final plain = await _isPlainFile(path);
    if (plain == true) {
      String? key;
      try { key = await _key(create: true); } catch (_) {}
      if (key != null && await _migrateToEncrypted(path, key)) {
        password = key;
      } else if (await _isPlainFile(path) == false) {
        password = await _key(create: false);   // another isolate finished the migration
      }
    } else if (plain == false) {
      try {
        password = await _key(create: false);
      } on StateError catch (e) {
        if (!e.message.contains('no DB key')) rethrow;
        // iPhone (22 Oct): the key is there but the locked phone cannot read it yet — not gone
        if (await WfAuth.iosKeyLocked(dbKeyName)) throw StateError('DB key unavailable: iPhone locked');
        // the key is definitely gone (secure store reset): the file can never be read again —
        // keep it aside (not deleted) and start a new encrypted DB
        // Audit 23 Oct (CO-06): never deleted — the file stays aside; logged for support
        debugPrint('⚠️ [DB] encrypted DB without key (after retries) — moved aside, not deleted: $path');
        await File(path).rename('$path.unreadable-${DateTime.now().millisecondsSinceEpoch}');
        password = await _key(create: true);
      }
    } else {
      password = await _key(create: true);   // new install / after wipe
    }
    _openedPlain = password == null;
    final raw = await openDatabase(
      path,
      password: password,
      // build 99: after a stuck call this engine stops sharing the native connection
      singleInstance: !_ownConnection,
      version: 34, // v34: engine / engine_version on points (Stage 1); v33: boot_id / elapsed_ms on points (engine step 1, server plan 10 Nov); v32: last_known on points (Work-Force, 30 Oct, §8.2); v31: one row per fix (unique at_utc + place, prod 30 Oct); v30: offline on points (Work-Force, 30 Oct, §8.2); v29: early_out on clock-outs (§7, D-107 C); v28: screen_on on points (run 2, F62); v27: speed_accuracy on points (v10.12 P1); v26: session_id on points (v10.10, audit P8); v25: at_utc on queued records + sealed selfies (v10.6); v24: point seq / GPS time / kind (D-100, MOBILE_API §21.2); v23: retry clock-ins refused for missing consent (409 CONSENT_REQUIRED); v22: GPS accuracy/speed/… on location_tracking
      // 28 Oct (prod ERR-843N9Z): wait up to 5 s for the other engine's lock instead of failing
      onConfigure: (db) async {
        try { await db.rawQuery('PRAGMA busy_timeout = 5000'); } catch (_) {}
      },
      onCreate: _createDB,
      onUpgrade: _onUpgrade,
    );
    return WfTimedDatabase(raw, markStuck);   // build 99: every call has a time limit
  }

  // ── MIGRATIONS ─────────────────────────────────────────────────────────────
  Future<void> _onUpgrade(Database db, int oldVersion, int newVersion) async {
    if (oldVersion < 2) {
      await _safeAlter(db,
        'ALTER TABLE $attendanceTable ADD COLUMN profile BLOB',
        '✅ [DB] v2 — profile column added to attendance_in',
      );
    }

    if (oldVersion < 3) {
      try {
        await db.execute(_taskTableDDL);
        debugPrint('✅ [DB] v3 — tasks table created');
      } catch (e) {
        debugPrint('⚠️ [DB] v3 — tasks table already exists: $e');
      }
    }

    if (oldVersion < 4) {
      await _safeAlter(db,
        "ALTER TABLE $taskTable ADD COLUMN task_type TEXT DEFAULT 'SELF'",
        '✅ [DB] v4 — task_type column added to tasks',
      );
    }

    if (oldVersion < 5) {
      await _safeAlter(db,
        'ALTER TABLE $attendanceTable    ADD COLUMN company_code TEXT',
        '✅ [DB] v5 — company_code → attendance_in',
      );
      await _safeAlter(db,
        'ALTER TABLE $attendanceOutTable ADD COLUMN company_code TEXT',
        '✅ [DB] v5 — company_code → attendance_out',
      );
      await _safeAlter(db,
        'ALTER TABLE $locationTable      ADD COLUMN company_code TEXT',
        '✅ [DB] v5 — company_code → location',
      );
      await _safeAlter(db,
        'ALTER TABLE $leaveTable         ADD COLUMN company_code TEXT',
        '✅ [DB] v5 — company_code → leave_application',
      );
      await _safeAlter(db,
        'ALTER TABLE $taskTable          ADD COLUMN company_code TEXT',
        '✅ [DB] v5 — company_code → tasks',
      );

      try {
        await db.execute('CREATE INDEX IF NOT EXISTS idx_attendance_company     ON $attendanceTable(company_code)');
        await db.execute('CREATE INDEX IF NOT EXISTS idx_attendance_out_company ON $attendanceOutTable(company_code)');
        await db.execute('CREATE INDEX IF NOT EXISTS idx_location_company       ON $locationTable(company_code)');
        await db.execute('CREATE INDEX IF NOT EXISTS idx_leave_company          ON $leaveTable(company_code)');
        await db.execute('CREATE INDEX IF NOT EXISTS idx_tasks_company          ON $taskTable(company_code)');
        debugPrint('✅ [DB] v5 — indexes created');
      } catch (e) {
        debugPrint('⚠️ [DB] v5 — index creation error (non-fatal): $e');
      }

      debugPrint('✅ [DB] v5 migration complete');
    }

    if (oldVersion < 6) {
      try {
        final tables = await db.rawQuery(
            "SELECT name FROM sqlite_master WHERE type='table' AND name='$fakeGpsTable'"
        );

        if (tables.isNotEmpty) {
          final columns = await db.rawQuery("PRAGMA table_info($fakeGpsTable)");
          final hasOldSchema = columns.any((col) => col['name'] == 'latitude');

          if (hasOldSchema) {
            debugPrint('⚠️ [DB] v6 — Old fake_gps_logs schema detected, dropping table');
            await db.execute('DROP TABLE $fakeGpsTable');
          }
        }

        await db.execute('''
          CREATE TABLE IF NOT EXISTS $fakeGpsTable (
            id            INTEGER PRIMARY KEY AUTOINCREMENT,
            emp_id        TEXT    NOT NULL,
            emp_name      TEXT,
            company_code  TEXT,
            real_latitude  REAL,
            real_longitude REAL,
            real_address   TEXT,
            fake_latitude  REAL,
            fake_longitude REAL,
            fake_address   TEXT,
            distance_km    REAL,
            detected_at   TEXT    NOT NULL,
            posted        INTEGER DEFAULT 0
          )
        ''');
        debugPrint('✅ [DB] v6 — fake_gps_logs table created with correct schema');
      } catch (e) {
        debugPrint('⚠️ [DB] v6 — fake_gps_logs error: $e');
      }
    }

    // ── v7: (reserved) ────────────────────────────────────────────────────────

    // ── v8: Add location_name column to attendance_in ─────────────────────────
    if (oldVersion < 8) {
      await _safeAlter(db,
        'ALTER TABLE $attendanceTable ADD COLUMN location_name TEXT',
        '✅ [DB] v8 — location_name column added to attendance_in',
      );
    }

    // ── v9: Add location_name column to attendance_out ────────────────────────
    if (oldVersion < 9) {
      await _safeAlter(db,
        'ALTER TABLE $attendanceOutTable ADD COLUMN location_name TEXT',
        '✅ [DB] v9 — location_name column added to attendance_out',
      );
    }

    // ── v10: Safety check — ensure location_name exists ───────────────────────
    if (oldVersion < 10) {
      await _safeAlter(db,
        'ALTER TABLE $attendanceOutTable ADD COLUMN location_name TEXT',
        '✅ [DB] v10 — safety check: location_name column ensured',
      );
    }

    // ── v11: Add location_tracking table ──────────────────────────────────────
    if (oldVersion < 11) {
      await db.execute('''
      CREATE TABLE IF NOT EXISTS $locationTrackingTable(
        id                    INTEGER PRIMARY KEY AUTOINCREMENT,
        locationtracking_id   TEXT UNIQUE,
        locationtracking_date TEXT,
        locationtracking_time TEXT,
        user_id               TEXT,
        lat_in                REAL,
        lng_in                REAL,
        booker_name           TEXT,
        designation           TEXT,
        company_code          TEXT,
        posted                INTEGER DEFAULT 0,
        created_at            TEXT DEFAULT (datetime('now'))
      )
      ''');

      try {
        await db.execute('CREATE INDEX IF NOT EXISTS idx_location_tracking_posted ON $locationTrackingTable(posted)');
        await db.execute('CREATE INDEX IF NOT EXISTS idx_location_tracking_company ON $locationTrackingTable(company_code)');
        debugPrint('✅ [DB] v11 — location_tracking table and indexes created');
      } catch (e) {
        debugPrint('⚠️ [DB] v11 — index creation error: $e');
      }

      debugPrint('✅ [DB] v11 migration complete');
    }

    // ── v12: Add clock_out_image column to attendance_out ─────────────────────
    if (oldVersion < 12) {
      await _safeAlter(db,
        'ALTER TABLE $attendanceOutTable ADD COLUMN clock_out_image TEXT',
        '✅ [DB] v12 — clock_out_image column added to attendance_out',
      );
      debugPrint('✅ [DB] v12 migration complete');
    }

    // ── v13: Add selfie_log table ──────────────────────────────────────────────
    if (oldVersion < 13) {
      try {
        await db.execute('''
          CREATE TABLE IF NOT EXISTS $selfieLogTable (
            id              INTEGER PRIMARY KEY AUTOINCREMENT,
            emp_id          TEXT,
            emp_name        TEXT,
            company_code    TEXT,
            selfie_image    TEXT,
            image_mime_type TEXT DEFAULT 'image/jpeg',
            latitude        REAL DEFAULT 0.0,
            longitude       REAL DEFAULT 0.0,
            captured_at     TEXT,
            posted          INTEGER DEFAULT 0,
            created_at      TEXT DEFAULT (datetime('now'))
          )
        ''');

        await db.execute(
          'CREATE INDEX IF NOT EXISTS idx_selfie_log_posted ON $selfieLogTable(posted)',
        );
        await db.execute(
          'CREATE INDEX IF NOT EXISTS idx_selfie_log_company ON $selfieLogTable(company_code)',
        );

        debugPrint('✅ [DB] v13 — selfie_log table and indexes created');
      } catch (e) {
        debugPrint('⚠️ [DB] v13 — selfie_log error: $e');
      }
      debugPrint('✅ [DB] v13 migration complete');
    }

    // ── v14: Add half_day_start_time & half_day_end_time to leave_application ──
    if (oldVersion < 14) {
      await _safeAlter(db,
        'ALTER TABLE $leaveTable ADD COLUMN half_day_start_time TEXT',
        '✅ [DB] v14 — half_day_start_time added to leave_application',
      );
      await _safeAlter(db,
        'ALTER TABLE $leaveTable ADD COLUMN half_day_end_time TEXT',
        '✅ [DB] v14 — half_day_end_time added to leave_application',
      );
      debugPrint('✅ [DB] v14 migration complete');
    }

    // ── v15: Add battery_events table ──────────────────────────────────────────
    if (oldVersion < 15) {
      try {
        await db.execute('''
          CREATE TABLE IF NOT EXISTS $batteryEventsTable (
            id            INTEGER PRIMARY KEY AUTOINCREMENT,
            emp_id        TEXT,
            emp_name      TEXT,
            company_code  TEXT,
            battery_mode  TEXT,
            event_time    TEXT,
            synced        INTEGER DEFAULT 0,
            created_at    TEXT DEFAULT (datetime('now'))
          )
        ''');

        await db.execute(
          'CREATE INDEX IF NOT EXISTS idx_battery_events_synced ON $batteryEventsTable(synced)',
        );
        await db.execute(
          'CREATE INDEX IF NOT EXISTS idx_battery_events_company ON $batteryEventsTable(company_code)',
        );

        debugPrint('✅ [DB] v15 — battery_events table and indexes created');
      } catch (e) {
        debugPrint('⚠️ [DB] v15 — battery_events error: $e');
      }
      debugPrint('✅ [DB] v15 migration complete');
    }

    // ── v16: Add power_off_events table ────────────────────────────────────────
    if (oldVersion < 16) {
      try {
        await db.execute('''
          CREATE TABLE IF NOT EXISTS $powerOffEventsTable (
            id            INTEGER PRIMARY KEY AUTOINCREMENT,
            emp_id        TEXT,
            emp_name      TEXT,
            company_code  TEXT,
            event_time    TEXT,
            synced_time   TEXT,
            synced        INTEGER DEFAULT 0,
            created_at    TEXT DEFAULT (datetime('now'))
          )
        ''');

        await db.execute(
          'CREATE INDEX IF NOT EXISTS idx_power_off_events_synced ON $powerOffEventsTable(synced)',
        );
        await db.execute(
          'CREATE INDEX IF NOT EXISTS idx_power_off_events_company ON $powerOffEventsTable(company_code)',
        );

        debugPrint('✅ [DB] v16 — power_off_events table and indexes created');
      } catch (e) {
        debugPrint('⚠️ [DB] v16 — power_off_events error: $e');
      }
      debugPrint('✅ [DB] v16 migration complete');
    }

    // ── v17: Add battery_used column to attendance_out ─────────────────────────
    if (oldVersion < 17) {
      await _safeAlter(db,
        'ALTER TABLE $attendanceOutTable ADD COLUMN battery_used INTEGER',
        '✅ [DB] v17 — battery_used column added to attendance_out',
      );
      debugPrint('✅ [DB] v17 migration complete');
    }

    // ── v18: sync diagnostics on attendance_out ────────────────────────────
    // posted: 0 = pending, 1 = posted, 2 = permanently rejected by server,
    //        -1 = soft-deleted (unchanged)
    if (oldVersion < 18) {
      await _safeAlter(db,
        'ALTER TABLE $attendanceOutTable ADD COLUMN last_sync_error TEXT',
        '✅ [DB] v18 — last_sync_error column added to attendance_out',
      );
      await _safeAlter(db,
        'ALTER TABLE $attendanceOutTable ADD COLUMN sync_attempts INTEGER DEFAULT 0',
        '✅ [DB] v18 — sync_attempts column added to attendance_out',
      );
      debugPrint('✅ [DB] v18 migration complete');
    }

    // ── v19: sync diagnostics on attendance_in (same scheme as attendance_out)
    if (oldVersion < 19) {
      await _safeAlter(db,
        'ALTER TABLE $attendanceTable ADD COLUMN last_sync_error TEXT',
        '✅ [DB] v19 — last_sync_error column added to attendance_in',
      );
      await _safeAlter(db,
        'ALTER TABLE $attendanceTable ADD COLUMN sync_attempts INTEGER DEFAULT 0',
        '✅ [DB] v19 — sync_attempts column added to attendance_in',
      );
      debugPrint('✅ [DB] v19 migration complete');
    }

    // ── v20: server verification stamps ──────────────────────────────────
    if (oldVersion < 20) {
      for (final t in [attendanceTable, attendanceOutTable]) {
        await _safeAlter(db, 'ALTER TABLE $t ADD COLUMN verified_at TEXT',
            '✅ [DB] v20 — verified_at added to $t');
        await _safeAlter(db, 'ALTER TABLE $t ADD COLUMN server_time TEXT',
            '✅ [DB] v20 — server_time added to $t');
      }
      debugPrint('✅ [DB] v20 migration complete');
    }

    // ── v21: attendance_mode ('online' | 'offline') ───────────────────────
    if (oldVersion < 21) {
      for (final t in [attendanceTable, attendanceOutTable]) {
        await _safeAlter(db, "ALTER TABLE $t ADD COLUMN attendance_mode TEXT DEFAULT 'online'",
            '✅ [DB] v21 — attendance_mode added to $t');
      }
      debugPrint('✅ [DB] v21 migration complete');
    }
    // ── v22: the new server needs the fix's accuracy (Mobile API §3.5) ──────
    if (oldVersion < 22) {
      for (final col in ['accuracy REAL', 'speed REAL', 'bearing REAL', 'altitude REAL', 'is_mock INTEGER DEFAULT 0', 'battery INTEGER']) {
        await _safeAlter(db, 'ALTER TABLE $locationTrackingTable ADD COLUMN $col',
            '✅ [DB] v22 — $col added to $locationTrackingTable');
      }
      // Clock-ins / clock-outs the server refused only because the app sent
      // "accuracyM": null (HTTP 400, fixed in this version) go back in the queue.
      for (final t in [attendanceTable, attendanceOutTable]) {
        await db.rawUpdate(
          "UPDATE $t SET posted = 0, sync_attempts = 0 WHERE posted = 2 AND last_sync_error LIKE '%400%' AND last_sync_error LIKE '%accuracyM%'");
      }
      debugPrint('✅ [DB] v22 migration complete');
    }
    // ── v23: clock-ins refused only because consent was not yet on the server ──
    if (oldVersion < 23) {
      for (final t in [attendanceTable, attendanceOutTable]) {
        await db.rawUpdate(
          "UPDATE $t SET posted = 0, sync_attempts = 0 WHERE posted = 2 AND "
          "(last_sync_error LIKE '%CONSENT_REQUIRED%' OR (last_sync_error LIKE '%400%' AND last_sync_error LIKE '%accuracyM%'))");
      }
      debugPrint('✅ [DB] v23 migration complete');
    }
    if (oldVersion < 25) await _addAtUtc(db);   // v10.6
    // ── v26 (v10.10, audit P8): each point keeps the session it was recorded in ──
    if (oldVersion < 26) {
      await _safeAlter(db, 'ALTER TABLE $locationTrackingTable ADD COLUMN session_id TEXT',
          '✅ [DB] v26 — session_id added to $locationTrackingTable');
    }
    // ── v27 (v10.12 P1 send): the fix's speed accuracy (m/s), nullable; sent as speedAccuracyMps
    // only with reliabilityV1 on. Guarded: a column already there is skipped, and a failed ALTER
    // never stops the upgrade (insertPoint only writes the column when it exists).
    if (oldVersion < 27) {
      try {
        if (!await _hasColumn(db, locationTrackingTable, 'speed_accuracy')) {
          await _safeAlter(db, 'ALTER TABLE $locationTrackingTable ADD COLUMN speed_accuracy REAL',
              '✅ [DB] v27 — speed_accuracy added to $locationTrackingTable');
        }
      } catch (e) {
        debugPrint('❌ [DB] v27 — speed_accuracy not added (points are saved without it): $e');
      }
    }
    // ── v32 (Work-Force, 30 Oct, §8.2): the point is the phone's cached last-known position ──
    // ── v34 (engine Stage 1): the engine that recorded the point ──
    if (oldVersion < 34) {
      for (final c in const ['engine TEXT', 'engine_version TEXT']) {
        try {
          if (!await _hasColumn(db, locationTrackingTable, c.split(' ').first)) {
            await _safeAlter(db, 'ALTER TABLE $locationTrackingTable ADD COLUMN $c', '✅ [DB] v34 — $c added');
          }
        } catch (e) {
          debugPrint('❌ [DB] v34 — $c not added (points are saved without it): $e');
        }
      }
    }
    // ── v33 (engine step 1): the phone's boot clock at the point's GPS fix (bootId + elapsedMs) ──
    if (oldVersion < 33) {
      for (final c in const ['boot_id TEXT', 'elapsed_ms INTEGER']) {
        try {
          if (!await _hasColumn(db, locationTrackingTable, c.split(' ').first)) {
            await _safeAlter(db, 'ALTER TABLE $locationTrackingTable ADD COLUMN $c', '✅ [DB] v33 — $c added');
          }
        } catch (e) {
          debugPrint('❌ [DB] v33 — $c not added (points are saved without it): $e');
        }
      }
    }
    if (oldVersion < 32) {
      try {
        if (!await _hasColumn(db, locationTrackingTable, 'last_known')) {
          await _safeAlter(db, 'ALTER TABLE $locationTrackingTable ADD COLUMN last_known INTEGER',
              '✅ [DB] v32 — last_known added to $locationTrackingTable');
        }
      } catch (e) {
        debugPrint('❌ [DB] v32 — last_known not added (points are saved without it): $e');
      }
    }
    // ── v30 (Work-Force, 30 Oct, §8.2): the point was recorded with no connection (1/0, null = unknown) ──
    if (oldVersion < 30) {
      try {
        if (!await _hasColumn(db, locationTrackingTable, 'offline')) {
          await _safeAlter(db, 'ALTER TABLE $locationTrackingTable ADD COLUMN offline INTEGER',
              '✅ [DB] v30 — offline added to $locationTrackingTable');
        }
      } catch (e) {
        debugPrint('❌ [DB] v30 — offline not added (points are saved without it): $e');
      }
    }
    // ── v28 (run 2, F62): screen on/off when the point was taken (1/0, null = unknown) ──
    // ── v29 (§7, D-107 C): the early-leave reason of a clock-out (JSON), sent as earlyOut ──
    if (oldVersion < 29) {
      try {
        if (!await _hasColumn(db, attendanceOutTable, 'early_out')) {
          await _safeAlter(db, 'ALTER TABLE $attendanceOutTable ADD COLUMN early_out TEXT',
              '✅ [DB] v29 — early_out added to $attendanceOutTable');
        }
      } catch (e) {
        debugPrint('❌ [DB] v29 — early_out not added: $e');
      }
    }
    if (oldVersion < 28) {
      try {
        if (!await _hasColumn(db, locationTrackingTable, 'screen_on')) {
          await _safeAlter(db, 'ALTER TABLE $locationTrackingTable ADD COLUMN screen_on INTEGER',
              '✅ [DB] v28 — screen_on added to $locationTrackingTable');
        }
      } catch (e) {
        debugPrint('❌ [DB] v28 — screen_on not added (points are saved without it): $e');
      }
    }
    // ── v24 (D-100, MOBILE_API §21.2): every point has its own seq, its GPS time and kind ──
    if (oldVersion < 24) {
      for (final col in ['seq INTEGER', 'at_utc TEXT', 'kind TEXT']) {
        await _safeAlter(db, 'ALTER TABLE $locationTrackingTable ADD COLUMN $col', '✅ [DB] v24 — $col added to $locationTrackingTable');
      }
      // points already waiting keep the seq they were (or would have been) sent with: their id
      await db.rawUpdate('UPDATE $locationTrackingTable SET seq = id WHERE seq IS NULL');
      // points already accepted by the server are no longer kept (only unsent points stay)
      await db.rawDelete('DELETE FROM $locationTrackingTable WHERE posted = 1');
      // v10.10 (audit M6): new seqs continue after the last one this install sent — base 0 could
      // reuse numbers after an earlier wipe, and the server drops those as duplicates
      var base = 0;
      try {
        final prefs = await SharedPreferences.getInstance();
        final last = prefs.getInt(pointSeqLastPref) ?? 0;
        final r = await db.rawQuery('SELECT coalesce(max(id), 0) AS m FROM $locationTrackingTable');
        final maxId = (r.first['m'] as int?) ?? 0;
        final seqMax = await db.rawQuery('SELECT coalesce(max(seq), 0) AS m FROM $locationTrackingTable');
        final top = [last, (seqMax.first['m'] as int?) ?? 0].reduce((a, b) => a > b ? a : b);
        base = top > maxId ? top - maxId : 0;
      } catch (_) {}
      await _createPointMeta(db, base);
      await db.execute('CREATE INDEX IF NOT EXISTS idx_location_tracking_seq ON $locationTrackingTable(seq)');
      debugPrint('✅ [DB] v24 migration complete');
    }
    // v31 last: it needs the v24 columns (at_utc)
    if (oldVersion < 31) await _ensureFixIndex(db);
  }

  /// `seq = base + id` (id = AUTOINCREMENT, atomic across isolates). A new database (new install,
  /// or after the sign-out wipe) starts from the last seq this install used (pref
  /// `wf_point_seq_last`, kept by the wipe), so numbers are never reused on this phone.
  static const String pointSeqLastPref = 'wf_point_seq_last';
  /// prod (30 Oct, DS-BD3 seq 27/28): the app's tracker and the shift service saved one fix twice
  /// within 14 ms — a check-then-insert can race. SQLite itself now refuses a second row for the
  /// same fix (time + place); weak points (no position) are not covered. Unsent repeats go first.
  static Future<void> _ensureFixIndex(DatabaseExecutor db) async {
    try {
      await db.execute('DELETE FROM $locationTrackingTable WHERE at_utc IS NOT NULL AND lat_in IS NOT NULL AND id NOT IN '
          '(SELECT min(id) FROM $locationTrackingTable WHERE at_utc IS NOT NULL AND lat_in IS NOT NULL GROUP BY at_utc, lat_in, lng_in)');
      await db.execute('CREATE UNIQUE INDEX IF NOT EXISTS idx_location_tracking_fix ON $locationTrackingTable(at_utc, lat_in, lng_in) '
          'WHERE at_utc IS NOT NULL AND lat_in IS NOT NULL');
    } catch (e) {
      debugPrint('❌ [DB] v31 — one-row-per-fix index not made (the meta list still guards): $e');
    }
  }

  Future<void> _createPointMeta(Database db, int base) async {
    await db.execute('CREATE TABLE IF NOT EXISTS wf_meta(key TEXT PRIMARY KEY, value TEXT)');
    await db.insert('wf_meta', {'key': 'point_seq_base', 'value': '$base'}, conflictAlgorithm: ConflictAlgorithm.ignore);
  }

  /// Runs an ALTER TABLE. Only "duplicate column" (already applied) is
  /// swallowed — any other failure must surface, otherwise later inserts
  /// die with "no such column".
  static Future<bool> _hasColumn(DatabaseExecutor db, String table, String column) async {
    final cols = await db.rawQuery('PRAGMA table_info($table)');
    return cols.any((c) => c['name'] == column);
  }

  /// v10.12 (P1 send): does location_tracking have speed_accuracy (null = not checked yet).
  static bool? _pointsHaveSpeedAccuracy;
  static bool? _pointsHaveScreenOn;   // run 2 (F62)
  static bool? _pointsHaveOffline;    // v30
  static bool? _pointsHaveLastKnown;  // v32
  static bool? _pointsHaveBootClock;  // v33
  static bool? _pointsHaveEngine;     // v34

  Future<void> _safeAlter(Database db, String sql, String successMsg) async {
    try {
      await db.execute(sql);
      debugPrint(successMsg);
    } catch (e) {
      if (e.toString().toLowerCase().contains('duplicate column')) {
        debugPrint('⚠️ [DB] ALTER skipped (already applied): $e');
      } else {
        debugPrint('❌ [DB] ALTER failed: $e');
        rethrow;
      }
    }
  }

  // ── CREATE (fresh install) ─────────────────────────────────────────────────
  Future<void> _createDB(Database db, int version) async {

    await db.execute('''
    CREATE TABLE IF NOT EXISTS $attendanceTable(
      attendance_in_id   TEXT PRIMARY KEY,
      attendance_in_date TEXT,
      attendance_in_time TEXT,
      emp_id             TEXT,
      emp_name           TEXT,
      job                TEXT,
      lat_in             TEXT,
      lng_in             TEXT,
      city               TEXT,
      address            TEXT,
      location_name      TEXT,
      posted             INTEGER DEFAULT 0,
      profile            BLOB,
      company_code       TEXT,
      last_sync_error    TEXT,
      sync_attempts      INTEGER DEFAULT 0,
      verified_at        TEXT,
      server_time        TEXT,
      attendance_mode    TEXT DEFAULT 'online'
    )
    ''');

    await db.execute('''
    CREATE TABLE IF NOT EXISTS $attendanceOutTable(
      attendance_out_id   TEXT PRIMARY KEY,
      attendance_out_date TEXT,
      attendance_out_time TEXT,
      total_time          TEXT,
      emp_id              TEXT,
      lat_out             TEXT,
      lng_out             TEXT,
      total_distance      TEXT,
      address             TEXT,
      location_name       TEXT,
      reason              TEXT DEFAULT 'manual',
      posted              INTEGER DEFAULT 0,
      company_code        TEXT,
      clock_out_image     TEXT,
      battery_used        INTEGER,
      last_sync_error     TEXT,
      sync_attempts       INTEGER DEFAULT 0,
      verified_at         TEXT,
      server_time         TEXT,
      attendance_mode     TEXT DEFAULT 'online',
      early_out           TEXT
    )
    ''');

    await db.execute('''
    CREATE TABLE IF NOT EXISTS $locationTable(
      location_id    TEXT PRIMARY KEY,
      location_date  TEXT,
      location_time  TEXT,
      file_name      TEXT,
      emp_id         TEXT,
      emp_name       TEXT,
      total_distance TEXT,
      posted         INTEGER DEFAULT 0,
      body           BLOB,
      company_code   TEXT
    )
    ''');

    // ── leave_application: includes half_day_start_time & half_day_end_time ──
    await db.execute('''
    CREATE TABLE IF NOT EXISTS $leaveTable(
      id                   TEXT PRIMARY KEY,
      leave_id             TEXT UNIQUE,
      emp_id               TEXT,
      emp_name             TEXT,
      job_role             TEXT,
      leave_type           TEXT,
      start_date           TEXT,
      end_date             TEXT,
      total_days           INTEGER,
      is_half_day          INTEGER DEFAULT 0,
      reason               TEXT,
      attachment_data      BLOB,
      attachment_image     TEXT,
      application_date     TEXT,
      application_time     TEXT,
      status               TEXT DEFAULT 'pending',
      posted               INTEGER DEFAULT 0,
      has_attachment       INTEGER DEFAULT 0,
      company_code         TEXT,
      half_day_start_time  TEXT,
      half_day_end_time    TEXT
    )
    ''');

    await db.execute('''
    CREATE TABLE IF NOT EXISTS $taskTable(
      id               INTEGER,
      emp_id           INTEGER,
      emp_name         TEXT,
      task_title       TEXT,
      task_description TEXT,
      status           TEXT,
      priority         TEXT,
      due_date         TEXT,
      comments         TEXT,
      assigned_by      TEXT,
      created_at       TEXT    DEFAULT (datetime('now')),
      task_type        TEXT    DEFAULT 'SELF',
      company_code     TEXT
    )
    ''');

    await db.execute('''
    CREATE TABLE IF NOT EXISTS $fakeGpsTable(
      id            INTEGER PRIMARY KEY AUTOINCREMENT,
      emp_id        TEXT    NOT NULL,
      emp_name      TEXT,
      company_code  TEXT,
      real_latitude  REAL,
      real_longitude REAL,
      real_address   TEXT,
      fake_latitude  REAL,
      fake_longitude REAL,
      fake_address   TEXT,
      distance_km    REAL,
      detected_at   TEXT    NOT NULL,
      posted        INTEGER DEFAULT 0
    )
    ''');

    await db.execute('''
    CREATE TABLE IF NOT EXISTS $locationTrackingTable(
      id                    INTEGER PRIMARY KEY AUTOINCREMENT,
      locationtracking_id   TEXT UNIQUE,
      locationtracking_date TEXT,
      locationtracking_time TEXT,
      user_id               TEXT,
      lat_in                REAL,
      lng_in                REAL,
      booker_name           TEXT,
      designation           TEXT,
      company_code          TEXT,
      posted                INTEGER DEFAULT 0,
      created_at            TEXT DEFAULT (datetime('now')),
      accuracy              REAL,
      speed                 REAL,
      bearing               REAL,
      altitude              REAL,
      is_mock               INTEGER DEFAULT 0,
      battery               INTEGER,
      seq                   INTEGER,
      at_utc                TEXT,
      kind                  TEXT,
      session_id            TEXT,
      speed_accuracy        REAL,
      screen_on             INTEGER,
      offline               INTEGER,
      last_known            INTEGER,
      boot_id               TEXT,
      elapsed_ms            INTEGER,
      engine                TEXT,
      engine_version        TEXT
    )
    ''');
    {
      int base = 0;
      try {
        final prefs = await SharedPreferences.getInstance();
        await prefs.reload();
        base = prefs.getInt(pointSeqLastPref) ?? 0;
      } catch (_) {}
      await _createPointMeta(db, base);
      await db.execute('CREATE INDEX IF NOT EXISTS idx_location_tracking_seq ON $locationTrackingTable(seq)');
      await _ensureFixIndex(db);
    }

    await db.execute('''
    CREATE TABLE IF NOT EXISTS $selfieLogTable(
      id              INTEGER PRIMARY KEY AUTOINCREMENT,
      emp_id          TEXT,
      emp_name        TEXT,
      company_code    TEXT,
      selfie_image    TEXT,
      image_mime_type TEXT DEFAULT 'image/jpeg',
      latitude        REAL DEFAULT 0.0,
      longitude       REAL DEFAULT 0.0,
      captured_at     TEXT,
      posted          INTEGER DEFAULT 0,
      created_at      TEXT DEFAULT (datetime('now'))
    )
    ''');

    await db.execute('''
    CREATE TABLE IF NOT EXISTS $batteryEventsTable(
      id            INTEGER PRIMARY KEY AUTOINCREMENT,
      emp_id        TEXT,
      emp_name      TEXT,
      company_code  TEXT,
      battery_mode  TEXT,
      event_time    TEXT,
      synced        INTEGER DEFAULT 0,
      created_at    TEXT DEFAULT (datetime('now'))
    )
    ''');

    await db.execute('''
    CREATE TABLE IF NOT EXISTS $powerOffEventsTable(
      id            INTEGER PRIMARY KEY AUTOINCREMENT,
      emp_id        TEXT,
      emp_name      TEXT,
      company_code  TEXT,
      event_time    TEXT,
      synced_time   TEXT,
      synced        INTEGER DEFAULT 0,
      created_at    TEXT DEFAULT (datetime('now'))
    )
    ''');

    try {
      await db.execute('CREATE INDEX IF NOT EXISTS idx_location_tracking_posted ON $locationTrackingTable(posted)');
      await db.execute('CREATE INDEX IF NOT EXISTS idx_location_tracking_company ON $locationTrackingTable(company_code)');
      await db.execute('CREATE INDEX IF NOT EXISTS idx_selfie_log_posted ON $selfieLogTable(posted)');
      await db.execute('CREATE INDEX IF NOT EXISTS idx_selfie_log_company ON $selfieLogTable(company_code)');
      await db.execute('CREATE INDEX IF NOT EXISTS idx_battery_events_synced ON $batteryEventsTable(synced)');
      await db.execute('CREATE INDEX IF NOT EXISTS idx_battery_events_company ON $batteryEventsTable(company_code)');
      await db.execute('CREATE INDEX IF NOT EXISTS idx_power_off_events_synced ON $powerOffEventsTable(synced)');
      await db.execute('CREATE INDEX IF NOT EXISTS idx_power_off_events_company ON $powerOffEventsTable(company_code)');
    } catch (e) {
      debugPrint('⚠️ [DB] Index creation error: $e');
    }    // v10.6 (audit 2): new databases get the at_utc columns at once
    await _addAtUtc(db);
  }

  /// v10.6 (audit 2): every queued record keeps its exact instant (UTC ISO) in `at_utc`, written
  /// when it is made and sent as `at`. Rows from before have none — they are read as before.
  static const List<String> atUtcTables = [attendanceTable, attendanceOutTable, selfieLogTable, batteryEventsTable, powerOffEventsTable, fakeGpsTable];
  Future<void> _addAtUtc(Database db) async {
    Future<void> alter(String sql) async {
      try { await _safeAlter(db, sql, '✅ [DB] v25 — $sql'); } catch (e) { debugPrint('⚠️ [DB] v25 skipped: $e'); }   // a table not made yet
    }
    for (final t in atUtcTables) {
      await alter('ALTER TABLE $t ADD COLUMN at_utc TEXT');
    }
  }

  // ── INSERT ─────────────────────────────────────────────────────────────────
  Future<int> insert(String table, Map<String, dynamic> data) async {
    final db = await database;

    if (_currentCompanyCode != null) {
      final existing = data['company_code'];
      if (existing == null) {
        data['company_code'] = _currentCompanyCode;
        debugPrint('🏢 [DB] Auto-injected company_code: $_currentCompanyCode → $table');
      }
    }

    return await db.insert(
      table,
      data,
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  // ── GET ALL ────────────────────────────────────────────────────────────────
  Future<List<Map<String, dynamic>>> getAll(String table) async {
    final db = await database;

    if (_currentCompanyCode != null) {
      if (table == attendanceTable) {
        // Audit 23 Oct (CO-02): the attendance-in selects carry at_utc so queued clock-ins send their real instant
        return await db.query(
          table,
          columns: [
            'attendance_in_id', 'attendance_in_date', 'attendance_in_time',
            'emp_id', 'emp_name', 'job', 'lat_in', 'lng_in',
            'city', 'address', 'location_name', 'posted', 'company_code', 'attendance_mode', 'at_utc',
          ],
          where: 'company_code = ?',
          whereArgs: [_currentCompanyCode],
        );
      }
      return await db.query(
        table,
        where: 'company_code = ?',
        whereArgs: [_currentCompanyCode],
      );
    }

    if (table == attendanceTable) {
      return await db.query(
        table,
        columns: [
          'attendance_in_id', 'attendance_in_date', 'attendance_in_time',
          'emp_id', 'emp_name', 'job', 'lat_in', 'lng_in',
          'city', 'address', 'location_name', 'posted', 'company_code', 'attendance_mode', 'at_utc',
        ],
      );
    }
    return await db.query(table);
  }

  // ── GET UNPOSTED ───────────────────────────────────────────────────────────
  Future<List<Map<String, dynamic>>> getUnposted(String table) async {
    final db = await database;

    if (_currentCompanyCode != null) {
      if (table == attendanceTable) {
        return await db.query(
          table,
          columns: [
            'attendance_in_id', 'attendance_in_date', 'attendance_in_time',
            'emp_id', 'emp_name', 'job', 'lat_in', 'lng_in',
            'city', 'address', 'location_name', 'posted', 'company_code', 'attendance_mode', 'at_utc',
          ],
          where: 'posted = ? AND company_code = ?',
          whereArgs: [0, _currentCompanyCode],
        );
      }
      return await db.query(
        table,
        where: 'posted = ? AND company_code = ?',
        whereArgs: [0, _currentCompanyCode],
      );
    }

    if (table == attendanceTable) {
      return await db.query(
        table,
        columns: [
          'attendance_in_id', 'attendance_in_date', 'attendance_in_time',
          'emp_id', 'emp_name', 'job', 'lat_in', 'lng_in',
          'city', 'address', 'location_name', 'posted', 'at_utc',
        ],
        where: 'posted = ?',
        whereArgs: [0],
      );
    }
    return await db.query(
      table,
      where: 'posted = ?',
      whereArgs: [0],
    );
  }

  // ── CLEANUP ────────────────────────────────────────────────────────────────
  Future<void> cleanupLargeProfiles() async {
    final db = await database;
    final cleared = await db.rawUpdate(
      "UPDATE $attendanceTable SET profile = NULL "
          "WHERE profile IS NOT NULL AND length(profile) > 50000",
    );
    debugPrint('🧹 [AttendanceRepo] cleanupLargeProfiles: cleared $cleared rows');
  }

  // ── MARK AS POSTED ─────────────────────────────────────────────────────────
  Future<int> markAsPosted(String table, String idColumn, String id) async {
    final db = await database;
    final n = await db.update(
      table,
      {"posted": 1},
      where: "$idColumn = ?",
      whereArgs: [id],
    );
    // "Last sync" for the Sync card/dialog — covers manual AND auto sync.
    if (n > 0 && (table == attendanceTable || table == attendanceOutTable)) {
      try {
        final prefs = await SharedPreferences.getInstance();
        await prefs.setString('attendance_last_sync_at', DateTime.now().toIso8601String());
      } catch (_) {}
    }
    return n;
  }

  // ── ATTENDANCE_IN sync bookkeeping (v19) ──────────────────────────────────
  /// Records a failed attempt. [permanent] = server rejected the payload
  /// (4xx / data error) → posted=2 so it is not retried blindly.
  /// v10.5 (audit 3): [rejected] = the server refused this record for good (409 GEOFENCE_REFUSED,
  /// SELFIE_REQUIRED, TIMEZONE_NOT_ALLOWED, 400; clock-out NOT_CLOCKED_IN) → posted = 3, a final
  /// state: never re-queued, never verified, never counted as waiting.
  Future<int> markInSyncFailure(String id, String error,
      {bool permanent = false, bool rejected = false}) async {
    final db = await database;
    final clipped = error.length > 400 ? error.substring(0, 400) : error;
    return await db.rawUpdate(
      'UPDATE $attendanceTable '
          'SET last_sync_error = ?, sync_attempts = COALESCE(sync_attempts, 0) + 1'
          '${rejected ? ", posted = 3" : permanent ? ", posted = 2" : ""} '
          'WHERE attendance_in_id = ?',
      [clipped, id],
    );
  }

  /// Server reported ID_COLLISION: move the local row to a new id.
  Future<int> renameAttendanceInId(String oldId, String newId) async {
    final db = await database;
    return await db.rawUpdate(
      'UPDATE $attendanceTable SET attendance_in_id = ?, last_sync_error = ? '
          'WHERE attendance_in_id = ?',
      [newId, 'ID_COLLISION: was $oldId', oldId],
    );
  }

  /// Rows the server permanently rejected — surfaced in the Sync Status card.
  Future<List<Map<String, dynamic>>> getFailedAttendanceIn() async {
    final db = await database;
    return await db.query(
      attendanceTable,
      columns: [
        'attendance_in_id', 'attendance_in_date', 'attendance_in_time',
        'emp_id', 'emp_name', 'posted', 'last_sync_error', 'sync_attempts',
      ],
      where: _currentCompanyCode != null
          ? 'posted = 2 AND company_code = ?'
          : 'posted = 2',
      whereArgs: _currentCompanyCode != null ? [_currentCompanyCode] : null,
      orderBy: 'rowid DESC',
    );
  }

  /// Phase 0 (17 Oct audit C2): the `posted` state of the clock-in [attendanceId] (null = no such
  /// row on this phone). Its clock-out waits while it is unsent (0) or to be retried (2).
  /// Device audit (20 Oct): the newest clock-out kept on the phone and its clock-in (local times)
  /// — includes one the shift service made at shift end, which the Home card never heard of.
  Future<({DateTime? inAt, DateTime? outAt})> latestClockOutSession() async {
    try {
      final db = await database;
      final r = await db.rawQuery(
          'SELECT o.at_utc AS out_utc, i.at_utc AS in_utc FROM $attendanceOutTable o '
          'LEFT JOIN $attendanceTable i ON i.attendance_in_id = o.attendance_out_id '
          'WHERE o.at_utc IS NOT NULL ORDER BY o.at_utc DESC LIMIT 1');
      if (r.isEmpty) return (inAt: null, outAt: null);
      DateTime? t(Object? v) => DateTime.tryParse('${v ?? ''}')?.toLocal();
      return (inAt: t(r.first['in_utc']), outAt: t(r.first['out_utc']));
    } catch (_) {
      return (inAt: null, outAt: null);
    }
  }

  Future<int?> clockInPosted(String attendanceId) async {
    final db = await database;
    final r = await db.query(attendanceTable, columns: ['posted'],
        where: 'attendance_in_id = ?', whereArgs: [attendanceId], limit: 1);
    if (r.isEmpty) return null;
    return (r.first['posted'] as num?)?.toInt() ?? 0;
  }

  Future<int> requeueAttendanceIn(String id) async {
    final db = await database;
    return await db.update(
      attendanceTable,
      {'posted': 0},
      where: 'attendance_in_id = ? AND posted = 2',
      whereArgs: [id],
    );
  }

  /// Rows written before setCompanyCode() ran have company_code = NULL and
  /// are invisible to every company-filtered query (never synced). Backfill.
  Future<void> backfillCompanyCode(String companyCode) async {
    if (companyCode.isEmpty) return;
    try {
      final db = await database;
      final a = await db.rawUpdate(
        'UPDATE $attendanceTable SET company_code = ? WHERE company_code IS NULL',
        [companyCode],
      );
      final b = await db.rawUpdate(
        'UPDATE $attendanceOutTable SET company_code = ? WHERE company_code IS NULL',
        [companyCode],
      );
      if (a + b > 0) debugPrint('🩹 [DB] backfilled company_code on $a IN / $b OUT rows');
    } catch (e) {
      debugPrint('⚠️ [DB] backfillCompanyCode error: $e');
    }
  }

  // ── SERVER VERIFICATION (v20) ─────────────────────────────────────────────
  /// IDs marked posted=1 that have not been verified in the last [maxAgeDays].
  Future<List<String>> getIdsToVerify(String table, String idColumn,
      {int limit = 100}) async {
    final db = await database;
    final rows = await db.query(
      table,
      columns: [idColumn],
      // v9.5: also re-check rows verified in the last 7 days — a "synced" row can be missing on the
      // server (a 200 "duplicate" of another employee's record before the server fix); the server
      // now checks per employee, and anything missing goes back to Pending and is sent again.
      where: _currentCompanyCode != null
          ? 'posted = 1 AND (verified_at IS NULL OR verified_at >= ?) AND company_code = ?'
          : 'posted = 1 AND (verified_at IS NULL OR verified_at >= ?)',
      whereArgs: [
        DateTime.now().subtract(const Duration(days: 7)).toIso8601String(),
        if (_currentCompanyCode != null) _currentCompanyCode,
      ],
      orderBy: 'rowid DESC',
      limit: limit,
    );
    return rows.map((r) => r[idColumn]?.toString() ?? '').where((s) => s.isNotEmpty).toList();
  }

  Future<void> markVerified(String table, String idColumn, String id,
      {String? serverTime}) async {
    final db = await database;
    await db.update(
      table,
      {
        'verified_at': DateTime.now().toIso8601String(),
        if (serverTime != null) 'server_time': serverTime,
      },
      where: '$idColumn = ?',
      whereArgs: [id],
    );
  }

  /// Server does NOT have this row although we marked it posted → re-queue.
  Future<void> markNotOnServer(String table, String idColumn, String id) async {
    final db = await database;
    await db.update(
      table,
      {
        'posted': 0,
        'verified_at': null,
        'last_sync_error': 'verify: not found on server — re-sending',
      },
      where: '$idColumn = ? AND posted = 1',
      whereArgs: [id],
    );
  }

  // ── ATTENDANCE_OUT sync bookkeeping (v18) ─────────────────────────────────
  /// Records a failed attempt. [permanent] = server rejected the payload
  /// (4xx / ORA-xxxxx) so retrying the same bytes can never succeed → posted=2.
  Future<int> markOutSyncFailure(String id, String error,
      {bool permanent = false, bool rejected = false}) async {
    final db = await database;
    final clipped = error.length > 400 ? error.substring(0, 400) : error;
    return await db.rawUpdate(
      'UPDATE $attendanceOutTable '
          'SET last_sync_error = ?, sync_attempts = COALESCE(sync_attempts, 0) + 1'
          '${rejected ? ", posted = 3" : permanent ? ", posted = 2" : ""} '
          'WHERE attendance_out_id = ?',
      [clipped, id],
    );
  }

  /// Rows the server permanently rejected — surfaced in the Sync Status card.
  Future<List<Map<String, dynamic>>> getFailedAttendanceOut() async {
    final db = await database;
    return await db.query(
      attendanceOutTable,
      where: _currentCompanyCode != null
          ? 'posted = 2 AND company_code = ?'
          : 'posted = 2',
      whereArgs: _currentCompanyCode != null ? [_currentCompanyCode] : null,
      orderBy: 'rowid DESC',
    );
  }

  /// Re-queue a permanently-failed row (after the payload has been repaired).
  Future<int> requeueAttendanceOut(String id) async {
    final db = await database;
    return await db.update(
      attendanceOutTable,
      {'posted': 0},
      where: 'attendance_out_id = ? AND posted = 2',
      whereArgs: [id],
    );
  }

  // ── DELETE (soft — sets posted = -1) ──────────────────────────────────────
  Future<int> delete(String table, String idColumn, String id) async {
    final db = await database;
    return await db.update(
      table,
      {"posted": -1},
      where: "$idColumn = ?",
      whereArgs: [id],
    );
  }

  // ── GET COMPANY CODE ASYNC ─────────────────────────────────────────────────
  static Future<String> getCompanyCodeAsync() async {
    if (_currentCompanyCode != null) {
      return _currentCompanyCode!;
    }

    final prefs = await SharedPreferences.getInstance();
    final companyCode = prefs.getString('companyCode') ?? '';
    if (companyCode.isNotEmpty) {
      _currentCompanyCode = companyCode;
    }
    return companyCode;
  }

  // ══════════════════════════════════════════════════════════════════════════
  // LOCATION TRACKING BULK OPERATIONS (v11)
  // ══════════════════════════════════════════════════════════════════════════

  // ── v10.2 (D-100, MOBILE_API §21.2): points saved first, sent in seq order, deleted after a 200 ──

  /// Saves one point and returns its seq. Throws if it cannot be saved (never silently dropped).
  /// Pure: one fix = its time and place; null for a weak point (no position, its own time).
  static String? pointFixKey(Map data) {
    final at = data['at_utc'], lat = data['lat_in'], lng = data['lng_in'];
    if (at == null || lat == null || lng == null || '$lat'.isEmpty || '$lng'.isEmpty) return null;
    return '$at|$lat|$lng';
  }

  /// 0 = the same fix was already saved (nothing new).
  /// Pure (engine step 1): {bootId, elapsedMs at the fix} from the clock read now; null when the
  /// clock is unknown, the fix time is unknown or in the future, or the fix is before this boot.
  @visibleForTesting
  static ({String bootId, int elapsedMs})? bootClockAtFix(Map<String, dynamic>? clock, DateTime? fixAt, DateTime now) {
    final id = clock?['bootId'], el = clock?['elapsedMs'];
    if (id == null || el is! num || fixAt == null) return null;
    final back = now.difference(fixAt).inMilliseconds;
    if (back < -5000) return null;            // a fix "from the future": the wall clock moved
    final at = el.toInt() - (back < 0 ? 0 : back);
    return at < 0 ? null : (bootId: '$id', elapsedMs: at);
  }

  Future<int> insertPoint(Map<String, dynamic> record) async {
    final db = await database;
    final data = Map<String, dynamic>.from(record)..remove('id');
    if (_currentCompanyCode != null && data['company_code'] == null) data['company_code'] = _currentCompanyCode;
    // v10.10 (audit P8): the session the point belongs to, fixed when it is recorded
    if (data['session_id'] == null) {
      try {
        final prefs = await SharedPreferences.getInstance();
        data['session_id'] = prefs.getString('wf_session_id');
      } catch (_) {}
    }
    // v10.12 (P1 send): speed_accuracy only when the column exists, so a failed migration can
    // never make the insert throw (the point is what matters)
    if (data.containsKey('speed_accuracy')) {
      try {
        _pointsHaveSpeedAccuracy ??= await _hasColumn(db, locationTrackingTable, 'speed_accuracy');
      } catch (_) {}
      if (_pointsHaveSpeedAccuracy != true) data.remove('speed_accuracy');
    }
    if (data.containsKey('screen_on')) {
      try {
        _pointsHaveScreenOn ??= await _hasColumn(db, locationTrackingTable, 'screen_on');
      } catch (_) {}
      if (_pointsHaveScreenOn != true) data.remove('screen_on');
    }
    if (data.containsKey('offline')) {
      try {
        _pointsHaveOffline ??= await _hasColumn(db, locationTrackingTable, 'offline');
      } catch (_) {}
      if (_pointsHaveOffline != true) data.remove('offline');
    }
    if (data.containsKey('last_known')) {
      try {
        _pointsHaveLastKnown ??= await _hasColumn(db, locationTrackingTable, 'last_known');
      } catch (_) {}
      if (_pointsHaveLastKnown != true) data.remove('last_known');
    }
    // engine step 1: the boot clock at the GPS fix — elapsedMs moved back from now to the fix time.
    // Optional: a headless engine without the native channel saves the point without it.
    if (data['boot_id'] == null) {
      try {
        _pointsHaveBootClock ??= await _hasColumn(db, locationTrackingTable, 'boot_id');
        if (_pointsHaveBootClock == true) {
          final c = await WfEvidence.clockNow();
          final b = bootClockAtFix(c, DateTime.tryParse('${data['at_utc'] ?? ''}'), DateTime.now());
          if (b != null) { data['boot_id'] = b.bootId; data['elapsed_ms'] = b.elapsedMs; }
        }
      } catch (_) {}
    }
    if (_pointsHaveBootClock != true) { data.remove('boot_id'); data.remove('elapsed_ms'); }
    // v34 (engine Stage 1): the engine that recorded the point (the old engine when not said)
    try {
      _pointsHaveEngine ??= await _hasColumn(db, locationTrackingTable, 'engine');
    } catch (_) {}
    if (_pointsHaveEngine == true) {
      data['engine'] ??= WfEngine.legacy;
      data['engine_version'] ??= WfEngine.legacyVersion;
    } else {
      data.remove('engine'); data.remove('engine_version');
    }
    // prod (30 Oct, EMP-0005): the app and the shift service both stood in the phone's same last
    // fix when GPS failed — one fix saved twice under two seqs (server seq 312/313, 288/289). The
    // last fixes saved are kept here (shared by both, sent rows are deleted) and a repeat is dropped.
    final fixKey = pointFixKey(data);
    final seq = await db.transaction((txn) async {
      if (fixKey != null) {
        final r = await txn.query('wf_meta', where: 'key = ?', whereArgs: ['point_recent_fixes']);
        final recent = r.isEmpty ? <String>[] : ((jsonDecode('${r.first['value']}') as List?) ?? const []).map((e) => '$e').toList();
        if (recent.contains(fixKey)) return 0;
        await txn.insert('wf_meta', {'key': 'point_recent_fixes', 'value': jsonEncode([...recent, fixKey].reversed.take(30).toList().reversed.toList())},
            conflictAlgorithm: ConflictAlgorithm.replace);
      }
      final id = await txn.insert(locationTrackingTable, data, conflictAlgorithm: ConflictAlgorithm.ignore);
      if (id <= 0) return 0;   // v31: this fix has a row already
      final meta = await txn.query('wf_meta', where: 'key = ?', whereArgs: ['point_seq_base']);
      final base = meta.isEmpty ? 0 : int.tryParse('${meta.first['value']}') ?? 0;
      final seq = base + id;
      await txn.update(locationTrackingTable, {'seq': seq}, where: 'id = ?', whereArgs: [id]);
      return seq;
    });
    if (seq == 0) return 0;   // the same fix was saved already
    try {
      final prefs = await SharedPreferences.getInstance();
      if (seq > (prefs.getInt(pointSeqLastPref) ?? 0)) await prefs.setInt(pointSeqLastPref, seq);
    } catch (_) {}
    await AppUsage.countPoint(); // "App usage today" card (display only)
    return seq;
  }

  /// Points not yet accepted by the server, oldest seq first (only this company's).
  Future<List<Map<String, dynamic>>> getUnsentPoints({int limit = 500}) async {
    final db = await database;
    final where = _currentCompanyCode != null ? 'posted = 0 AND company_code = ?' : 'posted = 0';
    return db.query(locationTrackingTable, where: where, whereArgs: _currentCompanyCode != null ? [_currentCompanyCode] : null,
        orderBy: 'coalesce(seq, id) ASC', limit: limit);
  }

  Future<int> getUnsentPointCount() async {
    final db = await database;
    final r = await db.rawQuery('SELECT COUNT(*) AS n FROM $locationTrackingTable WHERE posted = 0');
    return r.first['n'] as int? ?? 0;
  }

  /// v10.5 (audit 13): a point the server refused on its own (400) — posted = 9, kept on the phone
  /// for support but no longer sent or counted as waiting.
  Future<void> quarantinePoint(int id, String why) async {
    final db = await database;
    await db.rawUpdate('UPDATE $locationTrackingTable SET posted = 9 WHERE id = ?', [id]);
    debugPrint('🧪 [DB] point $id set aside: ${why.length > 120 ? why.substring(0, 120) : why}');
  }

  /// Only after a 200 for the batch that held them.
  Future<int> deletePoints(List<int> ids) async {
    if (ids.isEmpty) return 0;
    final db = await database;
    return db.rawDelete('DELETE FROM $locationTrackingTable WHERE id IN (${ids.map((_) => '?').join(',')})', ids);
  }

  // ── Phase 0 (audit C1, 17 Oct): an old build's native location buffer ──────────────────────
  //
  // Builds up to 8.6.0+78 let the native service keep location records in
  // files/bulk_location_offline.json, and the native code later wrote them into this database
  // with Android's plain SQLite. Since 15 Oct the database is SQLCipher-encrypted: that open
  // failed as "not a database" and Android's default error handler DELETED the database, with
  // every unsent clock-in/out, point and selfie. Native code no longer touches the database;
  // the file is imported here, through the encrypted connection, and deleted only after the
  // rows are committed. A file that cannot be read is kept aside, never deleted.

  static const String legacyNativePointsFile = 'bulk_location_offline.json';

  /// Pure: the rows to queue from the old native buffer [json] (a JSON array of
  /// {locationtracking_id, locationtracking_date, locationtracking_time, user_id, booker_name,
  /// designation, company_code, lat_in, lng_in, accuracy?, timestamp_ms? | at_utc?}).
  /// A record without a position (0,0 or missing) is skipped, as the native import did. The
  /// session is unknown (null): such points are never filed under the session open now.
  /// Throws [FormatException] when [json] is not a JSON array.
  static List<Map<String, dynamic>> legacyNativePointRows(String json, {String? companyCode, required int nowMs}) {
    final t = json.trim();
    if (t.isEmpty) return const [];
    final decoded = jsonDecode(t);
    if (decoded is! List) throw const FormatException('not a JSON array');
    String? str(Object? v) {
      final s = v?.toString().trim();
      return (s == null || s.isEmpty || s == 'null') ? null : s;
    }
    double? toNum(Object? v) => v is num ? v.toDouble() : double.tryParse('${v ?? ''}');
    final rows = <Map<String, dynamic>>[];
    for (var i = 0; i < decoded.length; i++) {
      final r = decoded[i];
      if (r is! Map) continue;
      final lat = toNum(r['lat_in']), lng = toNum(r['lng_in']);
      if (lat == null || lng == null || (lat.abs() < 0.001 && lng.abs() < 0.001)) continue;
      final acc = toNum(r['accuracy']);
      final ms = toNum(r['timestamp_ms']);
      final atUtc = ms != null && ms > 0
          ? DateTime.fromMillisecondsSinceEpoch(ms.toInt(), isUtc: true).toIso8601String()
          : str(r['at_utc']);
      rows.add({
        'locationtracking_id': str(r['locationtracking_id']) ?? 'LEGACY-$nowMs-$i',
        'locationtracking_date': str(r['locationtracking_date']),
        'locationtracking_time': str(r['locationtracking_time']),
        'user_id': str(r['user_id']),
        'lat_in': lat,
        'lng_in': lng,
        'booker_name': str(r['booker_name']),
        'designation': str(r['designation']) ?? 'GPS',
        'company_code': str(r['company_code']) ?? companyCode,
        'posted': 0,
        if (acc != null && acc > 0) 'accuracy': acc,
        if (atUtc != null) 'at_utc': atUtc,
        'session_id': null,
      });
    }
    return rows;
  }

  /// Moves an old build's native location buffer into the encrypted queue (see above). Returns
  /// how many points were queued. Run from the screen isolate only (main.dart), so the file is
  /// never imported twice at the same time.
  Future<int> importLegacyNativePoints() async {
    File? f;
    try {
      f = File(join((await getApplicationSupportDirectory()).path, legacyNativePointsFile));
      if (!await f.exists()) return 0;
    } catch (_) {
      return 0;
    }
    List<Map<String, dynamic>> rows;
    try {
      rows = legacyNativePointRows(await f.readAsString(),
          companyCode: _currentCompanyCode, nowMs: DateTime.now().millisecondsSinceEpoch);
    } catch (e) {
      // unreadable: kept aside for support, never deleted, never retried every start
      try {
        await f.rename('${f.path}.unreadable-${DateTime.now().millisecondsSinceEpoch}');
      } catch (_) {}
      debugPrint('⚠️ [DB] old native location buffer unreadable — kept aside: $e');
      return 0;
    }
    var added = 0;
    if (rows.isNotEmpty) {
      final db = await database;
      int lastSeq = 0;
      await db.transaction((txn) async {
        final meta = await txn.query('wf_meta', where: 'key = ?', whereArgs: ['point_seq_base']);
        final base = meta.isEmpty ? 0 : int.tryParse('${meta.first['value']}') ?? 0;
        for (final row in rows) {
          final dup = await txn.query(locationTrackingTable, columns: ['id'],
              where: 'locationtracking_id = ?', whereArgs: [row['locationtracking_id']], limit: 1);
          if (dup.isNotEmpty) continue;
          final id = await txn.insert(locationTrackingTable, row);
          lastSeq = base + id;
          await txn.update(locationTrackingTable, {'seq': lastSeq}, where: 'id = ?', whereArgs: [id]);
          added++;
        }
      });
      if (lastSeq > 0) {
        try {
          final prefs = await SharedPreferences.getInstance();
          if (lastSeq > (prefs.getInt(pointSeqLastPref) ?? 0)) await prefs.setInt(pointSeqLastPref, lastSeq);
        } catch (_) {}
      }
    }
    // committed (or nothing to keep): only now is the file removed
    try {
      await f.delete();
    } catch (_) {}
    debugPrint('📦 [DB] old native location buffer: $added point(s) queued');
    return added;
  }

  // ══════════════════════════════════════════════════════════════════════════
  // BATTERY EVENTS (v15)
  // ══════════════════════════════════════════════════════════════════════════

  Future<int> insertBatteryEvent({
    required String empId,
    required String empName,
    required String companyCode,
    required String batteryMode,
  }) async {
    final db = await database;
    final now = DateTime.now().toIso8601String();
    final id = await db.insert(batteryEventsTable, {
      'at_utc': DateTime.now().toUtc().toIso8601String(),   // v10.6 (audit 2)
      'emp_id': empId,
      'emp_name': empName,
      'company_code': companyCode,
      'battery_mode': batteryMode,
      'event_time': now,
      'synced': 0,
    });
    debugPrint('💾 [DB] Battery event inserted id=$id mode=$batteryMode');
    return id;
  }

  Future<List<Map<String, dynamic>>> getPendingBatteryEvents() async {
    final db = await database;
    return db.query(batteryEventsTable, where: 'synced = ?', whereArgs: [0]);
  }

  Future<void> markBatteryEventSynced(int id) async {
    final db = await database;
    await db.update(
      batteryEventsTable,
      {'synced': 1},
      where: 'id = ?',
      whereArgs: [id],
    );
  }

  // ══════════════════════════════════════════════════════════════════════════
  // POWER OFF EVENTS (v16)
  // ══════════════════════════════════════════════════════════════════════════

  /// Insert a power-off event. event_time is fixed at insert time and never
  /// changed again — it always reflects the actual shutdown moment, no matter
  /// when the sync eventually happens.
  Future<int> insertPowerOffEvent({
    required String empId,
    required String empName,
    required String companyCode,
    required String eventTime,
    String? atUtc,   // v10.6 (audit 2): the shutdown instant (UTC ISO)
  }) async {
    final db = await database;
    final id = await db.insert(powerOffEventsTable, {
      'emp_id': empId,
      'emp_name': empName,
      'company_code': companyCode,
      'event_time': eventTime,
      'at_utc': atUtc,
      'synced_time': null,
      'synced': 0,
    });
    debugPrint('💾 [DB] Power-off event inserted id=$id event_time=$eventTime');
    return id;
  }

  Future<List<Map<String, dynamic>>> getPendingPowerOffEvents() async {
    final db = await database;
    return db.query(powerOffEventsTable, where: 'synced = ?', whereArgs: [0]);
  }

  Future<void> markPowerOffEventSynced(int id, String syncedTime) async {
    final db = await database;
    await db.update(
      powerOffEventsTable,
      {'synced': 1, 'synced_time': syncedTime},
      where: 'id = ?',
      whereArgs: [id],
    );
  }

  // ══════════════════════════════════════════════════════════════════════════
  // SYNC STATUS — Unposted counts for all tables (used by SyncStatusCard)
  // ══════════════════════════════════════════════════════════════════════════

  /// Returns a map of label → unsynced count for every table that has pending
  /// items.  Used by SyncController to show real-time local DB pending data.
  /// v10.5 (audit 13): clock records refused once (posted = 2, re-queued later) — still on the
  /// phone and not on the server, so they count as "not sent" (posted = 3 = refused for good does not).
  Future<int> countAttendanceRetry() async {
    final db = await database;
    var n = 0;
    for (final t in [attendanceTable, attendanceOutTable]) {
      try {
        final r = await db.rawQuery('SELECT COUNT(*) AS c FROM $t WHERE posted = 2');
        n += (r.first['c'] as int?) ?? 0;
      } catch (_) {}
    }
    return n;
  }

  /// v10.5 (audit 13): at a sign-out the posted = 2 rows go into the kept store too (the server
  /// decides there) instead of being deleted with the database.
  Future<void> requeueAttendanceRetry() async {
    final db = await database;
    for (final t in [attendanceTable, attendanceOutTable]) {
      try { await db.rawUpdate('UPDATE $t SET posted = 0 WHERE posted = 2'); } catch (_) {}
    }
  }

  /// v10.10 (run 1 S7): prefs keys of old stores that nothing writes or sends any more.
  static const List<String> legacyPrefQueues = ['gps_customers_v1', 'gps_visits_v1', 'gps_followups_v1'];
  static const String legacyClearedFlag = 'legacy_queues_cleared_v1';

  /// v10.10 (run 1 S7): the old Customer/Visit/Follow-up prefs stores and the unsent rows of the
  /// `location` / `leave_application` tables were counted as "waiting" forever although nothing
  /// sends them any more. They are cleared once per install (flag [legacyClearedFlag]).
  static Future<void> clearLegacyQueuesOnce() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (prefs.getBool(legacyClearedFlag) == true) return;
      for (final k in legacyPrefQueues) {
        await prefs.remove(k);
      }
      final db = await DBHelper().database;
      for (final t in [locationTable, leaveTable]) {
        try { await db.delete(t, where: 'posted = 0'); } catch (_) {}
      }
      await prefs.setBool(legacyClearedFlag, true);
    } catch (_) {}
  }

  Future<Map<String, int>> getUnpostedCountsFromDB() async {
    final db = await database;
    final Map<String, int> counts = {};

    // Helper: tables that use posted = 0 as "not yet synced"
    Future<int> countPosted(String table) async {
      try {
        final hasCompany = _currentCompanyCode != null;
        final where = hasCompany
            ? 'posted = 0 AND company_code = ?'
            : 'posted = 0';
        final args = hasCompany ? [_currentCompanyCode] : null;
        final r = await db.rawQuery(
          'SELECT COUNT(*) as c FROM $table WHERE $where',
          args,
        );
        return r.first['c'] as int? ?? 0;
      } catch (_) {
        return 0;
      }
    }

    // Helper: tables that use synced = 0 as "not yet synced"
    Future<int> countSynced(String table) async {
      try {
        final hasCompany = _currentCompanyCode != null;
        final where = hasCompany
            ? 'synced = 0 AND company_code = ?'
            : 'synced = 0';
        final args = hasCompany ? [_currentCompanyCode] : null;
        final r = await db.rawQuery(
          'SELECT COUNT(*) as c FROM $table WHERE $where',
          args,
        );
        return r.first['c'] as int? ?? 0;
      } catch (_) {
        return 0;
      }
    }

    final clockIn  = await countPosted(attendanceTable);
    final clockOut = await countPosted(attendanceOutTable);
    // v10.10 (run 1 S7): `location` and `leave_application` are no longer counted — nothing
    // writes or sends them any more (see [clearLegacyQueuesOnce]).
    final gpsTrack = await countPosted(locationTrackingTable);
    final selfie   = await countPosted(selfieLogTable);
    final fakeGps  = await countPosted(fakeGpsTable);
    final battery  = await countSynced(batteryEventsTable);
    final powerOff = await countSynced(powerOffEventsTable);

    if (clockIn  > 0) counts['Clock In']  = clockIn;
    if (clockOut > 0) counts['Clock Out'] = clockOut;
    if (gpsTrack > 0) counts['GPS Track'] = gpsTrack;
    if (selfie   > 0) counts['Selfie']    = selfie;
    if (fakeGps  > 0) counts['Fake GPS']  = fakeGps;
    if (battery  > 0) counts['Battery']   = battery;
    if (powerOff > 0) counts['Power Off'] = powerOff;

    debugPrint('📊 [DB] Unsynced counts: $counts');
    return counts;
  }
}