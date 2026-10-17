// ═════════════════════════════════════════════════════════════════════════════
// wf_pacing.dart — the pure rules of the network layer (v10.3, D-101, MOBILE_API.md §22)
// No Flutter imports: test/network_simulation.dart runs these exact functions.
// ═════════════════════════════════════════════════════════════════════════════
import 'dart:math' as math;

/// §22.1: wait min(maxSeconds, minSeconds × 2^attempt) ± jitter (random share) before a retry.
/// [attempt] 0 = the first retry. [rnd] returns 0..1 (Random().nextDouble in the app).
Duration backoffDelay(int attempt, {num minSeconds = 15, num maxSeconds = 300, num jitter = 0.3, required double Function() rnd}) {
  final a = attempt < 0 ? 0 : (attempt > 20 ? 20 : attempt);
  final base = math.min(maxSeconds.toDouble(), minSeconds.toDouble() * math.pow(2, a));
  final j = jitter.clamp(0, 1).toDouble();
  final factor = 1 + (rnd() * 2 - 1) * j;            // 1 ± jitter
  final ms = (base * factor * 1000).round();
  return Duration(milliseconds: ms < 1000 ? 1000 : ms);
}

/// §22.3: `retryAfterSeconds` (429 SLOW_DOWN or `next`) plus up to `jitter` of it again, so
/// thousands of phones told to wait do not all come back in the same second.
Duration retryAfterDelay(num seconds, {num jitter = 0.3, required double Function() rnd}) {
  final s = seconds <= 0 ? 1 : seconds.toDouble();
  return Duration(milliseconds: (s * (1 + rnd() * jitter.clamp(0, 1)) * 1000).round());
}

/// §22.1: history upload due? (also at once when the phone came back online).
bool historyUploadDue({required DateTime now, required DateTime? lastUpload, required num uploadSeconds, DateTime? holdUntil, bool cameOnline = false}) {
  if (holdUntil != null && now.isBefore(holdUntil)) return false;   // the server said wait
  if (cameOnline || lastUpload == null) return true;
  return now.difference(lastUpload).inMilliseconds >= uploadSeconds * 1000;
}

/// §22.1: the API base for calls after sign-in: the server's apiUrl unless it has failed with
/// network errors for 5 minutes (then the built-in address until the next /config).
String apiBase({required String builtIn, required String? apiUrl, required DateTime? failingSince, required DateTime now}) {
  final u = (apiUrl ?? '').trim();
  if (u.isEmpty || !u.startsWith('https://')) return builtIn;
  // owner (17 Oct, dev / prod split): only this build's own server — a wrong portal setting can
  // never move phones to the other server
  final h = Uri.tryParse(u)?.host.toLowerCase(), own = Uri.tryParse(builtIn)?.host.toLowerCase();
  if (h == null || own == null || h != own) return builtIn;
  if (failingSince != null && now.difference(failingSince) >= const Duration(minutes: 5)) return builtIn;
  return u.endsWith('/') ? u.substring(0, u.length - 1) : u;
}

/// §22.2: which live transport to use now. mqtt falls back to https after 60 s without a
/// broker connection and goes back as soon as it connects; off = nothing.
String liveTransportNow({required String configured, required String fallback, required bool mqttConnected, required DateTime? mqttDownSince, required DateTime now}) {
  if (configured == 'off') return 'off';
  if (configured != 'mqtt') return 'https';
  if (mqttConnected) return 'mqtt';
  if (mqttDownSince != null && now.difference(mqttDownSince) >= const Duration(seconds: 60)) return fallback == 'off' ? 'off' : 'https';
  return 'mqtt';   // still trying (the position of this tick is dropped if it cannot be sent)
}
