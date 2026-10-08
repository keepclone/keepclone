import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:keepclone/core/core_bindings.dart'
    show Failure, Failure_AccountNotOpen, Failure_NoAccount, Failure_SignedOut;
import 'package:logging/logging.dart';

final _logger = Logger('sayTypingCouldNotBePlaced');

/// Answers a tap on a control that is greyed out.
///
/// A disabled `IconButton` swallows the pointer and says nothing, so a
/// person tapping it learns only that nothing happened. This sits over
/// the control and gives the reason.
///
/// It is excluded from semantics: the control underneath already
/// carries its name and its disabled state, and a second node over it
/// would be read twice.
class SayWhyDisabled extends StatelessWidget {
  const SayWhyDisabled({
    required this.when,
    required this.say,
    required this.child,
    super.key,
  });

  /// Whether to answer at all. False leaves the child untouched, so a
  /// control disabled for a reason nobody needs stated stays silent.
  final bool when;
  final VoidCallback say;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (!when) {
      return child;
    }
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      excludeFromSemantics: true,
      onTap: say,
      child: IgnorePointer(child: child),
    );
  }
}

/// What a trashed note answers a tap with, and the way out of it.
void sayItCannotBeEdited(
  BuildContext context, {
  required VoidCallback restore,
}) {
  ScaffoldMessenger.of(context)
    ..removeCurrentSnackBar()
    ..showSnackBar(
      SnackBar(
        content: const Text('Notes in Trash cannot be edited.'),
        action: SnackBarAction(label: 'Restore', onPressed: restore),
      ),
    );
}

/// What an open note says once, when a trash made elsewhere reaches
/// it, and the way back out.
void sayItWasMovedToTrash(
  BuildContext context, {
  required VoidCallback restore,
}) {
  ScaffoldMessenger.of(context)
    ..removeCurrentSnackBar()
    ..showSnackBar(
      SnackBar(
        content: const Text('This note was moved to Trash.'),
        action: SnackBarAction(label: 'Restore', onPressed: restore),
      ),
    );
}

/// What the screen under a closed editor says once, when the note it
/// had open turned out to be gone from the account.
///
/// Taken as the messenger rather than a context: the editor's route is
/// gone by the time it shows, and the sentence lands over whatever is
/// underneath. Where the core kept a copy of the note, the list's own
/// banner says so and leads to it; this names only what the person saw
/// vanish. [actLost] adds that the last thing they did was not kept.
void sayItWasDeletedForever(
  ScaffoldMessengerState messenger, {
  required bool actLost,
}) {
  messenger
    ..removeCurrentSnackBar()
    ..showSnackBar(
      SnackBar(content: Text(_deletedForeverSentence(actLost: actLost))),
    );
}

/// What the screen under a closed editor says when the core did not
/// answer the delete forever that closed it: the note is still in the
/// trash, and without this a delete that did nothing would look like
/// one that worked. Taken as the messenger, as [sayItWasDeletedForever]
/// is, for the same reason.
void sayItWasNotDeleted(ScaffoldMessengerState messenger) => _sayOver(
  messenger,
  'The app could not reach its own core, so the note was not deleted.',
);

/// What a Delete forever says when the core refused it because this
/// device holds a change of the note it cannot read yet: that change may
/// be a restore, and the note stays in the trash as this device last read
/// it. No remedy is named: it depends on the cause (a key arrives by
/// itself, a newer format needs an update), and the sync screen says it.
/// The trash's own Delete forever says it too.
const notDeletedOverAnUnreadChange =
    'Not deleted: another device changed this note, and this device cannot '
    'read that change yet.';

/// What the screen under a closed editor says when the core refused the
/// delete forever that closed it over a change it cannot read yet
/// ([notDeletedOverAnUnreadChange]). Taken as the messenger, as
/// [sayItWasDeletedForever] is, for the same reason.
void sayItWasNotDeletedOverAnUnreadChange(ScaffoldMessengerState messenger) =>
    _sayOver(messenger, notDeletedOverAnUnreadChange);

/// What the screen under a closed editor says when the core did not
/// answer the more sheet's Restore that closed it: the note is still in
/// the trash.
void sayItWasNotRestored(ScaffoldMessengerState messenger) => _sayOver(
  messenger,
  'The app could not reach its own core, so the note was not restored.',
);

/// What Delete says when the core did not answer: over the screen
/// beneath when the `Trash` got no answer, and over the editor, which
/// stays, when the trash window's read got none. No "Try again":
/// nothing in the app starts a stopped core again.
void sayItWasNotMovedToTrash(ScaffoldMessengerState messenger) => _sayOver(
  messenger,
  'The app could not reach its own core, so the note was not moved to '
  'the trash.',
);

void _sayOver(ScaffoldMessengerState messenger, String sentence) {
  messenger
    ..removeCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(sentence)));
}

String _deletedForeverSentence({required bool actLost}) => actLost
    ? 'This note was deleted forever. $_actLost'
    : 'This note was deleted forever.';

const _actLost = 'What you typed last could not be kept.';

/// What an open note says when the core will no longer read it, or
/// would not store what was done to it, once when the editor locks and
/// again on a tap on the locked note or a greyed control. [refusal] is
/// the core's reason for not reading it, which picks the sentence:
/// signing in again is something the person can do, a fault in the app
/// is not. It is null when the read was not refused; [notSaved] then
/// says the core would not store an act, and without it the core did
/// not answer at all, which is said as that. [actLost] adds that the
/// last thing they did was not kept.
void sayItCannotBeRead(
  BuildContext context, {
  required Failure? refusal,
  required bool notSaved,
  required bool actLost,
}) {
  final sentence = _cannotBeReadSentence(refusal, notSaved: notSaved);
  ScaffoldMessenger.of(context)
    ..removeCurrentSnackBar()
    ..showSnackBar(
      SnackBar(content: Text(actLost ? '$sentence $_actLost' : sentence)),
    );
}

String _cannotBeReadSentence(Failure? refusal, {required bool notSaved}) =>
    switch (refusal) {
      null when notSaved =>
        'This note could not be saved, so it cannot be edited.',
      null =>
        'The app could not reach its own core, so this note cannot be '
            'edited.',
      Failure_NoAccount() || Failure_AccountNotOpen() || Failure_SignedOut() =>
        'This device is no longer signed in, so this note cannot be edited.',
      _ => 'This note could not be read, so it cannot be edited.',
    };

/// What an open note says once when what the person typed last could
/// not be placed: the core refused it for a view it no longer holds,
/// and the note had moved under it by the read that followed — a fork
/// reset, a pass while it was closed. The field shows the note; Copy
/// puts [typed] on the clipboard, for one paste into the note or the
/// copy the core kept. A burst that only deleted leaves nothing to
/// copy, and is said without it.
void sayTypingCouldNotBePlaced(BuildContext context, {required String typed}) {
  ScaffoldMessenger.of(context)
    ..removeCurrentSnackBar()
    ..showSnackBar(
      SnackBar(
        content: const Text(
          'This note changed while you typed. What you typed last could '
          'not be placed.',
        ),
        action: typed.isEmpty
            ? null
            : SnackBarAction(
                label: 'Copy',
                onPressed: () => unawaited(_copy(typed)),
              ),
      ),
    );
}

Future<void> _copy(String typed) async {
  try {
    await Clipboard.setData(ClipboardData(text: typed));
  } on Object catch (went) {
    // Said nowhere else: the sentence is already gone with its action.
    _logger.warning('the clipboard did not take the typing: $went');
  }
}

/// What a control that belongs to a later unit answers.
Future<void> sayItIsNotBuiltYet(BuildContext context, String what) {
  return showDialog<void>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(what),
      content: const Text('This is not built yet.'),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('OK'),
        ),
      ],
    ),
  );
}
