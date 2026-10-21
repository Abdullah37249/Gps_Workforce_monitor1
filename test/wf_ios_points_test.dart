import 'package:flutter_test/flutter_test.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_ios_points.dart';

void main() {
  test('parses a native line', () {
    final p = WfIosPoints.parse('{"lat":31.5,"lng":74.3,"acc":8,"alt":200,"atMs":1700000000000,"speed":2.5,"course":90}')!;
    expect(p.latitude, 31.5);
    expect(p.longitude, 74.3);
    expect(p.accuracy, 8);
    expect(p.speed, 2.5);
    expect(p.heading, 90);
    expect(p.speedAccuracy, -1);
    expect(p.timestamp.millisecondsSinceEpoch, 1700000000000);
    expect(p.isMocked, isFalse);
  });

  test('rejects bad lines', () {
    for (final l in ['', 'x', '[]', '{"lat":1}', '{"lat":0,"lng":0,"atMs":1}', '{"lat":95,"lng":1,"atMs":1}']) {
      expect(WfIosPoints.parse(l), isNull, reason: l);
    }
  });

  test('parseAll sorts, drops old and keeps the newest', () {
    String l(int at) => '{"lat":31.5,"lng":74.3,"acc":5,"atMs":$at}';
    final r = WfIosPoints.parseAll([l(3000), 'bad', l(1000), l(2000)], afterMs: 1500);
    expect(r.map((p) => p.timestamp.millisecondsSinceEpoch), [2000, 3000]);
    expect(WfIosPoints.parseAll([l(1), l(2), l(3)], max: 2).map((p) => p.timestamp.millisecondsSinceEpoch), [2, 3]);
  });

  test('native stops when clocked out or the server ended recording', () {
    expect(WfIosPoints.shouldStopNative(clockedIn: true, serverStopped: false), isFalse);
    expect(WfIosPoints.shouldStopNative(clockedIn: false, serverStopped: false), isTrue);
    expect(WfIosPoints.shouldStopNative(clockedIn: true, serverStopped: true), isTrue);
  });
}
