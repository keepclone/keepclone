import 'package:checks/checks.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart' hide Card;
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/core/core_bindings.dart';
import 'package:keepclone/core/core_client.dart';
import 'package:keepclone/notes/editor/note_editor_screen.dart';
import 'package:keepclone/notes/list/notes_list_screen.dart';
import 'package:keepclone/notes/list/trash_view.dart';
import 'package:keepclone/notes/list/widgets/note_card.dart';
import 'package:keepclone/notes/list/widgets/read_refused_banner.dart';
import 'package:keepclone/notes/list/widgets/selection_app_bar.dart';
import 'package:keepclone/notes/list/widgets/trash_card_actions.dart';
import 'package:keepclone/shared/trouble_panel.dart';

import '../../support/fake_core_client.dart';
import '../../support/withholding_core.dart';

const _screen = Size(400, 900);

/// One note as this test's core keeps it.
final class _Note {
  _Note(this.id, {this.title, this.labels = const [], this.lines = 0});

  final String id;
  final String? title;
  final List<String> labels;
  final int lines;
  bool trashed = true;

  Card get card => Card(
    id: id,
    title: title ?? id,
    preview: CardPreview(
      lines: [
        for (var line = 0; line < lines; line++)
          PreviewLine(
            runs: [
              PreviewRun(
                text: 'line $line of $id, long enough to wrap in a column',
                bold: false,
                italic: false,
                underline: false,
              ),
            ],
            heading: Heading.none,
            indented: false,
          ),
      ],
      tickedCount: 0,
      truncated: false,
    ),
    pinned: false,
    archived: false,
    labels: labels,
    showsCheckboxes: false,
    attachments: const [],
  );
}

/// A core small enough to read: trashed notes that a restore or a
/// delete forever changes, and one `ViewChanged` raised per write before
/// its reply — which is how the real core reprojects an open view.
///
/// Which notes a filter admits is this fake's, standing in for the
/// core's; the screen under test decides nothing about it. Trash holds
/// the trashed notes and Notes the others. No note here is archived or
/// carries a label id, as `Labels` answers none, so Archive and a
/// label's view hold nothing; the label names on a card only draw its
/// chips.
final class _Trash {
  _Trash(this.notes);

  final List<_Note> notes;

  var windowDays = 30;
  var refusingWindow = false;

  /// The editor is answered a checklist rather than a line of text.
  var noteIsAChecklist = false;

  /// What `ViewCount` of a trash view says the pinned section is. The
  /// core answers 0 for the trash; a test sets it to show the screen
  /// does not read it. Every other view answers 0, as no note is pinned.
  var pinnedCount = 0;

  /// Notes whose every write is refused, and what with.
  final refusing = <String>{};
  Failure? refusingWith;

  /// Notes this device holds a newer row of that it cannot read yet.
  final heldUnread = <String>{};

  /// What `ViewCount` of a trash view is refused with, or null to answer
  /// it. Every other view is counted, so the list opens before.
  Failure? refusingTrashCount;

  var _opened = 0;
  final filters = <String, ViewFilter>{};
  final closed = <String>[];

  late final core = FakeCoreClient(answering: _answer);

  String get viewId => 'view-$_opened';

  List<_Note> _in(ViewFilter filter) => [
    for (final note in notes)
      if (switch (filter) {
        ViewFilter_Notes() => !note.trashed,
        ViewFilter_Archive() || ViewFilter_Label() => false,
        ViewFilter_Trash() => note.trashed,
      })
        note,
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
    Command_TrashWindow() when refusingWindow => const Reply.refused(
      failure: Failure.internal(message: 'core-words'),
    ),
    Command_TrashWindow() => Reply.trashWindow(days: windowDays),
    Command_OpenView(:final filter) => _open(filter),
    Command_CloseView(:final viewId) => _close(viewId),
    Command_ViewCount(:final viewId)
        when refusingTrashCount != null &&
            filters[viewId] is ViewFilter_Trash =>
      Reply.refused(failure: refusingTrashCount!),
    Command_ViewCount(:final viewId) => Reply.counted(
      count: _in(filters[viewId]!).length,
      pinnedCount: filters[viewId] is ViewFilter_Trash ? pinnedCount : 0,
      archivedCount: 0,
    ),
    Command_ViewWindow(:final viewId, :final offset, :final count) =>
      Reply.window(
        cards: [
          for (final note in _in(filters[viewId]!).skip(offset).take(count))
            note.card,
        ],
      ),
    Command_Restore(:final noteId) => _write(
      noteId,
      (note) => note.trashed = false,
    ),
    Command_DeleteForever(:final noteId) => _deleteForever(noteId),
    Command_Note(:final noteId) => Reply.noteRead(
      note: noteIsAChecklist ? _checklist : _noteOf(noteId),
    ),
    Command_Labels() => const Reply.labels(labels: []),
    _ => const Reply.done(),
  };

  Reply _open(ViewFilter filter) {
    filters['view-${++_opened}'] = filter;
    return Reply.viewOpened(viewId: viewId);
  }

  Reply _close(String viewId) {
    closed.add(viewId);
    return const Reply.viewClosed();
  }

  /// The core's rules: a note outside the trash, and then one this device
  /// holds an unread row of, is refused and kept, and no view is told
  /// anything.
  Reply _deleteForever(String noteId) {
    final held = notes.where((note) => note.id == noteId);
    if (held.isNotEmpty && !held.first.trashed) {
      return Reply.refused(failure: Failure.noteNotInTrash(noteId: noteId));
    }
    if (heldUnread.contains(noteId)) {
      return Reply.refused(
        failure: Failure.noteHasUnreadChange(noteId: noteId),
      );
    }
    return _write(noteId, notes.remove);
  }

  Reply _write(String noteId, void Function(_Note note) change) {
    if (refusing.contains(noteId)) {
      return Reply.refused(
        failure: refusingWith ?? Failure.noSuchNote(noteId: noteId),
      );
    }
    change(notes.firstWhere((note) => note.id == noteId));
    core.raisesNext.add(
      CoreEvent.viewChanged(
        viewId: viewId,
        from: 0,
        to: notes.length + 1,
        origin: const Origin.local(commandId: 1),
      ),
    );
    return const Reply.done();
  }

  /// `milk` open and `bread` ticked, in the two sections the core
  /// answers — given, never worked out from the lines.
  static const _checklist = Note(
    view: 0,
    title: 'Shopping',
    lines: [
      Line(
        spans: [
          Span(text: 'milk', bold: false, italic: false, underline: false),
        ],
        heading: Heading.none,
        checked: false,
        indented: false,
      ),
      Line(
        spans: [
          Span(text: 'bread', bold: false, italic: false, underline: false),
        ],
        heading: Heading.none,
        checked: true,
        indented: false,
      ),
    ],
    labels: [],
    attachments: [],
    showsCheckboxes: true,
    uncheckedRows: [
      ChecklistRow(line: 0, id: '0', parent: null, context: false),
    ],
    checkedRows: [ChecklistRow(line: 1, id: '1', parent: null, context: false)],
    pinned: false,
    archived: false,
    trashedAt: 1700000000,
    canUndo: false,
    canRedo: false,
  );

  static Note _noteOf(String noteId) => Note(
    view: 0,
    title: noteId,
    lines: [
      Line(
        spans: const [
          Span(text: 'milk', bold: false, italic: false, underline: false),
        ],
        heading: Heading.none,
        checked: false,
        indented: false,
      ),
    ],
    labels: const [],
    attachments: const [],
    showsCheckboxes: false,
    uncheckedRows: const [],
    checkedRows: const [],
    pinned: false,
    archived: false,
    trashedAt: 1700000000,
    canUndo: false,
    canRedo: false,
  );

  List<T> sentSince<T extends Command>(int from) =>
      core.commands.skip(from).whereType<T>().toList();
}

/// The list pushed over a host, so a test can take it off the navigator, and
/// the drawer's Trash chosen on it — in [columnCount] columns, which the
/// list's own toggle sets before the trash is shown.
Future<void> _pump(
  WidgetTester tester,
  CoreClient core, {
  Size size = _screen,
  int columnCount = 2,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(MaterialApp(home: _Host(screen: _listOver(core))));
  await tester.tap(find.text('open the list'));
  await tester.pumpAndSettle();
  if (columnCount == 1) {
    await tester.tap(find.byTooltip('List view'));
    await tester.pumpAndSettle();
  }
  await _choose(tester, 'Trash');
}

NotesListScreen _listOver(CoreClient core) => NotesListScreen(
  core: core,
  onAccount: () async {},
  onSettings: () async {},
);

/// Opens the drawer and chooses the destination titled [title].
Future<void> _choose(WidgetTester tester, String title) async {
  await tester.tap(find.byTooltip('Open navigation menu'));
  await tester.pumpAndSettle();
  await tester.tap(
    find.descendant(of: find.byType(Drawer), matching: find.text(title)),
  );
  await tester.pumpAndSettle();
}

/// The route the host last pushed the list on, so a test can take the
/// screen away while a question it asked is still up.
Route<void>? _listRoute;

/// Takes the list off the navigator from under whatever is above it —
/// what a sign-out does to a screen with a dialog open over it.
Future<void> _removeTheList(WidgetTester tester) async {
  tester
      .state<NavigatorState>(find.byType(Navigator).first)
      .removeRoute(_listRoute!);
  await tester.pump();
}

class _Host extends StatelessWidget {
  const _Host({required this.screen});

  final Widget screen;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Center(
        child: FilledButton(
          onPressed: () => Navigator.of(
            context,
          ).push(_listRoute = MaterialPageRoute<void>(builder: (_) => screen)),
          child: const Text('open the list'),
        ),
      ),
    );
  }
}

Finder _action(String tooltip, String noteId) => find.descendant(
  of: find.byKey(ValueKey('trash-cell-$noteId')),
  matching: find.byTooltip(tooltip),
);

Future<void> _emptyTheTrash(WidgetTester tester) async {
  await tester.tap(find.byTooltip('More options'));
  await tester.pumpAndSettle();
  await tester.tap(find.text('Empty trash'));
  await tester.pumpAndSettle();
}

void main() {
  group('the view', () {
    testWidgets('is opened under the Trash filter and closed on leaving '
        'it', (tester) async {
      final trash = _Trash([_Note('a')]);
      await _pump(tester, trash.core);
      final trashView = trash.viewId;

      check(
        trash.core.commands.whereType<Command_OpenView>().last.filter,
      ).equals(const ViewFilter.trash());
      expect(find.text('a'), findsOneWidget);

      await _choose(tester, 'Notes');

      check(trash.closed).contains(trashView);
      check(trash.closed).not((it) => it.contains(trash.viewId));
    });

    testWidgets('states the window TrashWindow answered, not seven days', (
      tester,
    ) async {
      final trash = _Trash([_Note('a')])..windowDays = 30;
      await _pump(tester, trash.core);

      expect(
        find.text('Notes in Trash are deleted after 30 days.'),
        findsOneWidget,
      );
      expect(find.textContaining('7 days'), findsNothing);
    });

    /// The seven days are the core's, not a setting (ADR-0013): it
    /// answers Keep's seven, and the banner says so.
    testWidgets('states the seven days the core answers', (tester) async {
      final trash = _Trash([_Note('a')])..windowDays = 7;
      await _pump(tester, trash.core);

      expect(
        find.text('Notes in Trash are deleted after 7 days.'),
        findsOneWidget,
      );
    });

    testWidgets('follows a different window on a re-open', (tester) async {
      final trash = _Trash([_Note('a')])..windowDays = 30;
      await _pump(tester, trash.core);
      await _choose(tester, 'Notes');
      trash.windowDays = 1;

      await _choose(tester, 'Trash');

      expect(
        find.text('Notes in Trash are deleted after 1 day.'),
        findsOneWidget,
      );
    });

    testWidgets('a window that will not read is said, not guessed', (
      tester,
    ) async {
      final trash = _Trash([_Note('a')])..refusingWindow = true;
      await _pump(tester, trash.core);

      expect(
        find.text('How long the trash keeps notes could not be read.'),
        findsOneWidget,
      );
      expect(find.textContaining('deleted after'), findsNothing);
    });

    testWidgets('a window that lands after the screen went touches '
        'nothing', (tester) async {
      final trash = _Trash([_Note('a')]);
      final withheld = WithholdingCore(
        trash.core,
        withholds: (command) => command is Command_TrashWindow,
      );
      await _pump(tester, withheld);

      await tester.pumpWidget(const SizedBox.shrink());
      withheld.release();
      await tester.pumpAndSettle();

      check(tester.takeException()).isNull();
    });

    testWidgets('a read refused over cards held shows them, and says so '
        'above the window line until Try again draws it', (tester) async {
      const sentence = 'The trash could not be read. Try again.';
      final trash = _Trash([_Note('a'), _Note('b')]);
      await _pump(tester, trash.core);
      trash.refusingTrashCount = const Failure.internal(message: 'core-words');

      trash.core.raise(
        CoreEvent.viewChanged(
          viewId: trash.viewId,
          from: 0,
          to: 2,
          origin: const Origin.remote(),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byType(NoteCard), findsNWidgets(2));
      expect(find.byType(TroublePanel), findsNothing);
      expect(find.widgetWithText(ReadRefusedBanner, sentence), findsOneWidget);
      check(
        tester.getTopLeft(find.byType(ReadRefusedBanner)).dy,
      ).isLessThan(tester.getTopLeft(find.textContaining('deleted after')).dy);

      trash.refusingTrashCount = null;
      await tester.tap(find.widgetWithText(TextButton, 'Try again'));
      await tester.pumpAndSettle();
      expect(find.byType(ReadRefusedBanner), findsNothing);
      expect(find.byType(NoteCard), findsNWidgets(2));
    });

    testWidgets('a read refused with nothing held shows the panel, and not '
        'an empty trash', (tester) async {
      final trash = _Trash([_Note('a')])
        ..refusingTrashCount = const Failure.internal(message: 'core-words');

      await _pump(tester, trash.core);

      expect(
        find.widgetWithText(
          TroublePanel,
          'The trash could not be read. Try again.',
        ),
        findsOneWidget,
      );
      expect(find.byType(ReadRefusedBanner), findsNothing);
      expect(find.text('Nothing in Trash'), findsNothing);
    });

    testWidgets('a window refused after the screen went touches nothing', (
      tester,
    ) async {
      final trash = _Trash([_Note('a')])..refusingWindow = true;
      final withheld = WithholdingCore(
        trash.core,
        withholds: (command) => command is Command_TrashWindow,
      );
      await _pump(tester, withheld);

      await tester.pumpWidget(const SizedBox.shrink());
      withheld.release();
      await tester.pumpAndSettle();

      check(tester.takeException()).isNull();
    });

    testWidgets('no card carries a deadline', (tester) async {
      final trash = _Trash([_Note('a'), _Note('b')]);
      await _pump(tester, trash.core);

      for (final card in tester.widgetList<NoteCard>(find.byType(NoteCard))) {
        final words = find.descendant(
          of: find.byWidget(card),
          matching: find.byType(Text),
        );
        for (final text in tester.widgetList<Text>(words)) {
          check(text.data ?? '').not((it) => it.contains('day'));
        }
      }
    });

    testWidgets('draws no Pinned header even when the view counts some', (
      tester,
    ) async {
      final trash = _Trash([_Note('a'), _Note('b')])..pinnedCount = 1;
      await _pump(tester, trash.core);

      expect(find.text('Pinned'), findsNothing);
      expect(find.text('Others'), findsNothing);
      expect(find.byType(NoteCard), findsNWidgets(2));
    });

    testWidgets('an empty trash says so, and offers no Empty trash', (
      tester,
    ) async {
      final trash = _Trash([]);
      await _pump(tester, trash.core);

      expect(find.text('Nothing in Trash'), findsOneWidget);
      expect(find.byTooltip('More options'), findsNothing);
    });

    testWidgets('under the manual sort a card held and moved lifts '
        'nothing, selects nothing and sends nothing', (tester) async {
      final trash = _Trash([_Note('a'), _Note('b'), _Note('c')]);
      await _pump(tester, trash.core);
      final from = trash.core.commands.length;

      final gesture = await tester.startGesture(
        tester.getCenter(find.text('a')),
      );
      await tester.pump(kLongPressTimeout + const Duration(milliseconds: 50));
      await gesture.moveBy(const Offset(0, kTouchSlop + 2));
      await tester.pump();
      await gesture.moveTo(tester.getCenter(find.text('c')));
      await tester.pump(const Duration(milliseconds: 200));

      expect(find.text('a'), findsOneWidget);
      await gesture.up();
      await tester.pumpAndSettle();

      check(trash.sentSince<Command_MoveNote>(from)).isEmpty();
      expect(find.byType(FloatingActionButton), findsNothing);
      expect(
        find.descendant(of: find.byType(AppBar), matching: find.text('Trash')),
        findsOneWidget,
      );
    });
  });

  group('one card', () {
    testWidgets('a second tap on Restore while the first is out sends '
        'nothing more', (tester) async {
      // Refused, so the card is still drawn when the second tap lands —
      // the moment before the core's answer has moved anything.
      final trash = _Trash([_Note('a'), _Note('b')])
        ..refusing.add('a')
        ..refusingWith = const Failure.internal(message: 'x');
      final withheld = WithholdingCore(
        trash.core,
        withholds: (command) => command is Command_Restore,
      );
      await _pump(tester, withheld);
      final from = trash.core.commands.length;

      // The second tap lands before the screen has redrawn, on a button
      // still drawn on: the guard in the handler is what stops it.
      await tester.tap(_action('Restore', 'a'));
      await tester.tap(_action('Restore', 'b'));
      await tester.pump();
      final buttons = tester.widgetList<IconButton>(
        find.descendant(
          of: find.byKey(const ValueKey('trash-cell-b')),
          matching: find.byType(IconButton),
        ),
      );
      check(buttons.every((button) => button.onPressed == null)).isTrue();
      await tester.tap(_action('Restore', 'a'));
      await tester.tap(_action('Restore', 'b'));
      await tester.pump();

      check(trash.sentSince<Command_Restore>(from)).length.equals(1);
      withheld.release();
      await tester.pumpAndSettle();
      check(trash.sentSince<Command_Restore>(from)).length.equals(1);
    });

    testWidgets('a second Delete forever that reaches the handler while '
        'the first is out asks nothing and sends nothing more', (tester) async {
      final trash = _Trash([_Note('a'), _Note('b')]);
      final withheld = WithholdingCore(
        trash.core,
        withholds: (command) => command is Command_DeleteForever,
      );
      await _pump(tester, withheld);
      final from = trash.core.commands.length;

      // Called, not tapped: pushing the first question makes the
      // Navigator absorb every pointer until the next frame, and that
      // frame draws the buttons off, so no tap reaches the handler's
      // own guard. Two calls in one frame are what it is there for.
      final view = tester.widget<TrashView>(find.byType(TrashView));
      view.onDeleteForever(view.cards.first);
      view.onDeleteForever(view.cards.last);
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsOneWidget);
      await tester.tap(find.widgetWithText(TextButton, 'Delete forever'));
      await tester.pump();

      check(
        trash.sentSince<Command_DeleteForever>(from).map((c) => c.noteId),
      ).deepEquals(['a']);
      withheld.release();
      await tester.pumpAndSettle();
      check(trash.sentSince<Command_DeleteForever>(from)).length.equals(1);
    });

    testWidgets('while one Delete forever is out, every other is drawn off', (
      tester,
    ) async {
      final trash = _Trash([_Note('a'), _Note('b')]);
      final withheld = WithholdingCore(
        trash.core,
        withholds: (command) => command is Command_DeleteForever,
      );
      await _pump(tester, withheld);
      final from = trash.core.commands.length;
      await tester.tap(_action('Delete forever', 'a'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(TextButton, 'Delete forever'));
      await tester.pump();

      final other = tester.widget<IconButton>(
        find.ancestor(
          of: _action('Delete forever', 'b'),
          matching: find.byType(IconButton),
        ),
      );
      check(other.onPressed).isNull();
      await tester.tap(_action('Delete forever', 'b'));
      await tester.pumpAndSettle();

      expect(find.byType(AlertDialog), findsNothing);
      check(trash.sentSince<Command_DeleteForever>(from)).length.equals(1);
      withheld.release();
      await tester.pumpAndSettle();
    });

    testWidgets('a note restored elsewhere while the question was up is '
        'not deleted', (tester) async {
      final trash = _Trash([_Note('a'), _Note('b')]);
      await _pump(tester, trash.core);
      final from = trash.core.commands.length;
      await tester.tap(_action('Delete forever', 'a'));
      await tester.pumpAndSettle();

      trash.notes.first.trashed = false;
      trash.core.raise(
        CoreEvent.viewChanged(
          viewId: trash.viewId,
          from: 0,
          to: 2,
          origin: const Origin.remote(),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(TextButton, 'Delete forever'));
      await tester.pumpAndSettle();

      check(trash.sentSince<Command_DeleteForever>(from)).isEmpty();
      expect(find.text('That note is no longer in the trash.'), findsOneWidget);
    });

    testWidgets('a note restored after the view was read is kept, and '
        'says so', (tester) async {
      final trash = _Trash([_Note('a'), _Note('b')]);
      await _pump(tester, trash.core);
      final from = trash.core.commands.length;
      await tester.tap(_action('Delete forever', 'a'));
      await tester.pumpAndSettle();

      trash.notes.first.trashed = false;
      await tester.tap(find.widgetWithText(TextButton, 'Delete forever'));
      await tester.pumpAndSettle();

      check(
        trash.sentSince<Command_DeleteForever>(from).map((c) => c.noteId),
      ).deepEquals(['a']);
      check(trash.notes.map((note) => note.id)).deepEquals(['a', 'b']);
      expect(
        find.text('Restored on another device — not deleted.'),
        findsOneWidget,
      );
    });

    testWidgets('a note changed elsewhere in a way this device cannot read '
        'is kept, and says why', (tester) async {
      final trash = _Trash([_Note('a'), _Note('b')])..heldUnread.add('a');
      await _pump(tester, trash.core);
      final from = trash.core.commands.length;

      await tester.tap(_action('Delete forever', 'a'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(TextButton, 'Delete forever'));
      await tester.pumpAndSettle();

      check(
        trash.sentSince<Command_DeleteForever>(from).map((c) => c.noteId),
      ).deepEquals(['a']);
      expect(
        find.text(
          'Not deleted: another device changed this note, and this device '
          'cannot read that change yet.',
        ),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('trash-cell-a')), findsOneWidget);
    });

    testWidgets('a delete confirmed after the screen went sends nothing', (
      tester,
    ) async {
      final trash = _Trash([_Note('a')]);
      await _pump(tester, trash.core);
      final from = trash.core.commands.length;
      await tester.tap(_action('Delete forever', 'a'));
      await tester.pumpAndSettle();

      await _removeTheList(tester);
      await tester.tap(find.widgetWithText(TextButton, 'Delete forever'));
      await tester.pumpAndSettle();

      check(trash.sentSince<Command_DeleteForever>(from)).isEmpty();
      check(tester.takeException()).isNull();
    });

    testWidgets('restore sends exactly one Restore for that note', (
      tester,
    ) async {
      final trash = _Trash([_Note('a'), _Note('b')]);
      await _pump(tester, trash.core);
      final from = trash.core.commands.length;

      await tester.tap(_action('Restore', 'a'));
      await tester.pumpAndSettle();

      check(
        trash.core.commands
            .skip(from)
            .where(
              (command) =>
                  command is! Command_ViewCount &&
                  command is! Command_ViewWindow,
            ),
      ).deepEquals([const Command.restore(noteId: 'a')]);
      expect(find.text('a'), findsNothing);
      expect(find.text('b'), findsOneWidget);
    });

    testWidgets('delete forever asks first, and cancelling sends nothing', (
      tester,
    ) async {
      final trash = _Trash([_Note('a')]);
      await _pump(tester, trash.core);
      final from = trash.core.commands.length;

      await tester.tap(_action('Delete forever', 'a'));
      await tester.pumpAndSettle();

      expect(find.text('Delete forever?'), findsOneWidget);
      check(trash.core.commands.skip(from)).isEmpty();

      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();

      check(trash.core.commands.skip(from)).isEmpty();
      expect(find.text('a'), findsOneWidget);
    });

    testWidgets('confirming sends exactly one DeleteForever', (tester) async {
      final trash = _Trash([_Note('a'), _Note('b')]);
      await _pump(tester, trash.core);
      final from = trash.core.commands.length;

      await tester.tap(_action('Delete forever', 'b'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(TextButton, 'Delete forever'));
      await tester.pumpAndSettle();

      check(
        trash.sentSince<Command_DeleteForever>(from).map((c) => c.noteId),
      ).deepEquals(['b']);
      check(trash.sentSince<Command_Restore>(from)).isEmpty();
      expect(find.text('b'), findsNothing);
    });

    testWidgets('a note deleted on another device is one sentence and no '
        'half state', (tester) async {
      final trash = _Trash([_Note('a')])
        ..refusing.add('a')
        ..refusingWith = const Failure.noSuchNote(noteId: 'a-secret');
      await _pump(tester, trash.core);

      await tester.tap(_action('Restore', 'a'));
      await tester.pumpAndSettle();

      expect(find.text('That note is no longer in the trash.'), findsOneWidget);
      expect(find.textContaining('a-secret'), findsNothing);
      expect(find.byType(TrashCardActions), findsOneWidget);
      check(tester.takeException()).isNull();
    });

    testWidgets('any other refusal says its own sentence, and nothing the '
        'core carried', (tester) async {
      final trash = _Trash([_Note('a')])
        ..refusing.add('a')
        ..refusingWith = const Failure.internal(message: 'core-words');
      await _pump(tester, trash.core);

      await tester.tap(_action('Delete forever', 'a'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(TextButton, 'Delete forever'));
      await tester.pumpAndSettle();

      expect(
        find.text('That note could not be deleted. Try again.'),
        findsOneWidget,
      );
      expect(find.textContaining('core-words'), findsNothing);
    });

    testWidgets('a refusal that lands after the trash was left says '
        'nothing on the view chosen', (tester) async {
      final trash = _Trash([_Note('a'), _Note('n')])..refusing.add('a');
      trash.notes.last.trashed = false;
      final withheld = WithholdingCore(
        trash.core,
        withholds: (command) => command is Command_Restore,
      );
      await _pump(tester, withheld);

      await tester.tap(_action('Restore', 'a'));
      await tester.pump();
      await _choose(tester, 'Notes');
      withheld.release();
      await tester.pumpAndSettle();

      expect(find.text('n'), findsOneWidget);
      expect(find.byType(SnackBar), findsNothing);
      expect(find.textContaining('no longer in the trash'), findsNothing);
    });

    testWidgets('a selection made on Notes is gone in the trash and on '
        'the way back', (tester) async {
      final trash = _Trash([_Note('a'), _Note('n')]);
      trash.notes.last.trashed = false;
      await _pump(tester, trash.core);
      await _choose(tester, 'Notes');
      await tester.longPress(find.text('n'));
      await tester.pumpAndSettle();
      expect(find.byType(SelectionAppBar), findsOneWidget);

      tester.state<ScaffoldState>(find.byType(Scaffold).last).openDrawer();
      await tester.pumpAndSettle();
      await tester.tap(
        find.descendant(of: find.byType(Drawer), matching: find.text('Trash')),
      );
      await tester.pumpAndSettle();

      expect(find.byType(SelectionAppBar), findsNothing);
      expect(
        find.descendant(of: find.byType(AppBar), matching: find.text('Trash')),
        findsOneWidget,
      );
      await _choose(tester, 'Notes');
      expect(find.byType(SelectionAppBar), findsNothing);
      expect(find.byTooltip('New note'), findsOneWidget);
    });

    testWidgets('a reply that lands after the screen went touches nothing', (
      tester,
    ) async {
      final trash = _Trash([_Note('a')])
        ..refusing.add('a')
        ..refusingWith = const Failure.internal(message: 'x');
      final withheld = WithholdingCore(
        trash.core,
        withholds: (command) => command is Command_Restore,
      );
      await _pump(tester, withheld);

      await tester.tap(_action('Restore', 'a'));
      await tester.pump();
      await tester.pumpWidget(const SizedBox.shrink());
      withheld.release();
      await tester.pumpAndSettle();

      check(tester.takeException()).isNull();
    });

    testWidgets('a trashed checklist draws its boxes and refuses them', (
      tester,
    ) async {
      final trash = _Trash([_Note('a')])..noteIsAChecklist = true;
      await _pump(tester, trash.core);
      await tester.tap(find.text('a'));
      await tester.pumpAndSettle();
      final from = trash.core.commands.length;

      expect(find.byIcon(Icons.check_box), findsOneWidget);
      await tester.tap(find.byIcon(Icons.check_box_outline_blank).first);
      await tester.pumpAndSettle();

      expect(find.text('Notes in Trash cannot be edited.'), findsOneWidget);
      check(trash.core.commands.skip(from)).isEmpty();
      expect(find.byIcon(Icons.check_box), findsOneWidget);
    });

    testWidgets('a tap opens the note locked, and leaving it sends no '
        'operation for it', (tester) async {
      final trash = _Trash([_Note('a')]);
      await _pump(tester, trash.core);
      final from = trash.core.commands.length;

      await tester.tap(find.text('a'));
      await tester.pumpAndSettle();

      check(
        tester.widgetList<TextField>(find.byType(TextField)),
      ).every((field) => field.has((it) => it.readOnly, 'readOnly').isTrue());

      await tester.enterText(find.byType(TextField).last, 'milk and eggs');
      await tester.pumpAndSettle();
      await tester.pageBack();
      await tester.pumpAndSettle();

      const reads = {
        Command_OpenNote,
        Command_Note,
        Command_CloseNote,
        Command_Labels,
        Command_ViewCount,
        Command_ViewWindow,
      };
      for (final command in trash.core.commands.skip(from)) {
        check(
          because: '$command is a write',
          reads.any((read) => command.runtimeType == read),
        ).isTrue();
      }
      expect(find.text('a'), findsOneWidget);
    });

    testWidgets('a long press held still and released opens nothing and '
        'sends nothing', (tester) async {
      final trash = _Trash([_Note('a')]);
      await _pump(tester, trash.core);
      final from = trash.core.commands.length;

      await tester.longPress(find.text('a'));
      await tester.pumpAndSettle();

      expect(find.byType(NoteEditorScreen), findsNothing);
      expect(
        find.descendant(of: find.byType(AppBar), matching: find.text('Trash')),
        findsOneWidget,
      );
      check(trash.core.commands.skip(from)).isEmpty();
    });
  });

  group('Empty trash', () {
    testWidgets('deletes what the trash holds once the question is '
        'answered, not what it held when asked', (tester) async {
      final trash = _Trash([_Note('a'), _Note('b'), _Note('c')]);
      await _pump(tester, trash.core);
      final from = trash.core.commands.length;
      await _emptyTheTrash(tester);

      trash.notes[1].trashed = false;
      trash.core.raise(
        CoreEvent.viewChanged(
          viewId: trash.viewId,
          from: 0,
          to: 3,
          origin: const Origin.remote(),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(TextButton, 'Empty trash'));
      await tester.pumpAndSettle();

      check(
        trash.sentSince<Command_DeleteForever>(from).map((c) => c.noteId),
      ).deepEquals(['a', 'c']);
    });

    testWidgets('an empty confirmed after the screen went sends nothing', (
      tester,
    ) async {
      final trash = _Trash([_Note('a'), _Note('b')]);
      await _pump(tester, trash.core);
      final from = trash.core.commands.length;
      await _emptyTheTrash(tester);

      await _removeTheList(tester);
      await tester.tap(find.widgetWithText(TextButton, 'Empty trash'));
      await tester.pumpAndSettle();

      check(trash.sentSince<Command_DeleteForever>(from)).isEmpty();
      check(tester.takeException()).isNull();
    });

    testWidgets('asks first, naming how many notes it destroys', (
      tester,
    ) async {
      final trash = _Trash([_Note('a'), _Note('b'), _Note('c')]);
      await _pump(tester, trash.core);
      final from = trash.core.commands.length;

      await _emptyTheTrash(tester);

      expect(find.text('Empty trash?'), findsOneWidget);
      expect(find.textContaining('3 notes will be deleted'), findsOneWidget);
      check(trash.core.commands.skip(from)).isEmpty();
    });

    testWidgets('cancelling sends nothing', (tester) async {
      final trash = _Trash([_Note('a'), _Note('b')]);
      await _pump(tester, trash.core);
      final from = trash.core.commands.length;

      await _emptyTheTrash(tester);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();

      check(trash.core.commands.skip(from)).isEmpty();
      expect(find.byType(NoteCard), findsNWidgets(2));
    });

    testWidgets('a note opened while the run is out keeps the list quiet '
        'until the run ends, then redraws once', (tester) async {
      // The card's tap is not behind the run's busy guard, so the
      // editor's pause nests inside the run's.
      final trash = _Trash([_Note('a'), _Note('b')]);
      final withheld = WithholdingCore(
        trash.core,
        withholds: (command) => command is Command_DeleteForever,
      );
      await _pump(tester, withheld);
      final from = trash.core.commands.length;
      await _emptyTheTrash(tester);
      await tester.tap(find.widgetWithText(TextButton, 'Empty trash'));
      await tester.pump();

      await tester.tap(find.text('b'));
      await tester.pumpAndSettle();
      expect(find.byType(NoteEditorScreen), findsOneWidget);
      await tester.pageBack();
      await tester.pumpAndSettle();

      check(trash.sentSince<Command_ViewCount>(from)).isEmpty();

      withheld.release();
      await tester.pumpAndSettle();

      check(trash.sentSince<Command_ViewCount>(from)).length.equals(1);
      expect(find.text('Nothing in Trash'), findsOneWidget);
    });

    testWidgets('sends one DeleteForever per note and redraws once', (
      tester,
    ) async {
      final trash = _Trash([_Note('a'), _Note('b'), _Note('c')]);
      await _pump(tester, trash.core);
      final from = trash.core.commands.length;

      await _emptyTheTrash(tester);
      await tester.tap(find.widgetWithText(TextButton, 'Empty trash'));
      await tester.pumpAndSettle();

      check(
        trash.sentSince<Command_DeleteForever>(from).map((c) => c.noteId),
      ).deepEquals(['a', 'b', 'c']);
      check(trash.sentSince<Command_ViewCount>(from)).length.equals(1);
      check(
        trash.core.commands.lastIndexWhere((c) => c is Command_DeleteForever),
      ).isLessThan(
        trash.core.commands.lastIndexWhere((c) => c is Command_ViewCount),
      );
      expect(find.text('Nothing in Trash'), findsOneWidget);
      expect(find.byTooltip('More options'), findsNothing);
    });

    testWidgets('a note gone meanwhile is said once and the rest still go', (
      tester,
    ) async {
      final trash = _Trash([_Note('a'), _Note('b'), _Note('c')])
        ..refusing.add('b');
      await _pump(tester, trash.core);
      final from = trash.core.commands.length;

      await _emptyTheTrash(tester);
      await tester.tap(find.widgetWithText(TextButton, 'Empty trash'));
      await tester.pumpAndSettle();

      check(
        trash.sentSince<Command_DeleteForever>(from).map((c) => c.noteId),
      ).deepEquals(['a', 'b', 'c']);
      expect(find.text('1 note was no longer in the trash.'), findsOneWidget);
    });

    testWidgets('a note restored after the ids were read stays, the rest '
        'go, and nothing is said', (tester) async {
      final trash = _Trash([_Note('a'), _Note('b'), _Note('c')]);
      await _pump(tester, trash.core);
      final from = trash.core.commands.length;
      await _emptyTheTrash(tester);

      trash.notes[1].trashed = false;
      await tester.tap(find.widgetWithText(TextButton, 'Empty trash'));
      await tester.pumpAndSettle();

      check(
        trash.sentSince<Command_DeleteForever>(from).map((c) => c.noteId),
      ).deepEquals(['a', 'b', 'c']);
      check(trash.notes.map((note) => note.id)).deepEquals(['b']);
      expect(find.byType(SnackBar), findsNothing);
    });

    testWidgets('a note restored meanwhile is not counted beside one gone '
        'elsewhere', (tester) async {
      final trash = _Trash([_Note('a'), _Note('b'), _Note('c')])
        ..refusing.add('a');
      await _pump(tester, trash.core);
      await _emptyTheTrash(tester);

      trash.notes[1].trashed = false;
      await tester.tap(find.widgetWithText(TextButton, 'Empty trash'));
      await tester.pumpAndSettle();

      expect(find.text('1 note was no longer in the trash.'), findsOneWidget);
      check(trash.notes.map((note) => note.id)).deepEquals(['a', 'b']);
    });

    testWidgets('a run refused otherwise counts what stayed', (tester) async {
      final trash = _Trash([_Note('a'), _Note('b'), _Note('c')])
        ..refusing.addAll(['a', 'c'])
        ..refusingWith = const Failure.internal(message: 'core-words');
      await _pump(tester, trash.core);

      await _emptyTheTrash(tester);
      await tester.tap(find.widgetWithText(TextButton, 'Empty trash'));
      await tester.pumpAndSettle();

      expect(
        find.text('2 notes could not be deleted. Try again.'),
        findsOneWidget,
      );
      expect(find.textContaining('core-words'), findsNothing);
      expect(find.byType(NoteCard), findsNWidgets(2));
    });

    testWidgets('a note changed elsewhere unread stays, the rest go, and '
        'why is said', (tester) async {
      final trash = _Trash([_Note('a'), _Note('b'), _Note('c')])
        ..heldUnread.add('b');
      await _pump(tester, trash.core);
      final from = trash.core.commands.length;

      await _emptyTheTrash(tester);
      await tester.tap(find.widgetWithText(TextButton, 'Empty trash'));
      await tester.pumpAndSettle();

      check(
        trash.sentSince<Command_DeleteForever>(from).map((c) => c.noteId),
      ).deepEquals(['a', 'b', 'c']);
      check(trash.notes.map((note) => note.id)).deepEquals(['b']);
      expect(
        find.text(
          '1 note was not deleted: another device changed it, and this '
          'device cannot read that change yet.',
        ),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('trash-cell-b')), findsOneWidget);
    });

    testWidgets('two notes changed elsewhere unread are counted in one '
        'sentence', (tester) async {
      final trash = _Trash([_Note('a'), _Note('b'), _Note('c')])
        ..heldUnread.addAll(['a', 'c']);
      await _pump(tester, trash.core);

      await _emptyTheTrash(tester);
      await tester.tap(find.widgetWithText(TextButton, 'Empty trash'));
      await tester.pumpAndSettle();

      expect(
        find.text(
          '2 notes were not deleted: another device changed them, and this '
          'device cannot read those changes yet.',
        ),
        findsOneWidget,
      );
      expect(find.byType(NoteCard), findsNWidgets(2));
    });

    testWidgets('a note changed elsewhere unread beside a signed-out '
        'refusal says the device is signed out', (tester) async {
      final trash = _Trash([_Note('a'), _Note('b'), _Note('c')])
        ..heldUnread.add('a')
        ..refusing.add('c')
        ..refusingWith = const Failure.signedOut();
      await _pump(tester, trash.core);

      await _emptyTheTrash(tester);
      await tester.tap(find.widgetWithText(TextButton, 'Empty trash'));
      await tester.pumpAndSettle();

      expect(
        find.text('This device is no longer signed in to the account.'),
        findsOneWidget,
      );
      expect(find.textContaining('cannot read'), findsNothing);
    });

    testWidgets('a note changed elsewhere unread beside one refused '
        'otherwise counts both as not deleted', (tester) async {
      final trash = _Trash([_Note('a'), _Note('b'), _Note('c')])
        ..heldUnread.add('a')
        ..refusing.add('c')
        ..refusingWith = const Failure.internal(message: 'core-words');
      await _pump(tester, trash.core);

      await _emptyTheTrash(tester);
      await tester.tap(find.widgetWithText(TextButton, 'Empty trash'));
      await tester.pumpAndSettle();

      expect(
        find.text('2 notes could not be deleted. Try again.'),
        findsOneWidget,
      );
    });

    testWidgets('a destination chosen during the run is left open and '
        'unpaused, even when part of the run was refused', (tester) async {
      final trash = _Trash([_Note('a'), _Note('b'), _Note('n')])
        ..refusing.add('b');
      trash.notes.last.trashed = false;
      final withheld = WithholdingCore(
        trash.core,
        withholds: (command) => command is Command_DeleteForever,
      );
      await _pump(tester, withheld);
      await _emptyTheTrash(tester);
      await tester.tap(find.widgetWithText(TextButton, 'Empty trash'));
      await tester.pump();

      await _choose(tester, 'Notes');
      withheld.release();
      await tester.pumpAndSettle();
      trash.notes.add(_Note('m')..trashed = false);
      trash.core.raise(
        CoreEvent.viewChanged(
          viewId: trash.viewId,
          from: 0,
          to: 2,
          origin: const Origin.remote(),
        ),
      );
      await tester.pumpAndSettle();

      check(
        trash.core.commands.whereType<Command_OpenView>().last.filter,
      ).equals(const ViewFilter.notes());
      expect(find.text('n'), findsOneWidget);
      expect(find.text('m'), findsOneWidget);
      expect(find.byType(SnackBar), findsNothing);
    });

    testWidgets('a run whose screen went meanwhile touches nothing', (
      tester,
    ) async {
      final trash = _Trash([_Note('a'), _Note('b')])..refusing.add('b');
      final withheld = WithholdingCore(
        trash.core,
        withholds: (command) => command is Command_DeleteForever,
      );
      await _pump(tester, withheld);

      await _emptyTheTrash(tester);
      await tester.tap(find.widgetWithText(TextButton, 'Empty trash'));
      await tester.pump();
      await tester.pumpWidget(const SizedBox.shrink());
      withheld.release();
      await tester.pumpAndSettle();

      check(tester.takeException()).isNull();
    });
  });

  group('a trashed cell', () {
    for (final (name, size, columns, scale) in [
      ('two columns', _screen, 2, 1.0),
      ('one column', _screen, 1, 1.0),
      ('a wide screen', const Size(800, 900), 2, 1.0),
      ('the largest text', _screen, 2, 2.0),
    ]) {
      testWidgets('is exactly as tall as it was packed, in $name', (
        tester,
      ) async {
        tester.platformDispatcher.textScaleFactorTestValue = scale;
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        final trash = _Trash([
          _Note('a'),
          _Note(
            'b',
            title: 'A title long enough to wrap over several lines here',
          ),
          _Note('c', labels: const ['Work', 'Home', 'Errands', 'Later']),
          _Note('d', lines: 4),
        ]);
        await _pump(tester, trash.core, size: size, columnCount: columns);

        for (final id in ['a', 'b', 'c', 'd']) {
          final cell = find.byKey(ValueKey('trash-cell-$id'));
          await tester.ensureVisible(cell);
          await tester.pumpAndSettle();
          final slot = tester.getRect(cell);
          final card = tester.getRect(
            find.descendant(of: cell, matching: find.byType(NoteCard)),
          );
          final row = tester.getRect(
            find.descendant(of: cell, matching: find.byType(TrashCardActions)),
          );
          check(because: 'card $id starts its slot', card.top).equals(slot.top);
          check(
            because: 'row $id sits on the card',
            row.top,
          ).equals(card.bottom);
          check(
            because: 'row $id ends the slot',
            row.bottom,
          ).equals(slot.bottom);
          check(row.height).equals(TrashCardActions.height);
        }
        check(tester.takeException()).isNull();
      });
    }
  });
}
