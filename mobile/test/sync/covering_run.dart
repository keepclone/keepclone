/// A host's run, as a sync surface's test hands it: it runs the route
/// it is given and says whether that route is still up.
///
/// What a surface owes its host is that its push happens inside the run
/// and that the run lasts until the route is left; this is what shows
/// both.
final class CoveringRun {
  /// How many routes were handed over.
  var runs = 0;

  /// A route handed over has not been left yet.
  var covering = false;

  Future<void> call(Future<void> Function() route) async {
    runs++;
    covering = true;
    try {
      await route();
    } finally {
      covering = false;
    }
  }
}

/// A host with nothing to pause: the route, and nothing around it.
Future<void> justRun(Future<void> Function() route) => route();
