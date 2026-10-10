// ignore_for_file: avoid_print — a dev script run with `dart run`, its output is the point
// v10.3 (D-101, MOBILE_API.md §22) — the network layer's rules, run on the app's own code
// (lib/Services/wf_pacing.dart has no Flutter imports). dart run test/network_simulation.dart
import 'dart:math' as math;

import 'package:GPS_Workforce_Monitor/Services/wf_pacing.dart';

void check(String what, bool ok, [Object? got]) {
  print('${ok ? 'OK  ' : 'FAIL'} $what${got == null ? '' : ': $got'}');
  if (!ok) throw StateError(what);
}

void main() {
  final t0 = DateTime.utc(2026, 10, 2, 9);

  // ── back-off: min(max, min × 2^attempt) ± jitter ──────────────────────────
  final mid = [for (var a = 0; a < 7; a++) backoffDelay(a, rnd: () => 0.5).inSeconds];
  check('back-off without jitter (rnd = 0.5): 15, 30, 60, 120, 240, 300, 300', mid.join(',') == '15,30,60,120,240,300,300', mid);
  check('jitter low end (rnd 0): 15 s → 10.5 s', backoffDelay(0, rnd: () => 0).inMilliseconds == 10500);
  check('jitter high end (rnd 1): 300 s cap → 390 s', backoffDelay(9, rnd: () => 1).inSeconds == 390);
  // 10,000 phones failing at the same moment do not all retry in the same second
  final r = math.Random(7);
  final secs = [for (var i = 0; i < 10000; i++) backoffDelay(2, rnd: r.nextDouble).inSeconds];
  final perSecond = <int, int>{};
  for (final s in secs) { perSecond[s] = (perSecond[s] ?? 0) + 1; }
  final busiest = perSecond.values.reduce(math.max);
  check('10,000 phones spread over ${perSecond.length} seconds (42–78 s), busiest second ≤ 4 % (100 % without jitter)', perSecond.length >= 30 && busiest <= 400, 'busiest $busiest');

  // ── pacing: history uploads, `next`, 429 SLOW_DOWN ────────────────────────
  check('first upload at once', historyUploadDue(now: t0, lastUpload: null, uploadSeconds: 30));
  check('not again after 20 s', !historyUploadDue(now: t0.add(const Duration(seconds: 20)), lastUpload: t0, uploadSeconds: 30));
  check('again after 30 s', historyUploadDue(now: t0.add(const Duration(seconds: 30)), lastUpload: t0, uploadSeconds: 30));
  check('server slows to 120 s (next.historyUploadSeconds): not at 60 s', !historyUploadDue(now: t0.add(const Duration(seconds: 60)), lastUpload: t0, uploadSeconds: 120));
  check('came back online: at once', historyUploadDue(now: t0.add(const Duration(seconds: 5)), lastUpload: t0, uploadSeconds: 30, cameOnline: true));
  final hold = t0.add(retryAfterDelay(60, rnd: () => 0.5));
  check('429 retryAfterSeconds 60 (+ jitter) → wait 69 s', hold.difference(t0).inSeconds == 69, hold.difference(t0).inSeconds);
  check('… nothing before that, even when back online', !historyUploadDue(now: t0.add(const Duration(seconds: 65)), lastUpload: t0, uploadSeconds: 30, holdUntil: hold, cameOnline: true));
  check('… then it sends', historyUploadDue(now: t0.add(const Duration(seconds: 70)), lastUpload: t0, uploadSeconds: 30, holdUntil: hold));

  // ── API address: apiUrl, fallback after 5 minutes of network errors ───────
  const builtIn = 'https://workforce.metaxperts.net/api/v1/mobile';
  check('no apiUrl → built-in', apiBase(builtIn: builtIn, apiUrl: null, failingSince: null, now: t0) == builtIn);
  check('apiUrl from /config', apiBase(builtIn: builtIn, apiUrl: 'https://api2.example.com/api/v1/mobile/', failingSince: null, now: t0) == 'https://api2.example.com/api/v1/mobile');
  check('http:// never used', apiBase(builtIn: builtIn, apiUrl: 'http://api2.example.com', failingSince: null, now: t0) == builtIn);
  check('failing 4 min → still apiUrl', apiBase(builtIn: builtIn, apiUrl: 'https://api2.example.com', failingSince: t0, now: t0.add(const Duration(minutes: 4))) == 'https://api2.example.com');
  check('failing 5 min → built-in', apiBase(builtIn: builtIn, apiUrl: 'https://api2.example.com', failingSince: t0, now: t0.add(const Duration(minutes: 5))) == builtIn);

  // ── live transport: mqtt → https after 60 s without the broker, back when it connects ──
  String tr(String c, bool up, int downFor) => liveTransportNow(configured: c, fallback: 'https', mqttConnected: up,
      mqttDownSince: downFor < 0 ? null : t0, now: t0.add(Duration(seconds: downFor < 0 ? 0 : downFor)));
  check('https configured → https', tr('https', false, -1) == 'https');
  check('off → off', tr('off', true, -1) == 'off');
  check('mqtt connected → mqtt', tr('mqtt', true, -1) == 'mqtt');
  check('mqtt down 30 s → still mqtt (position dropped)', tr('mqtt', false, 30) == 'mqtt');
  check('mqtt down 60 s → https', tr('mqtt', false, 60) == 'https');
  check('broker back → mqtt', tr('mqtt', true, 600) == 'mqtt');
  print('all network rules OK');
}
