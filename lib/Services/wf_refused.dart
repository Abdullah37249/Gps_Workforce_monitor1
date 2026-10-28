// ═══════════════════════════════════════════════════════════════════════════
// wf_refused.dart — v10.10 (audit week 1): one list of the records a queue dropped for good.
//
// Before, a queue that dropped a record (a validation refusal, a record that can no longer be
// read, an outbox store past its send-only pass) only wrote a debug line, so nobody could see
// that something never reached the server. Every drop is now kept here (newest last, at most
// [cap]) and listed in Sync details as "Not accepted: <reason>".
// ═══════════════════════════════════════════════════════════════════════════
import 'dart:async';
import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import 'wf_error_reporter.dart';
import 'wf_errors.dart';

class WfRefused {
  WfRefused._();

  static const String kList = 'wf_refused_all';
  static const int cap = 200;

  /// Keeps one dropped record. [stream] is the queue (e.g. "Breaks"), [what] what it was.
  static Future<void> add({
    required String stream,
    required String what,
    int status = 0,
    String code = '',
    String message = '',
    DateTime? at,
    bool report = true,
  }) async {
    // owner (19 Oct, errors): an unexpected failure (no answer / 5xx) is reported; refusals are not.
    // 28 Oct (prod ERR-3CFXXN): a point the phone itself sets aside by the server's rules is listed
    // only ([report] false) — expected, not an error.
    if (report && (status <= 0 || status >= 500)) {
      unawaited(WfErrorReporter.reportSync(stream: stream, status: status <= 0 ? null : status,
          code: code.isEmpty ? null : code, message: message));
    }
    try {
      final prefs = await SharedPreferences.getInstance();
      final l = append(prefs.getStringList(kList) ?? const <String>[], {
        'stream': stream,
        'what': what,
        'when': (at ?? DateTime.now()).toUtc().toIso8601String(),
        'status': status,
        'code': code,
        'message': message,
      });
      await prefs.setStringList(kList, l);
    } catch (_) {}
  }

  /// Pure: [list] with [entry] added, the oldest removed above [cap].
  static List<String> append(List<String> list, Map<String, dynamic> entry, {int max = cap}) {
    final l = List<String>.of(list)..add(jsonEncode(entry));
    return l.length > max ? l.sublist(l.length - max) : l;
  }

  static Future<List<Map<String, dynamic>>> all() async {
    final prefs = await SharedPreferences.getInstance();
    final out = <Map<String, dynamic>>[];
    for (final s in prefs.getStringList(kList) ?? const <String>[]) {
      try { out.add(Map<String, dynamic>.from(jsonDecode(s) as Map)); } catch (_) {}
    }
    return out;
  }

  static Future<void> clear() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(kList);
  }

  /// "Not accepted: <reason>" text for one entry.
  static String label(Map<String, dynamic> e) {
    final msg = '${e['message'] ?? ''}'.trim();
    final code = '${e['code'] ?? ''}'.trim();
    final status = e['status'] is int ? e['status'] as int : int.tryParse('${e['status']}') ?? 0;
    // owner (19 Oct, errors): raw server text never reaches the screen — only safe plain words,
    // else the app's text for the code, else a plain sentence.
    if (WfErrors.safeText(msg)) return 'Not accepted: $msg';
    final known = WfErrors.userMessageCodes[code] ?? WfErrors.serverTexts[code] ??
        WfErrors.clientTexts[code] ?? WfErrors.serverTexts['HTTP_$status'];
    return 'Not accepted: ${known ?? 'could not be sent'}';
  }
}
