// v10.12 (P1 keep running): pure brand mapping tests.
import 'package:flutter_test/flutter_test.dart';
import 'package:GPS_Workforce_Monitor/ui/keep_running_guide.dart';

void main() {
  group('brandFamily', () {
    final cases = <List<String>, BrandFamily>{
      ['TECNO', 'TECNO']: BrandFamily.transsion,
      ['INFINIX MOBILITY LIMITED', 'Infinix']: BrandFamily.transsion,
      ['itel', 'itel']: BrandFamily.transsion,
      ['samsung', 'samsung']: BrandFamily.samsung,
      ['Xiaomi', 'Redmi']: BrandFamily.xiaomi,
      ['Xiaomi', 'POCO']: BrandFamily.xiaomi,
      ['OPPO', 'OPPO']: BrandFamily.oppo,
      ['realme', 'realme']: BrandFamily.oppo,
      ['OnePlus', 'OnePlus']: BrandFamily.oppo,
      ['vivo', 'vivo']: BrandFamily.vivo,
      ['HUAWEI', 'HUAWEI']: BrandFamily.huawei,
      ['HONOR', 'HONOR']: BrandFamily.huawei,
      ['Google', 'google']: BrandFamily.pixel,
      ['motorola', 'motorola']: BrandFamily.motorola,
      ['DCODE', 'DCODE']: BrandFamily.generic,
      ['', '']: BrandFamily.generic,
    };
    cases.forEach((k, v) {
      test('${k[0]}/${k[1]} → ${v.name}', () => expect(brandFamily(k[0], k[1]), v));
    });
  });

  test('aggressive brands only', () {
    expect(isAggressiveBrand(BrandFamily.transsion), isTrue);
    expect(isAggressiveBrand(BrandFamily.huawei), isTrue);
    expect(isAggressiveBrand(BrandFamily.pixel), isFalse);
    expect(isAggressiveBrand(BrandFamily.motorola), isFalse);
    expect(isAggressiveBrand(BrandFamily.generic), isFalse);
  });

  test('every family has plain steps; samsung mentions Never sleeping apps', () {
    for (final f in BrandFamily.values) {
      expect(KeepRunningGuide.stepsForFamily(f).$2, isNotEmpty, reason: f.name);
    }
    expect(KeepRunningGuide.stepsFor('DCODE', 'DCODE'), isNotNull);
    expect(KeepRunningGuide.stepsForFamily(BrandFamily.samsung).$2.map((s) => s.en).join(),
        contains('Never sleeping apps'));
    expect(KeepRunningGuide.stepsForFamily(BrandFamily.pixel).$2.first.en, contains('Unrestricted'));
  });

  test('Huawei/Honor open their app launch screen; pixel falls back to App info', () {
    expect(KeepRunningGuide.autoStartScreens('HUAWEI', 'HUAWEI').first.$1, 'com.huawei.systemmanager');
    expect(KeepRunningGuide.autoStartScreens('Google', 'google'), isEmpty);
  });

  test('Mark as done is per device', () {
    expect(keepRunningDoneOn('fpA', storedDevice: 'fpA'), isTrue);
    expect(keepRunningDoneOn('fpB', storedDevice: 'fpA', legacyDone: true), isFalse);
    expect(keepRunningDoneOn('fpA', legacyDone: true), isTrue);
    expect(keepRunningDoneOn('fpA'), isFalse);
  });
}
