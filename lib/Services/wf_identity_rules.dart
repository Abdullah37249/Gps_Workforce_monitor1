// ═════════════════════════════════════════════════════════════════════════════
// wf_identity_rules.dart — ID and phone formats by country, the pure part
// (v10.4, owner 2026-10-03, MOBILE_API.md §23.1). No Flutter imports: the simulation
// test runs these exact functions. The server checks the same rules
// (apps/api/src/common/identity-rules.ts, payroll/identity.ts).
// ═════════════════════════════════════════════════════════════════════════════
import 'package:phone_numbers_parser/phone_numbers_parser.dart';

/// One ID document type: `mask` uses 0 for a digit, anything else is inserted as typed.
class IdRule {
  final String code, name, nameAr, pattern, example;
  final String? mask;
  const IdRule({required this.code, required this.name, required this.nameAr, required this.mask, required this.pattern, required this.example});

  factory IdRule.fromJson(Map j) => IdRule(code: '${j['code'] ?? ''}', name: '${j['name'] ?? ''}', nameAr: '${j['nameAr'] ?? j['name'] ?? ''}',
      mask: (j['mask'] == null || '${j['mask']}'.isEmpty) ? null : '${j['mask']}', pattern: '${j['pattern'] ?? '.+'}', example: '${j['example'] ?? ''}');

  int get digits => mask == null ? 0 : mask!.replaceAll(RegExp(r'[^0]'), '').length;
}

class IdentityRules {
  final String country;              // ISO 3166 alpha-2, e.g. PK, AE
  final String phoneExample;
  final List<IdRule> nationalIds;
  final List<IdRule> allIds;
  const IdentityRules({required this.country, required this.phoneExample, required this.nationalIds, required this.allIds});

  /// Pakistan (the app's default until the first /config arrives).
  static const IdentityRules pakistan = IdentityRules(country: 'PK', phoneExample: '0300-1234567', nationalIds: [
    IdRule(code: 'cnic', name: 'CNIC', nameAr: 'رقم البطاقة الوطنية', mask: '00000-0000000-0', pattern: r'^\d{5}-\d{7}-\d$', example: '35202-1234567-1'),
  ], allIds: []);

  factory IdentityRules.fromJson(Map j) {
    List<IdRule> list(dynamic v) => [for (final e in (v is List ? v : const [])) if (e is Map) IdRule.fromJson(e)];
    final national = list(j['nationalIds']);
    return IdentityRules(country: '${j['country'] ?? 'PK'}'.toUpperCase(), phoneExample: '${j['phoneExample'] ?? ''}',
        nationalIds: national.isEmpty ? pakistan.nationalIds : national, allIds: list(j['allIds']));
  }

  /// "CNIC" / "Emirates ID" / "Saudi ID / Iqama" (Arabic names when [arabic]).
  String idLabel({bool arabic = false}) => nationalIds.map((t) => arabic ? t.nameAr : t.name).toSet().join(' / ');
  String get idExample => nationalIds.first.example;
}

// ── ID numbers ──────────────────────────────────────────────────────────────

/// Lays the typed digits into [mask] while typing: `3520212345671` → `35202-1234567-1`; a separator is
/// inserted as soon as the next digit needs it; extra digits are cut off. No mask = upper case, no spaces.
String layIntoMask(String input, String? mask) {
  if (mask == null) return input.replaceAll(RegExp(r'\s+'), '').toUpperCase();
  final digits = input.replaceAll(RegExp(r'\D'), '');
  final out = StringBuffer();
  var k = 0;
  for (var i = 0; i < mask.length && k < digits.length; i++) {
    out.write(mask[i] == '0' ? digits[k++] : mask[i]);
  }
  return out.toString();
}

/// The mask to type into: the type whose digit count fits what was typed (Saudi ID and Iqama both 10, etc.).
IdRule ruleForTyping(String input, List<IdRule> rules) {
  final n = input.replaceAll(RegExp(r'\D'), '').length;
  for (final r in rules) {
    if (r.mask != null && r.digits >= n) return r;
  }
  return rules.first;
}

/// The value as stored (any of the country's types), or null when it is not valid. Empty = '' (allowed).
String? normalizeId(String input, List<IdRule> rules) {
  final s = input.trim();
  if (s.isEmpty) return '';
  for (final r in rules) {
    String out;
    if (r.mask != null) {
      final digits = s.replaceAll(RegExp(r'\D'), '');
      if (digits.length != r.digits) continue;
      out = layIntoMask(digits, r.mask);
    } else {
      out = s.replaceAll(RegExp(r'\s+'), '').toUpperCase();
    }
    if (RegExp(r.pattern).hasMatch(out)) return out;
  }
  return null;
}

// ── phone numbers ───────────────────────────────────────────────────────────

/// Pakistan while typing: digits only, 03XX-XXXXXXX with the dash after the fourth digit; +92 / 92 / 3… become 03….
String typePakistanPhone(String input) {
  final keepPlus = input.trimLeft().startsWith('+') && !input.trimLeft().startsWith('+92');
  if (keepPlus) return input.replaceAll(RegExp(r'[^\d+ ]'), '');            // another country's number: as typed
  var d = input.replaceAll(RegExp(r'\D'), '');
  if (d.startsWith('92')) d = '0${d.substring(2)}';
  if (d.startsWith('3')) d = '0$d';
  if (d.length > 11) d = d.substring(0, 11);
  return d.length > 4 && d.startsWith('03') ? '${d.substring(0, 4)}-${d.substring(4)}' : d;
}

/// Other countries while typing: digits, spaces and a leading +.
String typeOtherPhone(String input) {
  final t = input.replaceAll(RegExp(r'[^\d+ ]'), '');
  final plus = t.startsWith('+');
  final rest = t.replaceAll('+', '');
  return (plus ? '+' : '') + rest.replaceAll(RegExp(r' {2,}'), ' ');
}

/// The number as stored, or null when it is not a valid number for [country] (or international +…).
/// Pakistan mobiles → 03XX-XXXXXXX; same-country numbers in the national form (trunk 0 when the
/// country's example uses it); other countries' numbers in international form.
String? normalizePhone(String input, String country, {String example = ''}) {
  final s = input.trim();
  if (s.isEmpty) return '';
  final iso = IsoCode.values.where((c) => c.name == country.toUpperCase()).firstOrNull ?? IsoCode.PK;
  PhoneNumber p;
  try {
    p = PhoneNumber.parse(s, callerCountry: iso, destinationCountry: s.startsWith('+') ? null : iso);
  } catch (_) {
    return null;
  }
  if (!p.isValid()) return null;
  if (p.isoCode != iso) return '+${p.countryCode} ${p.formatNsn()}';
  if (iso == IsoCode.PK && RegExp(r'^3\d{9}$').hasMatch(p.nsn)) return '0${p.nsn.substring(0, 3)}-${p.nsn.substring(3)}';
  final trunk = example.startsWith('0') ? '0' : '';
  return '$trunk${p.formatNsn()}';
}
