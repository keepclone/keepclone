import 'dart:async';

import 'package:flutter/material.dart';

import '../core/core_bindings.dart';
import '../core/core_client.dart';
import '../core/core_sync.dart';
import 'sync_clock.dart';
import 'sync_presence.dart';

/// Sync, while the account is open: the timer, the lifecycle feed, and
/// the one [SyncPresence] every surface under it reads.
///
/// **It is wrapped around the whole open phase and nothing smaller.** It
/// has to keep running while the editor or the account screen is pushed
/// over the list, and it has to stop when the phase leaves `open` — both
/// are true of the root of that phase and of nothing under it.
///
/// **It reads the status and the notices on mount.** `Command.Start`
/// re-announces both, and that replay is over before any surface of the
/// open phase exists; the stream is a refresh signal from then on
/// (`mobile/doc/architecture/sync.md`).
///
/// **Nothing is sent once the phase leaves `open`.** Disposing cancels
/// the timer and sends no lifecycle event: the account is closed, and
/// the command would be refused.
class SyncRunning extends StatefulWidget {
  const SyncRunning({
    required this.core,
    required this.child,
    this.now,
    this.armTimer,
    super.key,
  });

  final CoreClient core;
  final Widget child;

  /// Injected so a test moves time rather than waiting for it. The real
  /// app takes the platform's clock and timer.
  final DateTime Function()? now;
  final ArmTimer? armTimer;

  @override
  State<SyncRunning> createState() => _SyncRunningState();
}

class _SyncRunningState extends State<SyncRunning> with WidgetsBindingObserver {
  late final SyncPresence _presence = SyncPresence(
    core: widget.core,
    // Late, so the two can name each other: the clock reports through
    // the presence, and a pass a surface asks for goes through the
    // clock's one guard.
    syncNow: () => _clock.syncNow(),
  );
  late final SyncClock _clock = SyncClock(
    core: widget.core,
    afterWorking: _presence.readStatus,
    now: widget.now,
    armTimer: widget.armTimer,
  );

  StreamSubscription<CoreEvent>? _events;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _events = widget.core.events.listen(_followed);
    unawaited(_start());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    unawaited(_events?.cancel());
    _clock.dispose();
    _presence.dispose();
    super.dispose();
  }

  Future<void> _start() async {
    await _presence.read();
    await _clock.reArm();
  }

  /// `StatusChanged` carries no payload and means "what you would read
  /// back has moved" — the status *and* the schedule. So both are asked
  /// again, and no pass is sent for it.
  void _followed(CoreEvent event) {
    switch (event) {
      case CoreEvent_StatusChanged():
        unawaited(_presence.readStatus());
        unawaited(_clock.reArm());
      case CoreEvent_NoticeRaised():
        unawaited(_presence.readNotices());
      default:
        break;
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final event = lifecycleEventFor(state);
    if (event == null) return;
    unawaited(_moved(event));
  }

  /// What each of the three events costs the clock.
  ///
  /// `Foreground` makes a pass due at once, so one is asked for and the
  /// schedule read again. `Background` stops the schedule — the core
  /// seals and sends on the way, and there is no background sync
  /// (ADR-0021). `GoingAway` seals and sends and leaves the schedule
  /// alone, and nothing follows it.
  ///
  /// The pass is the clock's [SyncClock.passNow] and not a `syncPass()`
  /// of its own: the clock keeps one command of its own out at a time,
  /// and a pass already in flight when the app comes back is the one the
  /// core coalesces this into. It is `SyncPass` and not *Sync now*'s
  /// `SyncNow`: coming back is not a person asking, so a full account's
  /// storage is read on the minute's floor. The clock also re-reads the
  /// status and re-arms when it lands, so nothing follows it here.
  ///
  /// The account can close while the core is being told — a sign-out
  /// takes the phase off `open` and this with it. Nothing is needed here
  /// for that: the clock is disposed on the way out and a disposed clock
  /// runs no pass.
  Future<void> _moved(LifecycleEvent event) async {
    if (event != LifecycleEvent.foreground) _clock.cancel();
    try {
      await widget.core.lifecycle(event);
    } on Object {
      // The core refusing to be told where the app is changes nothing
      // the shell can act on, and the process may already be leaving.
      return;
    }
    if (event != LifecycleEvent.foreground) return;
    try {
      await _clock.passNow();
    } on Object {
      // Offline is expected. The status says so.
    }
  }

  @override
  Widget build(BuildContext context) {
    return SyncPresenceScope(notifier: _presence, child: widget.child);
  }
}

/// How a surface under [SyncRunning] reaches the presence.
///
/// An `InheritedNotifier` rather than a package: the two surfaces the
/// notes list hosts stay `const`, the list's own constructor does not
/// grow a parameter, and nothing is added to `pubspec.yaml` to do what
/// the framework already does.
class SyncPresenceScope extends InheritedNotifier<SyncPresence> {
  const SyncPresenceScope({
    required SyncPresence super.notifier,
    required super.child,
    super.key,
  });

  /// The presence, or null where sync is not running.
  ///
  /// Null is a real answer and not a defect: the notes list is a screen
  /// on its own and is tested as one, with no account open under it.
  ///
  /// It does mean nothing below here can notice the wrap is missing —
  /// both ports would simply draw nothing. What holds it in place is the
  /// composition root's own test, `test/phase_route_test.dart`'s *the
  /// open phase syncs on its own, with nothing tapped*, which fails if
  /// walking the real route to `Phase.open` sends no pass.
  static SyncPresence? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<SyncPresenceScope>()?.notifier;
}
