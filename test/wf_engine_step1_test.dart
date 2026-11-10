import 'package:flutter_test/flutter_test.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_engine.dart';

void main() {
  test('server without an engine block: no fields (requests unchanged on today\'s server)', () {
    expect(WfEngine.fieldsFor(null), isEmpty);
    expect(WfEngine.fieldsFor({'flags': {'reliabilityV1': true}}), isEmpty);
  });

  test('server with /config.engine: the old engine is reported', () {
    final cfg = {'engine': {'android': 'legacy', 'ios': 'legacy', 'changedAt': '2026-11-10T00:00:00Z'}};
    expect(WfEngine.fieldsFor(cfg), {'engine': 'legacy', 'engineVersion': '1'});
  });

  test('a point keeps the engine saved with it', () {
    final cfg = {'engine': <String, dynamic>{}};
    expect(WfEngine.fieldsFor(cfg, engine: 'native', version: '2'), {'engine': 'native', 'engineVersion': '2'});
  });
}
