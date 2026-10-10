// ignore_for_file: avoid_print — a dev script run with `dart run`, its output is the point
// v10.4 (MOBILE_API.md §23.1) — ID and phone formats, run on the app's own code
// (lib/Services/wf_identity_rules.dart). dart run test/identity_simulation.dart (inside the app project)
import 'package:GPS_Workforce_Monitor/Services/wf_identity_rules.dart';

void check(String what, Object? got, Object? want) {
  final ok = got == want;
  print('${ok ? 'OK  ' : 'FAIL'} $what: $got${ok ? '' : ' (want $want)'}');
  if (!ok) throw StateError(what);
}

/// Types the characters one by one through the same rule the field formatter uses.
String typed(String keys, String Function(String) rule) {
  var v = '';
  for (final ch in keys.split('')) { v = rule(v + ch); }
  return v;
}

void main() {
  const pk = IdentityRules.pakistan;
  final ae = IdentityRules.fromJson({'country': 'AE', 'phoneExample': '050 123 4567', 'nationalIds': [
    {'code': 'emirates_id', 'name': 'Emirates ID', 'nameAr': 'الهوية الإماراتية', 'mask': '000-0000-0000000-0', 'pattern': r'^784-\d{4}-\d{7}-\d$', 'example': '784-1990-1234567-1'}]});
  final sa = IdentityRules.fromJson({'country': 'SA', 'phoneExample': '050 123 4567', 'nationalIds': [
    {'code': 'saudi_id', 'name': 'Saudi ID', 'nameAr': 'الهوية الوطنية', 'mask': '0000000000', 'pattern': r'^1\d{9}$', 'example': '1012345678'},
    {'code': 'iqama', 'name': 'Iqama', 'nameAr': 'الإقامة', 'mask': '0000000000', 'pattern': r'^2\d{9}$', 'example': '2012345678'}]});

  // ── typing into the mask ─────────────────────────────────────────────────
  String pkId(String t) => layIntoMask(t, ruleForTyping(t, pk.nationalIds).mask);
  String aeId(String t) => layIntoMask(t, ruleForTyping(t, ae.nationalIds).mask);
  check('PK CNIC while typing 3520212345671', typed('3520212345671', pkId), '35202-1234567-1');
  check('PK CNIC after 5 digits (dash comes with the 6th)', typed('35202', pkId), '35202');
  check('PK CNIC after 6 digits', typed('352021', pkId), '35202-1');
  check('PK CNIC extra digits cut off', typed('35202123456719', pkId), '35202-1234567-1');
  check('UAE Emirates ID while typing 784199012345671', typed('784199012345671', aeId), '784-1990-1234567-1');
  check('UAE label / hint', '${ae.idLabel()} · ${ae.idExample}', 'Emirates ID · 784-1990-1234567-1');
  check('UAE label in Arabic', ae.idLabel(arabic: true), 'الهوية الإماراتية');

  // ── checking (any of the country's types) ───────────────────────────────
  check('PK valid', normalizeId('35202-1234567-1', pk.nationalIds), '35202-1234567-1');
  check('PK typed without dashes', normalizeId('3520212345671', pk.nationalIds), '35202-1234567-1');
  check('PK too short', normalizeId('35202-123456', pk.nationalIds), null);
  check('UAE valid', normalizeId('784199012345671', ae.nationalIds), '784-1990-1234567-1');
  check('UAE wrong prefix', normalizeId('785199012345671', ae.nationalIds), null);
  check('Saudi ID', normalizeId('1012345678', sa.nationalIds), '1012345678');
  check('Iqama (second type of the country)', normalizeId('2012345678', sa.nationalIds), '2012345678');
  check('Saudi 3… refused', normalizeId('3012345678', sa.nationalIds), null);
  check('empty is allowed', normalizeId('  ', pk.nationalIds), '');

  // ── phones ──────────────────────────────────────────────────────────────
  check('PK typing 03001234567 → dash by itself', typed('03001234567', typePakistanPhone), '0300-1234567');
  check('PK typing +923001234567', typed('+923001234567', typePakistanPhone), '0300-1234567');
  check('PK typing 3001234567', typed('3001234567', typePakistanPhone), '0300-1234567');
  check('PK stored form', normalizePhone('0300 1234567', 'PK', example: pk.phoneExample), '0300-1234567');
  check('PK not a number', normalizePhone('0300-12', 'PK'), null);
  check('UAE mobile 0501234567', normalizePhone('0501234567', 'AE', example: ae.phoneExample), '050 123 4567');
  check('UAE +971501234567', normalizePhone('+971501234567', 'AE', example: ae.phoneExample), '050 123 4567');
  check('UAE company, a Pakistani number in international form', normalizePhone('+923001234567', 'AE', example: ae.phoneExample), '+92 300 1234567');
  check('UAE invalid', normalizePhone('0501', 'AE'), null);
  check('Saudi mobile', normalizePhone('0501234567', 'SA', example: sa.phoneExample), '050 123 4567');
  print('all ID / phone rules OK');
}
