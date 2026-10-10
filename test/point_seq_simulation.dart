// ignore_for_file: avoid_print — a dev script run with `dart run`, its output is the point
// v10.2 (D-100, MOBILE_API.md §21.2) — the point rules of LocationBulkTracker / DBHelper.insertPoint.
// dart run test/point_seq_simulation.dart
void check(String what, Object got, Object want) {
  final ok = got.toString() == want.toString();
  print('${ok ? 'OK  ' : 'FAIL'} $what: $got${ok ? '' : ' (want $want)'}');
  if (!ok) throw StateError(what);
}

/// A phone: SQLite AUTOINCREMENT ids restart with a new database (sign-out wipe); the pref
/// `wf_point_seq_last` survives the wipe and becomes the new database's base.
class Phone {
  int seqLastPref = 0;        // kept by the wipe (keepKeys)
  int base = 0, nextId = 1;   // the database
  final unsent = <int>[];
  int record() { final seq = base + nextId++; if (seq > seqLastPref) seqLastPref = seq; unsent.add(seq); return seq; }
  void wipe() { base = seqLastPref; nextId = 1; unsent.clear(); }
  /// One send: 200 deletes the batch (≤ 500, oldest first); anything else keeps everything.
  int send(bool ok) { if (!ok) return 0; final b = unsent.take(500).toList(); unsent.removeRange(0, b.length); return b.length; }
}

double angle(double a, double b) { final d = (a - b).abs() % 360; return d > 180 ? 360 - d : d; }   // = _angle
int backoff(int failures) { final f = failures.clamp(1, 6); return (15 * (1 << (f - 1))).clamp(15, 300); }   // = _scheduleRetry

void main() {
  final p = Phone();
  final first = [for (var i = 0; i < 3; i++) p.record()];
  check('first points', first, [1, 2, 3]);
  check('offline: send refused keeps all', '${p.send(false)} kept ${p.unsent.length}', '0 kept 3');
  check('online: 200 deletes the batch', '${p.send(true)} left ${p.unsent.length}', '3 left 0');
  p.record(); p.record();                        // 4, 5 sent at the sign-out pass
  p.wipe();                                      // sign out → database deleted
  check('after a new sign-in the numbers continue', p.record(), 6);
  for (var i = 0; i < 1200; i++) { p.record(); }  // a long offline day
  check('1201 waiting, sent in 3 batches', [p.send(true), p.send(true), p.send(true)], [500, 500, 201]);
  check('turn 350° → 10°', angle(350, 10), 20.0);
  check('turn 90° → 200°', angle(90, 200), 110.0);
  check('back-off', [for (var f = 1; f <= 7; f++) backoff(f)], [15, 30, 60, 120, 240, 300, 300]);
  print('all point rules OK');
}
