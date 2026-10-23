import 'package:flutter_test/flutter_test.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_breaks.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_helpdesk.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_timekeeper.dart';

void main() {
  test('Help Desk: canReply / canNote false hide the choice; missing keeps the old rights', () {
    final t = {'can': {'reply': true, 'note': true}};
    expect(WfHelpDesk.can(t, 'reply'), isTrue);
    expect(WfHelpDesk.can({...t, 'canReply': false}, 'reply'), isFalse);
    expect(WfHelpDesk.can({...t, 'canReply': false}, 'note'), isTrue);
    expect(WfHelpDesk.can({...t, 'canNote': false}, 'note'), isFalse);
  });
  test('Breaks: BREAK_LIMIT in the event result is a limit refusal', () {
    expect(WfBreaks.breakLimitRefused('{"results":[{"ok":false,"status":"refused","code":"BREAK_LIMIT"}]}'), isTrue);
    expect(WfBreaks.breakLimitRefused('{"results":[{"status":"stored"}]}'), isFalse);
    expect(WfBreaks.breakLimitRefused('not json'), isFalse);
  });
  test('Timekeeper: SITE_NOT_ASSIGNED has plain words', () {
    expect(WfTimekeeper.errorWords('SITE_NOT_ASSIGNED', null), 'Not one of your sites');
  });
}
