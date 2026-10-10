// ignore_for_file: avoid_print — a dev script run with `dart run`, its output is the point
// v9.5: the client-ref rule of WfApi.ref() and WfIds.attendancePart(), simulated for the two
// employees of the production bug (EMP-0001 Afaq and EMP-0007 GPSTEST, METAX1, 1 Oct 2026).
import 'package:uuid/uuid.dart';

final legacy = RegExp(r'ATD-EMP-\d{2}-');
String ref(String? emp, String seed) => (emp == null || legacy.hasMatch(seed))
    ? const Uuid().v5(Uuid.NAMESPACE_URL, 'wf:$seed')
    : const Uuid().v5(Uuid.NAMESPACE_URL, 'wf:$emp|$seed');
String atd(String code, int n) => 'METAX1-ATD-$code-01-Oct-26-${n.toString().padLeft(3, '0')}';

void main() {
  const afaq = '11111111-aaaa-4aaa-8aaa-000000000001', gps = '22222222-bbbb-4bbb-8bbb-000000000007';
  // before 9.5: both built METAX1-ATD-EMP-00-01-Oct-26-001 and the same ref
  const old = 'METAX1-ATD-EMP-00-01-Oct-26-001';
  print('before: Afaq ${ref(null, 'in|$old')}');
  print('before: GPST ${ref(null, 'in|$old')}   <- the same: the server saw a "duplicate"');
  final a = atd('EMP-0001', 1), g = atd('EMP-0007', 1);
  print('9.5 ids: $a  /  $g');
  print('9.5 refs: ${ref(afaq, 'in|$a')}  /  ${ref(gps, 'in|$g')}  differ=${ref(afaq, 'in|$a') != ref(gps, 'in|$g')}');
  print('same seed, two employees differ: ${ref(afaq, 'x') != ref(gps, 'x')}');
  print('old queued id keeps its old ref (re-send matches): ${ref(afaq, 'in|$old') == ref(null, 'in|$old')}');
  print('new id is not treated as old: ${!legacy.hasMatch('in|$a')}');
}
