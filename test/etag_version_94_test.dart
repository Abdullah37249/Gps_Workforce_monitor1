import 'package:flutter_test/flutter_test.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_api.dart';

void main() {
  test('new ETag "<version>-<hash>" → the version only', () {
    expect(WfApi.heartbeatConfigVersion(null, '"v412-1a2b3c4d"'), 'v412');
  });
  test('old ETag (version only) unchanged', () {
    expect(WfApi.heartbeatConfigVersion(null, 'W/"v412"'), 'v412');
  });
  test('the body configVersion always wins', () {
    expect(WfApi.heartbeatConfigVersion('v413', '"v412-1a2b3c4d"'), 'v413');
  });
}
