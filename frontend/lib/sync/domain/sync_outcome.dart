/// What one flush attempt did.
///
/// Named for a single attempt rather than a level-triggered "sync state" on
/// purpose: an attempt's result is the fact that is true regardless of what
/// is made of it. The level-triggered view is `SyncStatus`, which
/// `SyncStatusTracker` keeps by folding these into what the database
/// already says.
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
/// Named for the session because two unrelated refusals share this
/// classifier and neither is this one: content the server will never accept
/// is [SyncRejected], and a client below the API floor is
/// [SyncUpdateRequired].
final class SyncSessionRejected extends SyncOutcome {
  const SyncSessionRejected();
}

/// The server refused content it will never accept, and the rows it named
/// are held (`doc/adr/0028-outbox-gate.md`).
///
/// Apart from [SyncFailed] because it is neither a defect in this app nor
/// something a later tick can fix: retrying the same bytes is what wedged
/// the outbox before the gate existed. The user's work is not lost — a
/// snapshot is assembled from the domain tables, so the next edit of the
/// record supersedes the held row — but the edit *is* undelivered until
/// then, and the shell has to be able to say so rather than look synced.
///
/// Reported for a refusal of the whole request. A server that answers per
/// record refuses inside a 200, so the ordinary partial rejection is a
/// completed flush with rows held, which the held depth describes.
final class SyncRejected extends SyncOutcome {
  const SyncRejected();
}

/// This client is below the server's API floor and has to be updated
/// (`doc/adr/0029-api-version-negotiation.md` §4).
///
/// Not a failure to classify and not a row to blame: local editing carries
/// on, and the queue drains after the upgrade.
///
/// Reported once. Publishing it stops the loop, so every attempt after it
/// is a [SyncSkipped] naming [SyncSkipReason.updateRequired] instead — what
/// stays true while the build is too old is
/// `SyncModule.updateRequired`, not a repetition of this.
final class SyncUpdateRequired extends SyncOutcome {
  const SyncUpdateRequired();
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

  /// This build is below the server's API floor, so the loop has stopped
  /// (`doc/adr/0029-api-version-negotiation.md` §4).
  ///
  /// A precondition rather than a repeated failure: the answer cannot change
  /// while this build is running, so asking again would provoke the same 426
  /// and tell the user nothing they were not already told.
  updateRequired,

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
