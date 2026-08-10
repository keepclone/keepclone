/// What one flush attempt did.
///
/// Named for a single attempt rather than a level-triggered "sync state"
/// on purpose: what an indicator should display cannot be designed until
/// `F001` says what it needs, and an attempt's result is the fact that is
/// true regardless.
sealed class SyncOutcome {
  const SyncOutcome();
}

/// The queue drained and everything remote was applied.
final class SyncCompleted extends SyncOutcome {
  const SyncCompleted();
}

/// The server could not be reached.
///
/// An expected state in an offline-first app, not an error: the queue rows
/// stay unsynced and go out on a later tick. Reported quietly.
final class SyncUnreachable extends SyncOutcome {
  const SyncUnreachable();
}

/// The server refused this device's **token**.
///
/// Retrying cannot fix it. Acting on it is not sync's job either: the
/// session ends at the API boundary (`auth/auth_module.dart`), and the
/// scheduler stops because the session went null. This outcome exists so a
/// user who asked for a sync is told why nothing happened.
///
/// Named for the session because two unrelated refusals are due in this
/// same classifier, and neither is this one: a row the server will never
/// accept is held
/// (`doc/adr/0028-outbox-gate.md`), and a client below the API floor is
/// stopped (`doc/adr/0029-api-version-negotiation.md`).
final class SyncSessionRejected extends SyncOutcome {
  const SyncSessionRejected();
}

/// Nothing ran, because a precondition did not hold.
final class SyncSkipped extends SyncOutcome {
  const SyncSkipped(this.reason);

  final SyncSkipReason reason;
}

/// Which precondition a skipped attempt failed.
enum SyncSkipReason {
  /// No session, or no keyring.
  suspended,

  /// A flush was already in flight. Skipped rather than queued: the work is
  /// idempotent and the next tick is five seconds away.
  alreadyRunning,

  /// The scheduler has been torn down.
  disposed,

  /// The app was leaving and the flush did not finish in the window it was
  /// given (`SyncModule.deliverOnTheWayOut`).
  ///
  /// A skip rather than a failure, and deliberately: the flush was started
  /// and may well still be running — the caller merely stopped waiting for
  /// it. Nothing is lost either way, because a row is forgotten only once
  /// the server has acknowledged it
  /// (`doc/adr/0021-foreground-sync-and-best-effort-delivery.md`).
  timedOut,
}

/// The flush threw something that is neither offline nor a rejection.
///
/// A `SyncCodecException` from encode, a `StateError` from deriving a
/// record id with no keyring, anything out of the trash purge loop. These
/// used to reach nobody: the widget that owned the timer caught only
/// `ApiException`, so everything else became an unhandled async error with
/// no handler and no log, every five seconds.
final class SyncFailed extends SyncOutcome {
  const SyncFailed(this.error, this.stackTrace);

  final Object error;
  final StackTrace stackTrace;
}
