import 'package:flutter/foundation.dart';

import '../../core/core_bindings.dart';
import '../../core/core_client.dart';

/// What a batch did: the notes the core applied it to, and the ones it
/// refused, each with the reason it gave.
///
/// Composed here from one reply per command, because the core has no
/// command over a set of notes and no reply reporting a partial outcome
/// (`mobile/doc/architecture/notes-list.md`, "A batch is one command per
/// note"). Nothing in it is guessed: a note is in exactly one of the two.
@immutable
class BatchOutcome {
  const BatchOutcome({required this.applied, required this.refused});

  /// In the order the notes were sent.
  final List<String> applied;

  final Map<String, Failure> refused;

  bool get isClean => refused.isEmpty;
}

/// Sends [act] once per note in [noteIds], in order, and says what each
/// answered.
///
/// **Every note is attempted, whatever the one before it answered.** A
/// refusal is one note's outcome and not the batch's: stopping early
/// would leave the person guessing which of the rest were touched. What
/// is not a refusal — a core that answers nothing at all — is thrown,
/// because no further note could be answered either.
///
/// It does not pause the view. The caller does, around the whole run,
/// which is what turns one reprojection per note into one redraw.
Future<BatchOutcome> actOnEach(
  Iterable<String> noteIds,
  Future<void> Function(String noteId) act,
) async {
  final applied = <String>[];
  final refused = <String, Failure>{};
  for (final noteId in noteIds) {
    try {
      await act(noteId);
      applied.add(noteId);
    } on CoreRefused catch (refusal) {
      refused[noteId] = refusal.failure;
    }
  }
  return BatchOutcome(
    applied: List.unmodifiable(applied),
    refused: Map.unmodifiable(refused),
  );
}
