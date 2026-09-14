/// The local database's binding to exactly one account.
///
/// Signing out is not what keeps one account's notes away from the next: a
/// crash, a reinstall over old data or a restored backup all leave a database
/// behind that sign-out never got to touch. So enrolment checks this binding
/// and wipes when it does not name the account enrolling — including when it
/// names none — which holds regardless of how the app last exited.
///
/// **Every path that leaves the device signed in writes it**: enrolment,
/// restoring a session over an unbound database, and a sign-out that failed
/// after the clear removed it. That is what makes an unbound database mean
/// "nobody's", and a wipe of one safe (`AuthService`).
abstract class LocalAccountData {
  /// The account this database holds data for, or null when it is empty.
  Future<String?> accountId();

  /// Records that the local data belongs to [accountId].
  Future<void> bindTo(String accountId);

  /// Removes every note, label, setting and queued change on this device.
  ///
  /// The device id survives; everything the account owns does not.
  Future<void> clear();

  /// Whether this device holds changes the account has not received.
  ///
  /// Both halves count: records queued for delivery, and records whose
  /// snapshot is still owed and would be assembled from the local tables.
  /// The second is the more fragile of the two, because rewriting those
  /// tables changes what the snapshot will say.
  Future<bool> hasUndeliveredChanges();

  /// Forgets how far this device has pulled, so the next sync re-reads the
  /// account's log from the start.
  ///
  /// Nothing else is touched: the notes stay, and re-applying the log over
  /// them is idempotent.
  Future<void> forgetPullPosition();

  /// Records that this device rejoined the account still owing it work, so
  /// the next sync reconciles that work against a fresh read of the log
  /// (`doc/adr/0013-deletion-via-tombstone-and-purge.md`).
  ///
  /// Durable rather than a flag on the sync stack, because the re-read it
  /// belongs to can be interrupted and finished by a later flush — or by a
  /// later launch.
  Future<void> markRejoinReconciliation();
}
