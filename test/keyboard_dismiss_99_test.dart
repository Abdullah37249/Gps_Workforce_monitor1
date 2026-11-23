// Build 99 (iPhone test 23 Nov): the keyboard could not be closed on the iPhone. A tap outside any field
// now closes it; buttons and fields keep working.
import 'package:GPS_Workforce_Monitor/ui/wf_keyboard_dismiss.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late FocusNode a, b;
  late int pressed;

  Widget app() => MaterialApp(
        builder: (context, child) => WfKeyboardDismiss(child: child!),
        home: Scaffold(
          body: Column(children: [
            TextField(key: const Key('a'), focusNode: a),
            TextField(key: const Key('b'), focusNode: b),
            ElevatedButton(key: const Key('btn'), onPressed: () => pressed++, child: const Text('Send')),
            const SizedBox(key: Key('empty'), height: 200, width: 300),
          ]),
        ),
      );

  setUp(() {
    a = FocusNode();
    b = FocusNode();
    pressed = 0;
  });

  testWidgets('a tap on empty space closes the keyboard', (t) async {
    await t.pumpWidget(app());
    await t.tap(find.byKey(const Key('a')));
    await t.pump();
    expect(a.hasFocus, isTrue);
    await t.tap(find.byKey(const Key('empty')));
    await t.pump();
    expect(a.hasFocus, isFalse);
  });

  testWidgets('a button still works and does not steal the tap', (t) async {
    await t.pumpWidget(app());
    await t.tap(find.byKey(const Key('a')));
    await t.pump();
    await t.tap(find.byKey(const Key('btn')));
    await t.pump();
    expect(pressed, 1);
  });

  testWidgets('a tap on another field moves the focus there', (t) async {
    await t.pumpWidget(app());
    await t.tap(find.byKey(const Key('a')));
    await t.pump();
    await t.tap(find.byKey(const Key('b')));
    await t.pump();
    expect(a.hasFocus, isFalse);
    expect(b.hasFocus, isTrue);
  });

  testWidgets('with no field focused a tap changes nothing', (t) async {
    await t.pumpWidget(app());
    await t.tap(find.byKey(const Key('empty')));
    await t.pump();
    expect(a.hasFocus || b.hasFocus, isFalse);
    expect(pressed, 0);
  });
}
