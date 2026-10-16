import 'wf_server.dart';

class RemoteConfigService {
  // v10.5 (audit 6 / DEAD CODE): no Firebase Remote Config any more. Every request goes to our
  // server (WfApi); these URLs are only the labels the old call sites still pass to the WfApi
  // adapters, which ignore them. The Pakistan +05:00 time-zone rule is gone (server zones).

  // Default values (used when offline or fetch fails)
  static const Map<String, dynamic> _defaults = {
    // Base URL — v7: our server only; Firebase can no longer point the app
    // at another server (see getApiBaseUrl).
    'api_base_url': WfServer.mobile,

    // Audit 2: the old ORDS endpoint names are gone (nothing read them).

    // App Configuration
    'api_timeout_seconds': 30,
    'maintenance_mode': false,
    'force_update_version': '',
    'enable_analytics': true,
  };

  // ============================================================
  // HELPER METHODS
  // ============================================================

  // ============================================================
  // BASE URL GETTERS
  // ============================================================

  /// v7 (owner 2026-09-30): everything the app collects goes to our server only.
  /// The base is fixed in the app; a Firebase Remote Config value is ignored.
  static const String ourServer = WfServer.mobile;
  static String getApiBaseUrl() => ourServer;

  // v8.1: the old next-phase base is gone — the app talks only to our server (WfServer, v10.7).

  // ============================================================
  // AUTH & COMPANY URLS
  // ============================================================

  static String getGeofenceUrl(String empId, String companyCode) {
    return '${WfServer.mobile}/config';
  }

  // ============================================================
  // ATTENDANCE URLS
  // ============================================================

  // ============================================================
  // LOCATION URLS
  // ============================================================

  // ============================================================
  // LEAVE URLS
  // ============================================================

  // ============================================================
  // TASK URLS
  // ============================================================

  // ============================================================
  // OTHER URLS
  // ============================================================

  static String getFakeGpsUrl() {
    return '${WfServer.mobile}/events';
  }

  // ============================================================
  // SELFIE URLS
  // ============================================================

  static String getSelfiePolicyUrl(String empId, String companyCode) {
    return '${WfServer.mobile}/config';
  }

  static String getSelfiePostUrl() {
    return '${WfServer.mobile}/files';
  }

  // ── INTERVAL SELFIE URLS (presencecheck) ─────────────────────────────────

  static String getPresenceCheckGetUrl(String empId, String companyCode) {
    return '${WfServer.mobile}/config';
  }

  static String getPresenceCheckPostSelfieUrl({
    required String empId,
    required String empName,
    required String companyCode,
    required String imageMimeType,
    required double lat,
    required double lng,
    required String capturedAt,
  }) {
    return '${WfServer.mobile}/files';
  }

  // ============================================================
  // LOGOUT URLS
  // ============================================================

  // ============================================================
  // CONFIGURATION GETTERS
  // ============================================================

  static int getApiTimeout() {
    return _defaults['api_timeout_seconds'] as int;
  }

  // ============================================================
  // REFRESH METHOD
  // ============================================================

  // ============================================================
  // DEBUG METHOD - Get all config
  // ============================================================

}