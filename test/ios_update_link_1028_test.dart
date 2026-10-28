// iPhone (28 Oct): "Update Now" opens the App Store, never an Android-only link.
import 'package:flutter_test/flutter_test.dart';
import 'package:GPS_Workforce_Monitor/Services/update_check_service.dart';

void main() {
  test('iPhone: an App Store address is used as given', () {
    for (final u in ['https://apps.apple.com/app/id123456789', 'itms-apps://itunes.apple.com/app/id123456789']) {
      expect(UpdateCheckService.storeLink(u, ios: true), u);
    }
  });

  test('iPhone: none, or a Play Store address, opens the App Store search', () {
    for (final u in [null, '', 'https://play.google.com/store/apps/details?id=x', 'market://details?id=x']) {
      expect(UpdateCheckService.storeLink(u, ios: true), UpdateCheckService.appStoreSearch, reason: '$u');
    }
  });

  test('Android unchanged: the given address, else market://', () {
    expect(UpdateCheckService.storeLink('https://play.google.com/x', ios: false), 'https://play.google.com/x');
    expect(UpdateCheckService.storeLink(null, ios: false), startsWith('market://details?id='));
  });
}
