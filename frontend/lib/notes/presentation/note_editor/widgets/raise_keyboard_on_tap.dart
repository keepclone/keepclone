import 'package:flutter/material.dart';

/// Asks for the soft keyboard back when the note is touched while it is
/// down, without taking the touch away from what it wraps.
///
/// **A tap that does not move the caret leaves the keyboard closed.**
/// AppFlowy's mobile selection service does re-emit the selection a tap
/// resolves to, but `NonDeltaTextInputService.attach` returns at its first
/// line when the `TextEditingValue` it is handed equals the one it already
/// holds — and `TextInputConnection.show()` sits below that return. Every
/// tap in the white space under a short note resolves to the end of the
/// document, so the second such tap is swallowed; on a note with no text at
/// all the body then cannot be reached again except through the title.
///
/// Closing the connection first is what unblocks it. The editor's own tap
/// handling re-attaches a moment later, and that attach is what reaches
/// `show()`. The desktop path gets exactly this for free, from the keyboard
/// service's `canTap` interceptor — which the mobile selection service keeps
/// in a list and never consults.
///
/// **A [Listener] rather than a `GestureDetector`**, for the same reason the
/// trash notice is one: a gesture detector here would enter the arena and
/// take caret placement, selection and scrolling with it.
///
/// **On the way down, and with no slop test.** The editor acts on pointer-up
/// on Android and on pointer-down on desktop, so a hook on the way up would
/// run after the desktop attach and close the keyboard it had just raised.
/// Pointer events reach the render objects in the hit-test path before the
/// gesture arena is swept, so the way down precedes both. The cost is that a
/// drag closes the connection too: harmless while it scrolls, since nothing
/// is being typed into an idle connection, but a drag on a note too short to
/// scroll ends as a caret at the position it already had — and now raises the
/// keyboard where before it raised nothing.
///
/// **Only while the keyboard is down**, or every tap mid-typing would hide
/// and re-show it. On desktop and web that inset is always zero, so there
/// this leaves the editor in the state its own interceptor already produces.
///
/// That question goes to the [View] and not to a `MediaQuery`: a [Scaffold]
/// that resizes around the keyboard *removes* the bottom view inset from the
/// `MediaQuery` it gives its body, so a widget inside one is told the
/// keyboard is down while it is up.
class RaiseKeyboardOnTap extends StatelessWidget {
  const RaiseKeyboardOnTap({
    super.key,
    required this.enabled,
    required this.onTouchWhileClosed,
    required this.child,
  });

  /// Whether a touch is worth acting on. False leaves the child untouched
  /// rather than wrapped, so a note that refuses edits carries none of this.
  final bool enabled;

  /// Asked to bring the keyboard back. Called on every touch that lands
  /// while the keyboard is down, tap or not — see the note on the way down.
  final VoidCallback onTouchWhileClosed;

  final Widget child;

  void _onPointerDown(BuildContext context) {
    final keyboardInset = View.of(context).viewInsets.bottom;
    if (keyboardInset != 0) return;
    onTouchWhileClosed();
  }

  @override
  Widget build(BuildContext context) {
    if (!enabled) return child;
    return Listener(
      onPointerDown: (_) => _onPointerDown(context),
      child: child,
    );
  }
}
