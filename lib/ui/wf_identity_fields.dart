// ═══════════════════════════════════════════════════════════════════════════
// wf_identity_fields.dart — typing helpers for ID and phone fields (v10.4, §23.1)
//   • IdMaskFormatter   digits laid into the country's mask (CNIC 00000-0000000-0,
//                       Emirates ID 784-0000-0000000-0, …), separators inserted by themselves
//   • PhoneFormatter    Pakistan 03XX-XXXXXXX (dash inserted by itself); others digits / spaces / +
//   • idError / phoneError → the message under the field, or null (and the stored form)
// Used on every ID / phone field of the app: Field Operations (add shop) and, since v10.8, the CRM
// lead and contact forms; TimeKeeper gets them when it moves to our server.
// ═══════════════════════════════════════════════════════════════════════════
import 'package:flutter/services.dart';
import 'package:get/get.dart';

import '../Services/wf_identity.dart';

bool get _ar => Get.locale?.languageCode == 'ar';

/// Backspace over a separator removes the digit before it too (otherwise the separator comes back).
String _backspaceAware(TextEditingValue oldV, TextEditingValue newV, String Function(String) format) {
  var text = newV.text;
  final oldDigits = oldV.text.replaceAll(RegExp(r'\D'), ''), newDigits = text.replaceAll(RegExp(r'\D'), '');
  if (text.length < oldV.text.length && newDigits == oldDigits && newDigits.isNotEmpty) {
    text = newDigits.substring(0, newDigits.length - 1);
  }
  return format(text);
}

class IdMaskFormatter extends TextInputFormatter {
  final List<IdRule> rules;
  IdMaskFormatter(this.rules);
  @override
  TextEditingValue formatEditUpdate(TextEditingValue oldValue, TextEditingValue newValue) {
    final out = _backspaceAware(oldValue, newValue, (t) => layIntoMask(t, ruleForTyping(t, rules).mask));
    return TextEditingValue(text: out, selection: TextSelection.collapsed(offset: out.length));
  }
}

class PhoneFormatter extends TextInputFormatter {
  final String country;
  PhoneFormatter(this.country);
  @override
  TextEditingValue formatEditUpdate(TextEditingValue oldValue, TextEditingValue newValue) {
    final out = country == 'PK' ? _backspaceAware(oldValue, newValue, typePakistanPhone) : typeOtherPhone(newValue.text);
    return TextEditingValue(text: out, selection: TextSelection.collapsed(offset: out.length));
  }
}

/// Label, hint and formatter of the company's national ID field.
String idLabel(IdentityRules r) => r.idLabel(arabic: _ar);
String idHint(IdentityRules r) => r.idExample;
String phoneHint(IdentityRules r) => r.phoneExample.isEmpty ? (r.country == 'PK' ? '03XX-XXXXXXX' : '') : r.phoneExample;

/// null = fine (the stored form is in [normalized]); otherwise the message to show under the field.
(String? error, String normalized) idCheck(String v, IdentityRules r) {
  final n = normalizeId(v, r.nationalIds);
  if (n != null) return (null, n);
  return (_ar ? 'أدخل ${idLabel(r)} صحيحاً، مثال ${r.idExample}' : 'Enter a valid ${idLabel(r)}, e.g. ${r.idExample}', v);
}

(String? error, String normalized) phoneCheck(String v, IdentityRules r) {
  final n = normalizePhone(v, r.country, example: r.phoneExample);
  if (n != null) return (null, n);
  return (_ar ? 'أدخل رقم هاتف صحيحاً، مثال ${phoneHint(r)}' : 'Enter a valid phone number, e.g. ${phoneHint(r)}', v);
}
