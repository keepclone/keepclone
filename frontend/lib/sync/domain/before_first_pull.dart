/// Fetches the named records and applies them, as an ordinary intake would.
typedef FetchRecords = Future<void> Function(List<String> recordIds);

/// The step a device takes before its first cursor scan.
///
/// **Sync owns the *when*; the account owns the *what*.** This is the only
/// layer that knows there is connectivity, so it is the only one that can say
/// "now, and again next time if this fails". Which records matter and in what
/// order they can even be reached is not sync's to know — that sequence lives
/// in `AccountBootstrap`, at the composition layer, where it is one file read
/// top to bottom (`doc/adr/0018-records-on-the-wire.md`).
///
/// [FetchRecords] is handed in rather than held, which is what bounds this:
/// the whole capability an implementation has is visible in the signature.
abstract class BeforeFirstPull {
  /// Runs the sequence. Called once per session, and again on the next flush
  /// if it throws — a device that starts offline is exactly the device the
  /// prioritised fetch exists for.
  Future<void> run(FetchRecords fetch);
}
