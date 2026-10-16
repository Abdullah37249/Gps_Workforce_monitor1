import 'package:GPS_Workforce_Monitor/Services/wf_crm.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('duplicate candidates: top level and nested data', () {
    expect(WfCrm.duplicateCandidates({'candidates': [{'code': 'L1'}]}).single['code'], 'L1');
    expect(WfCrm.duplicateCandidates({'data': {'candidates': [{'code': 'L2'}]}}).single['code'], 'L2');
    expect(WfCrm.duplicateCandidates(null), isEmpty);
    expect(WfCrm.duplicateCandidates({'candidates': 'x'}), isEmpty);
  });
  test('performance null reply means no target', () {
    expect(WfCrm.performanceFrom({'items': null}), isNull);
    expect(WfCrm.performanceFrom({}), isNull);
    final p = {'month': '2026-10', 'target': {}, 'actual': {}, 'achievement': {}, 'score': 80};
    expect(WfCrm.performanceFrom(p), same(p));
  });
  test('commission decision uses approved_at / cancelled_at', () {
    expect(WfCrm.commissionDecision({'approved_at': 'a'}), ('Approved', 'a'));
    expect(WfCrm.commissionDecision({'approved_at': 'a', 'cancelled_at': 'c'}), ('Cancelled', 'c'));
    expect(WfCrm.commissionDecision({'decided_at': 'd'}), ('Decided', 'd'));
    expect(WfCrm.commissionDecision({}), isNull);
  });
  test('convert body uses server names and drops empties', () {
    expect(WfCrm.convertBody(dealTitle: ' Big ', value: '', pipelineId: 'p', stageId: null, expectedClose: '2026-11-01', createCompany: true),
        {'dealTitle': 'Big', 'pipelineId': 'p', 'expectedClose': '2026-11-01', 'createCompany': true});
    expect(WfCrm.convertBody(), isEmpty);
  });
}
