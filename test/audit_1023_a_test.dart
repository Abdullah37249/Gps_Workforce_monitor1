// Audit 23 Oct (SA-01, SC-01/SC-04, F2-01): pure helpers.
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_field_ops.dart';
import 'package:GPS_Workforce_Monitor/Screens/HelpDesk/hd_ticket_screen.dart';

void main() {
  test('coord parses numbers and numeric strings, else null', () {
    expect(WfFieldOps.coord(31.5), 31.5);
    expect(WfFieldOps.coord(74), 74.0);
    expect(WfFieldOps.coord(' 31.52 '), 31.52);
    expect(WfFieldOps.coord(null), isNull);
    expect(WfFieldOps.coord(''), isNull);
    expect(WfFieldOps.coord('abc'), isNull);
    expect(WfFieldOps.coord('NaN'), isNull);
    expect(WfFieldOps.coord(const {}), isNull);
  });

  test('damaged queue errors are classified; transient ones are not', () {
    Object caught(void Function() f) { try { f(); } catch (e) { return e; } return 'none'; }
    expect(WfFieldOps.isDamagedQueueError(caught(() => jsonDecode('{bad'))), isTrue);
    final Map<String, dynamic> item = {'body': null};
    expect(WfFieldOps.isDamagedQueueError(caught(() => item['body'] as Map)), isTrue);
    expect(WfFieldOps.isDamagedQueueError(Exception('network')), isFalse);
  });

  test('composer note decision', () {
    expect(hdComposerSendsNote(canReply: true, canNote: true, noteChosen: false), isFalse);
    expect(hdComposerSendsNote(canReply: true, canNote: true, noteChosen: true), isTrue);
    expect(hdComposerSendsNote(canReply: false, canNote: true, noteChosen: false), isTrue);
    expect(hdComposerSendsNote(canReply: true, canNote: false, noteChosen: true), isFalse);
  });
}
