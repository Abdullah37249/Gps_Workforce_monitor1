// ═════════════════════════════════════════════════════════════════════════════
// WfEarlyOut — leaving before the shift end (MOBILE_API §7 earlyOut, D-107 C)
//
// From /config:  "earlyOutReasons": [{ "code", "name", "nameAr", "needsText" }, …]
//                "company": { "earlyOutApprovalMinutes": 30, … }
// A clock-out by hand before the shift end asks for a reason (sheet in early_out_sheet.dart) and
// sends  earlyOut: { minutesEarly, reasonCode, reasonText }  with the clock-out. The server never
// refuses it; its reply carries  earlyExit: { id, code, minutesEarly, status: noted|pending,
// needsApproval }. No reasons in /config → no sheet (the clock-out goes as before).
// Automatic clock-outs (shift end, geofence, remote) never ask.
// The earlyOut block is kept with the queued clock-out row (attendanceOut.early_out, JSON), so a
// clock-out sent later still carries it.
// ═════════════════════════════════════════════════════════════════════════════
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:get/get.dart';

import '../ui/app_toast.dart';
import 'wf_travel.dart' show trT;

class EarlyOutReason {
  final String code;
  final String name;
  final String? nameAr;
  final bool needsText;
  const EarlyOutReason(this.code, this.name, {this.nameAr, this.needsText = false});

  /// The name in the app language (Arabic only when the app runs in Arabic and one is given).
  String label({bool? arabic}) {
    final ar = arabic ?? (Get.locale?.languageCode.toLowerCase() == 'ar');
    return ar && (nameAr ?? '').trim().isNotEmpty ? nameAr!.trim() : name;
  }
}

/// The reply's earlyExit block.
class EarlyExit {
  final String? id;
  final String? code;
  final int? minutesEarly;
  final String status;   // noted | pending
  final bool needsApproval;
  const EarlyExit({this.id, this.code, this.minutesEarly, required this.status, this.needsApproval = false});
  bool get pending => status == 'pending';
}

class WfEarlyOut {
  WfEarlyOut._();

  static const int maxTextLength = 200;

  /// Pure: the reasons of /config (bad entries skipped). Empty = no sheet.
  static List<EarlyOutReason> reasons(Map? cfg) {
    final raw = cfg?['earlyOutReasons'];
    if (raw is! List) return const [];
    final out = <EarlyOutReason>[];
    for (final r in raw) {
      if (r is! Map) continue;
      final code = '${r['code'] ?? ''}'.trim();
      // prod v1.9.0 sends label / labelAr (device test 21 Oct); name / nameAr kept for older servers
      final name = '${r['label'] ?? r['name'] ?? ''}'.trim();
      if (code.isEmpty || name.isEmpty) continue;
      out.add(EarlyOutReason(code, name,
          nameAr: (r['labelAr'] ?? r['nameAr'])?.toString(), needsText: r['needsText'] == true));
    }
    return out;
  }

  /// Pure: company.earlyOutApprovalMinutes (null = not set).
  static int? approvalMinutes(Map? cfg) {
    // prod v1.9.0 sends it top-level (device test 21 Oct); company.* kept for older servers
    final c = cfg?['company'];
    final v = cfg?['earlyOutApprovalMinutes'] ?? (c is Map ? c['earlyOutApprovalMinutes'] : null);
    return v is num ? v.toInt() : int.tryParse('${v ?? ''}');
  }

  /// Pure: whole minutes before [shiftEnd] at [now], rounded up (0 = not early).
  /// Owner (21 Nov): a clock-out before the shift has started ([shiftStart]) is never an early exit.
  static int minutesEarly(DateTime? shiftEnd, DateTime now, {DateTime? shiftStart}) {
    if (shiftEnd == null || !now.isBefore(shiftEnd)) return 0;
    if (shiftStart != null && now.isBefore(shiftStart)) return 0;
    final s = shiftEnd.difference(now).inSeconds;
    return (s + 59) ~/ 60;
  }

  /// Pure: is the reason text acceptable for [r]?
  static bool textOk(EarlyOutReason r, String text) {
    final t = text.trim();
    if (t.length > maxTextLength) return false;
    return !r.needsText || t.isNotEmpty;
  }

  /// Pure: the earlyOut body block.
  static Map<String, dynamic> body({required int minutesEarly, required String reasonCode, String? reasonText}) {
    final t = (reasonText ?? '').trim();
    return {
      'minutesEarly': minutesEarly,
      'reasonCode': reasonCode,
      'reasonText': t.isEmpty ? null : (t.length > maxTextLength ? t.substring(0, maxTextLength) : t),
    };
  }

  /// Pure: the block kept on the row (JSON text) → the body block; anything unreadable → null.
  static Map<String, dynamic>? fromStored(dynamic stored) {
    if (stored == null) return null;
    try {
      final j = stored is Map ? stored : jsonDecode('$stored');
      if (j is! Map || j['reasonCode'] == null) return null;
      final m = j['minutesEarly'];
      return body(
          minutesEarly: m is num ? m.toInt() : int.tryParse('$m') ?? 0,
          reasonCode: '${j['reasonCode']}',
          reasonText: j['reasonText']?.toString());
    } catch (_) {
      return null;
    }
  }

  /// Pure: the reply's earlyExit block (null when there is none).
  static EarlyExit? exitOf(String replyBody) {
    try {
      final j = jsonDecode(replyBody);
      final e = j is Map ? j['earlyExit'] : null;
      if (e is! Map) return null;
      final m = e['minutesEarly'];
      return EarlyExit(
        id: e['id']?.toString(),
        code: e['code']?.toString(),
        minutesEarly: m is num ? m.toInt() : int.tryParse('${m ?? ''}'),
        status: '${e['status'] ?? 'noted'}',
        needsApproval: e['needsApproval'] == true,
      );
    } catch (_) {
      return null;
    }
  }

  static String pendingText() =>
      trT('Your early leave is waiting for your manager', 'مغادرتك المبكرة بانتظار موافقة مديرك');

  /// After a clock-out reply: a quiet note when the early leave waits for the manager.
  static void afterReply(String replyBody) {
    final e = exitOf(replyBody);
    if (e == null || !e.pending) return;
    try {
      if (Get.overlayContext == null) return;   // background engine: nothing to show
      AppToast.show(pendingText(), tone: ToastTone.info);
    } catch (e) {
      debugPrint('ℹ️ [EARLY OUT] note not shown: $e');
    }
  }
}
