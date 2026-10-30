// Run 1, second pass (nav_home_sync): Home back, bottom-bar "More", sync sheet texts, Settings > Sync now.
import 'package:flutter_test/flutter_test.dart';
import 'package:GPS_Workforce_Monitor/Screens/home_screen.dart' show HomeBack;
import 'package:GPS_Workforce_Monitor/Screens/HomeScreenComponents/app_bottom_navbar.dart';
import 'package:GPS_Workforce_Monitor/Screens/attendance_sync_dialog_screen.dart' show SyncSheetText;
import 'package:GPS_Workforce_Monitor/Screens/settings_screen.dart' show SettingsSync;
import 'package:GPS_Workforce_Monitor/ui/sync_streams.dart' show SyncStream;
import 'package:GPS_Workforce_Monitor/ui/app_date_fmt.dart';

void main() {
  group('G2 Home back', () {
    final t0 = DateTime(2026, 10, 10, 12, 0, 0);
    test('first press does not exit', () => expect(HomeBack.shouldExit(null, t0), isFalse));
    test('second press within 2 s exits', () {
      expect(HomeBack.shouldExit(t0, t0.add(const Duration(milliseconds: 1500))), isTrue);
      expect(HomeBack.shouldExit(t0, t0.add(const Duration(seconds: 2))), isTrue);
    });
    test('second press after 2 s asks again', () =>
        expect(HomeBack.shouldExit(t0, t0.add(const Duration(milliseconds: 2001))), isFalse));
    test('clock going back never exits', () =>
        expect(HomeBack.shouldExit(t0, t0.subtract(const Duration(seconds: 1))), isFalse));
  });

  group('G1/G9/C3 bottom bar More', () {
    test('the slot is always called More', () => expect(AppBottomNavBarLabels.more, 'More'));
    test('one chat number for More and the Chats tile', () {
      expect(AppBottomNavBarLabels.chatBadge(3, 0), 3);
      expect(AppBottomNavBarLabels.chatBadge(0, 2), 2);
      expect(AppBottomNavBarLabels.chatBadge(0, 0), 0);
      expect(AppBottomNavBarLabels.chatBadge(0, -1), 0);
    });
    test('More has a badge only when Chats is inside the sheet', () {
      expect(AppBottomNavBarLabels.moreBadge(overflowHasChats: true, unreadChats: 1, fallback: 0), 1);
      expect(AppBottomNavBarLabels.moreBadge(overflowHasChats: false, unreadChats: 1, fallback: 0), 0);
    });
  });

  group('S8/S9 sync sheet header', () {
    final sync = DateTime(2026, 10, 10, 11, 47);
    test('no time yet is "not yet", never the button text', () {
      expect(SyncSheetText.when(null), 'not yet');
      expect(SyncSheetText.verifiedLine(sync, null), 'Server verified: not yet');
    });
    test('a check before the last sync says so', () {
      final v = DateTime(2026, 10, 10, 10, 55);
      expect(SyncSheetText.verifyIsStale(sync, v), isTrue);
      expect(SyncSheetText.verifiedLine(sync, v), endsWith('(before the last sync)'));
    });
    test('a check after (or within a minute of) the sync is plain', () {
      expect(SyncSheetText.verifyIsStale(sync, sync.add(const Duration(minutes: 2))), isFalse);
      expect(SyncSheetText.verifyIsStale(sync, sync.subtract(const Duration(seconds: 30))), isFalse);
      expect(SyncSheetText.verifiedLine(sync, sync.add(const Duration(minutes: 2))),
          'Server verified: ${AppDateFmt.dateTime(sync.add(const Duration(minutes: 2)))}');
      expect(SyncSheetText.verifyIsStale(null, null), isFalse);
    });
  });

  group('S4 sync sheet record', () {
    test('local date and time in the app format', () {
      expect(SyncSheetText.day('10-Oct-2026'), 'Sat 10 Oct 2026');
      expect(SyncSheetText.day(null), '—');
      expect(SyncSheetText.day('junk'), 'junk');
      expect(SyncSheetText.clock('10:58:01'), '10:58 AM');
      expect(SyncSheetText.clock('16:05'), '04:05 PM');
      expect(SyncSheetText.clock('2026-10-10 16:05:07.123'), '04:05 PM');
      expect(SyncSheetText.clock(null), '—');
    });
    test('server ISO time shown in local time, hidden when the same minute', () {
      final utc = DateTime.utc(2026, 10, 10, 5, 58, 4, 827);
      final l = utc.toLocal();
      final iso = utc.toIso8601String();
      String two(int n) => n.toString().padLeft(2, '0');
      final date = '${two(l.day)}-${['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'][l.month - 1]}-${l.year}';
      expect(SyncSheetText.serverTime(iso, localDate: date, localTime: '${two(l.hour)}:${two(l.minute)}:01'), isNull);
      final shown = SyncSheetText.serverTime(iso, localDate: date, localTime: '${two((l.hour + 1) % 24)}:00:00');
      expect(shown, AppDateFmt.time(l));
      expect(shown, isNot(contains('T')));
      expect(shown, isNot(contains('Z')));
    });
    test('server time on another day carries the date', () {
      final utc = DateTime.utc(2026, 10, 12, 9, 0);
      expect(SyncSheetText.serverTime(utc.toIso8601String(), localDate: '01-Jan-2020', localTime: '09:00:00'),
          AppDateFmt.dateTime(utc.toLocal()));
    });
    test('missing or unreadable server time', () {
      expect(SyncSheetText.serverTime(null), isNull);
      expect(SyncSheetText.serverTime('  '), isNull);
      expect(SyncSheetText.serverTime('soon'), 'soon');
    });
    test('coordinates in the one app format', () {
      expect(SyncSheetText.coords('32.50150', '74.49777'), '32.501500, 74.497770');
      expect(SyncSheetText.coords('', '74.4'), isNull);
      expect(SyncSheetText.coords(null, null), isNull);
      expect(SyncSheetText.coords('0.000000', '0.000000'), 'No location');   // offline clock-out, no fix
    });
  });

  group('S11 Settings > Sync now', () {
    test('waiting sums every queue', () {
      expect(SettingsSync.waiting(const [SyncStream(title: 'a', waiting: 2), SyncStream(title: 'b', waiting: 3)]), 5);
    });
    test('result lines', () {
      expect(SettingsSync.result(before: 0, after: 0, refused: 0), 'Everything is on the server.');
      expect(SettingsSync.result(before: 5, after: 0, refused: 0), 'Sent 5 records. Everything is on the server.');
      expect(SettingsSync.result(before: 5, after: 2, refused: 0), 'Sent 3 records. 2 records are still waiting — see Sync details.');
      expect(SettingsSync.result(before: 1, after: 1, refused: 0), '1 record is still waiting — see Sync details.');
      expect(SettingsSync.result(before: 1, after: 0, refused: 1),
          'Sent 1 record. Nothing is waiting. 1 record was not accepted — see Sync details.');
    });
  });
}
