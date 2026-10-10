import 'package:flutter/material.dart';

import '../../core/core_bindings.dart';
import '../sync_presence.dart';
import '../sync_words.dart';
import 'row_card.dart';

/// The cards under [picturesMissingHeading]: the notes holding a picture
/// that can still arrive and is not on this device yet, each with the
/// way to it — where the grey box the summary speaks of is. The screen
/// draws the heading, and draws neither while the list is empty.
///
/// **Notes, never pictures** (ADR-0032's 2026-10-06 revision): a person
/// looks for a note, and the tile in it is where one picture is tried
/// again. A picture that can never arrive names no note: the core leaves
/// it out, and its tile says it.
///
/// **A note whose picture the server did not hold when this device last
/// asked says so** (RFC008), with the way out: the device that added it
/// may be gone, and then deleting the picture in the note is the only
/// one. The note stays listed, since the same answer comes for a picture
/// still on its way, and the card says only what this device was told:
/// the picture may have reached the server since. Opening the note asks
/// again before its Delete is offered.
///
/// **The notes come from the status on every build**, as the owed
/// section's do: a picture that lands takes its note off the next status
/// once it was the note's last missing one.
///
/// A trashed note is listed too, since its picture still comes down; its
/// editor opens read-only, as the trash does. So a trashed note whose
/// picture the server does not hold names the trash's way out: restore
/// the note and delete the picture, or delete the note forever.
class PicturesMissingSection extends StatelessWidget {
  PicturesMissingSection({
    required this.noteIds,
    required List<String> notStored,
    required List<String> trashed,
    required this.presence,
    super.key,
  }) : notStored = notStored.toSet(),
       trashed = trashed.toSet();

  final List<String> noteIds;

  /// Those of [noteIds] naming a picture the server answered it does not
  /// hold, from `Status.notesWithPicturesNotStored`.
  final Set<String> notStored;

  /// Those of [notStored] in the trash, from
  /// `Status.trashedNotesWithPicturesNotStored`.
  final Set<String> trashed;

  /// Handed on to the editor "Open note" pushes.
  final SyncPresence presence;

  @override
  Widget build(BuildContext context) => SliverList.builder(
    itemCount: noteIds.length,
    itemBuilder: (context, index) => RowCard(
      title: recordTitleFor(RecordKind.note, noteIds[index]),
      sentence: pictureMissingSentenceFor(
        noteIds[index],
        notStored: notStored,
        trashed: trashed,
      ),
      action: OpenNoteButton(noteId: noteIds[index], presence: presence),
    ),
  );
}
