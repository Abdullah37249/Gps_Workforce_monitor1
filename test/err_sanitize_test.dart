// owner (19 Oct, errors): reports carry no secrets or personal data.
import 'package:flutter_test/flutter_test.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_errors.dart';

void main() {
  test('masks token / password / CNIC / phone / email / coords / name / paths / query', () {
    const raw = 'Bearer abc.def.ghi password=hunter2 token: s3cr3t cnic 35202-1234567-1 call 03001234567 '
        'mail ali.khan@example.com at 31.520370,74.358749 Ali Khan opened /data/user/0/com.metax.app/files/a.db '
        'https://gps.metaxperts.net/api/v1/mobile/x?lat=31.5&token=zz eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxIn0.sig';
    final s = WfErrors.sanitize(raw, name: 'Ali Khan');
    for (final bad in ['abc.def.ghi', 'hunter2', 's3cr3t', '35202-1234567-1', '03001234567', 'ali.khan@example.com',
        '31.520370', '74.358749', 'Ali', 'Khan', '/data/user/0', 'lat=31.5', 'token=zz', 'eyJhbGci']) {
      expect(s.contains(bad), isFalse, reason: '$bad in $s');
    }
    expect(s, contains('<name>'));
    expect(s, contains('<app>'));
  });

  test('stack: every frame line (ours, Flutter, dart:), at most 60', () {
    final lines = [
      for (var i = 0; i < 60; i++) '#$i      f$i (package:GPS_Workforce_Monitor/a.dart:$i:1)',
      '#61 x (package:flutter/src/widgets/framework.dart:1:1)',
      '#62 y (dart:async/zone.dart:1:1)',
      'some text 03001234567',
    ].join('\n');
    final s = WfErrors.sanitizeStack(lines);
    expect(s.split('\n').length, 60);
    expect(s.contains('03001234567'), isFalse);
    final short = WfErrors.sanitizeStack(['#0 a (package:flutter/src/gestures/recognizer.dart:9:1)',
        '#1 b (dart:_compact_hash:721)', 'not a frame'].join('\n'));
    expect(short.split('\n').length, 2);
    expect(short, contains('package:flutter/src/gestures/recognizer.dart'));
    expect(s.contains('03001234567'), isFalse);
  });

  test('fingerprint stable; numbers ignored', () {
    final a = WfErrors.fingerprint(category: 'api', type: 'X', code: 'C', message: 'failed after 12 ms', apiPath: '/a/:id');
    final b = WfErrors.fingerprint(category: 'api', type: 'X', code: 'C', message: 'failed after 99 ms', apiPath: '/a/:id');
    final c = WfErrors.fingerprint(category: 'api', type: 'X', code: 'D', message: 'failed after 99 ms', apiPath: '/a/:id');
    expect(a, b);
    expect(a, isNot(c));
    expect(a.length, 16);
  });

  test('api path: no query, ids → :id', () {
    expect(WfErrors.apiPath('/leave/123/withdraw?x=1'), '/leave/:id/withdraw');
    expect(WfErrors.apiPath('/tasks/3f2a9c1e-0b5d-4e5f-9a7b-1c2d3e4f5a6b'), '/tasks/:id');
    expect(WfErrors.apiPath('/employees/EMP-0007/visits'), '/employees/:id/visits');
    expect(WfErrors.apiPath('/attendance/today'), '/attendance/today');
  });
}
