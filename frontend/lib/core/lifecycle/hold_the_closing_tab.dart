import 'package:flutter/widgets.dart';

import 'hold_the_closing_tab_native.dart'
    if (dart.library.js_interop) 'hold_the_closing_tab_web.dart';

/// Asks [whileUndelivered] and answers the browser, and hands back what
/// takes the hold off again.
///
/// The native half installs nothing and returns a remover that does
/// nothing; the web half is the one that registers a listener. Which one
/// answers is decided by `dart.library.js_interop`, which is the browser
/// and nothing else.
typedef InstallBeforeUnload = void Function() Function(bool Function());

/// Holds a closing browser tab while this device still owes the server
/// something, so the last edit does not wait for the next visit.
///
/// [whileUndelivered] is asked at the instant the tab tries to go, and at
/// no other time. A `ValueListenable` would rebuild the tree on every
/// status tick for a value nothing draws, and a captured `bool` would be
/// the answer to an older question. It must not do I/O: `beforeunload` is
/// synchronous, so nothing started inside it ever finishes
/// (`doc/adr/0037-web-is-a-supported-target.md` r5).
///
/// On the web it puts the browser's own confirmation up, in wording fixed
/// since about 2016 that takes no message from us. It asks only once the
/// page has sticky activation, and a mobile browser may skip it altogether
/// (`frontend/doc/architecture/outbox.md`). Every other build renders its
/// child and asks nothing: a device's exit is `OnLeavingForeground`'s,
/// which waits for a flush instead of blocking a close (ADR-0021).
///
/// **It is not a third case inside `OnLeavingForeground`.** Flutter's web
/// engine maps only `focus`, `blur` and `visibilitychange` onto lifecycle
/// states and never fires `didRequestAppExit` on the web, so there is no
/// callback there to answer from — the event has to be listened for
/// directly.
///
/// A widget rather than an `install(...)` the root calls, for the reason
/// `OnLeavingForeground` beside it already gives: it has a lifetime, and
/// `app.dart` wires it in one line.
class HoldTheClosingTab extends StatefulWidget {
  const HoldTheClosingTab({
    super.key,
    required this.whileUndelivered,
    required this.child,
    this.install = installBeforeUnload,
  });

  final bool Function() whileUndelivered;
  final Widget child;

  /// How the hold is put on, defaulting to whichever half this build
  /// compiled. A test supplies its own: the halves differ by platform, and
  /// what belongs to this widget is that it installs on the way in and
  /// removes on the way out.
  final InstallBeforeUnload install;

  @override
  State<HoldTheClosingTab> createState() => _HoldTheClosingTabState();
}

class _HoldTheClosingTabState extends State<HoldTheClosingTab> {
  late final void Function() _remove;

  @override
  void initState() {
    super.initState();
    _remove = widget.install(widget.whileUndelivered);
  }

  @override
  void dispose() {
    _remove();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
