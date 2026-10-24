import 'package:flutter_test/flutter_test.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_swipe_notice.dart';

void main() {
  test('shown only on iPhone, while clocked in, after a swipe-away', () {
    expect(WfSwipeNotice.shouldShow(isIos: true, flag: true, clockedIn: true), isTrue);
    expect(WfSwipeNotice.shouldShow(isIos: false, flag: true, clockedIn: true), isFalse);
    expect(WfSwipeNotice.shouldShow(isIos: true, flag: false, clockedIn: true), isFalse);
    expect(WfSwipeNotice.shouldShow(isIos: true, flag: true, clockedIn: false), isFalse);
  });
}
