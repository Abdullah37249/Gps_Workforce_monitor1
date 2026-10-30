// ═══════════════════════════════════════════════════════════════════════════
// wf_event_chain.dart — v10.12 (MOBILE_API §9.7): every event this install sends is linked to
// the one before it: `chain: { seq, prevHash, hash }`.
//
//   hash = SHA-256 (hex) of the canonical JSON of {clientRef, type, at, data, seq, prevHash}:
//   keys sorted at every level, no spaces, `at` = UTC ISO with milliseconds (JS toISOString),
//   whole-number doubles written as integers (as JavaScript writes them). The first event's
//   prevHash is 64 zeros.
//
// A link is kept only once the server took the event (run 2, F50), and then ONCE per clientRef, so
// a re-send after a lost answer carries the same seq / hash. Breaks are reported to admins by the server, never refused.
// ═══════════════════════════════════════════════════════════════════════════
import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite/sqflite.dart';

import '../Database/db_helper.dart';

class WfEventChain {
  static const String kHead = 'wf_chain_head'; // {"seq":n,"hash":"…"}
  static const String kLinks = 'wf_chain_links'; // clientRef → {"seq","prevHash","hash"}
  static const int _keepLinks = 3000; // links kept for re-sends (oldest dropped first)
  static final String zeroHash = '0' * 64;

  static Future<void> _lock = Future.value();

  /// Runs [f] alone (one chain writer at a time) — in this isolate (a queue) AND across isolates
  /// (the app and the "Shift Active" service): run 2 retest, Work-Force found a fork at chain seq
  /// 88 — APP_PROCESS_START and AUTO_TIME both read head 87 right after a restart, the server
  /// reported "seq reused" / "prev mismatch" (a false tamper alert). The cross-isolate lock is a
  /// lease row in the app's SQLite database (shared by every isolate; SQLite serialises writers).
  static Future<T> _serial<T>(Future<T> Function() f) {
    final done = Completer<T>();
    _lock = _lock.then((_) async {
      final held = await _acquire();
      // 30 Oct: a send can outlast the lease (30-s timeout + one retry); the holder renews it while
      // it works, so the other isolate never takes a lease that is still in use
      final renew = held ? Timer.periodic(_renewEvery, (_) => _renew()) : null;
      try {
        done.complete(await f());
      } catch (e, s) {
        done.completeError(e, s);
      } finally {
        renew?.cancel();
        if (held) await _release();
      }
    });
    return done.future;
  }

  static final String _me = '${DateTime.now().microsecondsSinceEpoch}-${identityHashCode(Object())}';
  // 30 Oct: the wait is longer than the lease — a holder that died frees it after 60 s, a live one
  // renews it every 20 s; going on unlocked is left for a database that stays unusable
  static const Duration _lease = Duration(seconds: 60), _waitMax = Duration(seconds: 90),
      _renewEvery = Duration(seconds: 20);

  /// Pure: may [me] take the lease held by [owner] until [until] (ms) at [nowMs]?
  @visibleForTesting
  static bool leaseFree(String? owner, int? until, String me, int nowMs) =>
      owner == null || owner.isEmpty || owner == me || (until ?? 0) <= nowMs;

  static Future<Database?> _db() async {
    try {
      final db = await DBHelper().database;
      await db.execute('CREATE TABLE IF NOT EXISTS wf_chain_lock(id INTEGER PRIMARY KEY CHECK (id = 1), owner TEXT, until INTEGER)');
      return db;
    } catch (_) {
      return null;   // no database (tests) — this isolate's queue only
    }
  }

  /// true = this isolate holds the lease. Waits up to [_waitMax] (longer than [_lease]), then goes
  /// on without it (a lost lease must never stop events; the worst case is the old behaviour).
  static Future<bool> _acquire() async {
    final db = await _db();
    if (db == null) return false;
    final end = DateTime.now().add(_waitMax);
    while (true) {
      try {
        final took = await db.transaction((txn) async {
          final now = DateTime.now().millisecondsSinceEpoch;
          final r = await txn.query('wf_chain_lock', where: 'id = 1');
          final owner = r.isEmpty ? null : r.first['owner'] as String?;
          final until = r.isEmpty ? null : (r.first['until'] as num?)?.toInt();
          if (!leaseFree(owner, until, _me, now)) return false;
          await txn.insert('wf_chain_lock', {'id': 1, 'owner': _me, 'until': now + _lease.inMilliseconds},
              conflictAlgorithm: ConflictAlgorithm.replace);
          return true;
        });
        if (took) return true;
      } catch (_) {
        // 29 Oct (prod, seq_reused on CRASH events): a busy database (the other isolate writing)
        // is a wait, not "go on unlocked" — two engines appending at once forked the chain
      }
      if (DateTime.now().isAfter(end)) return false;
      await Future.delayed(const Duration(milliseconds: 200));
    }
  }

  static Future<void> _renew() async {
    try {
      final db = await _db();
      await db?.update('wf_chain_lock', {'until': DateTime.now().millisecondsSinceEpoch + _lease.inMilliseconds},
          where: 'id = 1 AND owner = ?', whereArgs: [_me]);
    } catch (_) {}
  }

  static Future<void> _release() async {
    try {
      final db = await _db();
      await db?.delete('wf_chain_lock', where: 'id = 1 AND owner = ?', whereArgs: [_me]);
    } catch (_) {}
  }

  /// Run 2 (F50): links [items] (each a wire event with clientRef/type/at/data; `chain` is added
  /// in place), runs [post], and KEEPS the new links only when [ok] says the server took the
  /// batch. A batch the server refused (4xx) gives its seq numbers back; one that may have reached
  /// it (no answer, 5xx) keeps them (29 Oct), since a reused seq is a tamper alert and a hole is not. An event already linked and delivered
  /// (re-send after a lost answer) keeps its first link.
  static Future<T> linkAndSend<T>(List<Map<String, dynamic>> items, Future<T> Function() post, bool Function(T) ok) =>
      _serial(() async {
        final prefs = await SharedPreferences.getInstance();
        // the other isolate may have moved the head: read it from disk, not this isolate's cache
        try {
          await prefs.reload();
        } catch (_) {}
        final links = _readMap(prefs.getString(kLinks));
        final head = _readMap(prefs.getString(kHead));
        var seq = (head['seq'] as num?)?.toInt() ?? 0;
        var prev = (head['hash'] as String?) ?? zeroHash;
        final made = <String, Map<String, dynamic>>{};
        for (final m in items) {
          final ref = '${m['clientRef']}';
          final old = links[ref];
          if (old is Map) {
            m['chain'] = Map<String, dynamic>.from(old);
            continue;
          }
          seq += 1;
          final hash = hashOf(clientRef: ref, type: '${m['type']}', at: '${m['at']}', data: m['data'], seq: seq, prevHash: prev);
          final link = <String, dynamic>{'seq': seq, 'prevHash': prev, 'hash': hash};
          m['chain'] = link;
          made[ref] = link;
          prev = hash;
        }
        // 29 Oct (prod, seq_reused): a send that may have reached the server (no answer, 5xx) keeps
        // its links too. The server stored seq N, the app gave N back, and the next event took N
        // again. A re-send reuses the kept link; a link never delivered is only a gap.
        T r;
        try {
          r = await post();
        } catch (_) {
          if (made.isNotEmpty) await _keep(prefs, links, made, seq, prev);
          rethrow;
        }
        if (made.isNotEmpty && (ok(r) || mayHaveStored(r is http.Response ? r.statusCode : null))) {
          await _keep(prefs, links, made, seq, prev);
        }
        return r;
      });

  /// Pure: a reply after which the server may hold the batch (a gateway or server error).
  /// A 4xx is a refusal before storing: its seq numbers are given back.
  @visibleForTesting
  static bool mayHaveStored(int? status) => status != null && status >= 500;

  static Future<void> _keep(SharedPreferences prefs, Map<String, dynamic> links,
      Map<String, Map<String, dynamic>> made, int seq, String prev) async {
    links.addAll(made);
    if (links.length > _keepLinks) {
      final keys = links.keys.toList()
        ..sort((a, b) => ((links[a] as Map)['seq'] as num).compareTo((links[b] as Map)['seq'] as num));
      for (final k in keys.take(links.length - _keepLinks)) {
        links.remove(k);
      }
    }
    await prefs.setString(kLinks, jsonEncode(links));
    await prefs.setString(kHead, jsonEncode({'seq': seq, 'hash': prev}));
  }

  /// One event's link, kept at once (tests and callers that send on their own).
  static Future<Map<String, dynamic>> linkFor({
    required String clientRef,
    required String type,
    required String atIso,
    required Object? data,
  }) async {
    final m = <String, dynamic>{'clientRef': clientRef, 'type': type, 'at': atIso, 'data': data};
    await linkAndSend<bool>([m], () async => true, (v) => v);
    return Map<String, dynamic>.from(m['chain'] as Map);
  }

  static Map<String, dynamic> _readMap(String? s) {
    if (s == null || s.isEmpty) return <String, dynamic>{};
    try {
      final v = jsonDecode(s);
      return v is Map ? Map<String, dynamic>.from(v) : <String, dynamic>{};
    } catch (_) {
      return <String, dynamic>{};
    }
  }

  /// Pure: the §9.7 hash.
  static String hashOf({
    required String clientRef,
    required String type,
    required String at,
    required Object? data,
    required int seq,
    required String prevHash,
  }) {
    final text = canonical({
      'clientRef': clientRef,
      'type': type,
      'at': jsIso(at),
      'data': data ?? <String, dynamic>{},
      'seq': seq,
      'prevHash': prevHash,
    });
    return sha256.convert(utf8.encode(text)).toString();
  }

  /// Pure: `at` as JavaScript's toISOString writes it (UTC, exactly 3 fraction digits).
  static String jsIso(String at) {
    final d = DateTime.tryParse(at);
    if (d == null) return at;
    final u = d.toUtc();
    String p(int n, [int w = 2]) => n.toString().padLeft(w, '0');
    return '${p(u.year, 4)}-${p(u.month)}-${p(u.day)}T${p(u.hour)}:${p(u.minute)}:${p(u.second)}.${p(u.millisecond, 3)}Z';
  }

  /// Pure: canonical JSON (sorted keys at every level, no spaces, JS number form).
  static String canonical(Object? v) {
    if (v is Map) {
      final keys = v.keys.map((k) => '$k').toList()..sort();
      return '{${keys.map((k) => '${jsonEncode(k)}:${canonical(v[k])}').join(',')}}';
    }
    if (v is Iterable) return '[${v.map(canonical).join(',')}]';
    if (v is double && v.isFinite && v == v.truncateToDouble() && v.abs() < 1e21) {
      return v.toInt().toString();
    }
    return jsonEncode(v);
  }
}
