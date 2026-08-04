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

/// The server refused this device's token (401).
///
/// Retrying cannot fix it, so it is published for whoever owns the session
/// to act on rather than handled here.
final class SyncRejected extends SyncOutcome {
  const SyncRejected();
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
