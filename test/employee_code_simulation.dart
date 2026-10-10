// ignore_for_file: avoid_print — a dev script run with `dart run`, its output is the point
// v9.6: the employee-code rules of EmployeeCodeFormatter (same string logic, without Flutter).
String typed(String old, String now, String prefix) {
  var t = now.toUpperCase().replaceAll(' ', '');
  final deletingDash = old.toUpperCase() == '$prefix-' && t == prefix;
  final m = RegExp('^${RegExp.escape(prefix)}(\\d+)\$').firstMatch(t);
  if (m != null && !deletingDash) t = '$prefix-${m.group(1)}';
  return t;
}
String normalize(String raw, String prefix, int digits) {
  final t = raw.trim().toUpperCase().replaceAll(' ', '');
  if (RegExp(r'^\d+$').hasMatch(t)) return '$prefix-${t.padLeft(digits, '0')}';
  final m = RegExp('^${RegExp.escape(prefix)}-?(\\d+)\$').firstMatch(t);
  if (m != null) return '$prefix-${m.group(1)!.padLeft(digits, '0')}';
  return t;
}
void main() {
  // typing "emp7" one key at a time
  var v = '';
  for (final ch in 'emp7'.split('')) { v = typed(v, v + ch, 'EMP'); }
  print('typing emp7 → $v → on leaving: ${normalize(v, 'EMP', 4)}');
  print('typing EMP0007 → ${typed('EMP000', 'EMP0007', 'EMP')} → ${normalize('EMP0007', 'EMP', 4)}');
  print('only digits 7 → ${normalize('7', 'EMP', 4)}');
  print('deleting the dash: "EMP-" ← backspace → "${typed('EMP-', 'EMP', 'EMP')}"');
  print('other company prefix STF, 3 digits: ${normalize('stf12', 'STF', 3)}');
  print('not a code (left as typed, upper-case): ${normalize('admin.x', 'EMP', 4)}');
}
