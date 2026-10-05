// ═══════════════════════════════════════════════════════════════════════════
// wf_late_selfie.dart — v10.10 (Mobile API §7.6, D-106): a selfie that was TAKEN but could not be
// uploaded with its clock record.
//
//   • The clock record goes without selfieFileId and with "selfieTaken": true (the server accepts
//     it and flags "selfie_missing" for the manager).
//   • The photo waits here, sealed (WfVault), and is sent later:
//       POST /files (kind selfie_in | selfie_out)  →  POST /attendance/selfie {clientRef, selfieFileId, at}
//   • 200 → deleted. 404 (clock record not on the server yet) or a "later" answer → kept.
//     Any other refusal → dropped (the clock record already carries the flag).
// ═══════════════════════════════════════════════════════════════════════════
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'wf_api.dart';
import 'wf_vault.dart';

class WfLateSelfie {
  WfLateSelfie._();

  static const String _kQueue = 'wf_late_selfies';
  static bool _draining = false;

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
      final prefs = await SharedPreferences.getInstance();
      final l = prefs.getStringList(_kQueue) ?? <String>[];
      l.removeWhere((e) => (jsonDecode(e) as Map)['clientRef'] == clientRef);
      l.add(jsonEncode({'clientRef': clientRef, 'kind': kind, 'seed': seed, 'at': at.toUtc().toIso8601String(), 'file': f.path}));
      await prefs.setStringList(_kQueue, l);
    } catch (e) {
      debugPrint('⚠️ [LateSelfie] could not keep the selfie: $e');
    }
  }

  /// Sends what is waiting (oldest first). Safe to call often.
  static Future<void> drain() async {
    if (_draining) return;
    _draining = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      final l = prefs.getStringList(_kQueue) ?? <String>[];
      final keep = <String>[];
      var stop = false;
      for (final raw in l) {
        if (stop) { keep.add(raw); continue; }
        final e = Map<String, dynamic>.from(jsonDecode(raw) as Map);
        final f = File('${e['file']}');
        if (!await f.exists()) continue;
        final at = DateTime.tryParse('${e['at']}') ?? DateTime.now();
        try {
          final fileId = await WfApi.uploadFile(await WfVault.readFile(f), kind: '${e['kind']}', seed: '${e['seed']}', at: at);
          if (fileId == null) { keep.add(raw); stop = true; continue; }   // storage full: later
          final r = await WfApi.post('/attendance/selfie', {
            'clientRef': e['clientRef'], 'selfieFileId': fileId, 'at': WfApi.utcIso(at),
          });
          if (r.statusCode == 200) {
            await f.delete();
          } else if (r.statusCode == 404 || WfApi.isLater(r.statusCode)) {
            keep.add(raw);   // clock record not there yet / server busy
            if (WfApi.isLater(r.statusCode)) stop = true;
          } else {
            debugPrint('⚠️ [LateSelfie] refused for good (${r.statusCode}) — dropped');
            await f.delete();
          }
        } on SocketException {
          keep.add(raw);
          stop = true;
        } on WfApiError catch (err) {
          if (WfApi.isLater(err.status)) { keep.add(raw); stop = true; } else { await f.delete(); }
        } catch (err) {
          debugPrint('⚠️ [LateSelfie] $err');
          keep.add(raw);
          stop = true;
        }
      }
      await prefs.setStringList(_kQueue, keep);
    } finally {
      _draining = false;
    }
  }
}
