import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_api.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_open_temp.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_ui_stuck.dart';

void main() {
  group('F4-04 WfOpenTemp', () {
    test('isStale after 10 minutes only', () {
      final now = DateTime(2026, 10, 23, 12);
      expect(WfOpenTemp.isStale(now.subtract(const Duration(minutes: 5)), now), isFalse);
      expect(WfOpenTemp.isStale(now.subtract(const Duration(minutes: 11)), now), isTrue);
    });

    test('fileFor writes into the subfolder; clearAll empties it', () async {
      final base = await Directory.systemTemp.createTemp('wfopen');
      final f = await WfOpenTemp.fileFor('a.pdf', base: base);
      expect(f.path, '${base.path}/${WfOpenTemp.folderName}/a.pdf');
      await f.writeAsBytes([1, 2]);
      await WfOpenTemp.clearOld(base: base);
      expect(await f.exists(), isTrue);   // fresh copy kept for the viewer
      await WfOpenTemp.clearOld(base: base, now: DateTime.now().add(const Duration(minutes: 11)));
      expect(await f.exists(), isFalse);
      final g = await WfOpenTemp.fileFor('b.pdf', base: base);
      await g.writeAsBytes([1]);
      await WfOpenTemp.clearAll(base: base);
      expect(await g.exists(), isFalse);
      await base.delete(recursive: true);
    });
  });

  test('F10-04 private screens are not photographed', () {
    for (final r in ['/SalarySlipScreen', '/LoanHistoryScreen', '/ExpenseHistoryScreen', '/ProfileViewScreen', '/documents']) {
      expect(WfUiStuck.screenshotAllowed(r), isFalse, reason: r);
    }
  });

  group('SB-09 company day', () {
    final cfg = {
      'shifts': [
        {'date': '2026-10-22', 'kind': 'workday', 'start': '2026-10-22T09:00:00', 'end': '2026-10-22T17:00:00'},
        {'date': '2026-10-23', 'kind': 'workday', 'start': '2026-10-23T10:00:00', 'end': '2026-10-23T18:00:00'},
      ],
    };
    test('todayShift uses the given company day', () {
      expect(WfConfig.todayShift(cfg, today: DateTime(2026, 10, 22))?['date'], '2026-10-22');
      expect(WfConfig.todayShift(cfg, today: DateTime(2026, 10, 23))?['date'], '2026-10-23');
    });
    test('routes filter by the company weekday', () {
      final c = {
        'routes': [
          {'id': 1, 'name': 'Thu', 'days': [4], 'stops': []},
          {'id': 2, 'name': 'Fri', 'days': [5], 'stops': []},
        ],
      };
      final thu = WfConfig.legacyItems('routes', c, today: DateTime(2026, 10, 22));
      final fri = WfConfig.legacyItems('routes', c, today: DateTime(2026, 10, 23));
      expect(thu.length, 1);
      expect(fri.length, 1);
      expect(thu.first.toString() == fri.first.toString(), isFalse);
    });
  });
}
