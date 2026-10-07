// v10.10 (D-109, MOBILE_API.md §26): a Help Desk ticket queued for a customer added offline names it
// by {ref:<clientRef>} in its BODY; the queue swaps it for the id once that customer is sent.
import 'package:flutter_test/flutter_test.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_field_ops.dart';

void main() {
  final body = {'clientRef': 't1', 'contactId': WfFieldOps.refPath('c1'), 'subject': 'Leak', 'priority': 'high'};

  test('body ref is swapped for the known id', () {
    final out = WfFieldOps.swapBodyRefs(body, (r) => r == 'c1' ? 'uuid-1' : null)!;
    expect(out['contactId'], 'uuid-1');
    expect(out['subject'], 'Leak');
    expect(body['contactId'], '{ref:c1}');   // the stored body is not changed
  });

  test('waits (null) while the ref is not known', () {
    expect(WfFieldOps.swapBodyRefs(body, (_) => null), isNull);
  });

  test('refused record id comes through so the item can be dropped', () {
    final out = WfFieldOps.swapBodyRefs(body, (_) => WfFieldOps.refusedId)!;
    expect(out.values.contains(WfFieldOps.refusedId), isTrue);
  });

  test('bodies without refs are untouched', () {
    final plain = {'clientRef': 'x', 'contactId': 'abc', 'note': 'see {ref:inside text}'};
    expect(WfFieldOps.hasBodyRef({'contactId': 'abc'}), isFalse);
    expect(WfFieldOps.swapBodyRefs(plain, (_) => null)?["note"], "see {ref:inside text}");   // only whole values are refs
  });
}
