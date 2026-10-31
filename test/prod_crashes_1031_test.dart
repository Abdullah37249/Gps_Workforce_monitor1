// Prod crashes 31 Oct 2026 (Work-Force): ISS-0003 said only "/home · Instance of 'ErrorDescription'
// · gesture". The release-safe description reads the nodes' own names and values.
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_error_reporter.dart';

void main() {
  test('context of a gesture error reads as its text', () {
    expect(WfErrorReporter.describeNode(ErrorDescription('while routing a pointer event')),
        'while routing a pointer event');
    expect(WfErrorReporter.errorScreen('/home', ErrorDescription('while handling a gesture')),
        '/home · while handling a gesture');
    expect(WfErrorReporter.errorScreen('/home', null), '/home');
  });

  test('gesture handler and recognizer are named', () {
    final recognizer = TapGestureRecognizer();
    final d = FlutterErrorDetails(
      exception: TypeError(),
      library: 'gesture',
      context: ErrorDescription('while handling a gesture'),
      informationCollector: () => <DiagnosticsNode>[
        StringProperty('Handler', 'onTap'),
        DiagnosticsProperty<GestureRecognizer>('Recognizer', recognizer),
      ],
    );
    final info = WfErrorReporter.errorInfo(d);
    expect(info, contains('Handler: onTap'));
    expect(info, contains('Recognizer: '));
    expect(info, isNot(contains('Instance of')));
    recognizer.dispose();
  });

  test('release-style "Instance of" text keeps only the type', () {
    expect(WfErrorReporter.describeNode(DiagnosticsProperty<Object>('event', _Opaque())), 'event: _Opaque');
  });

  test('a collector that throws gives nothing, never an error', () {
    final d = FlutterErrorDetails(exception: Exception('x'), informationCollector: () => throw StateError('boom'));
    expect(WfErrorReporter.errorInfo(d), '');
  });
}

class _Opaque {
  @override
  String toString() => "Instance of '_Opaque'";
}
