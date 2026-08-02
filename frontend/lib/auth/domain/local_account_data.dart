/// The local database's binding to exactly one account.
///
/// Signing out is not what keeps one account's notes away from the next: a
/// crash, a reinstall over old data or a restored backup all leave a database
/// behind that sign-out never got to touch. So enrolment checks this binding
/// and wipes when it does not match, which holds regardless of how the app
/// last exited.
abstract class LocalAccountData {
  /// The account this database holds data for, or null when it is empty.
  Future<String?> accountId();

  /// Records that the local data belongs to [accountId].
  Future<void> bindTo(String accountId);

  /// Removes every note, label, setting and queued change on this device.
  ///
  /// The device id survives; everything the account owns does not.
  Future<void> clear();
}
