import 'dart:async';

import 'package:flutter/material.dart';

// `Card` is Material's here; the core's `Card` is a note's card and
// no surface in this slice draws one.
import '../core/core_bindings.dart' hide Card;
import '../core/core_client.dart';
import '../core/core_editor.dart';
import '../core/core_notes.dart';
import '../shared/shared_words.dart';
import 'copy_words.dart';
import 'sync_presence.dart';
import 'sync_words.dart';

/// Past this, the two versions sit side by side; below it they stack.
///
/// Material's compact/medium boundary. Two columns narrower than this
/// leave each version about twenty characters wide, which is not a
/// comparison — and a phone in landscape and a folded screen are both
/// this target, so the answer cannot be a device class.
const double _sideBySideFrom = 600;

const _gap = 16.0;
const _padding = EdgeInsets.all(16);

/// The copy the core kept, beside what the account has, and the three
/// ways out of it (ADR-0027, ADR-0032).
///
/// **Reading and choosing, never merging.** There is no diff and no
/// apply-this-change: a merge nobody can use confidently is worse than
/// three clear buttons, and neither of these versions is wrong.
///
/// **Each outcome is one core command, and a keep-one lands on the note.**
/// *Keep both* acknowledges the notice; *Keep the note* is `KeepNote`,
/// which trashes the copy and ends the notice in one write; *Keep the
/// copy* is `KeepCopyContent`, which writes the copy's content onto the
/// note, trashes the copy and ends the notice in one write. The note is
/// never trashed and no Dart composes one note onto the other: the note
/// carries every other device's edits and the account's history, so the
/// copy is always what goes, and its undo is the trash's restore of the
/// copy. Where the copy stands alone, its note gone or in the trash,
/// none of the three is drawn: its way out is the acknowledgement, under
/// a label that names no second note. Where the note is in the trash it
/// can also be restored, and the screen stays to draw the comparison
/// that brings.
///
/// **It reads both notes itself.** `Command.Note` is asked of an open
/// note, so this opens both, reads both, and closes on the way out —
/// the discipline the editor already keeps. It renders each side as
/// read-only text joined from the lines the core already split, rather
/// than reaching into the editor for a field that must not be typed in.
///
/// **Only a note out of the trash is there to compare.** A trashed note
/// still opens and reads, and trashing the copy of one would leave both
/// in the trash. It reads both again whenever another device changes
/// either, so an answer drawn once does not go stale while it is open;
/// and where a keep-one is pressed before that change has reached it,
/// the core refuses the keep-one naming the note that moved, and the
/// screen reads both again.
///
/// **A notice already gone closes it.** Answered on another device, or
/// forgotten with a copy deleted for good, the notice is the thing every
/// way out exists to end, so a `NoSuchNotice` leaves the screen. The
/// page beneath says the copy was already dealt with: the choice pressed
/// did not happen, and a silent close would let the person think it did.
class CopyReviewScreen extends StatefulWidget {
  const CopyReviewScreen({
    required this.presence,
    required this.notice,
    super.key,
  });

  final SyncPresence presence;
  final Notice notice;

  @override
  State<CopyReviewScreen> createState() => _CopyReviewScreenState();
}

class _CopyReviewScreenState extends State<CopyReviewScreen> {
  CoreClient get _core => widget.presence.core;

  Note? _copy;
  Note? _account;

  /// Every note this screen has sent `OpenNote` for, the answer still
  /// out included, so [dispose] closes those and no others.
  final _opened = <String>{};

  var _reading = true;
  String? _unreadable;
  var _acting = false;

  /// Which read is the latest: an older one that finishes last must not
  /// draw over the newer answer.
  var _readCount = 0;
  late final StreamSubscription<CoreEvent> _changes;

  @override
  void initState() {
    super.initState();
    _changes = _core.events.listen(_onEvent);
    unawaited(_read());
  }

  /// Another device changed one of the two notes.
  ///
  /// Only `Remote`: a local change while this screen is open is one of
  /// its own writes — the copy's `NoteChanged` that `KeepNote` raises, or
  /// the two that `KeepCopyContent` raises — and each of those leaves the
  /// screen. The one that stays, the note's `Restore`, reads both itself.
  void _onEvent(CoreEvent event) {
    if (event is! CoreEvent_NoteChanged) return;
    if (event.origin is! Origin_Remote) return;
    final notice = widget.notice;
    if (event.noteId != notice.noteId && event.noteId != notice.copyId) {
      return;
    }
    unawaited(_read());
  }

  /// Closes every note this screen sent `OpenNote` for, one whose open
  /// has not answered yet included; no `CloseNote` is ever sent later.
  ///
  /// **Commands run in the order they were sent** (ADR-0038), so a close
  /// sent here runs after this screen's own open of the note and before
  /// anything another screen sends once this one has gone. A close sent
  /// when a late open answered would end the session an editor opened
  /// on the same note in between: the core counts no holders, and one
  /// `CloseNote` ends a session, its undo stack and carets with it.
  @override
  void dispose() {
    unawaited(_changes.cancel());
    for (final noteId in _opened) {
      // Not awaited: the screen is going, and a session left open holds
      // an undo stack and the note's carets for the process's life.
      unawaited(_close(noteId));
    }
    super.dispose();
  }

  Future<void> _close(String noteId) async {
    try {
      await _core.closeNote(noteId);
    } on Object {
      // A note the core no longer holds is already closed.
    }
  }

  Future<void> _read() async {
    final thisRead = ++_readCount;
    Note? copy;
    Note? account;
    String? unreadable;
    var copyRead = false;
    try {
      copy = await _readNote(widget.notice.copyId);
      copyRead = true;
      if (!mounted) return;
      account = await _readNote(widget.notice.noteId);
    } on Object {
      // Not "the note is gone": nobody answered. The two are different
      // facts and this screen offers a different thing for each — and
      // the sentence names the read that failed, not the other one.
      unreadable = copyRead ? couldNotReadTheNote : couldNotReadTheCopy;
    }
    if (!mounted || thisRead != _readCount) return;
    setState(() {
      _copy = copy;
      _account = account;
      _unreadable = unreadable;
      _reading = false;
    });
  }

  /// The note, or null where the account does not have it any more.
  ///
  /// **Only `NoSuchNote` is gone.** Every other refusal is a failure to
  /// ask — a core that will not answer, a session it would not open —
  /// and answering one with "no longer in your notes" would offer an
  /// acknowledgement that cannot be taken back over a question nobody
  /// answered.
  ///
  /// **The note is one to close from the moment its `OpenNote` is sent**,
  /// refused or not: [dispose] closes it then, in send order, so an open
  /// that answers after the screen went only answers null here. Nothing
  /// is opened once the screen has gone, since nothing would close it.
  Future<Note?> _readNote(String noteId) async {
    if (!mounted) return null;
    try {
      _opened.add(noteId);
      await _core.openNote(noteId);
      if (!mounted) return null;
      return await _core.note(noteId);
    } on CoreRefused catch (refused) {
      if (refused.failure is Failure_NoSuchNote) return null;
      rethrow;
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text(copyReviewTitle)),
      body: SafeArea(child: _body()),
    );
  }

  Widget _body() {
    if (_reading) return const Center(child: CircularProgressIndicator());
    final unreadable = _unreadable;
    if (unreadable != null) {
      return Padding(
        padding: _padding,
        child: Center(child: Text(unreadable, textAlign: TextAlign.center)),
      );
    }
    final copy = _copy;
    // The copy is the whole point of the screen. Without it there is
    // nothing to compare and nothing to delete — only the notice, which
    // comes back at every launch until it is acknowledged. A copy in the
    // trash is the same case: deleting it again would do nothing.
    if (copy == null || copy.trashedAt != null) {
      return _NoticeAlone(onDismissed: _acting ? null : _acknowledge);
    }
    return _Review(
      cause: widget.notice.cause,
      copy: copy,
      account: _account,
      onAcknowledge: _acting ? null : _acknowledge,
      onKeepBoth: _acting ? null : _keepBoth,
      onKeepTheCopy: _acting ? null : _keepTheCopy,
      onKeepTheNote: _acting ? null : _keepTheNote,
      onRestoreTheNote: _acting ? null : _restoreTheNote,
    );
  }

  /// Every way out ends the notice; this is the one that ends nothing
  /// else, which is all that is left once the copy has gone, and all
  /// there is to do where the copy stands alone. Nothing is said after
  /// it: the screen said what it does before it was pressed.
  Future<void> _acknowledge() => _finish(() async {
    await widget.presence.acknowledge(widget.notice.copyId);
  });

  /// "Both notes kept" is said only where there were two notes on
  /// screen: beside a copy standing alone it would describe a note the
  /// reader cannot see.
  Future<void> _keepBoth() => _finish(
    () => widget.presence.acknowledge(widget.notice.copyId),
    afterwards: _comparedOf(_account) == null ? null : _sayBothKept,
  );

  /// One command, as *Keep the copy* is: the core trashes the copy and
  /// ends the notice together, and refuses before writing where either
  /// note has gone or is in the trash, so the copy is never trashed
  /// beside a note in the trash. A refusal naming either note means one
  /// of them moved since they were read, so the answer is to read them
  /// again.
  Future<void> _keepTheNote() => _finish(
    () => widget.presence.keepNote(widget.notice.copyId),
    afterwards: _sayCopyTrashed,
    rereadOn: _namesEitherNote,
  );

  /// One command: the core writes the copy onto the note, trashes the
  /// copy and ends the notice together, while both notes are still open
  /// here. A refusal naming either note means one of them moved since
  /// they were read, so the answer is to read them again.
  Future<void> _keepTheCopy() => _finish(
    () => widget.presence.keepCopyContent(widget.notice.copyId),
    afterwards: _sayCopyTrashed,
    rereadOn: _namesEitherNote,
  );

  bool _namesEitherNote(Failure failure) => switch (failure) {
    Failure_NoSuchNote(:final noteId) || Failure_NoteInTrash(:final noteId) =>
      noteId == widget.notice.noteId || noteId == widget.notice.copyId,
    _ => false,
  };

  void _sayBothKept(ScaffoldMessengerState messenger) =>
      _say(messenger, const SnackBar(content: Text(bothNotesKept)));

  /// Built from the seam and the id alone: the undo is pressed after
  /// this screen has gone, and must not reach back into its state.
  ///
  /// `persist: false` because a snackbar carrying an action persists by
  /// default: an `Undo` still on screen long after would take back a
  /// decision long since made.
  void _sayCopyTrashed(ScaffoldMessengerState messenger) {
    final core = _core;
    final copyId = widget.notice.copyId;
    _say(
      messenger,
      SnackBar(
        persist: false,
        content: const Text(copyMovedToTrash),
        action: SnackBarAction(
          label: undoLabel,
          onPressed: () => unawaited(_restoreCopy(core, copyId, messenger)),
        ),
      ),
    );
  }

  /// Runs [outcome] and leaves; what it closes is the notice.
  ///
  /// The messenger is read before the await: after the pop this
  /// context is gone, and [afterwards] speaks on the page beneath.
  ///
  /// A `NoSuchNotice` leaves too, since there is nothing left here to
  /// end. A refusal [rereadOn] names is answered by reading both notes
  /// again. Every other refusal, and a core that will not answer, is
  /// said and the screen stays, its ways out live again.
  ///
  /// Where back left the screen while the command was on its way, every
  /// refusal is said on the page beneath, a re-read one included: there
  /// is no screen left to redraw, and the choice pressed did not happen.
  Future<void> _finish(
    Future<void> Function() outcome, {
    void Function(ScaffoldMessengerState messenger)? afterwards,
    bool Function(Failure failure) rereadOn = _never,
  }) async {
    setState(() => _acting = true);
    final leave = _popThisRouteOnly();
    final messenger = ScaffoldMessenger.of(context);
    try {
      await outcome();
    } on CoreRefused catch (refused) {
      final failure = refused.failure;
      if (failure is Failure_NoSuchNotice) {
        return _leaveDealtWith(leave, messenger, failure);
      }
      if (mounted && rereadOn(failure)) return _reread();
      return _refused(messenger, refusalSentenceFor(failure));
    } on Object {
      return _refused(messenger, coreIsGone);
    }
    // Only the pop is the screen's: one left by back while the command
    // was on its way still landed, and the page beneath says so.
    leave();
    afterwards?.call(messenger);
  }

  /// Said also where the person pressed back while the command was on
  /// its way: the page beneath is where they now are, and the choice
  /// they pressed did not happen.
  void _leaveDealtWith(
    VoidCallback leave,
    ScaffoldMessengerState messenger,
    Failure failure,
  ) {
    leave();
    _say(messenger, SnackBar(content: Text(refusalSentenceFor(failure))));
  }

  /// Pops this screen's route, taken now, only if it is still the top
  /// one when called. Back, or the open phase ending, can pop it while a
  /// command is out, and the route stays mounted through its exit
  /// animation: `mounted` alone would let a second pop take the page
  /// beneath.
  VoidCallback _popThisRouteOnly() {
    final navigator = Navigator.of(context);
    final route = ModalRoute.of(context);
    return () {
      if (route != null && route.isCurrent) navigator.pop();
    };
  }

  /// The redrawn screen is the sentence: the copy alone where the note
  /// went, the notice alone where the copy did.
  Future<void> _reread() async {
    await _read();
    if (mounted) setState(() => _acting = false);
  }

  /// Said over the review, its ways out live again, or on the page
  /// beneath where back has left it, through the messenger read before
  /// the await.
  void _refused(ScaffoldMessengerState messenger, String sentence) {
    if (mounted) setState(() => _acting = false);
    _say(messenger, SnackBar(content: Text(sentence)));
  }

  /// The note out of the trash, and the screen stays: it does not hear
  /// its own `Local` change, so it reads both notes again itself, and
  /// the comparison it then draws is the answer.
  ///
  /// A refusal naming the note — purged since it was read — reads again
  /// too, and draws the copy alone. Any other refusal is said; where
  /// back left the screen while the command was on its way, the page
  /// beneath says it, through the messenger read before the await.
  Future<void> _restoreTheNote() async {
    setState(() => _acting = true);
    final messenger = ScaffoldMessenger.of(context);
    try {
      await _core.restore(widget.notice.noteId);
    } on CoreRefused catch (refused) {
      if (mounted && _namesEitherNote(refused.failure)) return _reread();
      return _refused(messenger, refusalSentenceFor(refused.failure));
    } on Object {
      return _refused(messenger, coreIsGone);
    }
    if (mounted) await _reread();
  }
}

bool _never(Failure failure) => false;

void _say(ScaffoldMessengerState messenger, SnackBar said) => messenger
  ..removeCurrentSnackBar()
  ..showSnackBar(said);

/// The undo of either keep-one: the copy out of the trash, as a note of
/// its own. The notice does not come back — it ended with the outcome —
/// and after *Keep the copy* neither do the note's old words (ADR-0027).
/// A refusal is said where the undo was pressed.
Future<void> _restoreCopy(
  CoreClient core,
  String copyId,
  ScaffoldMessengerState messenger,
) async {
  try {
    await core.restore(copyId);
  } on CoreRefused catch (refused) {
    _say(
      messenger,
      SnackBar(content: Text(refusalSentenceFor(refused.failure))),
    );
  } on Object {
    _say(messenger, const SnackBar(content: Text(coreIsGone)));
  }
}

/// The note, where it is out of the trash; null where the copy has
/// nothing to be compared with, and so nothing either keep-one could
/// land on.
Note? _comparedOf(Note? account) {
  if (account == null || account.trashedAt != null) return null;
  return account;
}

/// The copy, the note where it is there to compare, and the ways out.
///
/// The three outcomes are offered only where [_compared] is not null, so
/// none of them stands beside a note in the trash or names a note that
/// is not on screen. Where the copy stands alone the way out is
/// [onAcknowledge], which keeps the copy as the note it already is;
/// beside a note in the trash, and only there, [onRestoreTheNote] is
/// offered under it, since only a trashed note can be restored.
class _Review extends StatelessWidget {
  const _Review({
    required this.cause,
    required this.copy,
    required this.account,
    required this.onAcknowledge,
    required this.onKeepBoth,
    required this.onKeepTheCopy,
    required this.onKeepTheNote,
    required this.onRestoreTheNote,
  });

  final NoticeCause cause;
  final Note copy;
  final Note? account;
  final Future<void> Function()? onAcknowledge;
  final Future<void> Function()? onKeepBoth;
  final Future<void> Function()? onKeepTheCopy;
  final Future<void> Function()? onKeepTheNote;
  final Future<void> Function()? onRestoreTheNote;

  Note? get _compared => _comparedOf(account);

  bool get _noteInTrash => account?.trashedAt != null;

  /// Why the copy stands alone, or null where it does not.
  String? get _aloneBecause {
    final account = this.account;
    if (account == null) return copyAloneExplanation;
    if (account.trashedAt != null) return copyOfTrashedNoteExplanation;
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final compared = _compared;
    final aloneBecause = _aloneBecause;
    return LayoutBuilder(
      builder: (context, constraints) => ListView(
        padding: _padding,
        children: [
          Text(
            copyReviewLead(cause),
            style: Theme.of(context).textTheme.bodyMedium,
          ),
          const SizedBox(height: 8),
          Text(aloneBecause ?? copyReviewChoice),
          const SizedBox(height: _gap),
          _Versions(
            cause: cause,
            copy: copy,
            account: compared,
            sideBySide: constraints.maxWidth >= _sideBySideFrom,
          ),
          const SizedBox(height: _gap),
          if (compared == null) ...[
            _Outcome(
              label: acknowledgeCopyAloneLabel,
              explanation: acknowledgeCopyAloneExplanation,
              filled: true,
              onChosen: onAcknowledge,
            ),
            if (_noteInTrash) ...[
              const SizedBox(height: _gap),
              _Outcome(
                label: restoreTheNoteLabel,
                explanation: restoreTheNoteExplanation,
                filled: false,
                onChosen: onRestoreTheNote,
              ),
            ],
          ] else ...[
            _Outcome(
              label: keepBothLabel,
              explanation: keepBothExplanation,
              filled: true,
              onChosen: onKeepBoth,
            ),
            const SizedBox(height: _gap),
            _Outcome(
              label: keepTheCopyLabel,
              explanation: keepTheCopyExplanation,
              filled: false,
              onChosen: onKeepTheCopy,
            ),
            const SizedBox(height: _gap),
            _Outcome(
              label: keepTheNoteLabel,
              explanation: keepTheNoteExplanation,
              filled: false,
              onChosen: onKeepTheNote,
            ),
          ],
        ],
      ),
    );
  }
}

/// What is left when the copy itself has gone: the notice, and the one
/// thing that stops it being raised again.
class _NoticeAlone extends StatelessWidget {
  const _NoticeAlone({required this.onDismissed});

  final Future<void> Function()? onDismissed;

  @override
  Widget build(BuildContext context) => ListView(
    padding: _padding,
    children: [
      const Text(copyIsGoneExplanation),
      const SizedBox(height: _gap),
      _Outcome(
        label: dismissTheNoticeLabel,
        explanation: dismissTheNoticeExplanation,
        filled: true,
        onChosen: onDismissed,
      ),
    ],
  );
}

/// The two versions, side by side where there is room for a comparison
/// and stacked where there is not.
class _Versions extends StatelessWidget {
  const _Versions({
    required this.cause,
    required this.copy,
    required this.account,
    required this.sideBySide,
  });

  final NoticeCause cause;
  final Note copy;
  final Note? account;
  final bool sideBySide;

  @override
  Widget build(BuildContext context) {
    final account = this.account;
    final copyCard = _VersionCard(
      note: copy,
      heading: copyHeading,
      subheading: copySubheading(cause),
    );
    if (account == null) return copyCard;
    final accountCard = _VersionCard(
      note: account,
      heading: accountHeading,
      subheading: accountSubheading,
    );
    if (!sideBySide) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          copyCard,
          const SizedBox(height: _gap),
          accountCard,
        ],
      );
    }
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(child: copyCard),
        const SizedBox(width: _gap),
        Expanded(child: accountCard),
      ],
    );
  }
}

/// One version, read-only: its title and its body as text.
class _VersionCard extends StatelessWidget {
  const _VersionCard({
    required this.note,
    required this.heading,
    required this.subheading,
  });

  final Note note;
  final String heading;
  final String subheading;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final body = plainTextOf(note);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(heading, style: theme.textTheme.titleMedium),
            Text(subheading, style: theme.textTheme.bodySmall),
            const Divider(height: 16),
            if (note.title.isNotEmpty) ...[
              Text(note.title, style: theme.textTheme.titleSmall),
              const SizedBox(height: 4),
            ],
            Text(
              body.isEmpty ? nothingWritten : body,
              style: theme.textTheme.bodyMedium,
            ),
          ],
        ),
      ),
    );
  }
}

/// The note's body as plain text, from the lines the core already split.
///
/// A checklist keeps its boxes as characters rather than as widgets: the
/// two sides are here to be read and compared, not ticked.
String plainTextOf(Note note) => [
  for (final line in note.lines)
    '${_boxFor(note, line)}${_indentFor(line)}'
        '${line.spans.map((span) => span.text).join()}',
].join('\n');

String _boxFor(Note note, Line line) {
  if (!note.showsCheckboxes) return '';
  return line.checked ? '☑ ' : '☐ ';
}

String _indentFor(Line line) => line.indented ? '    ' : '';

/// One way out, with what it will do said before it is pressed.
class _Outcome extends StatelessWidget {
  const _Outcome({
    required this.label,
    required this.explanation,
    required this.filled,
    required this.onChosen,
  });

  final String label;
  final String explanation;
  final bool filled;
  final Future<void> Function()? onChosen;

  @override
  Widget build(BuildContext context) {
    final onPressed = onChosen;
    final press = onPressed == null ? null : () => unawaited(onPressed());
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (filled)
          FilledButton(onPressed: press, child: Text(label))
        else
          OutlinedButton(onPressed: press, child: Text(label)),
        const SizedBox(height: 4),
        Text(explanation, style: Theme.of(context).textTheme.bodySmall),
      ],
    );
  }
}
