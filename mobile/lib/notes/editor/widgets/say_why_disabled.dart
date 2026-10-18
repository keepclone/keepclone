import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:keepclone/core/core_bindings.dart'
    show Failure, Failure_AccountNotOpen, Failure_NoAccount, Failure_SignedOut;
import 'package:logging/logging.dart';

import '../../../shared/shared_words.dart';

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
void sayItWasNotDeleted(ScaffoldMessengerState messenger) =>
    _sayOver(messenger, '$coreUnreachable, so the note was not deleted.');

/// What the screen under a closed editor says when the core refused the
/// delete forever that closed it over a change it cannot read yet
/// ([notDeletedOverAnUnreadChange]). Taken as the messenger, as
/// [sayItWasDeletedForever] is, for the same reason.
void sayItWasNotDeletedOverAnUnreadChange(ScaffoldMessengerState messenger) =>
    _sayOver(messenger, notDeletedOverAnUnreadChange);

/// What the screen under a closed editor says when the core did not
/// answer the more sheet's Restore that closed it: the note is still in
/// the trash.
void sayItWasNotRestored(ScaffoldMessengerState messenger) =>
    _sayOver(messenger, '$coreUnreachable, so the note was not restored.');

/// What Delete says when the core did not answer: over the screen
/// beneath when the `Trash` got no answer, and over the editor, which
/// stays, when the trash window's read got none. No "Try again":
/// nothing in the app starts a stopped core again.
void sayItWasNotMovedToTrash(ScaffoldMessengerState messenger) => _sayOver(
  messenger,
  '$coreUnreachable, so the note was not moved to the trash.',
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
      null => '$coreUnreachable, so this note cannot be edited.',
      Failure_NoAccount() || Failure_AccountNotOpen() || Failure_SignedOut() =>
        'This device is no longer signed in, so this note cannot be edited.',
      _ => 'This note could not be read, so it cannot be edited.',
    };

/// What an open note says once when what the person typed last could
/// not be placed: the core refused it for a view it no longer holds,
/// and the note had moved under it by the read that followed — a fork
/// reset, a pass while it was closed. The field shows the note, so the
/// sentence holds the only copy of [typed].
///
/// [noteMoved] is false where the core refused a resend for the very
/// view it had just handed over, a defect, over a note that did not
/// move: only that the typing could not be placed is said there, since
/// saying the note changed would be untrue.
///
/// So [typed] is offered in a banner on the app's messenger, with Copy
/// and Dismiss, and not in a snack bar: every other sentence in the app
/// replaces the current snack bar, and nothing removes a messenger
/// banner but its own buttons. It stays over the screen beneath once
/// the editor closes, where the copy the core kept may be. A second
/// offer waits behind the first. A burst that only deleted leaves
/// nothing to copy, and is said in a snack bar without it.
void sayTypingCouldNotBePlaced(
  BuildContext context, {
  required String typed,
  required bool noteMoved,
}) {
  final messenger = ScaffoldMessenger.of(context);
  final sentence = noteMoved ? _noteChanged : _couldNotBePlaced;
  if (typed.isEmpty) {
    messenger
      ..removeCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(sentence)));
    return;
  }
  _offer(messenger, typed, sentence: sentence);
}

const _couldNotBePlaced = 'What you typed last could not be placed.';

const _noteChanged = 'This note changed while you typed. $_couldNotBePlaced';

/// Shows the banner saying [sentence] and offering [typed]. Taken as
/// the messenger: Copy and Dismiss are pressed after the editor's
/// context may be gone.
///
/// It closes once, whichever button closes it first. The messenger's
/// `close` asserts its banner is the current one, and a second close
/// after the first has gone would take the offer queued behind it.
void _offer(
  ScaffoldMessengerState messenger,
  String typed, {
  required String sentence,
}) {
  late final ScaffoldFeatureController<
    MaterialBanner,
    MaterialBannerClosedReason
  >
  banner;
  var closing = false;
  void close() {
    if (closing || !messenger.mounted) {
      return;
    }
    closing = true;
    banner.close();
  }

  banner = messenger.showMaterialBanner(
    MaterialBanner(
      content: Text(sentence),
      actions: [
        TextButton(
          onPressed: () => unawaited(_copy(typed, then: close)),
          child: const Text('Copy'),
        ),
        TextButton(onPressed: close, child: const Text('Dismiss')),
      ],
    ),
  );
}

/// Puts [typed] on the clipboard, and calls [then] once it is there. A
/// clipboard that refuses it calls nothing: the banner stays, so the
/// typing is still within reach, and Copy can be pressed again.
Future<void> _copy(String typed, {required VoidCallback then}) async {
  try {
    await Clipboard.setData(ClipboardData(text: typed));
  } on Object catch (went) {
    _logger.warning('the clipboard did not take the typing: $went');
    return;
  }
  then();
}
