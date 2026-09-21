import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// A tap on the note always brings the keyboard back.
///
/// A field that still holds the focus while the keyboard is down
/// resolves a tap to the same `TextEditingValue` it already has, and a
/// value that did not change raises nothing. So when the keyboard is
/// down and the body still has the focus, the platform is asked for it
/// directly.
///
/// A `Listener` rather than a `GestureDetector`: it never enters the
/// gesture arena, so the field's own tap, its selection handles and the
/// scroll are all untouched.
class RaiseKeyboardOnTap extends StatelessWidget {
  const RaiseKeyboardOnTap({
    required this.focusNode,
    required this.child,
    super.key,
  });

  final FocusNode focusNode;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Listener(onPointerDown: (_) => _raise(context), child: child);
  }

  void _raise(BuildContext context) {
    final keyboardIsDown = MediaQuery.viewInsetsOf(context).bottom == 0;
    if (keyboardIsDown && focusNode.hasFocus) {
      SystemChannels.textInput.invokeMethod<void>('TextInput.show');
    }
  }
}
