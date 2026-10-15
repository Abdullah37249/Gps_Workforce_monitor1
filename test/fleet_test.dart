import 'package:flutter_test/flutter_test.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_fleet.dart';

void main() {
  group('odometer', () {
    test('required and numeric', () {
      expect(WfFleet.odometer('').error, isNotNull);
      expect(WfFleet.odometer('', required: false).ok, isTrue);
      expect(WfFleet.odometer('abc').error, isNotNull);
      expect(WfFleet.odometer('-5').error, isNotNull);
      expect(WfFleet.odometer('12,500').ok, isTrue);
    });
    test('below last reading is a warning, not a block', () {
      final c = WfFleet.odometer('900', currentKm: 1000);
      expect(c.ok, isTrue);
      expect(c.warning, isNotNull);
      expect(WfFleet.odometer('1000', currentKm: 1000).warning, isNull);
    });
  });

  test('litres', () {
    expect(WfFleet.litres('').ok, isFalse);
    expect(WfFleet.litres('0').ok, isFalse);
    expect(WfFleet.litres('40.5').ok, isTrue);
    expect(WfFleet.litres('5000').ok, isTrue);
    expect(WfFleet.litres('5001').ok, isFalse);
  });

  test('amount', () {
    expect(WfFleet.amount('').ok, isFalse);
    expect(WfFleet.amount('0').ok, isTrue);
    expect(WfFleet.amount('-1').ok, isFalse);
  });

  test('title 3..200', () {
    expect(WfFleet.title('ab').ok, isFalse);
    expect(WfFleet.title('  ab  ').ok, isFalse);
    expect(WfFleet.title('abc').ok, isTrue);
    expect(WfFleet.title('x' * 200).ok, isTrue);
    expect(WfFleet.title('x' * 201).ok, isFalse);
  });

  test('flags to text', () {
    expect(WfFleet.flagText('odometer_below'), 'odometer lower than last reading');
    expect(WfFleet.flagText('no_photo_in'), 'no odometer photo');
    expect(WfFleet.flagText('something_new'), 'something new');
    expect(WfFleet.savedMessage('Saved', const []), 'Saved');
    expect(WfFleet.savedMessage('Saved', null), 'Saved');
    expect(WfFleet.savedMessage('Saved', ['odometer_below']), 'Saved — odometer lower than last reading');
  });

  test('required checks', () {
    final items = [
      {'id': 'a', 'required': true},
      {'id': 'b', 'required': false},
      {'id': 'c', 'required': true},
    ];
    expect(WfFleet.missingRequired(items, {'a': false}), ['c']);
    expect(WfFleet.missingRequired(items, {'a': true, 'c': false}), isEmpty);
  });

  test('licence state', () {
    final today = DateTime(2026, 10, 15);
    expect(WfFleet.licenceState(null, today), 'none');
    expect(WfFleet.licenceState({'valid': false}, today), 'expired');
    expect(WfFleet.licenceState({'expires_on': '2026-10-14'}, today), 'expired');
    expect(WfFleet.licenceState({'expires_on': '2026-10-15', 'valid': true}, today), 'valid');
  });

  test('km and duration', () {
    expect(WfFleet.km(12400), '12.4 km');
    expect(WfFleet.duration(65 * 60), '1 h 05 min');
    expect(WfFleet.duration(720), '12 min');
  });
}
