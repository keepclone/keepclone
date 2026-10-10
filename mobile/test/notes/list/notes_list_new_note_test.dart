import 'package:checks/checks.dart';
import 'package:flutter/material.dart' hide Card;
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/core/core_bindings.dart';
import 'package:keepclone/core/core_client.dart';
import 'package:keepclone/notes/editor/note_editor_screen.dart';
import 'package:keepclone/notes/editor/widgets/note_label_chips.dart';
import 'package:keepclone/notes/list/notes_list_screen.dart';

import '../../support/fake_core_client.dart';
import '../../support/withholding_core.dart';
import '../editor/note_fixture.dart';

/// A phone-sized window, tall enough that the drawer is drawn whole.
const _screen = Size(400, 900);

const _made = 'made-1';
const _work = 'l-work';

/// What the bridge fails a command with once the core is gone.
const _stopped = CoreUnavailable(
  kind: CoreUnavailableKind.stopped,
  message: 'the core is gone',
);

/// A core with one label, Work, and no notes until the list's `+`
/// makes one. Which notes a filter admits is this fake's, standing in
/// for the core's: the new note is in Notes, and in Work's view once
/// `AddLabel` put it there, and only in Trash once trashed. It is never
/// archived, so Archive holds nothing.
final class _Keep {
  _Keep({
    this.labelRefusal,
    this.goneAtLabel = false,
    this.firstCreateRefusal,
    this.goneAtFirstCreate = false,
    this.goneAtFirstRead = false,
  });

  /// Whether the editor's first read of the note is refused as a note
  /// gone from the account, so that editor closes itself. Every later
  /// read is answered.
  final bool goneAtFirstRead;

  var _reads = 0;

  /// What the first `CreateNote` is refused with, or null to take it.
  /// Every later one is taken.
  final Failure? firstCreateRefusal;

  /// Whether the first `CreateNote` finds the core gone, so its reply
  /// fails with `CoreUnavailable(stopped)`. Every later one is taken.
  final bool goneAtFirstCreate;

  var _creates = 0;

  /// What `AddLabel` is refused with, or null to take it.
  final Failure? labelRefusal;

  /// Whether `AddLabel` finds the core gone, so its reply fails with
  /// `CoreUnavailable(stopped)`.
  final bool goneAtLabel;

  var _opened = 0;
  final _filters = <String, ViewFilter>{};

  var _created = false;
  var _labelled = false;
  var _written = false;
  var _trashed = false;

  late final core = FakeCoreClient(answering: _answer);

  List<Command> get commands => core.commands;

  List<Card> _in(ViewFilter filter) => [
    if (_created &&
        switch (filter) {
          ViewFilter_Notes() => !_trashed,
          ViewFilter_Label(:final labelId) =>
            !_trashed && _labelled && labelId == _work,
          ViewFilter_Archive() => false,
          ViewFilter_Trash() => _trashed,
        })
      Card(
        id: _made,
        title: _written ? 'Shopping' : '',
        preview: const CardPreview(lines: [], tickedCount: 0, truncated: false),
        pinned: false,
        archived: false,
        labels: [if (_labelled) 'Work'],
        showsCheckboxes: false,
        attachments: const [],
      ),
  ];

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
    Command_Labels() => const Reply.labels(
      labels: [Label(id: _work, name: 'Work', trashed: false, aliases: [])],
    ),
    Command_TrashWindow() => const Reply.trashWindow(days: 30),
    Command_OpenView(:final filter) => _open(filter),
    Command_CloseView() => const Reply.viewClosed(),
    Command_ViewCount(:final viewId) => Reply.counted(
      count: _in(_filters[viewId]!).length,
      pinnedCount: 0,
      archivedCount: 0,
    ),
    Command_ViewWindow(:final viewId, :final offset, :final count) =>
      Reply.window(
        cards: _in(_filters[viewId]!).skip(offset).take(count).toList(),
      ),
    Command_CreateNote() => _create(),
    Command_AddLabel(:final noteId, :final labelId) => _label(noteId, labelId),
    Command_Note() => _read(),
    Command_Edit() => _write(),
    Command_Trash(:final noteId) ||
    Command_Restore(:final noteId) ||
    Command_DeleteForever(:final noteId) when !_holds(noteId) => Reply.refused(
      failure: Failure.noSuchNote(noteId: noteId),
    ),
    Command_Trash() => _trash(),
    _ => const Reply.done(),
  };

  Reply _open(ViewFilter filter) {
    final viewId = 'view-${++_opened}';
    _filters[viewId] = filter;
    return Reply.viewOpened(viewId: viewId);
  }

  Reply _create() {
    if (++_creates == 1) {
      if (goneAtFirstCreate) throw _stopped;
      final refusal = firstCreateRefusal;
      if (refusal != null) return Reply.refused(failure: refusal);
    }
    _created = true;
    _changed();
    return const Reply.noteCreated(noteId: _made);
  }

  Reply _read() {
    if (++_reads == 1 && goneAtFirstRead) {
      return const Reply.refused(failure: Failure.noSuchNote(noteId: _made));
    }
    return Reply.noteRead(
      note: noteSaying(
        '',
        title: _written ? 'Shopping' : '',
        labels: [if (_labelled) 'Work'],
      ),
    );
  }

  Reply _label(String noteId, String labelId) {
    if (goneAtLabel) throw _stopped;
    final refusal = labelRefusal;
    if (refusal != null) return Reply.refused(failure: refusal);
    if (noteId == _made && labelId == _work) _labelled = true;
    _changed();
    return const Reply.done();
  }

  Reply _write() {
    _written = true;
    _changed();
    return const Reply.edited(
      changed: true,
      automatic: false,
      canUndo: true,
      canRedo: false,
    );
  }

  /// Whether this core holds [noteId]: only the one note, once made. The
  /// core refuses a note-naming command for any other `NoSuchNote`.
  bool _holds(String noteId) => noteId == _made && _created;

  Reply _trash() {
    _trashed = true;
    _changed();
    return const Reply.done();
  }

  /// Closes the event stream. The editor a test leaves open still
  /// trashes its empty note as the tree is torn down, after this.
  Future<void> close() {
    _closed = true;
    return core.close();
  }

  var _closed = false;

  /// The core reprojecting the view last opened, as it does for every
  /// write that moves a note in or out of it.
  void _changed() {
    if (_opened == 0 || _closed) return;
    core.raisesNext.add(
      CoreEvent.viewChanged(
        viewId: 'view-$_opened',
        from: 0,
        to: 1,
        origin: const Origin.local(commandId: 1),
      ),
    );
  }
}

Future<void> _pump(WidgetTester tester, _Keep keep, {CoreClient? over}) async {
  tester.view.physicalSize = _screen;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  addTearDown(keep.close);
  await tester.pumpWidget(
    MaterialApp(
      home: NotesListScreen(
        core: over ?? keep.core,
        onAccount: () async {},
        onSettings: () async {},
      ),
    ),
  );
  await tester.pumpAndSettle();
}

/// Opens the drawer and chooses the destination titled [title].
Future<void> _choose(WidgetTester tester, String title) async {
  await tester.tap(find.byTooltip('Open navigation menu'));
  await tester.pumpAndSettle();
  await tester.tap(
    find.descendant(of: find.byType(Drawer), matching: find.text(title)),
  );
  await tester.pumpAndSettle();
}

Future<void> _plus(WidgetTester tester) async {
  await tester.tap(find.byTooltip('New note'));
  await tester.pumpAndSettle();
}

Future<void> _back(WidgetTester tester) async {
  await tester.binding.handlePopRoute();
  await tester.pumpAndSettle();
}

Finder get _workChip => find.descendant(
  of: find.byType(NoteLabelChips),
  matching: find.text('Work'),
);

Finder get _card => find.descendant(
  of: find.byType(NotesListScreen),
  matching: find.text('Shopping'),
);

/// Every editor pushed, one under another included: an opaque route
/// under another is offstage, and a default finder skips it.
Finder get _editors => find.byType(NoteEditorScreen, skipOffstage: false);

/// Two taps on `+`, a frame apart: the second lands while the path the
/// first started is still out.
Future<void> _plusTwice(WidgetTester tester) async {
  await tester.tap(find.byTooltip('New note'));
  await tester.pump();
  await tester.tap(find.byTooltip('New note'));
  await tester.pump();
}

int _indexOf(List<Command> commands, Command command) =>
    commands.indexOf(command);

void main() {
  group("+ in a label's view", () {
    testWidgets('labels the new note after making it and before the editor '
        'opens it', (tester) async {
      final keep = _Keep();
      await _pump(tester, keep);
      await _choose(tester, 'Work');

      await _plus(tester);

      final created = _indexOf(keep.commands, const Command.createNote());
      final labelled = _indexOf(
        keep.commands,
        const Command.addLabel(noteId: _made, labelId: _work),
      );
      final opened = _indexOf(
        keep.commands,
        const Command.openNote(noteId: _made),
      );
      check(created).isGreaterOrEqual(0);
      check(labelled).isGreaterThan(created);
      check(opened).isGreaterThan(labelled);
    });

    testWidgets('opens no editor while the label is still being put on', (
      tester,
    ) async {
      final keep = _Keep();
      final holding = WithholdingCore(
        keep.core,
        withholds: (command) => command is Command_AddLabel,
      );
      await _pump(tester, keep, over: holding);
      await _choose(tester, 'Work');

      await tester.tap(find.byTooltip('New note'));
      await tester.pumpAndSettle();

      check(
        keep.commands,
      ).not((it) => it.contains(const Command.openNote(noteId: _made)));
      expect(find.byType(NoteEditorScreen), findsNothing);

      holding.release();
      await tester.pumpAndSettle();

      expect(find.byType(NoteEditorScreen), findsOneWidget);
      expect(_workChip, findsOneWidget);
    });

    testWidgets("draws the label's chip on the empty note before a key is "
        'pressed', (tester) async {
      final keep = _Keep();
      await _pump(tester, keep);
      await _choose(tester, 'Work');

      await _plus(tester);

      expect(find.byType(NoteEditorScreen), findsOneWidget);
      check(keep.commands.whereType<Command_Edit>()).isEmpty();
      expect(_workChip, findsOneWidget);
    });

    testWidgets('left empty, the note is discarded and it says so', (
      tester,
    ) async {
      final keep = _Keep();
      await _pump(tester, keep);
      await _choose(tester, 'Work');
      await _plus(tester);

      await _back(tester);

      check(
        keep.commands.whereType<Command_Trash>().map((trash) => trash.noteId),
      ).deepEquals([_made]);
      expect(find.text('Empty note discarded'), findsOneWidget);
    });

    testWidgets("written in, the note stays and is in the label's view on "
        'return', (tester) async {
      final keep = _Keep();
      await _pump(tester, keep);
      await _choose(tester, 'Work');
      await _plus(tester);

      await tester.enterText(
        find.widgetWithText(TextField, 'Title'),
        'Shopping',
      );
      await tester.pumpAndSettle();
      await _back(tester);

      check(keep.commands.whereType<Command_Trash>()).isEmpty();
      expect(find.byType(NoteEditorScreen), findsNothing);
      expect(_card, findsOneWidget);
    });
  });

  group('+ outside a label view', () {
    for (final title in ['Notes', 'Archive']) {
      testWidgets('in $title, after a visit to a label, sends no label', (
        tester,
      ) async {
        final keep = _Keep();
        await _pump(tester, keep);
        await _choose(tester, 'Work');
        await _choose(tester, title);

        await _plus(tester);

        expect(find.byType(NoteEditorScreen), findsOneWidget);
        check(keep.commands.whereType<Command_AddLabel>()).isEmpty();
      });
    }
  });

  group('a label the core will not put on', () {
    final refusals = {
      'refused': (
        () => _Keep(labelRefusal: const Failure.noSuchNote(noteId: _made)),
        '1 note could not be labelled. Try again.',
      ),
      'refused as signed out': (
        () => _Keep(labelRefusal: const Failure.signedOut()),
        'This device is no longer signed in to the account.',
      ),
      'refused as full': (
        () => _Keep(labelRefusal: const Failure.accountFull()),
        'This account is full. Empty the trash, or remove some pictures.',
      ),
      'lost to a gone core': (
        () => _Keep(goneAtLabel: true),
        'The app could not reach its own core. Try again.',
      ),
    };
    for (final MapEntry(key: how, value: (keepOf, sentence))
        in refusals.entries) {
      testWidgets('$how, still opens the bare note and says so', (
        tester,
      ) async {
        final keep = keepOf();
        await _pump(tester, keep);
        await _choose(tester, 'Work');

        await _plus(tester);

        check(keep.commands).contains(const Command.openNote(noteId: _made));
        expect(find.byType(NoteEditorScreen), findsOneWidget);
        expect(_workChip, findsNothing);
        expect(find.text(sentence), findsOneWidget);
      });
    }

    testWidgets('refused, then back with nothing written: the discard '
        'replaces the refusal at once', (tester) async {
      final keep = _Keep(labelRefusal: const Failure.noSuchNote(noteId: _made));
      await _pump(tester, keep);
      await _choose(tester, 'Work');
      await _plus(tester);
      expect(
        find.text('1 note could not be labelled. Try again.'),
        findsOneWidget,
      );

      await _back(tester);

      expect(find.byType(NoteEditorScreen), findsNothing);
      expect(find.text('Empty note discarded'), findsOneWidget);
      expect(
        find.text('1 note could not be labelled. Try again.'),
        findsNothing,
      );
    });
  });

  group('+ tapped twice in quick succession', () {
    testWidgets('while the note is being made, makes one note and opens one '
        'editor', (tester) async {
      final keep = _Keep();
      final holding = WithholdingCore(
        keep.core,
        withholds: (command) => command is Command_CreateNote,
      );
      await _pump(tester, keep, over: holding);

      await _plusTwice(tester);
      holding.release();
      await tester.pumpAndSettle();

      expect(_editors, findsOneWidget);
      check(keep.commands.whereType<Command_CreateNote>()).length.equals(1);
    });

    testWidgets("in a label's view, while the label is being put on, makes "
        'one note, labels it once and opens one editor', (tester) async {
      final keep = _Keep();
      final holding = WithholdingCore(
        keep.core,
        withholds: (command) => command is Command_AddLabel,
      );
      await _pump(tester, keep, over: holding);
      await _choose(tester, 'Work');

      await _plusTwice(tester);
      holding.release();
      await tester.pumpAndSettle();

      expect(_editors, findsOneWidget);
      check(keep.commands.whereType<Command_CreateNote>()).length.equals(1);
      check(keep.commands.whereType<Command_AddLabel>()).length.equals(1);
    });
  });

  group('after a + that has ended, the next + makes a note and opens it', () {
    final endings = {
      'refused': () => _Keep(firstCreateRefusal: const Failure.accountFull()),
      'lost to a gone core': () => _Keep(goneAtFirstCreate: true),
      'whose editor closed itself on a gone note': () =>
          _Keep(goneAtFirstRead: true),
    };
    for (final MapEntry(key: how, value: keepOf) in endings.entries) {
      testWidgets('one $how', (tester) async {
        final keep = keepOf();
        await _pump(tester, keep);
        await _plus(tester);
        expect(_editors, findsNothing);

        await _plus(tester);

        check(keep.commands.whereType<Command_CreateNote>()).length.equals(2);
        expect(_editors, findsOneWidget);
      });
    }

    testWidgets('one whose editor was left with back', (tester) async {
      final keep = _Keep();
      await _pump(tester, keep);
      await _plus(tester);
      await _back(tester);
      expect(_editors, findsNothing);

      await _plus(tester);

      check(keep.commands.whereType<Command_CreateNote>()).length.equals(2);
      expect(_editors, findsOneWidget);
    });
  });

  test('the fake refuses a Trash, Restore or DeleteForever naming a note '
      'it does not hold, as the core does', () async {
    final keep = _Keep();
    await keep.core.send(const Command.createNote()).reply;
    const other = 'note-2';

    final answers = [
      for (final command in const [
        Command.trash(noteId: other),
        Command.restore(noteId: other),
        Command.deleteForever(noteId: other),
      ])
        await keep.core.send(command).reply,
    ];

    check(answers).deepEquals([
      for (var i = 0; i < 3; i++)
        const Reply.refused(failure: Failure.noSuchNote(noteId: other)),
    ]);
  });
}
