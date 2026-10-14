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
import 'package:shared_preferences/shared_preferences.dart';

class WfEventChain {
  static const String kHead = 'wf_chain_head'; // {"seq":n,"hash":"…"}
  static const String kLinks = 'wf_chain_links'; // clientRef → {"seq","prevHash","hash"}
  static const int _keepLinks = 3000; // links kept for re-sends (oldest dropped first)
  static final String zeroHash = '0' * 64;

  static Future<void> _lock = Future.value();

  /// Runs [f] alone (one chain writer at a time).
  static Future<T> _serial<T>(Future<T> Function() f) {
    final done = Completer<T>();
    _lock = _lock.then((_) async {
      try {
        done.complete(await f());
      } catch (e, s) {
        done.completeError(e, s);
      }
    });
    return done.future;
  }

  /// Run 2 (F50): links [items] (each a wire event with clientRef/type/at/data; `chain` is added
  /// in place), runs [post], and KEEPS the new links only when [ok] says the server took the
  /// batch. A batch that fails (no internet, refused) gives its seq numbers back, so an event that
  /// is dropped later never leaves a hole in the chain. An event already linked and delivered
  /// (re-send after a lost answer) keeps its first link.
  static Future<T> linkAndSend<T>(List<Map<String, dynamic>> items, Future<T> Function() post, bool Function(T) ok) =>
      _serial(() async {
        final prefs = await SharedPreferences.getInstance();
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
        final r = await post();
        if (made.isNotEmpty && ok(r)) {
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
        return r;
      });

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
