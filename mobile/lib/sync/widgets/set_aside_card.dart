import 'dart:async';

import 'package:flutter/material.dart';

// `Card` is Material's here; the core's `Card` is a note's card and
// no surface in this slice draws one.
import '../../core/core_bindings.dart' hide Card;
import '../../core/core_client.dart';
import '../../core/core_sync.dart';
import '../../notes/editor/note_editor_screen.dart';
import '../sync_presence.dart';
import '../sync_words.dart';

/// The sync screen's last section: every row of this device's that is
/// not being sent, every version from the account this device could
/// not apply (ADR-0024 §9, ADR-0028 §5), and every note holding a
/// picture the server refused as too large (ADR-0032).
///
/// The rows are read when the screen opens and again after every retry,
/// because a retry that worked takes its row off the list and a list
/// that still showed it would be claiming the retry did nothing.
///
/// **The notes come from the status, never from that read**, handed in
/// on every build: a picture deleted in the editor takes its note off
/// the next status, and a copy kept here would outlive it. A refused
/// read of the rows still draws the notes.
///
/// **A list the core will not give is said, not left blank.** Drawing
/// nothing here reads as "nothing is set aside", which is the one answer
/// this section must not give when it does not have it.
class SetAsideSection extends StatefulWidget {
  const SetAsideSection({
    required this.presence,
    required this.notesWithPicturesTooLarge,
    super.key,
  });

  /// What the rows are read from, and what a note's editor is handed.
  final SyncPresence presence;
  final List<NoteWithPicturesTooLarge> notesWithPicturesTooLarge;

  @override
  State<SetAsideSection> createState() => _SetAsideSectionState();
}

class _SetAsideSectionState extends State<SetAsideSection> {
  var _held = const <HeldRow>[];
  var _quarantined = const <QuarantinedRow>[];
  var _read = false;
  String? _trouble;

  /// Which read is the newest, so an older one answering last is
  /// dropped.
  var _reads = 0;

  @override
  void initState() {
    super.initState();
    unawaited(_reread());
  }

  Future<void> _reread() async {
    final read = ++_reads;
    final Reply_HeldRows rows;
    try {
      rows = await widget.presence.core.heldRows();
    } on CoreRefused catch (refused) {
      _say(read, refusalSentenceFor(refused.failure));
      return;
    } on Object {
      _say(read, coreIsGone);
      return;
    }
    if (!mounted || read != _reads) return;
    setState(() {
      _held = rows.held;
      _quarantined = rows.quarantined;
      _trouble = null;
      _read = true;
    });
  }

  /// Why the section has no list, in its own words.
  void _say(int read, String trouble) {
    if (!mounted || read != _reads) return;
    setState(() {
      _held = const [];
      _quarantined = const [];
      _trouble = trouble;
      _read = true;
    });
  }

  /// The sentence heading the section, if it has one: why there are no
  /// rows, or that nothing at all is set aside.
  String? get _sentence {
    if (!_read) return null;
    if (_trouble != null) return _trouble;
    final nothing =
        _held.isEmpty &&
        _quarantined.isEmpty &&
        widget.notesWithPicturesTooLarge.isEmpty;
    return nothing ? nothingIsSetAside : null;
  }

  @override
  Widget build(BuildContext context) {
    final sentence = _sentence;
    final lead = sentence == null ? 0 : 1;
    final rows = _held.length + _quarantined.length;
    return SliverList.builder(
      itemCount: lead + rows + widget.notesWithPicturesTooLarge.length,
      itemBuilder: (context, index) =>
          index < lead ? _Said(sentence!) : _entryAt(index - lead),
    );
  }

  /// The held rows, then the quarantined ones, then the notes.
  Widget _entryAt(int index) {
    if (index < _held.length) {
      return HeldRowCard(
        row: _held[index],
        core: widget.presence.core,
        onRetried: _reread,
      );
    }
    final quarantined = index - _held.length;
    if (quarantined < _quarantined.length) {
      return QuarantinedRowCard(row: _quarantined[quarantined]);
    }
    return PicturesTooLargeCard(
      note: widget.notesWithPicturesTooLarge[quarantined - _quarantined.length],
      presence: widget.presence,
    );
  }
}

/// The section's one sentence: nothing is set aside, or nobody would
/// say which rows are.
class _Said extends StatelessWidget {
  const _Said(this.sentence);

  final String sentence;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 8),
    child: Text(sentence),
  );
}

/// One row of this device's that is not going out, and the one thing
/// there may be to do about it.
///
/// **Retry is offered only where `can_retry` says it would do
/// something.** A row held behind a quarantined version, or one waiting
/// for a newer writer, clears when the fact behind it does — a button
/// that could not help would look as though it had.
class HeldRowCard extends StatelessWidget {
  const HeldRowCard({
    required this.row,
    required this.core,
    required this.onRetried,
    super.key,
  });

  final HeldRow row;
  final CoreClient core;
  final Future<void> Function() onRetried;

  @override
  Widget build(BuildContext context) {
    return _RowCard(
      title: recordTitleFor(row.recordKind, row.recordId),
      sentence: reasonForHeldRow(row),
      action: row.canRetry
          ? TextButton(
              onPressed: () => unawaited(_retry(context)),
              child: const Text('Retry'),
            )
          : null,
    );
  }

  Future<void> _retry(BuildContext context) async {
    final messenger = ScaffoldMessenger.of(context);
    String? said;
    try {
      await core.retryHeld(row.recordId);
      said = 'This record goes out again with the next sync.';
    } on CoreRefused catch (refused) {
      said = refusalSentenceFor(refused.failure);
    } on Object {
      said = coreIsGone;
    }
    await onRetried();
    messenger
      ..removeCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(said)));
  }
}

/// One version from the account this device could not apply. There is
/// nothing to retry: what releases it is the app version, the key or the
/// earlier version it is waiting for.
class QuarantinedRowCard extends StatelessWidget {
  const QuarantinedRowCard({required this.row, super.key});

  final QuarantinedRow row;

  @override
  Widget build(BuildContext context) => _RowCard(
    title: recordTitleFor(row.recordKind, row.recordId),
    sentence: reasonForQuarantinedRow(row),
    action: null,
  );
}

/// A note holding pictures the server refused as too large, and the way
/// to it.
///
/// **It opens the note rather than deleting from here**: which picture
/// it is shows in the note, where the tile wears its mark and the viewer
/// asks before it deletes. **There is no retry**: a picture refused for
/// its size is refused for good, and only removing or replacing it
/// takes the note off this list.
class PicturesTooLargeCard extends StatelessWidget {
  const PicturesTooLargeCard({
    required this.note,
    required this.presence,
    super.key,
  });

  final NoteWithPicturesTooLarge note;

  /// Handed on to the editor, which is pushed from here and so is not
  /// under `SyncRunning`.
  final SyncPresence presence;

  @override
  Widget build(BuildContext context) => _RowCard(
    title: recordTitleFor(RecordKind.note, note.noteId),
    sentence: picturesTooLargeFor(note.pictureCount),
    action: TextButton(
      onPressed: () => unawaited(_open(context)),
      child: const Text('Open note'),
    ),
  );

  Future<void> _open(BuildContext context) => Navigator.of(context).push(
    MaterialPageRoute<void>(
      builder: (_) => NoteEditorScreen(
        core: presence.core,
        noteId: note.noteId,
        presence: presence,
      ),
    ),
  );
}

class _RowCard extends StatelessWidget {
  const _RowCard({
    required this.title,
    required this.sentence,
    required this.action,
  });

  final String title;
  final String sentence;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(title, style: theme.textTheme.titleMedium),
            const SizedBox(height: 8),
            Text(sentence),
            if (action != null)
              Align(alignment: Alignment.centerRight, child: action),
          ],
        ),
      ),
    );
  }
}
