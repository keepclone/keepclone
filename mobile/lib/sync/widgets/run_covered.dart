/// Runs [route] — a push over the host, answering when that route is
/// left — the way the host runs a route over itself.
///
/// The host supplies it, because what a route on top costs is the
/// host's to decide: the notes list pauses its view around it, so a
/// list nobody can see is neither read nor redrawn until it is in sight
/// again. A sync surface only hands its push over and answers nothing:
/// a route that could not be opened is the host's to say, in its words.
typedef RunCovered = Future<void> Function(Future<void> Function() route);
