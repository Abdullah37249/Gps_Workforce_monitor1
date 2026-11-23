// Build 99 (iPhone test 23 Nov, owner approved): on the iPhone the keyboard could not be closed. The
// number pad has no Done key, a multi-line field only "return", and tapping outside or dragging did
// nothing (Android has the back key). It hid the loan form's required reason field, and a task comment
// just sent stayed behind it (the tester posted it twice).
//
// A tap anywhere outside a field now closes the keyboard, app-wide. Taps on buttons, fields and list
// rows work as before: their own recognisers are deeper in the tree and win the gesture arena, so this
// one only fires on a tap that nothing else takes.
import 'package:flutter/widgets.dart';

class WfKeyboardDismiss extends StatelessWidget {
  const WfKeyboardDismiss({super.key, required this.child});

  final Widget child;

  /// Closes the keyboard when a text field has the focus; nothing else changes.
  static void dismiss() {
    final f = FocusManager.instance.primaryFocus;
    if (f == null || !isTextFocus(f)) return;
    f.unfocus();
  }

  /// A focus node that belongs to a text field (an [EditableText] at or above its context).
  @visibleForTesting
  static bool isTextFocus(FocusNode f) {
    final c = f.context;
    if (c == null) return false;
    return c.widget is EditableText || c.findAncestorWidgetOfExactType<EditableText>() != null;
  }

  @override
  Widget build(BuildContext context) => GestureDetector(
        behavior: HitTestBehavior.translucent,
        onTap: dismiss,
        child: child,
      );
}
