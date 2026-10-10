// ignore_for_file: avoid_print — a dev script run with `dart run`, its output is the point
// v10.0 / v10.1 (D-98, D-94) — the Field Operations rules the app shows before the server decides.
// dart run test/field_ops_rules_simulation.dart
import 'dart:math' as math;

double distanceM(double lat1, double lng1, double lat2, double lng2) {   // = WfFieldOps.distanceM
  const r = 6371000.0;
  double rad(double d) => d * math.pi / 180;
  final dLat = rad(lat2 - lat1), dLng = rad(lng2 - lng1);
  final a = math.pow(math.sin(dLat / 2), 2) + math.cos(rad(lat1)) * math.cos(rad(lat2)) * math.pow(math.sin(dLng / 2), 2);
  return 2 * r * math.asin(math.sqrt(a.clamp(0, 1)));
}

/// = FoVisitFormScreen._allowed and the server: radius + least(tolerance, accuracy).
double allowed(double radius, double tolerance, double? accuracy) => radius + (accuracy == null ? tolerance : math.min(accuracy, tolerance));

String ordinal(int n) {   // = fo_widgets.ordinal
  if (n % 100 >= 11 && n % 100 <= 13) return '${n}th';
  return switch (n % 10) { 1 => '${n}st', 2 => '${n}nd', 3 => '${n}rd', _ => '${n}th' };
}

void check(String what, Object got, Object want) {
  final ok = got == want;
  print('${ok ? 'OK  ' : 'FAIL'} $what: $got${ok ? '' : ' (want $want)'}');
  if (!ok) throw StateError(what);
}

// = WfOutbox.isCaptured (v10.1): the Field Operations records kept for the send-only pass after a sign-out
const captured = {'/locations', '/events', '/attendance/clock-in', '/attendance/clock-out', '/field-ops/shops', '/field-ops/visits'};
final capturedPattern = RegExp(r'^/field-ops/shops/[0-9a-fA-F-]{36}/location$');
bool isCaptured(String path) => captured.contains(path) || capturedPattern.hasMatch(path);

void main() {
  check('outbox keeps a visit', isCaptured('/field-ops/visits'), true);
  check('outbox keeps a shop', isCaptured('/field-ops/shops'), true);
  check('outbox keeps a location fix', isCaptured('/field-ops/shops/3f2b8c1e-1a2b-4c3d-8e9f-0a1b2c3d4e5f/location'), true);
  check('outbox ignores the duplicate check', isCaptured('/field-ops/shops/duplicates'), false);
  check('outbox ignores reads', isCaptured('/field-ops/plan'), false);
  // Sialkot shop and the test points of the server test (≈40 m, ≈150 m, ≈2 km north)
  const shop = (32.4945, 74.5229);
  check('40 m away', distanceM(shop.$1, shop.$2, 32.49485, 74.5229).round(), 39);
  check('150 m away', distanceM(shop.$1, shop.$2, 32.49585, 74.5229).round(), 150);
  check('2 km away', (distanceM(shop.$1, shop.$2, 32.5125, 74.5229) / 100).round() * 100, 2000);
  check('allowed, accuracy 10 m', allowed(100, 30, 10), 110.0);
  check('allowed, accuracy 80 m', allowed(100, 30, 80), 130.0);
  check('allowed, no accuracy', allowed(100, 30, null), 130.0);
  check('inside at 39 m', distanceM(shop.$1, shop.$2, 32.49485, 74.5229) <= allowed(100, 30, 10), true);
  check('outside at 150 m', distanceM(shop.$1, shop.$2, 32.49585, 74.5229) <= allowed(100, 30, 10), false);
  check('rank 1', ordinal(1), '1st');
  check('rank 3', ordinal(3), '3rd');
  check('rank 12', ordinal(12), '12th');
  check('rank 22', ordinal(22), '22nd');
  print('all Field Operations rules OK');
}
