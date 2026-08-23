/// The questions asked before a note leaves, wherever they are asked from.
///
/// A purge is confirmed because it is the one action in this app that
/// destroys something, on every device, for good
/// (`doc/adr/0013-deletion-via-tombstone-and-purge.md`), and the question is
/// shared by the trash screen and the editor's trash mode rather than written
/// twice. The label trash asks it in the same shape
/// (`notes/presentation/labels/labels_screen.dart`).
///
/// Trashing is confirmed for a different reason: it is reversible, but only
/// here and only for as long as the account's window lasts, and the note is
/// gone from every device in the meantime. What the two have in common is
/// that the user is told what happens before it does, which is why they live
/// in one file.
///
/// All four take a count of the notes whose past goes with what is being
/// deleted, and all four say it in one sentence built in one place
/// ([_historyCost]). Zero leaves the question exactly as it was.
library;

import 'package:flutter/material.dart';

/// Whether the user confirmed moving one note to the trash.
///
/// [window] is the account's retention window rather than a literal seven
/// days, for the reason `TrashBanner` renders the same number from settings:
/// a device that has pulled a longer window has to say the longer one. It is
/// always plural — 7, 14 or 30 (`settings/domain/client_settings.dart`).
Future<bool> confirmTrashNote(
  BuildContext context, {
  required Duration window,
  required int historyDependents,
}) => _confirm(
  context,
  title: 'Delete note?',
  message:
      'This note will be moved to the trash and permanently deleted from '
      'all your devices after ${window.inDays} days.'
      '${_historyCost(historyDependents, oneNote: true)}',
  action: 'Delete',
);

/// Whether the user confirmed moving [count] notes to the trash.
///
/// A selection of one asks the singular question, word for word: what the
/// user is deleting is one note, and a sentence counting it would read as a
/// different act from the same press in the editor.
Future<bool> confirmTrashNotes(
  BuildContext context, {
  required int count,
  required Duration window,
  required int historyDependents,
}) {
  if (count == 1) {
    return confirmTrashNote(
      context,
      window: window,
      historyDependents: historyDependents,
    );
  }
  return _confirm(
    context,
    title: 'Delete $count notes?',
    message:
        'These $count notes will be moved to the trash and permanently '
        'deleted from all your devices after ${window.inDays} days.'
        '${_historyCost(historyDependents, oneNote: false)}',
    action: 'Delete',
  );
}

/// Whether the user confirmed dropping one note for good.
Future<bool> confirmDeleteForever(
  BuildContext context, {
  required int historyDependents,
}) => _confirm(
  context,
  title: 'Delete forever?',
  message:
      'This note is deleted from every device, with its history. This '
      'cannot be undone.'
      '${_historyCost(historyDependents, oneNote: true)}',
  action: 'Delete forever',
);

/// Whether the user confirmed dropping everything in the trash.
///
/// [count] is named because "empty trash" says nothing about how much is in
/// it, and the number is the difference between a tidy-up and a mistake.
Future<bool> confirmEmptyTrash(
  BuildContext context, {
  required int count,
  required int historyDependents,
}) {
  final notes = count == 1 ? 'note' : 'notes';
  return _confirm(
    context,
    title: 'Empty trash?',
    message:
        '$count $notes will be deleted from every device, with their '
        'history. This cannot be undone.'
        '${_historyCost(historyDependents, oneNote: count == 1)}',
    action: 'Empty trash',
  );
}

/// What the delete takes from the copies that forked off what is going, or
/// the empty string when nothing forked off it.
///
/// A conflict copy's history starts at the fork; everything before it lives
/// once, under the record the copy came from
/// (`doc/adr/0027-fork-detection-and-resolution.md` §4). Deleting that record
/// destroys those versions, and until this paragraph existed the app said
/// nothing about it.
///
/// **One builder for all four questions**, so the sentence cannot drift into
/// four versions of itself, and it is *appended* -- a note nothing forked off
/// asks exactly the question it always asked, word for word. It says what the
/// user loses in their terms rather than naming a pointer, and the count is a
/// numeral, the way this file already counts notes.
///
/// [oneNote] is about what is being deleted, [dependents] about what loses by
/// it. The two are independent: one note can hold the past of several, and
/// several can hold the past of one.
String _historyCost(int dependents, {required bool oneNote}) {
  if (dependents < 1) return '';
  final holder = oneNote ? 'This note holds' : 'These notes hold';
  final source = oneNote ? 'it' : 'them';
  final forked = dependents == 1
      ? '1 other note that was'
      : '$dependents other notes that were';
  final keep = dependents == 1
      ? 'The note keeps its text; its history will start where it was '
            'split off.'
      : 'The $dependents notes keep their text; their history will start '
            'where they were split off.';
  return '\n\n$holder the earlier versions of $forked split off $source. '
      'Deleting $source deletes those versions too. $keep';
}

/// Dismissed without choosing reads as "no", which is what makes tapping
/// outside the dialog safe.
///
/// **Scrollable, because an `AlertDialog` does not scroll its content by
/// default** -- it gives it whatever height is left and the text is simply
/// cut off, with no overflow reported and nothing to drag. The longest of
/// these questions is a paragraph long on a small screen, and longer again at
/// a large text scale, so what would be lost is the half that says what the
/// delete costs.
Future<bool> _confirm(
  BuildContext context, {
  required String title,
  required String message,
  required String action,
}) async {
  final choice = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      scrollable: true,
      title: Text(title),
      content: Text(message),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(false),
          child: const Text('Cancel'),
        ),
        TextButton(
          onPressed: () => Navigator.of(context).pop(true),
          child: Text(action),
        ),
      ],
    ),
  );
  return choice ?? false;
}
