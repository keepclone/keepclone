import 'note_fork_edge.dart';

/// Which live notes each note holds the past of, keyed by the note holding
/// it.
///
/// A conflict copy's own history starts at the fork. Everything before it
/// belongs to both notes and is stored once, under the original's record id,
/// where the copy reaches it by following `forked_from`
/// (`doc/adr/0027-fork-detection-and-resolution.md` §4). So deleting that
/// original destroys versions nothing else holds, and this map is the answer
/// to "what would this delete take with it", read at the note being deleted.
///
/// **Traversing and counting are two rules, and conflating them gets one of
/// them wrong.** The walk goes through every edge, trashed or not: in
/// `B -> A -> O` a trashed `A` still links `B` to `O`, and dropping trashed
/// rows from the input would lose that chain. Only a *live* note is counted
/// as a dependent: a trashed one is already on its way out, and warning
/// about what it would lose would fire for a note the user has finished with
/// (`frontend/doc/architecture/conflict-review.md`).
///
/// An ancestor this device does not hold ends the walk and is recorded
/// nowhere. A `deleted_elsewhere` copy names a record that was purged, so
/// there is no note here whose deletion could cost anything.
///
/// A cycle terminates rather than hangs. `forked_from` is written once when a
/// copy is minted and never rewritten, so one should not arise; a `visited`
/// set is cheaper than trusting that.
Map<String, Set<String>> liveDependentsByAncestor(
  Iterable<NoteForkEdge> edges,
) {
  final byId = {for (final edge in edges) edge.id: edge};
  final dependents = <String, Set<String>>{};
  for (final edge in edges) {
    if (edge.trashed) continue;
    final visited = <String>{edge.id};
    var ancestorId = edge.forkedFromRecordId;
    while (ancestorId != null && visited.add(ancestorId)) {
      final ancestor = byId[ancestorId];
      if (ancestor == null) break;
      dependents.putIfAbsent(ancestorId, () => <String>{}).add(edge.id);
      ancestorId = ancestor.forkedFromRecordId;
    }
  }
  return dependents;
}
