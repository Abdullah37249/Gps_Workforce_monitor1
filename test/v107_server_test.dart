// v10.7: the server address is chosen at build time in ONE place (WfServer).
//   flutter test test/v107_server_test.dart                                   → development address
//   flutter test --dart-define=WF_SERVER=app.example.com test/v107_server_test.dart → that address
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_server.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_auth.dart';

void main() {
  test('one address for the whole build', () {
    expect(WfServer.mobile, 'https://${WfServer.host}/api/v1/mobile');
    expect(WfAuth.baseUrl, WfServer.mobile);
    expect(WfServer.host.contains('/'), isFalse);
    expect(WfServer.host.startsWith('http'), isFalse);
  });

  test('no server address is typed anywhere else in lib/', () {
    final typed = <String>[];
    for (final f in Directory('lib').listSync(recursive: true).whereType<File>()) {
      if (!f.path.endsWith('.dart') || f.path.endsWith('wf_server.dart')) continue;
      final lines = f.readAsLinesSync();
      for (var i = 0; i < lines.length; i++) {
        final l = lines[i].trimLeft();
        if (l.startsWith('//')) continue;
        if (RegExp(r"""['"](https?://)?[a-z0-9.-]*metaxperts\.net""").hasMatch(l)) typed.add('${f.path}:${i + 1}');
      }
    }
    expect(typed, isEmpty, reason: 'use WfServer.host / WfServer.mobile');
  });
}
