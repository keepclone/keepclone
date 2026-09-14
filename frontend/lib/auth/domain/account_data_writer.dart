/// Something on this device that writes the signed-in account's data, and
/// can be told to stop before signing out empties the database.
///
/// Declared here and implemented elsewhere, because signing out is auth's
/// and the writers are not: `app.dart` registers them with
/// `AuthService.addAccountDataWriter`, so auth reaches none of the features
/// that write. **Registration order is the order they settle and stop in.**
///
/// It exists because the clear is a moment and a writer is not. A flush
/// applying a pulled page, a closed editor sealing a picture, a snapshot
/// whose debounce fires: any of them still running when the database is
/// emptied writes the account back into it, where the next account to
/// enrol finds it (`frontend/doc/architecture/auth.md`).
abstract interface class AccountDataWriter {
  /// Completes once what this writer has under way has become durable,
  /// without stopping anything.
  ///
  /// What a count of undelivered work reads after, so that the count
  /// includes it. Throws when that work could not be written.
  Future<void> settle();

  /// Completes once this writer will write no account data before
  /// [resume] is called.
  ///
  /// Whatever it has buffered and not written is dropped: the caller
  /// settled it first, and is about to delete what it wrote.
  Future<void> stop();

  /// Undoes a [stop] the sign-out could not finish, so a device that stays
  /// signed in goes on writing.
  ///
  /// A resume that throws is logged by `AuthService`, and the other writers
  /// are resumed regardless.
  ///
  /// What a writer does once the session has changed is its own business:
  /// a sign-out that did finish never calls this.
  Future<void> resume();
}
