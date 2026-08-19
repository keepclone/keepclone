/// What sync is doing right now
/// (`doc/adr/0032-what-the-app-says-about-sync.md` §1).
///
/// One of the two axes the shell reports, and the one the engine publishes:
/// `SyncEngine` is the only thing that knows which half of a flush it is in,
/// and it says so through a callback rather than through `SyncOutcome`,
/// which is what an attempt *did* and is terminal by construction.
///
/// It is a file of its own so the engine can report a phase without
/// importing the whole status it ends up on.
///
/// **A phase is published only when it has work.** An attempt that pulls
/// nothing and pushes nothing reports nothing, because the five-second loop
/// would otherwise strobe the icon for a second in every five, forever.
enum SyncActivity {
  /// Nothing is in flight, or the attempt that is running found no work.
  idle,

  /// A pull has delivered records this device did not write.
  downloading,

  /// A non-empty batch is on its way to the server.
  uploading,
}
