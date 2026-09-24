import 'package:flutter/material.dart';

import '../../core/core_bindings.dart';
import '../sync_presence.dart';
import '../sync_words.dart';
import 'row_card.dart';

/// The cards under [picturesWaitingHeading]: the notes holding a picture
/// this device has not uploaded yet, each with the way to it — what the
/// summary's "waiting to go out" leaves to this section while no row is
/// queued. The screen draws the heading, and draws neither while the
/// list is empty.
///
/// **Its own section, not a part of what is set aside.** A picture on
/// its way moves without the person, as a queued row does; set-aside is
/// what does not. Put there, it would make "nothing is set aside" read
/// wrong beside it.
///
/// **The notes come from the status on every build** and are never kept
/// here: an upload, or a picture deleted in the editor, takes its note
/// off the next status, and a copy held here would outlive it.
///
/// **No number.** The core names the notes and does not count the
/// pictures (ADR-0032 r2026-09-16), and a card says what the tile says.
/// A trashed note is listed too, since its picture still goes up; its
/// editor opens read-only, as the trash does.
class PicturesOwedSection extends StatelessWidget {
  const PicturesOwedSection({
    required this.noteIds,
    required this.accountState,
    required this.presence,
    super.key,
  });

  final List<String> noteIds;

  /// Whether a card says the wait is for room.
  final AccountState accountState;

  /// Handed on to the editor "Open note" pushes.
  final SyncPresence presence;

  @override
  Widget build(BuildContext context) => SliverList.builder(
    itemCount: noteIds.length,
    itemBuilder: (context, index) => RowCard(
      title: recordTitleFor(RecordKind.note, noteIds[index]),
      sentence: pictureOwedSentenceFor(accountState),
      action: OpenNoteButton(noteId: noteIds[index], presence: presence),
    ),
  );
}
