import 'package:checks/checks.dart';
import 'package:flutter/material.dart' hide Card;
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/core/core_bindings.dart';
import 'package:keepclone/notes/editor/note_editor_screen.dart';
import 'package:keepclone/notes/list/notes_list_screen.dart';

import '../../support/fake_core_client.dart';
import '../editor/note_fixture.dart';

const _oneBack = 'A deleted note was changed on another device, so it is back.';

/// What the list says when the core names deleted notes a refused delete
/// brought back: one sentence, with Open for one note, over whatever
/// route is on top, and nothing kept of it.
void main() {
  testWidgets('one note back says so, and Open shows the editor on it', (
    tester,
  ) async {
    final account = _Account(cards: [_card('a'), _card('milk')]);
    await account.pump(tester);

    account.core.raise(const CoreEvent.deletedNotesReturned(noteIds: ['milk']));
    await tester.pumpAndSettle();

    expect(find.text(_oneBack), findsOneWidget);
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    final editor = tester.widget<NoteEditorScreen>(
      find.byType(NoteEditorScreen),
    );
    check(editor.noteId).equals('milk');
    final opened = account.core.commands.whereType<Command_OpenNote>();
    check(opened.map((command) => command.noteId)).deepEquals(['milk']);
  });

  testWidgets('several notes back are counted, with nothing to open', (
    tester,
  ) async {
    final account = _Account(cards: [_card('a')]);
    await account.pump(tester);

    account.core.raise(
      const CoreEvent.deletedNotesReturned(noteIds: ['a', 'b', 'c']),
    );
    await tester.pumpAndSettle();

    expect(
      find.text(
        '3 deleted notes were changed on another device, so they are back.',
      ),
      findsOneWidget,
    );
    expect(find.byType(SnackBarAction), findsNothing);
  });

  testWidgets('a note back while an editor covers the list is said over '
      'the editor', (tester) async {
    final account = _Account(cards: [_card('a')]);
    await account.pump(tester);
    await tester.tap(find.text('a'));
    await tester.pumpAndSettle();

    account.core.raise(const CoreEvent.deletedNotesReturned(noteIds: ['milk']));
    await tester.pumpAndSettle();

    final overTheEditor = find.descendant(
      of: find.byType(NoteEditorScreen),
      matching: find.text(_oneBack),
    );
    expect(overTheEditor, findsOneWidget);
  });

  testWidgets('a note back replaces the message already showing', (
    tester,
  ) async {
    final account = _Account(cards: [_card('a')]);
    await account.pump(tester);
    account.core.raise(
      const CoreEvent.deletedNotesReturned(noteIds: ['a', 'b']),
    );
    await tester.pumpAndSettle();
    const earlier =
        '2 deleted notes were changed on another device, so they are back.';
    expect(find.text(earlier), findsOneWidget);

    account.core.raise(const CoreEvent.deletedNotesReturned(noteIds: ['milk']));
    await tester.pumpAndSettle();

    expect(find.text(_oneBack), findsOneWidget);
    expect(find.text(earlier), findsNothing);
  });

  testWidgets('an event naming no note says nothing', (tester) async {
    final account = _Account(cards: [_card('a')]);
    await account.pump(tester);

    account.core.raise(const CoreEvent.deletedNotesReturned(noteIds: []));
    await tester.pumpAndSettle();

    expect(find.byType(SnackBar), findsNothing);
  });
}

Card _card(String id) => Card(
  id: id,
  title: id,
  preview: const CardPreview(lines: [], tickedCount: 0, truncated: false),
  pinned: false,
  archived: false,
  labels: const [],
  showsCheckboxes: false,
  attachments: const [],
);

/// A core answering one view of [cards] and opening any note as an
/// empty one: the list and the editor it pushes need no more.
final class _Account {
  _Account({required this.cards});

  final List<Card> cards;

  late final core = FakeCoreClient(answering: _answer);

  Future<void> pump(WidgetTester tester) async {
    tester.view.physicalSize = const Size(400, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    addTearDown(core.close);
    await tester.pumpWidget(
      MaterialApp(
        home: NotesListScreen(
          core: core,
          onAccount: () async {},
          onSettings: () async {},
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Reply _answer(Command command) => switch (command) {
    Command_Settings() => const Reply.settings(
      settings: Settings(
        account: AccountSettings(
          snapshotCadenceSeconds: 60,
          recoveryKitSaved: true,
        ),
        device: DeviceSettings(
          noteSort: ViewSort.manual(),
          noteLayout: NoteLayout.grid,
        ),
      ),
    ),
    Command_OpenView() => const Reply.viewOpened(viewId: 'view-1'),
    Command_CloseView() => const Reply.viewClosed(),
    Command_ViewCount() => Reply.counted(
      count: cards.length,
      pinnedCount: 0,
      archivedCount: 0,
    ),
    Command_ViewWindow(:final offset, :final count) => Reply.window(
      cards: cards.skip(offset).take(count).toList(growable: false),
    ),
    Command_Labels() => const Reply.labels(labels: []),
    Command_Note() => Reply.noteRead(note: noteSaying('')),
    _ => const Reply.done(),
  };
}
