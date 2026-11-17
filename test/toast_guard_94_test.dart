// Build 94: the clock-in crash (GetX closing a snackbar still animating) must never reach the caller.
// Build 94b (prod 17 Nov): the close is ASYNC — its error came back through the Future, so the
// try/catch of build 94 never caught it and all 6 test clock-ins still crashed.
import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:GPS_Workforce_Monitor/ui/app_toast.dart';

void main() {
  test('a throwing close is swallowed and reported as failed', () {
    expect(AppToast.guard(() => throw TypeError()), isFalse);
  });
  test('a normal call runs', () {
    var ran = false;
    expect(AppToast.guard(() => ran = true), isTrue);
    expect(ran, isTrue);
  });

  group('build 94b: safe close', () {
    tearDown(() => AppToast.status = null);
    test('only an opening or open snackbar is closed (a closing one may already be disposed)', () {
      expect(AppToast.closable(SnackbarStatus.OPENING), isTrue);
      expect(AppToast.closable(SnackbarStatus.OPEN), isTrue);
      expect(AppToast.closable(SnackbarStatus.CLOSING), isFalse);
      expect(AppToast.closable(SnackbarStatus.CLOSED), isFalse);
      expect(AppToast.closable(null), isFalse);
    });
    test('prod 17 Nov: the async "Null check operator" from the close never escapes', () async {
      AppToast.status = SnackbarStatus.OPEN;
      final errors = <Object>[];
      await runZonedGuarded(() async {
        AppToast.closeCurrent(open: true, closer: () async => throw TypeError());
        await Future<void>.delayed(Duration.zero);
      }, (e, _) => errors.add(e));
      expect(errors, isEmpty);
    });
    test('a closing / closed snackbar is not closed again', () {
      var calls = 0;
      for (final s in [SnackbarStatus.CLOSING, SnackbarStatus.CLOSED]) {
        AppToast.status = s;
        AppToast.closeCurrent(open: true, closer: () async => calls++);
      }
      expect(calls, 0);
    });
    testWidgets('three toasts in a row during clock-in: no error', (t) async {
      await t.pumpWidget(const GetMaterialApp(home: Scaffold(body: SizedBox())));
      AppToast.show('Checking your device');
      await t.pump(const Duration(milliseconds: 100));
      AppToast.show('Location check');
      await t.pump(const Duration(milliseconds: 300));
      AppToast.show('Clocked in successfully');
      for (var i = 0; i < 40; i++) {
        await t.pump(const Duration(milliseconds: 200));
      }
      expect(t.takeException(), isNull);
    });
  });
}
