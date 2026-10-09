import 'dart:async';

import 'package:checks/checks.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/core/core_bindings.dart' hide Card;
import 'package:keepclone/notes/editor/note_editor_screen.dart';
import 'package:keepclone/notes/editor/widgets/copy_notice_line.dart';

import '../../support/fake_core_client.dart';
import 'note_fixture.dart';

const _copyId = 'copy-1';
const _noteId = 'note-1';

const _horizon = CopyNotice(cause: NoticeCause.horizon, noteId: _noteId);

/// The kept copy's line in its editor (ADR-0027): the copy says why it
/// is a copy, by its cause, and leads to the note it was made from while
/// the core says this device holds it.
void main() {
  testWidgets('a copy kept because the device was away says so and offers '
      'the note', (tester) async {
    final world = _World({
      _copyId: noteSaying('mine', copyNotice: _horizon),
      _noteId: noteSaying('theirs'),
    });

    await world.open(tester, _copyId);

    expect(find.text(copyNoticeLine(NoticeCause.horizon)), findsOneWidget);
    expect(find.text(openTheNoteLabel), findsOneWidget);
    expect(
      find.text(copyNoticeLine(NoticeCause.deletedElsewhere)),
      findsNothing,
    );
  });

  testWidgets('a copy kept because the note was deleted elsewhere says so '
      'and offers nothing to open', (tester) async {
    final world = _World({
      _copyId: noteSaying(
        'mine',
        copyNotice: const CopyNotice(cause: NoticeCause.deletedElsewhere),
      ),
    });

    await world.open(tester, _copyId);

    expect(
      find.text(copyNoticeLine(NoticeCause.deletedElsewhere)),
      findsOneWidget,
    );
    expect(find.text(copyNoticeLine(NoticeCause.horizon)), findsNothing);
    expect(find.text(openTheNoteLabel), findsNothing);
  });

  testWidgets('a copy whose note is gone offers nothing to open', (
    tester,
  ) async {
    final world = _World({
      _copyId: noteSaying(
        'mine',
        copyNotice: const CopyNotice(cause: NoticeCause.horizon),
      ),
    });

    await world.open(tester, _copyId);

    expect(find.text(copyNoticeLine(NoticeCause.horizon)), findsOneWidget);
    expect(find.text(openTheNoteLabel), findsNothing);
  });

  testWidgets('an ordinary note says nothing about copies', (tester) async {
    final world = _World({_noteId: noteSaying('theirs')});

    await world.open(tester, _noteId);

    expect(find.byType(CopyNoticeLine), findsNothing);
    expect(find.text(openTheNoteLabel), findsNothing);
  });

  testWidgets('Open the note opens the note over the copy, and back returns '
      'to the copy', (tester) async {
    final world = _World({
      _copyId: noteSaying('mine', copyNotice: _horizon),
      _noteId: noteSaying('theirs'),
    });
    await world.open(tester, _copyId);

    await tester.tap(find.text(openTheNoteLabel));
    await tester.pumpAndSettle();

    final top = tester.widget<NoteEditorScreen>(
      find.byType(NoteEditorScreen).last,
    );
    check(top.noteId).equals(_noteId);
    expect(find.text('theirs'), findsOneWidget);
    check(
      world.core.commands.whereType<Command_AcknowledgeNotice>(),
      because: 'reading the note answers nothing of the review',
    ).isEmpty();

    await tester.pageBack();
    await tester.pumpAndSettle();

    expect(find.byType(NoteEditorScreen), findsOneWidget);
    expect(find.text('mine'), findsOneWidget);
    expect(find.text(copyNoticeLine(NoticeCause.horizon)), findsOneWidget);
  });

  testWidgets('back from a note deleted for good there leaves the copy '
      'offering nothing to open', (tester) async {
    final world = _World({
      _copyId: noteSaying('mine', copyNotice: _horizon),
      _noteId: noteSaying('theirs'),
    });
    await world.open(tester, _copyId);
    await tester.tap(find.text(openTheNoteLabel));
    await tester.pumpAndSettle();

    world.notes[_copyId] = noteSaying(
      'mine',
      copyNotice: const CopyNotice(cause: NoticeCause.horizon),
    );
    await tester.pageBack();
    await tester.pumpAndSettle();

    expect(find.text(copyNoticeLine(NoticeCause.horizon)), findsOneWidget);
    expect(find.text(openTheNoteLabel), findsNothing);
  });

  testWidgets('a copy in the trash keeps its line, and its button opens the '
      'note rather than saying the copy takes no edit', (tester) async {
    final world = _World({
      _copyId: noteSaying('mine', copyNotice: _horizon, trashedAt: 1700000000),
      _noteId: noteSaying('theirs'),
    });
    await world.open(tester, _copyId);
    expect(find.text(copyNoticeLine(NoticeCause.horizon)), findsOneWidget);

    await tester.tap(find.text(openTheNoteLabel));
    await tester.pumpAndSettle();

    final top = tester.widget<NoteEditorScreen>(
      find.byType(NoteEditorScreen).last,
    );
    check(top.noteId).equals(_noteId);
    expect(find.byType(SnackBar), findsNothing);
  });

  testWidgets('an answered review takes the line away while the copy is '
      'open', (tester) async {
    final world = _World({
      _copyId: noteSaying('mine', copyNotice: _horizon),
      _noteId: noteSaying('theirs'),
    });
    await world.open(tester, _copyId);

    world.notes[_copyId] = noteSaying('mine');
    world.core.raise(
      const CoreEvent.noteChanged(
        noteId: _copyId,
        origin: Origin.local(commandId: 99),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byType(CopyNoticeLine), findsNothing);
  });
}

/// The core holding [notes] by id: each opens and reads while it is
/// there, and a note it does not hold is refused as the core refuses it.
final class _World {
  _World(Map<String, Note> notes) : notes = {...notes};

  final Map<String, Note> notes;

  late final core = FakeCoreClient(
    answering: (command) => switch (command) {
      Command_OpenNote(:final noteId) when !notes.containsKey(noteId) =>
        Reply.refused(failure: Failure.noSuchNote(noteId: noteId)),
      Command_Note(:final noteId) when notes[noteId] != null => Reply.noteRead(
        note: notes[noteId]!,
      ),
      Command_Note(:final noteId) => Reply.refused(
        failure: Failure.noSuchNote(noteId: noteId),
      ),
      Command_HoldCaret() => const Reply.caretHeld(anchorId: 1),
      Command_ResolveCaret() => const Reply.refused(
        failure: Failure.noSuchAnchor(anchorId: 1),
      ),
      _ => const Reply.done(),
    },
  );

  /// The editor on [noteId], pushed over a page as the list pushes it.
  Future<void> open(WidgetTester tester, String noteId) async {
    addTearDown(core.close);
    await tester.pumpWidget(const MaterialApp(home: Scaffold()));
    final navigator = tester.state<NavigatorState>(find.byType(Navigator));
    // The route completes only when it is popped.
    unawaited(
      navigator.push(
        MaterialPageRoute<void>(
          builder: (_) => NoteEditorScreen(core: core, noteId: noteId),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }
}
