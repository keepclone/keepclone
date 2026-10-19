import 'package:checks/checks.dart';
import 'package:flutter/material.dart' hide Card;
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/core/core_bindings.dart';
import 'package:keepclone/core/core_client.dart';
import 'package:keepclone/notes/editor/note_editor_screen.dart';
import 'package:keepclone/notes/list/notes_list_screen.dart';
import 'package:keepclone/notes/list/widgets/note_card.dart';
import 'package:logging/logging.dart';

import '../../support/core_harness.dart';
import '../../support/fake_core_client.dart';
import '../../support/theme_fixture.dart';
import '../../support/withholding_core.dart';

/// A phone-sized window, tall enough that the drawer is drawn whole.
const _screen = Size(400, 900);

/// What the bridge fails a command with once the core is gone.
const _stopped = CoreUnavailable(
  kind: CoreUnavailableKind.stopped,
  message: 'the core is gone',
);

/// One note as this test's core keeps it.
final class _Note {
  _Note(this.id, {this.pinned = false, this.archived = false, this.labelId});

  final String id;
  bool pinned;
  bool archived;
  bool trashed = false;
  String? colour;
  final String? labelId;

  Card get card => Card(
    id: id,
    title: id,
    preview: const CardPreview(lines: [], tickedCount: 0, truncated: false),
    pinned: pinned,
    archived: archived,
    colour: ThemeFixture.stored(colour),
    labels: const [],
    showsCheckboxes: false,
    attachments: const [],
  );
}

/// A core small enough to read: notes that a write changes, views that
/// a filter selects from, and one `ViewChanged` raised per write before
/// its reply — which is how the real core reprojects every open view.
///
/// Which notes a filter admits and the pinned-first order are this
/// fake's, standing in for the core's; the screen under test decides
/// neither. A label's view holds its archived notes last, pinned or not,
/// and counts them, and the trash holds the trashed notes with no Pinned
/// section, as the core does.
final class _Keep {
  _Keep(this.notes);

  final List<_Note> notes;

  /// Notes whose every write is refused.
  final refusing = <String>{};

  /// What those refusals say; `NoSuchNote` unless a test says otherwise.
  Failure? refusingWith;

  /// Every write fails with `CoreUnavailable(stopped)`, as the bridge
  /// fails a command once the core is gone.
  var gone = false;

  var trashWindowDays = 14;

  final labels = const [
    Label(id: 'l-work', name: 'Work', trashed: false, aliases: []),
    Label(id: 'l-gone', name: 'Gone', trashed: true, aliases: []),
  ];

  var _opened = 0;
  final _filters = <String, ViewFilter>{};

  late final core = FakeCoreClient(answering: _answer);

  String get viewId => 'view-$_opened';

  List<_Note> _in(ViewFilter filter) {
    final held = notes.where(
      (note) => switch (filter) {
        ViewFilter_Notes() => !note.trashed && !note.archived,
        ViewFilter_Archive() => !note.trashed && note.archived,
        ViewFilter_Label(:final labelId) =>
          !note.trashed && note.labelId == labelId,
        ViewFilter_Trash() => note.trashed,
      },
    );
    bool leads(_Note note) => _leads(note, filter);
    bool last(_Note note) => _last(note, filter);
    return [
      ...held.where(leads),
      ...held.where((note) => !leads(note) && !last(note)),
      ...held.where(last),
    ];
  }

  /// Whether [note] stands in a label view's Archive section, after
  /// every live note.
  static bool _last(_Note note, ViewFilter filter) =>
      note.archived && filter is ViewFilter_Label;

  /// Whether [note] is drawn in the Pinned section: never in the trash,
  /// and never from a label view's Archive section.
  static bool _leads(_Note note, ViewFilter filter) =>
      note.pinned && filter is! ViewFilter_Trash && !_last(note, filter);

  Reply _answer(Command command) {
    if (gone && _isWrite(command)) throw _stopped;
    return switch (command) {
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
      Command_Labels() => Reply.labels(labels: labels),
      Command_TrashWindow() => Reply.trashWindow(days: trashWindowDays),
      Command_OpenView(:final filter) => _open(filter),
      Command_CloseView() => const Reply.viewClosed(),
      Command_ViewCount(:final viewId) => _count(viewId),
      Command_ViewWindow(:final viewId, :final offset, :final count) =>
        Reply.window(
          cards: [
            for (final note in _in(_filters[viewId]!).skip(offset).take(count))
              note.card,
          ],
        ),
      Command_SetPinned(:final noteId, :final pinned) => _writeLive(
        noteId,
        (note) => note.pinned = pinned,
      ),
      Command_SetArchived(:final noteId, :final archived) => _writeLive(
        noteId,
        (note) => note.archived = archived,
      ),
      Command_SetColour(:final noteId, :final colour) => _writeLive(
        noteId,
        (note) => note.colour = colour,
      ),
      Command_Trash(:final noteId) => _write(
        noteId,
        (note) => note.trashed = true,
      ),
      Command_Restore(:final noteId) => _write(
        noteId,
        (note) => note.trashed = false,
      ),
      Command_ActOnNotes(:final noteIds, :final action) => _actOn(
        noteIds,
        action,
      ),
      _ => const Reply.done(),
    };
  }

  static bool _isWrite(Command command) =>
      command is Command_SetPinned ||
      command is Command_SetArchived ||
      command is Command_SetColour ||
      command is Command_Trash ||
      command is Command_ActOnNotes;

  /// The core's batch: every note attempted by its single command's
  /// rules, and one `ViewChanged` for the lot when any note took it.
  Reply _actOn(List<String> noteIds, NoteAction action) {
    final applied = <String>[];
    final refused = <NoteRefusal>[];
    for (final noteId in noteIds) {
      final failure = _apply(noteId, action);
      if (failure == null) {
        applied.add(noteId);
      } else {
        refused.add(NoteRefusal(noteId: noteId, failure: failure));
      }
    }
    if (applied.isNotEmpty) changed();
    return Reply.actedOnNotes(applied: applied, refused: refused);
  }

  /// One note of a batch: the refusal its single command would answer,
  /// or null once the change is made.
  Failure? _apply(String noteId, NoteAction action) {
    final note = notes.firstWhere((note) => note.id == noteId);
    final intoTheNote =
        action is! NoteAction_Trash && action is! NoteAction_Restore;
    if (intoTheNote && note.trashed) {
      return Failure.noteInTrash(noteId: noteId);
    }
    if (refusing.contains(noteId)) {
      return refusingWith ?? Failure.noSuchNote(noteId: noteId);
    }
    switch (action) {
      case NoteAction_SetPinned(:final pinned):
        note.pinned = pinned;
      case NoteAction_SetArchived(:final archived):
        note.archived = archived;
      case NoteAction_SetColour(:final colour):
        note.colour = colour;
      case NoteAction_Trash():
        note.trashed = true;
      case NoteAction_Restore():
        note.trashed = false;
      case NoteAction_AddLabel() || NoteAction_RemoveLabel():
        break;
    }
    return null;
  }

  Reply _open(ViewFilter filter) {
    _filters['view-${++_opened}'] = filter;
    return Reply.viewOpened(viewId: viewId);
  }

  Reply _count(String viewId) {
    final filter = _filters[viewId]!;
    final held = _in(filter);
    return Reply.counted(
      count: held.length,
      pinnedCount: held.takeWhile((note) => _leads(note, filter)).length,
      archivedCount: held.where((note) => _last(note, filter)).length,
    );
  }

  /// A write into a note's content or state, which the core refuses
  /// with `NoteInTrash` while the note is in the trash.
  Reply _writeLive(String noteId, void Function(_Note note) change) {
    final note = notes.firstWhere((note) => note.id == noteId);
    if (note.trashed) {
      return Reply.refused(failure: Failure.noteInTrash(noteId: noteId));
    }
    return _write(noteId, change);
  }

  Reply _write(String noteId, void Function(_Note note) change) {
    if (refusing.contains(noteId)) {
      return Reply.refused(
        failure: refusingWith ?? Failure.noSuchNote(noteId: noteId),
      );
    }
    change(notes.firstWhere((note) => note.id == noteId));
    changed();
    return const Reply.done();
  }

  /// What the core raises for the open view when anything moved in it.
  void changed() => core.raisesNext.add(
    CoreEvent.viewChanged(
      viewId: viewId,
      from: 0,
      to: notes.length,
      origin: const Origin.local(commandId: 1),
    ),
  );

  /// Another device's write: raised now, with no command of this
  /// screen's under it.
  void changedElsewhere() => core.raise(
    CoreEvent.viewChanged(
      viewId: viewId,
      from: 0,
      to: notes.length,
      origin: const Origin.remote(),
    ),
  );

  /// Commands sent since [from], by type.
  List<T> sentSince<T extends Command>(int from) =>
      core.commands.skip(from).whereType<T>().toList();

  /// The batches sent since [from], as sent.
  List<Command> batchesSince(int from) => sentSince<Command_ActOnNotes>(from);
}

/// The batch the list sends for [action] over [noteIds].
Command _batch(List<String> noteIds, NoteAction action) =>
    Command.actOnNotes(noteIds: noteIds, action: action);

Future<void> _pump(WidgetTester tester, _Keep keep) async {
  tester.view.physicalSize = _screen;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await CoreHarness(core: keep.core).pump(
    tester,
    (core) => NotesListScreen(
      core: core,
      onAccount: () async {},
      onSettings: () async {},
    ),
  );
}

/// The screen over any core, and an account or settings route that may
/// throw.
Future<void> _pumpOver(
  WidgetTester tester,
  CoreClient core, {
  Future<void> Function()? onAccount,
  Future<void> Function()? onSettings,
}) async {
  tester.view.physicalSize = _screen;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      theme: ThemeFixture.light,
      home: NotesListScreen(
        core: core,
        onAccount: onAccount ?? () async {},
        onSettings: onSettings ?? () async {},
      ),
    ),
  );
  await tester.pumpAndSettle();
}

/// What a push over the list throws under [_RefusingNavigator].
final _refused = StateError('the screen would not open');

/// What the list says when a screen over it could not be opened.
const _couldNotOpen = 'That screen could not be opened. Try again.';

/// A navigator whose every push throws [_refused], as a push with a bug
/// in it would. Its first route is generated, not pushed, so the list
/// itself is drawn.
final class _RefusingNavigator extends Navigator {
  const _RefusingNavigator({required super.onGenerateRoute});

  @override
  NavigatorState createState() => _RefusingNavigatorState();
}

final class _RefusingNavigatorState extends NavigatorState {
  @override
  Future<T?> push<T extends Object?>(Route<T> route) => throw _refused;
}

/// The screen over [core], under a navigator that opens no screen over
/// it. `MaterialApp`'s messenger stands above both navigators, so what
/// the list says is still shown.
Future<void> _pumpUnderARefusingNavigator(
  WidgetTester tester,
  CoreClient core,
) async {
  tester.view.physicalSize = _screen;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      theme: ThemeFixture.light,
      home: _RefusingNavigator(
        onGenerateRoute: (_) => MaterialPageRoute<void>(
          builder: (_) => NotesListScreen(
            core: core,
            onAccount: () async {},
            onSettings: () async {},
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

/// Every text in a snack bar on screen, actions included.
List<String?> _snackBarTexts(WidgetTester tester) => [
  for (final text in tester.widgetList<Text>(
    find.descendant(of: find.byType(SnackBar), matching: find.byType(Text)),
  ))
    text.data,
];

/// Taps [entry] at the foot of the drawer, scrolled to first.
Future<void> _openFromTheDrawerFoot(WidgetTester tester, String entry) async {
  await tester.tap(find.byTooltip('Open navigation menu'));
  await tester.pumpAndSettle();
  await tester.scrollUntilVisible(
    find.text(entry),
    100,
    scrollable: find.descendant(
      of: find.byType(Drawer),
      matching: find.byType(Scrollable),
    ),
  );
  await tester.tap(find.text(entry));
  await tester.pumpAndSettle();
}

/// Every record logged from here to the end of the test.
List<LogRecord> _recordLogs() {
  final records = <LogRecord>[];
  final listening = Logger.root.onRecord.listen(records.add);
  addTearDown(listening.cancel);
  return records;
}

Iterable<LogRecord> _severe(List<LogRecord> records) =>
    records.where((record) => record.level >= Level.SEVERE);

Future<void> _select(WidgetTester tester, List<String> ids) async {
  await tester.longPress(find.text(ids.first));
  await tester.pumpAndSettle();
  for (final id in ids.skip(1)) {
    await tester.tap(find.text(id));
    await tester.pumpAndSettle();
  }
}

/// Taps [entry] in the selection bar's overflow. The entry is found as
/// a menu row, because a label view's `Archive` heading reads the same.
Future<void> _overflow(WidgetTester tester, String entry) async {
  await tester.tap(find.byTooltip('More options'));
  await tester.pumpAndSettle();
  await tester.tap(find.widgetWithText(ListTile, entry));
  await tester.pumpAndSettle();
}

/// Opens the colour sheet over the selection.
Future<void> _openTheColourSheet(WidgetTester tester) async {
  await tester.tap(find.byTooltip('Colour'));
  await tester.pumpAndSettle();
  expect(find.byTooltip('Sage'), findsOneWidget);
}

/// What the selection bar's overflow offers, closed again afterwards.
Future<List<String>> _overflowOffers(WidgetTester tester) async {
  await tester.tap(find.byTooltip('More options'));
  await tester.pumpAndSettle();
  final offered = [
    for (final tile in tester.widgetList<ListTile>(find.byType(ListTile)))
      if (tile.title case Text(:final data?)) data,
  ];
  await tester.tapAt(const Offset(5, 450));
  await tester.pumpAndSettle();
  return offered;
}

/// Where [text] is drawn, top to bottom.
double _top(WidgetTester tester, String text) =>
    tester.getTopLeft(find.text(text)).dy;

bool _isSelected(WidgetTester tester, String id) => tester
    .widget<NoteCard>(
      find.ancestor(of: find.text(id), matching: find.byType(NoteCard)),
    )
    .selected;

Future<void> _openTheDrawerAndTap(WidgetTester tester, String entry) async {
  await tester.tap(find.byTooltip('Open navigation menu'));
  await tester.pumpAndSettle();
  await tester.tap(find.text(entry));
  await tester.pumpAndSettle();
}

void main() {
  group('selection', () {
    testWidgets('a long press selects that card and the bar counts it', (
      tester,
    ) async {
      final keep = _Keep([_Note('a'), _Note('b')]);
      await _pump(tester, keep);

      await tester.longPress(find.text('a'));
      await tester.pumpAndSettle();

      check(_isSelected(tester, 'a')).isTrue();
      check(_isSelected(tester, 'b')).isFalse();
      expect(find.byTooltip('Cancel selection'), findsOneWidget);
      expect(find.text('1'), findsOneWidget);
    });

    testWidgets('a tap while selecting adds and removes, and opens nothing', (
      tester,
    ) async {
      final keep = _Keep([_Note('a'), _Note('b')]);
      await _pump(tester, keep);
      await _select(tester, ['a', 'b']);
      expect(find.text('2'), findsOneWidget);

      await tester.tap(find.text('b'));
      await tester.pumpAndSettle();

      check(_isSelected(tester, 'b')).isFalse();
      expect(find.text('1'), findsOneWidget);
      expect(find.byType(NoteEditorScreen), findsNothing);
      check(keep.core.commands.whereType<Command_OpenNote>()).isEmpty();
    });

    testWidgets('deselecting the last note leaves the mode', (tester) async {
      final keep = _Keep([_Note('a')]);
      await _pump(tester, keep);
      await _select(tester, ['a']);

      await tester.tap(find.text('a'));
      await tester.pumpAndSettle();

      expect(find.byTooltip('Cancel selection'), findsNothing);
      expect(find.text('Notes'), findsOneWidget);
    });

    testWidgets('the close control leaves the mode', (tester) async {
      final keep = _Keep([_Note('a')]);
      await _pump(tester, keep);
      await _select(tester, ['a']);

      await tester.tap(find.byTooltip('Cancel selection'));
      await tester.pumpAndSettle();

      check(_isSelected(tester, 'a')).isFalse();
      expect(find.byTooltip('Cancel selection'), findsNothing);
    });

    testWidgets('the system back leaves the mode, not the screen', (
      tester,
    ) async {
      final keep = _Keep([_Note('a')]);
      await _pump(tester, keep);
      await _select(tester, ['a']);

      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();

      expect(find.byTooltip('Cancel selection'), findsNothing);
      expect(find.byType(NotesListScreen), findsOneWidget);
    });

    testWidgets('the plus and the drawer swipe are off while selecting', (
      tester,
    ) async {
      final keep = _Keep([_Note('a')]);
      await _pump(tester, keep);
      check(
        tester
            .widget<Scaffold>(find.byType(Scaffold))
            .drawerEnableOpenDragGesture,
      ).isTrue();

      await _select(tester, ['a']);

      expect(find.byType(FloatingActionButton), findsNothing);
      check(
        tester
            .widget<Scaffold>(find.byType(Scaffold))
            .drawerEnableOpenDragGesture,
      ).isFalse();
    });

    testWidgets('a note trashed on another device leaves the selection', (
      tester,
    ) async {
      final keep = _Keep([_Note('a'), _Note('b')]);
      await _pump(tester, keep);
      await _select(tester, ['a', 'b']);

      keep.notes.first.trashed = true;
      keep.changedElsewhere();
      await tester.pumpAndSettle();

      expect(find.text('1'), findsOneWidget);
      check(_isSelected(tester, 'b')).isTrue();
    });

    testWidgets('a selected card is exactly as tall as an unselected one', (
      tester,
    ) async {
      // The card's own Material, not the NoteCard: the grid fixes the
      // slot, so a card drawn shorter inside it would leave the slot's
      // rect unchanged.
      final drawn = find
          .descendant(
            of: find.byType(NoteCard),
            matching: find.byType(Material),
          )
          .first;
      final keep = _Keep([_Note('a')]);
      await _pump(tester, keep);
      final before = tester.getRect(drawn);

      await _select(tester, ['a']);

      check(tester.getRect(drawn)).equals(before);
    });
  });

  group('a batch', () {
    testWidgets('sends one batch over the selection, no command per note, '
        'and redraws the view once', (tester) async {
      final keep = _Keep([_Note('a'), _Note('b'), _Note('c')]);
      await _pump(tester, keep);
      await _select(tester, ['a', 'b', 'c']);
      final from = keep.core.commands.length;

      await tester.tap(find.byTooltip('Pin'));
      await tester.pumpAndSettle();

      check(keep.batchesSince(from)).deepEquals([
        _batch(['a', 'b', 'c'], const NoteAction.setPinned(pinned: true)),
      ]);
      check(keep.sentSince<Command_SetPinned>(from)).isEmpty();
      check(keep.sentSince<Command_ViewCount>(from)).length.equals(1);
      check(keep.sentSince<Command_ViewWindow>(from)).length.equals(1);
      expect(find.text('Pinned'), findsOneWidget);
    });

    testWidgets('a mixed selection pins rather than inverting', (tester) async {
      final keep = _Keep([_Note('a', pinned: true), _Note('b')]);
      await _pump(tester, keep);
      await _select(tester, ['a', 'b']);
      final from = keep.core.commands.length;

      await tester.tap(find.byTooltip('Pin'));
      await tester.pumpAndSettle();

      check(keep.batchesSince(from)).deepEquals([
        _batch(['a', 'b'], const NoteAction.setPinned(pinned: true)),
      ]);
    });

    testWidgets('an all-pinned selection offers and performs unpin', (
      tester,
    ) async {
      final keep = _Keep([_Note('a', pinned: true), _Note('b', pinned: true)]);
      await _pump(tester, keep);
      await _select(tester, ['a', 'b']);
      final from = keep.core.commands.length;

      await tester.tap(find.byTooltip('Unpin'));
      await tester.pumpAndSettle();

      check(keep.batchesSince(from)).deepEquals([
        _batch(['a', 'b'], const NoteAction.setPinned(pinned: false)),
      ]);
      expect(find.text('Pinned'), findsNothing);
    });

    testWidgets('a refused note is said and left selected, the rest '
        'applied', (tester) async {
      final keep = _Keep([_Note('a'), _Note('b'), _Note('c')])
        ..refusing.add('b');
      await _pump(tester, keep);
      await _select(tester, ['a', 'b', 'c']);
      final from = keep.core.commands.length;

      await tester.tap(find.byTooltip('Pin'));
      await tester.pumpAndSettle();

      check(keep.batchesSince(from)).deepEquals([
        _batch(['a', 'b', 'c'], const NoteAction.setPinned(pinned: true)),
      ]);
      check(
        keep.notes.where((note) => note.pinned).map((note) => note.id),
      ).unorderedEquals(['a', 'c']);
      expect(
        find.text('1 note could not be pinned. Try again.'),
        findsOneWidget,
      );
      expect(find.text('1'), findsOneWidget);
      check(_isSelected(tester, 'b')).isTrue();
      check(_isSelected(tester, 'a')).isFalse();
      check(_isSelected(tester, 'c')).isFalse();
    });

    testWidgets('a run refused as signed out says so, not a count', (
      tester,
    ) async {
      final keep = _Keep([_Note('a'), _Note('b')])
        ..refusing.add('b')
        ..refusingWith = const Failure.signedOut();
      await _pump(tester, keep);
      await _select(tester, ['a', 'b']);

      await tester.tap(find.byTooltip('Pin'));
      await tester.pumpAndSettle();

      expect(
        find.text('This device is no longer signed in to the account.'),
        findsOneWidget,
      );
    });

    testWidgets('a run refused as account full says so, not a count', (
      tester,
    ) async {
      final keep = _Keep([_Note('a'), _Note('b')])
        ..refusing.add('b')
        ..refusingWith = const Failure.accountFull();
      await _pump(tester, keep);
      await _select(tester, ['a', 'b']);

      await tester.tap(find.byTooltip('Pin'));
      await tester.pumpAndSettle();

      expect(
        find.text(
          'This account is full. Empty the trash, or remove some pictures.',
        ),
        findsOneWidget,
      );
    });

    testWidgets('the Undo notice goes by itself', (tester) async {
      // Archive two notes, go and do something else: an Undo still on
      // screen minutes later would take back a decision long since made.
      final keep = _Keep([_Note('a'), _Note('b'), _Note('c')]);
      await _pump(tester, keep);
      await _select(tester, ['a', 'b']);
      await _overflow(tester, 'Archive');
      expect(find.text('Undo'), findsOneWidget);

      await tester.pump(const Duration(seconds: 10));
      await tester.pumpAndSettle();

      expect(find.text('Undo'), findsNothing);
      expect(find.text('2 notes archived'), findsNothing);
    });

    testWidgets('a run whose screen went meanwhile touches nothing', (
      tester,
    ) async {
      final keep = _Keep([_Note('a'), _Note('b')])..refusing.add('b');
      final withheld = WithholdingCore(
        keep.core,
        withholds: (command) => command is Command_ActOnNotes,
      );
      await _pumpOver(tester, withheld);
      await _select(tester, ['a', 'b']);

      await tester.tap(find.byTooltip('Pin'));
      await tester.pump();
      await tester.pumpWidget(const SizedBox.shrink());
      withheld.release();
      await tester.pumpAndSettle();

      check(tester.takeException()).isNull();
    });

    testWidgets('back pressed while a batch is out leaves the mode closed '
        'when it ends, and the refusal is still said', (tester) async {
      final keep = _Keep([_Note('a'), _Note('b'), _Note('c')])
        ..refusing.add('b');
      final withheld = WithholdingCore(
        keep.core,
        withholds: (command) => command is Command_ActOnNotes,
      );
      await _pumpOver(tester, withheld);
      await _select(tester, ['a', 'b']);
      await _overflow(tester, 'Archive');

      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      withheld.release();
      await tester.pumpAndSettle();

      expect(find.byTooltip('Cancel selection'), findsNothing);
      check(_isSelected(tester, 'b')).isFalse();
      expect(
        find.text('1 note could not be archived. Try again.'),
        findsOneWidget,
      );
    });

    testWidgets('the close control tapped while a batch is out leaves the '
        'mode closed when it ends', (tester) async {
      final keep = _Keep([_Note('a'), _Note('b')])..refusing.add('b');
      final withheld = WithholdingCore(
        keep.core,
        withholds: (command) => command is Command_ActOnNotes,
      );
      await _pumpOver(tester, withheld);
      await _select(tester, ['a', 'b']);
      await tester.tap(find.byTooltip('Pin'));
      await tester.pump();

      await tester.tap(find.byTooltip('Cancel selection'));
      await tester.pumpAndSettle();
      withheld.release();
      await tester.pumpAndSettle();

      expect(find.byTooltip('Cancel selection'), findsNothing);
      expect(
        find.text('1 note could not be pinned. Try again.'),
        findsOneWidget,
      );
    });

    testWidgets('a selection made while a batch is out is the one left '
        'when it ends', (tester) async {
      final keep = _Keep([_Note('a'), _Note('b'), _Note('c')])
        ..refusing.add('b');
      final withheld = WithholdingCore(
        keep.core,
        withholds: (command) => command is Command_ActOnNotes,
      );
      await _pumpOver(tester, withheld);
      await _select(tester, ['a', 'b']);
      await tester.tap(find.byTooltip('Pin'));
      await tester.pump();

      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      await _select(tester, ['c']);
      withheld.release();
      await tester.pumpAndSettle();

      expect(find.text('1'), findsOneWidget);
      check(_isSelected(tester, 'c')).isTrue();
      check(_isSelected(tester, 'b')).isFalse();
      expect(
        find.text('1 note could not be pinned. Try again.'),
        findsOneWidget,
      );
    });

    testWidgets('a run nobody touched leaves the refused notes in view '
        'selected, though a note left the view meanwhile', (tester) async {
      // `c` trashed on another device as the run goes out: the core
      // refuses its pin, and the redraw prunes it from the selection,
      // which is the list's doing and not the person's.
      final keep = _Keep([_Note('a'), _Note('b'), _Note('c')])
        ..refusing.addAll(['b', 'c']);
      final withheld = WithholdingCore(
        keep.core,
        withholds: (command) => command is Command_ActOnNotes,
      );
      await _pumpOver(tester, withheld);
      await _select(tester, ['a', 'b', 'c']);
      await tester.tap(find.byTooltip('Pin'));
      await tester.pump();

      keep.notes.last.trashed = true;
      keep.changedElsewhere();
      await tester.pump();
      withheld.release();
      await tester.pumpAndSettle();

      expect(find.text('1'), findsOneWidget);
      check(_isSelected(tester, 'b')).isTrue();
      check(_isSelected(tester, 'a')).isFalse();
      expect(
        find.text('2 notes could not be pinned. Try again.'),
        findsOneWidget,
      );
    });

    testWidgets('an archive nobody touched while it ran leaves exactly the '
        'refused note selected', (tester) async {
      final keep = _Keep([_Note('a'), _Note('b'), _Note('c')])
        ..refusing.add('b');
      await _pump(tester, keep);
      await _select(tester, ['a', 'b']);

      await _overflow(tester, 'Archive');

      expect(find.text('1'), findsOneWidget);
      check(_isSelected(tester, 'b')).isTrue();
      check(_isSelected(tester, 'c')).isFalse();
      expect(
        find.text('1 note could not be archived. Try again.'),
        findsOneWidget,
      );
    });

    testWidgets('a run that meets a stopped core leaves the view live', (
      tester,
    ) async {
      final keep = _Keep([_Note('a')]);
      await _pump(tester, keep);
      await _select(tester, ['a']);
      keep.gone = true;

      await tester.tap(find.byTooltip('Pin'));
      await tester.pumpAndSettle();
      expect(
        find.text('The app could not reach its own core. Try again.'),
        findsOneWidget,
      );
      keep.notes.add(_Note('b'));
      keep.changedElsewhere();
      await tester.pumpAndSettle();

      expect(find.byType(NoteCard), findsNWidgets(2));
    });

    testWidgets('archiving says so, and Undo un-archives exactly those', (
      tester,
    ) async {
      final keep = _Keep([_Note('a'), _Note('b'), _Note('c')]);
      await _pump(tester, keep);
      await _select(tester, ['a', 'b']);

      await _overflow(tester, 'Archive');

      expect(find.text('2 notes archived'), findsOneWidget);
      expect(find.byTooltip('Cancel selection'), findsNothing);
      expect(find.byType(NoteCard), findsOneWidget);
      final from = keep.core.commands.length;

      await tester.tap(find.text('Undo'));
      await tester.pumpAndSettle();

      check(keep.batchesSince(from)).deepEquals([
        _batch(['a', 'b'], const NoteAction.setArchived(archived: false)),
      ]);
      expect(find.byType(NoteCard), findsNWidgets(3));
    });

    testWidgets('trashing asks first, naming the days the core answers', (
      tester,
    ) async {
      final keep = _Keep([_Note('a'), _Note('b')]);
      await _pump(tester, keep);
      await _select(tester, ['a', 'b']);
      final from = keep.core.commands.length;

      await _overflow(tester, 'Delete');

      expect(find.text('Delete 2 notes?'), findsOneWidget);
      expect(find.textContaining('after 14 days'), findsOneWidget);
      // Asking reads the window and writes nothing: a trash sent before
      // the answer would already have moved the notes.
      check(
        keep.core.commands.skip(from),
      ).deepEquals([const Command.trashWindow()]);
    });

    testWidgets('cancelling the question sends nothing', (tester) async {
      final keep = _Keep([_Note('a')]);
      await _pump(tester, keep);
      await _select(tester, ['a']);
      final from = keep.core.commands.length;
      await _overflow(tester, 'Delete');

      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();

      check(
        keep.core.commands.skip(from),
      ).deepEquals([const Command.trashWindow()]);
      check(_isSelected(tester, 'a')).isTrue();
    });

    testWidgets('trashing moves them, and Undo restores exactly those', (
      tester,
    ) async {
      final keep = _Keep([_Note('a'), _Note('b'), _Note('c')]);
      await _pump(tester, keep);
      await _select(tester, ['a', 'c']);
      await _overflow(tester, 'Delete');

      await tester.tap(find.text('Delete'));
      await tester.pumpAndSettle();

      expect(find.text('2 notes moved to trash'), findsOneWidget);
      check(keep.batchesSince(0)).deepEquals([
        _batch(['a', 'c'], const NoteAction.trash()),
      ]);
      final from = keep.core.commands.length;

      await tester.tap(find.text('Undo'));
      await tester.pumpAndSettle();

      check(keep.batchesSince(from)).deepEquals([
        _batch(['a', 'c'], const NoteAction.restore()),
      ]);
      expect(find.byType(NoteCard), findsNWidgets(3));
    });
  });

  group('the colour sheet', () {
    testWidgets('each tap writes to every selected note and it stays open', (
      tester,
    ) async {
      final keep = _Keep([_Note('a'), _Note('b'), _Note('c')]);
      await _pump(tester, keep);
      await _select(tester, ['a', 'b']);
      await tester.tap(find.byTooltip('Colour'));
      await tester.pumpAndSettle();
      final from = keep.core.commands.length;

      await tester.tap(find.byTooltip('Mint'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Sage'));
      await tester.pumpAndSettle();

      check(keep.batchesSince(from)).deepEquals([
        _batch(['a', 'b'], const NoteAction.setColour(colour: '#E2F6D3')),
        _batch(['a', 'b'], const NoteAction.setColour(colour: '#B4DDD3')),
      ]);
      expect(find.text('Colour'), findsOneWidget);
    });

    testWidgets('a colour refused for one note closes the sheet, says so '
        'where it can be seen, and leaves that note selected', (tester) async {
      // `b` deleted on another device before the redraw pruned it: the
      // core answers its write NoSuchNote.
      final keep = _Keep([_Note('a'), _Note('b')])..refusing.add('b');
      await _pump(tester, keep);
      await _select(tester, ['a', 'b']);
      await _openTheColourSheet(tester);

      await tester.tap(find.byTooltip('Mint'));
      await tester.pumpAndSettle();

      expect(find.byTooltip('Sage', skipOffstage: false), findsNothing);
      expect(
        find.text('1 note could not be coloured. Try again.').hitTestable(),
        findsOneWidget,
      );
      check(_isSelected(tester, 'b')).isTrue();
      check(_isSelected(tester, 'a')).isFalse();
    });

    testWidgets('a colour the core does not answer closes the sheet and '
        'says so where it can be seen', (tester) async {
      final keep = _Keep([_Note('a')]);
      await _pump(tester, keep);
      await _select(tester, ['a']);
      await _openTheColourSheet(tester);
      keep.gone = true;

      await tester.tap(find.byTooltip('Mint'));
      await tester.pumpAndSettle();

      expect(find.byTooltip('Sage', skipOffstage: false), findsNothing);
      expect(
        find
            .text('The app could not reach its own core. Try again.')
            .hitTestable(),
        findsOneWidget,
      );
      check(_isSelected(tester, 'a')).isTrue();
    });

    testWidgets('two refused colours close the sheet once, not the list', (
      tester,
    ) async {
      final keep = _Keep([_Note('a'), _Note('b')])..refusing.add('b');
      final withheld = WithholdingCore(
        keep.core,
        withholds: (command) => command is Command_ActOnNotes,
      );
      await _pumpOver(tester, withheld);
      await _select(tester, ['a', 'b']);
      await _openTheColourSheet(tester);

      await tester.tap(find.byTooltip('Mint'));
      await tester.pump();
      await tester.tap(find.byTooltip('Sage'));
      await tester.pump();
      withheld.release();
      await tester.pumpAndSettle();

      expect(find.byTooltip('Sage', skipOffstage: false), findsNothing);
      expect(find.byType(NotesListScreen), findsOneWidget);
      check(_isSelected(tester, 'b')).isTrue();
    });

    testWidgets('a refusal that lands after the sheet was put away leaves '
        'open what was opened since', (tester) async {
      final keep = _Keep([_Note('a'), _Note('b')])..refusing.add('b');
      final withheld = WithholdingCore(
        keep.core,
        withholds: (command) => command is Command_ActOnNotes,
      );
      await _pumpOver(tester, withheld);
      await _select(tester, ['a', 'b']);
      await _openTheColourSheet(tester);
      await tester.tap(find.byTooltip('Mint'));
      await tester.pump();
      await tester.tapAt(const Offset(5, 100));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('More options'));
      await tester.pumpAndSettle();

      withheld.release();
      await tester.pumpAndSettle();

      expect(find.widgetWithText(ListTile, 'Delete'), findsOneWidget);
      expect(
        find.text('1 note could not be coloured. Try again.'),
        findsOneWidget,
      );
    });

    testWidgets('it seeds its tick from the colour the selection wears', (
      tester,
    ) async {
      final keep = _Keep([_Note('a')..colour = '#E2F6D3', _Note('b')]);
      await _pump(tester, keep);
      await _select(tester, ['a']);

      await tester.tap(find.byTooltip('Colour'));
      await tester.pumpAndSettle();

      expect(
        find.descendant(
          of: find.byTooltip('Mint'),
          matching: find.byIcon(Icons.check),
        ),
        findsOneWidget,
      );
    });
  });

  group('the sort', () {
    testWidgets('is stored and the view re-opened under it', (tester) async {
      final keep = _Keep([_Note('a')]);
      await _pump(tester, keep);
      final from = keep.core.commands.length;

      await tester.tap(find.byTooltip('Sort order'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Title'));
      await tester.pumpAndSettle();

      check(
        keep.sentSince<Command_SetNoteSort>(from).single.sort,
      ).equals(const ViewSort.title(zToA: false));
      check(
        keep.sentSince<Command_CloseView>(from).single.viewId,
      ).equals('view-1');
      final reopened = keep.sentSince<Command_OpenView>(from).single;
      check(reopened.sort).equals(const ViewSort.title(zToA: false));
      check(reopened.filter).equals(const ViewFilter.notes());
      expect(find.byType(NoteCard), findsOneWidget);
    });

    testWidgets('a sort stored after the screen went re-opens nothing', (
      tester,
    ) async {
      final keep = _Keep([_Note('a')]);
      final withheld = WithholdingCore(
        keep.core,
        withholds: (command) => command is Command_SetNoteSort,
      );
      await _pumpOver(tester, withheld);
      await tester.tap(find.byTooltip('Sort order'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Title'));
      await tester.pump();
      final opened = keep.core.commands.whereType<Command_OpenView>().length;

      await tester.pumpWidget(const SizedBox.shrink());
      withheld.release();
      await tester.pumpAndSettle();

      check(tester.takeException()).isNull();
      check(
        keep.core.commands.whereType<Command_OpenView>().length,
      ).equals(opened);
    });

    testWidgets('the sort already in force writes and re-opens nothing', (
      tester,
    ) async {
      final keep = _Keep([_Note('a')]);
      await _pump(tester, keep);
      final from = keep.core.commands.length;

      await tester.tap(find.byTooltip('Sort order'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Manual'));
      await tester.pumpAndSettle();
      await tester.tapAt(const Offset(10, 10));
      await tester.pumpAndSettle();

      check(keep.sentSince<Command_SetNoteSort>(from)).isEmpty();
      check(keep.sentSince<Command_OpenView>(from)).isEmpty();
    });
  });

  group('the layout', () {
    testWidgets('a second tap while the layout is being stored sends '
        'nothing', (tester) async {
      final keep = _Keep([_Note('a')]);
      final withheld = WithholdingCore(
        keep.core,
        withholds: (command) => command is Command_SetNoteLayout,
      );
      await _pumpOver(tester, withheld);

      await tester.tap(find.byTooltip('List view'));
      await tester.pump();
      await tester.tap(find.byTooltip('List view'));
      await tester.pump();
      withheld.release();
      await tester.pumpAndSettle();

      check(
        keep.core.commands.whereType<Command_SetNoteLayout>().length,
      ).equals(1);
    });

    testWidgets('a layout stored after the screen went touches nothing', (
      tester,
    ) async {
      final keep = _Keep([_Note('a')]);
      final withheld = WithholdingCore(
        keep.core,
        withholds: (command) => command is Command_SetNoteLayout,
      );
      await _pumpOver(tester, withheld);
      await tester.tap(find.byTooltip('List view'));
      await tester.pump();

      await tester.pumpWidget(const SizedBox.shrink());
      withheld.release();
      await tester.pumpAndSettle();

      check(tester.takeException()).isNull();
      check(
        keep.core.commands.whereType<Command_SetNoteLayout>().length,
      ).equals(1);
    });
  });

  group('the destinations', () {
    testWidgets('Archive closes the notes and opens the archive, titled', (
      tester,
    ) async {
      final keep = _Keep([_Note('a'), _Note('z', archived: true)]);
      await _pump(tester, keep);
      final from = keep.core.commands.length;

      await _openTheDrawerAndTap(tester, 'Archive');

      check(
        keep.sentSince<Command_CloseView>(from).single.viewId,
      ).equals('view-1');
      check(
        keep.sentSince<Command_OpenView>(from).single.filter,
      ).equals(const ViewFilter.archive());
      expect(find.widgetWithText(AppBar, 'Archive'), findsOneWidget);
      expect(find.text('z'), findsOneWidget);
      expect(find.text('a'), findsNothing);
    });

    testWidgets('a label shows its notes under its name', (tester) async {
      final keep = _Keep([_Note('a'), _Note('w', labelId: 'l-work')]);
      await _pump(tester, keep);

      await _openTheDrawerAndTap(tester, 'Work');

      check(
        keep.core.commands.whereType<Command_OpenView>().last.filter,
      ).equals(const ViewFilter.label(labelId: 'l-work'));
      expect(find.widgetWithText(AppBar, 'Work'), findsOneWidget);
      expect(find.text('w'), findsOneWidget);
      expect(find.text('a'), findsNothing);
    });

    testWidgets('a trashed label is not in the drawer', (tester) async {
      final keep = _Keep([_Note('a')]);
      await _pump(tester, keep);

      await tester.tap(find.byTooltip('Open navigation menu'));
      await tester.pumpAndSettle();

      expect(find.text('Work'), findsOneWidget);
      expect(find.text('Gone'), findsNothing);
    });

    testWidgets('an empty archive and an empty label say so', (tester) async {
      final keep = _Keep([_Note('a')]);
      await _pump(tester, keep);

      await _openTheDrawerAndTap(tester, 'Archive');
      expect(find.text('Nothing in Archive'), findsOneWidget);

      await _openTheDrawerAndTap(tester, 'Work');
      expect(find.text('Nothing in Work'), findsOneWidget);
    });

    testWidgets('and back on the notes, an empty account still says '
        'No notes yet', (tester) async {
      final keep = _Keep([_Note('z', archived: true)]);
      await _pump(tester, keep);
      await _openTheDrawerAndTap(tester, 'Archive');

      await _openTheDrawerAndTap(tester, 'Notes');

      expect(find.text('No notes yet'), findsOneWidget);
      expect(find.widgetWithText(AppBar, 'Notes'), findsOneWidget);
    });

    testWidgets('an account route that throws leaves the view live', (
      tester,
    ) async {
      final keep = _Keep([_Note('a')]);
      await _pumpOver(
        tester,
        keep.core,
        onAccount: () async => throw StateError('the route would not open'),
      );
      await _openFromTheDrawerFoot(tester, 'Account');
      expect(
        find.text('Your account could not be opened. Try again.'),
        findsOneWidget,
      );

      keep.notes.add(_Note('b'));
      keep.changedElsewhere();
      await tester.pumpAndSettle();

      expect(find.byType(NoteCard), findsNWidgets(2));
    });

    testWidgets('an account route that throws logs what was thrown, once, '
        'with no note text', (tester) async {
      final keep = _Keep([_Note('groceries')]);
      final thrown = StateError('the route would not open');
      await _pumpOver(tester, keep.core, onAccount: () async => throw thrown);
      final records = _recordLogs();

      await _openFromTheDrawerFoot(tester, 'Account');

      final record = _severe(records).single;
      check(record.level).equals(Level.SEVERE);
      check(record.error).identicalTo(thrown);
      check(record.stackTrace).isNotNull();
      check(record.message).not((it) => it.contains('groceries'));
      expect(
        find.text('Your account could not be opened. Try again.'),
        findsOneWidget,
      );
    });

    testWidgets('a settings route that throws logs what was thrown, and '
        'says so', (tester) async {
      final keep = _Keep([_Note('a')]);
      final thrown = StateError('the route would not open');
      await _pumpOver(tester, keep.core, onSettings: () async => throw thrown);
      final records = _recordLogs();

      await _openFromTheDrawerFoot(tester, 'Settings');

      final record = _severe(records).single;
      check(record.error).identicalTo(thrown);
      check(record.stackTrace).isNotNull();
      expect(
        find.text('Settings could not be opened. Try again.'),
        findsOneWidget,
      );
    });

    testWidgets('an account or settings route left normally logs '
        'nothing', (tester) async {
      final keep = _Keep([_Note('a')]);
      await _pumpOver(tester, keep.core);
      final records = _recordLogs();

      await _openFromTheDrawerFoot(tester, 'Account');
      await _openFromTheDrawerFoot(tester, 'Settings');

      check(_severe(records)).isEmpty();
      expect(find.textContaining('could not be opened'), findsNothing);
    });

    testWidgets('a card whose screen cannot be opened says so in one snack '
        'bar, and says nothing else', (tester) async {
      final keep = _Keep([_Note('a')]);
      await _pumpUnderARefusingNavigator(tester, keep.core);

      await tester.tap(find.text('a'));
      await tester.pumpAndSettle();

      expect(find.byType(SnackBar), findsOneWidget);
      check(_snackBarTexts(tester)).deepEquals([_couldNotOpen]);
      expect(find.byType(NoteEditorScreen), findsNothing);
    });

    testWidgets('a card whose screen cannot be opened leaves the view live', (
      tester,
    ) async {
      final keep = _Keep([_Note('a')]);
      await _pumpUnderARefusingNavigator(tester, keep.core);
      await tester.tap(find.text('a'));
      await tester.pumpAndSettle();

      keep.notes.add(_Note('b'));
      keep.changedElsewhere();
      await tester.pumpAndSettle();

      expect(find.byType(NoteCard), findsNWidgets(2));
    });

    testWidgets('a card whose screen cannot be opened logs what was thrown, '
        'once, with no note text', (tester) async {
      final keep = _Keep([_Note('groceries')]);
      await _pumpUnderARefusingNavigator(tester, keep.core);
      final records = _recordLogs();

      await tester.tap(find.text('groceries'));
      await tester.pumpAndSettle();

      final record = _severe(records).single;
      check(record.level).equals(Level.SEVERE);
      check(record.error).identicalTo(_refused);
      check(record.stackTrace).isNotNull();
      check(record.message).not((it) => it.contains('groceries'));
    });

    testWidgets('the archive\'s bar unarchives and says so', (tester) async {
      final keep = _Keep([
        _Note('y', archived: true),
        _Note('z', archived: true),
      ]);
      await _pump(tester, keep);
      await _openTheDrawerAndTap(tester, 'Archive');
      await _select(tester, ['y', 'z']);
      final from = keep.core.commands.length;

      await _overflow(tester, 'Unarchive');

      expect(find.text('2 notes unarchived'), findsOneWidget);
      check(keep.batchesSince(from)).deepEquals([
        _batch(['y', 'z'], const NoteAction.setArchived(archived: false)),
      ]);
      expect(find.text('Nothing in Archive'), findsOneWidget);
    });
  });

  group('a label view', () {
    List<_Note> labelled() => [
      _Note('p', pinned: true, labelId: 'l-work'),
      _Note('o', labelId: 'l-work'),
      _Note('z', archived: true, labelId: 'l-work'),
      _Note('zp', archived: true, pinned: true, labelId: 'l-work'),
      _Note('elsewhere'),
    ];

    testWidgets('draws Pinned, Others and Archive, each card once in its '
        'own section', (tester) async {
      final keep = _Keep(labelled());
      await _pump(tester, keep);

      await _openTheDrawerAndTap(tester, 'Work');

      for (final text in ['Pinned', 'Others', 'Archive', 'p', 'o', 'z', 'zp']) {
        expect(find.text(text), findsOneWidget, reason: text);
      }
      expect(find.text('elsewhere'), findsNothing);
      check(_top(tester, 'Pinned')).isLessThan(_top(tester, 'p'));
      check(_top(tester, 'p')).isLessThan(_top(tester, 'Others'));
      check(_top(tester, 'Others')).isLessThan(_top(tester, 'o'));
      check(_top(tester, 'o')).isLessThan(_top(tester, 'Archive'));
      check(_top(tester, 'Archive')).isLessThan(_top(tester, 'z'));
      check(_top(tester, 'Archive')).isLessThan(_top(tester, 'zp'));
    });

    testWidgets('with only live unpinned notes draws no heading', (
      tester,
    ) async {
      final keep = _Keep([_Note('o', labelId: 'l-work')]);
      await _pump(tester, keep);

      await _openTheDrawerAndTap(tester, 'Work');

      expect(find.text('o'), findsOneWidget);
      for (final heading in ['Pinned', 'Others', 'Archive']) {
        expect(find.text(heading), findsNothing, reason: heading);
      }
    });

    testWidgets('with pinned and archived notes and no others draws no '
        'Others', (tester) async {
      final keep = _Keep([
        _Note('p', pinned: true, labelId: 'l-work'),
        _Note('z', archived: true, labelId: 'l-work'),
      ]);
      await _pump(tester, keep);

      await _openTheDrawerAndTap(tester, 'Work');

      expect(find.text('Others'), findsNothing);
      check(_top(tester, 'Pinned')).isLessThan(_top(tester, 'p'));
      check(_top(tester, 'p')).isLessThan(_top(tester, 'Archive'));
      check(_top(tester, 'Archive')).isLessThan(_top(tester, 'z'));
    });

    testWidgets('with every note pinned draws only Pinned, though notes '
        'outside the label are not', (tester) async {
      final keep = _Keep([
        _Note('p', pinned: true, labelId: 'l-work'),
        _Note('q', pinned: true, labelId: 'l-work'),
        _Note('elsewhere'),
      ]);
      await _pump(tester, keep);
      expect(find.text('Others'), findsOneWidget);

      await _openTheDrawerAndTap(tester, 'Work');

      expect(find.text('elsewhere'), findsNothing);
      expect(find.text('Others'), findsNothing);
      expect(find.text('Archive'), findsNothing);
      check(_top(tester, 'Pinned')).isLessThan(_top(tester, 'p'));
      check(_top(tester, 'Pinned')).isLessThan(_top(tester, 'q'));
    });

    testWidgets('with every note archived draws only Archive, not the empty '
        'sentence', (tester) async {
      final keep = _Keep([
        _Note('z', archived: true, labelId: 'l-work'),
        _Note('zp', archived: true, pinned: true, labelId: 'l-work'),
      ]);
      await _pump(tester, keep);

      await _openTheDrawerAndTap(tester, 'Work');

      expect(find.text('Nothing in Work'), findsNothing);
      expect(find.text('Pinned'), findsNothing);
      expect(find.text('Others'), findsNothing);
      check(_top(tester, 'Archive')).isLessThan(_top(tester, 'z'));
      check(_top(tester, 'Archive')).isLessThan(_top(tester, 'zp'));
    });

    testWidgets('with live and archived notes heads both, and nothing '
        'Pinned', (tester) async {
      final keep = _Keep([
        _Note('o', labelId: 'l-work'),
        _Note('z', archived: true, labelId: 'l-work'),
      ]);
      await _pump(tester, keep);

      await _openTheDrawerAndTap(tester, 'Work');

      expect(find.text('Pinned'), findsNothing);
      check(_top(tester, 'Others')).isLessThan(_top(tester, 'o'));
      check(_top(tester, 'o')).isLessThan(_top(tester, 'Archive'));
      check(_top(tester, 'Archive')).isLessThan(_top(tester, 'z'));
    });

    testWidgets('offers Unarchive for archived cards, Archive for live '
        'ones, and both for a mix', (tester) async {
      final keep = _Keep(labelled());
      await _pump(tester, keep);
      await _openTheDrawerAndTap(tester, 'Work');

      await _select(tester, ['z', 'zp']);
      final archived = await _overflowOffers(tester);
      await tester.tap(find.byTooltip('Cancel selection'));
      await tester.pumpAndSettle();
      await _select(tester, ['p', 'o']);
      final live = await _overflowOffers(tester);
      await tester.tap(find.text('z'));
      await tester.pumpAndSettle();
      final mixed = await _overflowOffers(tester);

      check(archived).deepEquals(['Unarchive', 'Delete']);
      check(live).deepEquals(['Archive', 'Delete']);
      check(mixed).deepEquals(['Archive', 'Unarchive', 'Delete']);
    });

    testWidgets('Unarchive leaves the notes in the view under Others, and '
        'Undo puts them back', (tester) async {
      final keep = _Keep([
        _Note('o', labelId: 'l-work'),
        _Note('z', archived: true, labelId: 'l-work'),
      ]);
      await _pump(tester, keep);
      await _openTheDrawerAndTap(tester, 'Work');
      await _select(tester, ['z']);
      final from = keep.core.commands.length;

      await _overflow(tester, 'Unarchive');

      check(keep.batchesSince(from)).deepEquals([
        _batch(['z'], const NoteAction.setArchived(archived: false)),
      ]);
      expect(find.text('1 note unarchived'), findsOneWidget);
      expect(find.text('z'), findsOneWidget);
      expect(find.text('Archive'), findsNothing);
      final undoFrom = keep.core.commands.length;

      await tester.tap(find.text('Undo'));
      await tester.pumpAndSettle();

      check(keep.batchesSince(undoFrom)).deepEquals([
        _batch(['z'], const NoteAction.setArchived(archived: true)),
      ]);
      check(_top(tester, 'Archive')).isLessThan(_top(tester, 'z'));
    });

    testWidgets('a mixed selection archives only its live notes, and Undo '
        'takes back only those', (tester) async {
      final keep = _Keep([
        _Note('o', labelId: 'l-work'),
        _Note('z', archived: true, labelId: 'l-work'),
      ]);
      await _pump(tester, keep);
      await _openTheDrawerAndTap(tester, 'Work');
      await _select(tester, ['o', 'z']);
      final from = keep.core.commands.length;

      await _overflow(tester, 'Archive');

      check(keep.batchesSince(from)).deepEquals([
        _batch(['o'], const NoteAction.setArchived(archived: true)),
      ]);
      expect(find.text('1 note archived'), findsOneWidget);
      final undoFrom = keep.core.commands.length;

      await tester.tap(find.text('Undo'));
      await tester.pumpAndSettle();

      check(keep.batchesSince(undoFrom)).deepEquals([
        _batch(['o'], const NoteAction.setArchived(archived: false)),
      ]);
      check(keep.notes.map((note) => note.archived)).deepEquals([false, true]);
    });

    testWidgets('a mixed selection unarchives only its archived notes, and '
        'Undo takes back only those', (tester) async {
      final keep = _Keep([
        _Note('o', labelId: 'l-work'),
        _Note('z', archived: true, labelId: 'l-work'),
      ]);
      await _pump(tester, keep);
      await _openTheDrawerAndTap(tester, 'Work');
      await _select(tester, ['o', 'z']);
      final from = keep.core.commands.length;

      await _overflow(tester, 'Unarchive');

      check(keep.batchesSince(from)).deepEquals([
        _batch(['z'], const NoteAction.setArchived(archived: false)),
      ]);
      final undoFrom = keep.core.commands.length;

      await tester.tap(find.text('Undo'));
      await tester.pumpAndSettle();

      check(keep.batchesSince(undoFrom)).deepEquals([
        _batch(['z'], const NoteAction.setArchived(archived: true)),
      ]);
      check(keep.notes.map((note) => note.archived)).deepEquals([false, true]);
    });

    testWidgets('a clean Archive ends selection mode, the notes under '
        'Archive', (tester) async {
      final keep = _Keep(labelled());
      await _pump(tester, keep);
      await _openTheDrawerAndTap(tester, 'Work');
      await _select(tester, ['p', 'o']);

      await _overflow(tester, 'Archive');

      expect(find.byTooltip('Cancel selection'), findsNothing);
      check(_isSelected(tester, 'p')).isFalse();
      check(_isSelected(tester, 'o')).isFalse();
      expect(find.text('2 notes archived'), findsOneWidget);
      check(_top(tester, 'Archive')).isLessThan(_top(tester, 'p'));
      check(_top(tester, 'Archive')).isLessThan(_top(tester, 'o'));
    });

    testWidgets('a clean Unarchive ends selection mode', (tester) async {
      final keep = _Keep(labelled());
      await _pump(tester, keep);
      await _openTheDrawerAndTap(tester, 'Work');
      await _select(tester, ['z', 'zp']);

      await _overflow(tester, 'Unarchive');

      expect(find.byTooltip('Cancel selection'), findsNothing);
      check(_isSelected(tester, 'z')).isFalse();
      check(_isSelected(tester, 'zp')).isFalse();
      expect(find.text('2 notes unarchived'), findsOneWidget);
      expect(find.text('Archive'), findsNothing);
    });

    testWidgets('a mixed selection\'s clean Archive ends selection mode, '
        'its archived note deselected too', (tester) async {
      final keep = _Keep(labelled());
      await _pump(tester, keep);
      await _openTheDrawerAndTap(tester, 'Work');
      await _select(tester, ['o', 'z']);
      final from = keep.core.commands.length;

      await _overflow(tester, 'Archive');

      check(keep.batchesSince(from)).deepEquals([
        _batch(['o'], const NoteAction.setArchived(archived: true)),
      ]);
      expect(find.byTooltip('Cancel selection'), findsNothing);
      check(_isSelected(tester, 'z')).isFalse();
    });

    testWidgets('Undo after a clean Archive takes back exactly those, and '
        'leaves a selection made since as it is', (tester) async {
      final keep = _Keep(labelled());
      await _pump(tester, keep);
      await _openTheDrawerAndTap(tester, 'Work');
      await _select(tester, ['o']);
      await _overflow(tester, 'Archive');
      await _select(tester, ['p']);
      final from = keep.core.commands.length;

      await tester.tap(find.text('Undo'));
      await tester.pumpAndSettle();

      check(keep.batchesSince(from)).deepEquals([
        _batch(['o'], const NoteAction.setArchived(archived: false)),
      ]);
      expect(find.text('1'), findsOneWidget);
      check(_isSelected(tester, 'p')).isTrue();
      check(_isSelected(tester, 'o')).isFalse();
    });

    testWidgets('a partly refused Archive leaves exactly the refused note '
        'selected, and says so', (tester) async {
      final keep = _Keep(labelled())..refusing.add('o');
      await _pump(tester, keep);
      await _openTheDrawerAndTap(tester, 'Work');
      await _select(tester, ['p', 'o']);

      await _overflow(tester, 'Archive');

      expect(find.text('1'), findsOneWidget);
      check(_isSelected(tester, 'o')).isTrue();
      check(_isSelected(tester, 'p')).isFalse();
      expect(
        find.text('1 note could not be archived. Try again.'),
        findsOneWidget,
      );
    });

    testWidgets('a selection made while a clean Archive is out is the one '
        'left when it ends', (tester) async {
      final keep = _Keep(labelled());
      final withheld = WithholdingCore(
        keep.core,
        withholds: (command) => command is Command_ActOnNotes,
      );
      await _pumpOver(tester, withheld);
      await _openTheDrawerAndTap(tester, 'Work');
      await _select(tester, ['p', 'o']);
      await _overflow(tester, 'Archive');

      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      await _select(tester, ['z']);
      withheld.release();
      await tester.pumpAndSettle();

      expect(find.text('1'), findsOneWidget);
      check(_isSelected(tester, 'z')).isTrue();
      check(_isSelected(tester, 'p')).isFalse();
    });

    testWidgets('back pressed while a clean Archive is out leaves the mode '
        'closed when it ends', (tester) async {
      final keep = _Keep(labelled());
      final withheld = WithholdingCore(
        keep.core,
        withholds: (command) => command is Command_ActOnNotes,
      );
      await _pumpOver(tester, withheld);
      await _openTheDrawerAndTap(tester, 'Work');
      await _select(tester, ['p', 'o']);
      await _overflow(tester, 'Archive');

      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      withheld.release();
      await tester.pumpAndSettle();

      expect(find.byTooltip('Cancel selection'), findsNothing);
      expect(find.text('Work'), findsOneWidget);
    });

    testWidgets('a clean pin keeps the whole selection', (tester) async {
      final keep = _Keep(labelled());
      await _pump(tester, keep);
      await _openTheDrawerAndTap(tester, 'Work');
      await _select(tester, ['p', 'o']);

      await tester.tap(find.byTooltip('Pin'));
      await tester.pumpAndSettle();

      check(
        keep.notes.take(2).map((note) => note.pinned),
      ).deepEquals([true, true]);
      expect(find.text('2'), findsOneWidget);
      check(_isSelected(tester, 'p')).isTrue();
      check(_isSelected(tester, 'o')).isTrue();
    });

    testWidgets('a clean colour keeps the whole selection, the sheet open', (
      tester,
    ) async {
      final keep = _Keep(labelled());
      await _pump(tester, keep);
      await _openTheDrawerAndTap(tester, 'Work');
      await _select(tester, ['p', 'o']);
      await _openTheColourSheet(tester);

      await tester.tap(find.byTooltip('Mint'));
      await tester.pumpAndSettle();

      check(
        keep.notes.take(2).map((note) => note.colour),
      ).deepEquals(['#E2F6D3', '#E2F6D3']);
      expect(find.byTooltip('Sage'), findsOneWidget);
      check(_isSelected(tester, 'p')).isTrue();
      check(_isSelected(tester, 'o')).isTrue();
    });

    testWidgets('Notes and Archive offer the one action each did', (
      tester,
    ) async {
      final keep = _Keep([
        _Note('a', labelId: 'l-work'),
        _Note('z', archived: true, labelId: 'l-work'),
      ]);
      await _pump(tester, keep);
      await _select(tester, ['a']);
      final inNotes = await _overflowOffers(tester);
      await tester.tap(find.byTooltip('Cancel selection'));
      await tester.pumpAndSettle();
      await _openTheDrawerAndTap(tester, 'Archive');
      await _select(tester, ['z']);
      final inArchive = await _overflowOffers(tester);

      check(inNotes).deepEquals(['Archive', 'Delete']);
      check(inArchive).deepEquals(['Unarchive', 'Delete']);
    });
  });
}
