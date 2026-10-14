// ═══════════════════════════════════════════════════════════════════════════
// wf_event_chain.dart — v10.12 (MOBILE_API §9.7): every event this install sends is linked to
// the one before it: `chain: { seq, prevHash, hash }`.
//
//   hash = SHA-256 (hex) of the canonical JSON of {clientRef, type, at, data, seq, prevHash}:
//   keys sorted at every level, no spaces, `at` = UTC ISO with milliseconds (JS toISOString),
//   whole-number doubles written as integers (as JavaScript writes them). The first event's
//   prevHash is 64 zeros.
//
// A link is made ONCE per clientRef and kept, so a re-send after a lost answer carries the same
// seq / hash. Breaks are reported to admins by the server, never refused.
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

  /// The chain link for one event; the same clientRef always gets the same link.
  static Future<Map<String, dynamic>> linkFor({
    required String clientRef,
    required String type,
    required String atIso,
    required Object? data,
  }) {
    final done = Completer<Map<String, dynamic>>();
    _lock = _lock.then((_) async {
      try {
        done.complete(await _link(clientRef, type, atIso, data));
      } catch (e, s) {
        done.completeError(e, s);
      }
    });
    return done.future;
  }

  static Future<Map<String, dynamic>> _link(String clientRef, String type, String atIso, Object? data) async {
    final prefs = await SharedPreferences.getInstance();
    final links = _readMap(prefs.getString(kLinks));
    final old = links[clientRef];
    if (old is Map) return Map<String, dynamic>.from(old);

    final head = _readMap(prefs.getString(kHead));
    final seq = ((head['seq'] as num?)?.toInt() ?? 0) + 1;
    final prevHash = (head['hash'] as String?) ?? zeroHash;
    final hash = hashOf(clientRef: clientRef, type: type, at: atIso, data: data, seq: seq, prevHash: prevHash);
    final link = <String, dynamic>{'seq': seq, 'prevHash': prevHash, 'hash': hash};

    links[clientRef] = link;
    if (links.length > _keepLinks) {
      final keys = links.keys.toList()
        ..sort((a, b) => ((links[a] as Map)['seq'] as num).compareTo((links[b] as Map)['seq'] as num));
      for (final k in keys.take(links.length - _keepLinks)) {
        links.remove(k);
      }
    }
    await prefs.setString(kLinks, jsonEncode(links));
    await prefs.setString(kHead, jsonEncode({'seq': seq, 'hash': hash}));
    return link;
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
