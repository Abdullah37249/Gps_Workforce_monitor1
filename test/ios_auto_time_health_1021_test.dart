import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_health.dart';

void main() {
  test('iOS (21 Oct): server auto-time text is not shown on iPhone; Android keeps it', () {
    const local = [HealthCheck('auto_time', null, {}, null, title: 'Date & time', explain: 'Set by iOS.')];
    const server = [ServerCheck('auto_time', title: 'Automatic time', text: 'The phone could not check this.')];
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    expect(withServerText(local, server).single.explain, 'Set by iOS.');
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    expect(withServerText(local, server).single.explain, 'The phone could not check this.');
    debugDefaultTargetPlatformOverride = null;
  });
}
