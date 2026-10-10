import 'package:flutter_test/flutter_test.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_evidence.dart';

void main() {
  final f = {'clientRef': 'a', 'at': '2026-10-10T08:00:00Z'};
  final sync = WfEvidence.syncFields({'serverTime': '2026-10-10T08:00:00Z', 'phoneTime': '2026-10-10T08:00:02Z'});

  test('sync fields: offset = phone − server, lastSyncAt = server time', () {
    expect(sync['serverOffsetMs'], 2000);
    expect(sync['lastSyncAt'], '2026-10-10T08:00:00.000Z');
    expect(WfEvidence.syncFields(null)['serverOffsetMs'], isNull);
  });

  test('first punch: seq 1, prevHash zeros; next links to it', () {
    final (s1, c1) = WfEvidence.link({}, 'a', f, sync);
    expect(s1['evidence'], contains('"seq":1'));
    expect(s1['evidence'], contains('"prevHash":"${WfEvidence.zeroHash}"'));
    final (s2, c2) = WfEvidence.link(c1, 'b', {...f, 'clientRef': 'b'}, sync);
    expect(s2['evidence'], contains('"seq":2'));
    expect(s2['evidence'], contains('"prevHash":"${s1['evidenceHash']}"'));
    expect(c2['next'], 3);
  });

  test('re-send of a linked record: same text and hash, chain unchanged', () {
    final (s1, c1) = WfEvidence.link({}, 'a', f, sync);
    final (again, c1b) = WfEvidence.link(c1, 'a', f, WfEvidence.syncFields(null));
    expect(again['evidence'], s1['evidence']);
    expect(again['evidenceHash'], s1['evidenceHash']);
    expect(identical(c1b, c1), isTrue);
  });

  test('hash is SHA-256 of the exact text', () {
    final (s1, _) = WfEvidence.link({}, 'a', f, sync);
    expect(s1['evidenceHash'], WfEvidence.sha256Hex(s1['evidence']!));
  });

  test('same clientRef with other fields (a new attempt) takes the next seq', () {
    final (s1, c1) = WfEvidence.link({}, 'a', f, sync);
    final (s2, c2) = WfEvidence.link(c1, 'a', {...f, 'at': '2026-10-10T08:01:00Z'}, sync);
    expect(s2['evidence'], contains('"seq":2'));
    expect(s2['evidence'], contains('"prevHash":"${s1['evidenceHash']}"'));
    expect(c2['next'], 3);
  });
}
