import '../../core/network/api_client.dart';

/// What went wrong with a flush, as a fact about the failure rather than as
/// something to display (`doc/adr/0028-outbox-gate.md` §3).
///
/// Two callers need the same answer and would otherwise derive it twice:
/// `SyncEngine` asks whether a refusal is permanent, because that decides
/// whether rows are held or left queued, and `SyncScheduler` asks so it can
/// say which kind of failure this was. Two classifiers would eventually
/// disagree, and the disagreement would be an outbox that replays a batch
/// the user was told was refused.
enum SyncFailure {
  /// The server refused this device's token; the session is over.
  sessionRejected,

  /// The server could not be reached at all — the expected state in an
  /// offline-first app rather than an error.
  unreachable,

  /// The server was reached and could not answer *now*: it is overloaded,
  /// rate-limiting, or broken. The rows stay queued for the next tick.
  temporary,

  /// The server refused this content and will refuse it again. Retrying the
  /// same bytes is what wedges an outbox, so the rows are held instead.
  permanent,

  /// This client is below the server's API floor and must be updated
  /// (`doc/adr/0029-api-version-negotiation.md` §4). Neither temporary nor
  /// permanent: it blames no row, and the queue drains after the upgrade.
  updateRequired,

  /// Anything else, which is a defect in this app rather than an answer from
  /// the server.
  defect,
}

/// The status a server sends a client below its API floor
/// (`doc/adr/0029-api-version-negotiation.md`).
const int upgradeRequiredStatus = 426;

/// The 4xx statuses that mean *this content* will never be accepted.
///
/// Listed rather than taken as "any 4xx", because the rest of that class
/// says something else entirely: a 401 is a session, a 404 is the wrong
/// address, a 429 is "not now". Holding a row over one of those would
/// convert a passing fault into an undelivered edit.
const Set<int> _permanentStatuses = {400, 409, 413, 422};

/// Which kind of failure [error] is.
///
/// Every branch tests a type or a status the *server* chose, never a
/// message. `ApiClient` turns every transport failure into an
/// [ApiException] with no status code, so a missing code is exactly "could
/// not reach the server" and needs no exception type of its own.
SyncFailure classifySyncFailure(Object error) {
  if (error is SessionRejected) return SyncFailure.sessionRejected;
  if (error is! ApiException) return SyncFailure.defect;

  final status = error.statusCode;
  return switch (status) {
    null => SyncFailure.unreachable,
    upgradeRequiredStatus => SyncFailure.updateRequired,
    429 => SyncFailure.temporary,
    _ when status >= 500 => SyncFailure.temporary,
    _ when _permanentStatuses.contains(status) => SyncFailure.permanent,
    _ => SyncFailure.defect,
  };
}
