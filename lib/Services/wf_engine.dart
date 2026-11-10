// wf_engine.dart — engine step 1 (owner "start", 10 Nov 2026; server plan MOBILE_APP_CONTROL_PLAN.md):
// every location point, heartbeat and clock-in says which tracking engine recorded it.
// Today there is one engine ('legacy'); the new native engine reports itself when it exists.
// The fields are sent only once the server's /config carries an `engine` block (server step 1
// live) — before that nothing in any request changes.
import 'wf_policy.dart';

class WfEngine {
  WfEngine._();

  static const String legacy = 'old';   // server's name for the old engine (/config.engine)
  static const String legacyVersion = '1';

  /// The engine recording now. Step 1: always the old engine.
  static String get current => legacy;
  static String get currentVersion => legacyVersion;

  /// Pure: the server understands engine fields — its /config has an `engine` block.
  static bool supportedBy(Map<String, dynamic>? cfg) => cfg?['engine'] is Map;

  /// Pure: {engine, engineVersion} for a request, or {} while the server does not know them.
  static Map<String, String> fieldsFor(Map<String, dynamic>? cfg,
          {String? engine, String? version}) =>
      supportedBy(cfg) ? {'engine': engine ?? current, 'engineVersion': version ?? currentVersion} : const {};

  static Map<String, String> get fields => fieldsFor(WfPolicy.snapshot);
}
