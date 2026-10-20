// ═════════════════════════════════════════════════════════════════════════════
// wf_server_switch.dart — owner (17 Oct, dev / prod split): a phone whose app now talks to ANOTHER
// server (e.g. a dev-built phone updated to the store build) signs out locally and sends NOTHING
// to the new server: the token, the saved copies, /config + ETag, network settings and every
// queue belong to the old server.
//
// • The host the phone was signed in on is saved ([kHost]). Builds before the split saved none
//   and all talked to the dev host ([legacyHost]) — a phone with data and no saved host counts as dev.
// • Until the local wipe has run, [blocked] is true in EVERY process (screen, shift service, push,
//   headless senders): WfAuth.token() returns no token and the unsent-records sender stays idle,
//   so nothing signed can reach the new server. main() runs the wipe before anything else.
// ═════════════════════════════════════════════════════════════════════════════
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../constants.dart';
import 'wf_server.dart';

class WfServerSwitch {
  WfServerSwitch._();

  static const String kHost = 'wf_server_host';
  /// When this phone moved to the current server (set by the wipe): anything dated before it
  /// belongs to the old server and is never sent (prod test 20 Oct: an old NET_STATE survived).
  static const String kSince = 'wf_server_since';

  /// Pure: may a record made at [at] be sent, given the switch time [since]?
  static bool sendable(DateTime? at, DateTime? since) => since == null || at == null || !at.isBefore(since);
  static const String legacyHost = WfServer.devHost;

  /// Pure: the server this phone's data belongs to — the saved host, else (data from a build
  /// before the split) the dev host, else none (a new install).
  static String? previousHost({required String? saved, required bool hasData}) =>
      (saved != null && saved.isNotEmpty) ? saved : (hasData ? legacyHost : null);

  /// Pure: must this phone forget its data before talking to [current]?
  static bool changed({required String? saved, required bool hasData, required String current}) {
    final p = previousHost(saved: saved, hasData: hasData);
    return p != null && p != current;
  }

  /// Pure: is there anything on the phone from an earlier sign-in? (prefs only — no secure store)
  static bool hasData(SharedPreferences p) =>
      (p.getBool(prefIsAuthenticated) ?? false) ||
      (p.getString(prefCompanyCode) ?? '').isNotEmpty ||
      (p.getString('wf_employee_id') ?? '').isNotEmpty;

  /// Owner (20 Oct): a phone updated from the OLD store app (no saved host) keeps its unsent
  /// clock-ins / outs / GPS points; they are sent to the new server after the SAME employee signs
  /// in again (else deleted). The old employee code is kept here until then.
  static const String kLegacyEmp = 'wf_legacy_unsent_emp';

  /// Pure: keep the old unsent records? Only for an old-app install (no saved host) with data.
  static bool keepOldRecords({required String? saved, required bool hasData}) =>
      (saved == null || saved.isEmpty) && hasData;

  /// Pure: after sign-in — send the kept records only when the same employee signed in.
  static bool sameEmployee(String? kept, String? signedIn) {
    String n(String? s) => (s ?? '').trim().toUpperCase().replaceAll(RegExp(r'^0+'), '');
    return n(kept).isNotEmpty && n(kept) == n(signedIn);
  }

  /// Owner (20 Oct): old ids (1, 2, 3) repeat across companies — the old app's company code is
  /// kept too, and the records go out only when the company matches as well.
  static const String kLegacyCompany = 'wf_legacy_unsent_company';

  /// Pure: the kept old company code equals one of [signedIn] (company.legacyCode / company.code),
  /// trimmed and case-insensitive. No kept code → no match (the records are deleted, never sent).
  static bool sameCompany(String? kept, Iterable<String?> signedIn) {
    String n(String? s) => (s ?? '').trim().toUpperCase();
    return n(kept).isNotEmpty && signedIn.any((c) => n(c) == n(kept));
  }

  static bool? _blocked;

  /// True while this phone's data belongs to another server (checked once per process).
  static Future<bool> blocked() async {
    if (_blocked != null) return _blocked!;
    try {
      final p = await SharedPreferences.getInstance();
      await p.reload();
      _blocked = changed(saved: p.getString(kHost), hasData: hasData(p), current: WfServer.host);
    } catch (_) {
      _blocked = false;
    }
    if (_blocked!) debugPrint('🔀 [SERVER] this phone\'s data belongs to another server — nothing is sent until it is cleared');
    return _blocked!;
  }

  /// After the local wipe (or on a new install): this phone now belongs to [WfServer.host].
  static Future<void> settle() async {
    try {
      final p = await SharedPreferences.getInstance();
      await p.setString(kHost, WfServer.host);
    } catch (_) {}
    _blocked = false;
  }
}
