// Parity audit gaps (28 Oct): Retry-After header, heartbeat accuracy, PERSON_INACTIVE wording.
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_api.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_errors.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_network.dart';

void main() {
  test('Retry-After header in seconds; missing / bad / zero → null', () {
    expect(WfNetwork.retryAfterHeader({'retry-after': '45'}), 45);
    expect(WfNetwork.retryAfterHeader({'retry-after': ' 12 '}), 12);
    expect(WfNetwork.retryAfterHeader({}), isNull);
    expect(WfNetwork.retryAfterHeader({'retry-after': 'Wed, 21 Oct 2026 07:28:00 GMT'}), isNull);
    expect(WfNetwork.retryAfterHeader({'retry-after': '0'}), isNull);
  });

  test('heartbeat accuracy only when the saved fix is the position sent', () {
    final fix = jsonEncode({'lat': 31.5, 'lng': 74.3, 'acc': 12.5});
    expect(WfApi.fixAccuracy(fix, 31.5, 74.3), 12.5);
    expect(WfApi.fixAccuracy(fix, 31.6, 74.3), isNull);
    expect(WfApi.fixAccuracy(jsonEncode({'lat': 31.5, 'lng': 74.3, 'acc': 0}), 31.5, 74.3), isNull);
    expect(WfApi.fixAccuracy(null, 31.5, 74.3), isNull);
  });

  test('PERSON_INACTIVE is about another person, never "your record"', () {
    final t = WfErrors.serverTexts['PERSON_INACTIVE']!;
    expect(t, contains('This person'));
    expect(t, isNot(contains('Your employee record')));
  });
}
