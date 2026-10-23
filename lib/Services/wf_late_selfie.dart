// ═══════════════════════════════════════════════════════════════════════════
// wf_late_selfie.dart — v10.10 (Mobile API §7.6, D-106): a selfie that was TAKEN but could not be
// uploaded with its clock record.
//
//   • The clock record goes without selfieFileId and with "selfieTaken": true (the server accepts
//     it and flags "selfie_missing" for the manager).
//   • The photo waits here, sealed (WfVault), and is sent later:
//       POST /files (kind selfie_in | selfie_out)  →  POST /attendance/selfie {clientRef, selfieFileId, at}
//   • 200 → deleted. A "later" answer (incl. module off / consent) → kept; 404 (clock record not
//     on the server yet) → kept for 3 days. Any other refusal → listed in WfRefused and dropped.
// ═══════════════════════════════════════════════════════════════════════════
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'wf_queue_lock.dart';
import 'wf_api.dart';
import 'wf_refused.dart';
import 'wf_vault.dart';
import 'wf_visit_actions.dart';

class WfLateSelfie {
  WfLateSelfie._();

  static const String _kQueue = 'wf_late_selfies';
  static bool _draining = false;

  /// v10.10 (audit week 1): a 404 (clock record not on the server) is retried this long, then
  /// listed as refused — before, it was retried for ever.
  static const Duration notFoundFor = Duration(days: 3);

  static Future<Directory> _dir() async {
    final d = Directory(p.join((await getApplicationDocumentsDirectory()).path, 'late_selfies'));
    if (!await d.exists()) await d.create(recursive: true);
    return d;
  }

  /// Keeps [bytes] for the clock record [clientRef] ([kind] selfie_in | selfie_out).
  static Future<void> add({required String clientRef, required String kind, required String seed,
      required Uint8List bytes, required DateTime at}) async {
    try {
      final f = File(p.join((await _dir()).path, '$clientRef.bin'));
      await WfVault.writeFile(f, bytes);
      // sync audit (20 Oct, risk 1): under the shared queue lock
      await WfQueueLock.edit(_kQueue, (l) => l
        ..removeWhere((e) { try { return (jsonDecode(e) as Map)['clientRef'] == clientRef; } catch (_) { return false; } })
        ..add(jsonEncode({'clientRef': clientRef, 'kind': kind, 'seed': seed, 'at': at.toUtc().toIso8601String(), 'file': f.path})));
    } catch (e) {
      debugPrint('⚠️ [LateSelfie] could not keep the selfie: $e');
    }
  }

  /// Audit 23 Oct (F9-02): selfies that could not be read on the phone — kept, out of the queue.
  static const String kAside = 'wf_late_selfies_aside';

  static Future<void> _setAside(String raw, String why, {DateTime? at}) async {
    await WfQueueLock.append(kAside, raw);
    await WfRefused.add(stream: 'Selfies', what: 'A selfie', message: why, at: at);
  }

  /// Sends what is waiting (oldest first). Safe to call often.
  static Future<void> drain() async {
    if (_draining) return;
    _draining = true;
    try {
      final l = await WfQueueLock.read(_kQueue);
      final keep = <String>[];
      var stop = false;
      for (final raw in l) {
        if (stop) { keep.add(raw); continue; }
        // Audit 23 Oct (F9-02): a damaged line is set aside (kept), the rest still goes
        final Map<String, dynamic> e;
        try {
          e = Map<String, dynamic>.from(jsonDecode(raw) as Map);
        } catch (_) {
          await _setAside(raw, 'Damaged on the phone');
          continue;
        }
        final f = File('${e['file']}');
        if (!await f.exists()) continue;
        final at = DateTime.tryParse('${e['at']}') ?? DateTime.now();
        try {
          final fileId = await WfApi.uploadFile(await WfVault.readFile(f), kind: '${e['kind']}', seed: '${e['seed']}', at: at);
          if (fileId == null) { keep.add(raw); stop = true; continue; }   // no fileId in the reply: later
          final r = await WfApi.post('/attendance/selfie', {
            'clientRef': e['clientRef'], 'selfieFileId': fileId, 'at': WfApi.utcIso(at),
            'kind': e['kind'],   // Audit 2 (16 Oct): selfie_in | selfie_out (server reads kind)
          });
          final code = WfApi.codeOf(r.body);
          if (r.statusCode == 200) {
            await f.delete();
          } else if (WfApi.isHold(r.statusCode, code)) {
            keep.add(raw);   // server busy / module off / consent not yet accepted
            stop = true;
          } else if (r.statusCode == 404 && DateTime.now().difference(at) < notFoundFor) {
            keep.add(raw);   // clock record not on the server yet
          } else {
            debugPrint('⚠️ [LateSelfie] refused for good (${r.statusCode}) — dropped');
            await WfRefused.add(stream: 'Selfies', what: e['kind'] == 'selfie_out' ? 'Clock-out selfie' : 'Clock-in selfie',
                status: r.statusCode, code: code,
                message: r.statusCode == 404 ? 'Its clock record never reached the server' : WfApi.messageOf(r.body), at: at);
            await f.delete();
          }
        } on SocketException {
          keep.add(raw);
          stop = true;
        } on WfApiError catch (err) {
          if (WfApi.isHold(err.status, err.code)) {
            keep.add(raw);
            stop = true;
          } else {
            await WfRefused.add(stream: 'Selfies', what: e['kind'] == 'selfie_out' ? 'Clock-out selfie' : 'Clock-in selfie',
                status: err.status, code: err.code, message: err.message, at: at);
            await f.delete();
          }
        } catch (err) {
          debugPrint('⚠️ [LateSelfie] $err');
          if (WfVisitActions.isNetworkFault(err)) {
            keep.add(raw);
            stop = true;
          } else {
            // Audit 23 Oct (F9-02): an unreadable photo (vault/file error) is set aside (file kept),
            // no longer stopping every selfie after it for good
            await _setAside(raw, 'Could not be read on the phone — kept', at: at);
          }
        }
      }
      // sync audit (20 Oct, risk 1): only what this run finished leaves (a selfie kept meanwhile stays)
      final gone = {...l}..removeAll(keep);
      await WfQueueLock.edit(_kQueue, (now) => now.where((e) => !gone.contains(e)).toList());
    } finally {
      _draining = false;
    }
  }
}
