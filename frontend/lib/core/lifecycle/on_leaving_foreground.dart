import 'dart:async';
import 'dart:ui' show AppExitResponse;

import 'package:flutter/widgets.dart';

/// Calls [onLeaving] when the app stops being visible, and again when the
/// platform asks it to exit.
///
/// The moment matters because it is the last one the app is told about: a
/// backgrounded process is killed whenever the system wants the memory, with
/// no further callback. Anything that must be durable has to become durable
/// here (`doc/adr/0021-foreground-sync-and-best-effort-delivery.md`).
///
/// It exists as a widget so that `app.dart` can wire a feature to the
/// lifecycle in one line rather than growing a `WidgetsBindingObserver` of
/// its own (`doc/adr/0022-features-are-modules.md`).
///
/// ## Why `hidden` and not `paused`
///
/// `AppLifecycleState.paused` is **only ever entered on iOS and Android**,
/// and `detached` only on iOS, Android and web, so an observer built on
/// either is silently dead on desktop. `hidden` is the one state every
/// platform reaches — an app about to be paused on mobile, a minimized
/// window on desktop, a hidden tab on the web — and Flutter synthesizes it
/// on the way to `paused` and `detached` precisely so that a cross-platform
/// handler can be written once. Listening to it alone is therefore both
/// wider and simpler than listening to the mobile-only states.
///
/// Desktop closes a window without ever going through `hidden`, so
/// [didRequestAppExit] covers that separately. It is the one exit this app
/// can actually *wait* for, and it does.
///
/// ## What a caller must tolerate
///
/// On the visibility path [onLeaving] is started, not awaited: the platform
/// is on its way out and nothing here may delay it. It can also run more
/// than once for a single exit — hidden, then an exit request — so every
/// caller must be safe to call again, which is what "flush what is
/// outstanding" already is.
///
/// None of this is a guarantee. A process killed outright reports nothing at
/// all, and the web may report nothing on a closing tab; what makes an edit
/// safe there is that it was written down before the app ever left, not this
/// callback.
class OnLeavingForeground extends StatefulWidget {
  const OnLeavingForeground({
    super.key,
    required this.onLeaving,
    required this.child,
  });

  final Future<void> Function() onLeaving;
  final Widget child;

  @override
  State<OnLeavingForeground> createState() => _OnLeavingForegroundState();
}

class _OnLeavingForegroundState extends State<OnLeavingForeground>
    with WidgetsBindingObserver {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    switch (state) {
      case AppLifecycleState.hidden:
        unawaited(widget.onLeaving());
      case AppLifecycleState.resumed:
      case AppLifecycleState.inactive:
      case AppLifecycleState.paused:
      case AppLifecycleState.detached:
        break;
    }
  }

  /// The desktop close button, which is the one exit that waits.
  ///
  /// A window closing does not pass through [AppLifecycleState.hidden], and
  /// the platform is asking rather than telling — so this is the single
  /// place the app can finish writing before it goes. It never answers
  /// [AppExitResponse.cancel]: refusing to close would turn a lost edit into
  /// a window that will not shut.
  @override
  Future<AppExitResponse> didRequestAppExit() async {
    await widget.onLeaving();
    return AppExitResponse.exit;
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
