import 'package:flutter/material.dart';

/// Gives a disabled control an answer to a tap, without giving it back its
/// job.
///
/// A disabled `IconButton` carries `onPressed: null`, and an `InkResponse`
/// passes its null callbacks straight through to its `GestureDetector`, so
/// the control registers no recognisers and the tap dies where it lands.
/// That is right for the button and wrong for the screen: a note in the trash
/// says why a tap in its body did nothing, and then stays silent for the taps
/// that were most deliberate — the user reaching for the control they want.
///
/// **A `GestureDetector` here, unlike the notice over the note's body.**
/// There is no arena to lose: the button underneath has no recognisers in it,
/// so nothing competes for the tap. `HitTestBehavior.opaque` is what makes it
/// surer than a `Listener` would be — it catches the tap over the button's
/// padding too, rather than only where a child happens to hit-test.
///
/// **Excluded from semantics on purpose.** The control is disabled and has to
/// go on saying so. This is a courtesy to a tap that already happened, not an
/// action to advertise.
class SayWhyDisabled extends StatelessWidget {
  const SayWhyDisabled({super.key, required this.onTap, required this.child});

  /// What to say when the control is tapped, or null when there is nothing to
  /// say. Null leaves the child untouched rather than wrapped, so a note that
  /// takes edits carries none of this.
  final VoidCallback? onTap;

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final say = onTap;
    if (say == null) return child;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      excludeFromSemantics: true,
      onTap: say,
      child: child,
    );
  }
}
