import 'package:checks/checks.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart' hide Card;
import 'package:flutter/material.dart' as material show Card;
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/core/core_bindings.dart';
import 'package:keepclone/core/core_client.dart';
import 'package:keepclone/notes/list/notes_list_screen.dart';
import 'package:keepclone/notes/list/widgets/note_card.dart';

import '../../support/core_harness.dart';
import '../../support/fake_core_client.dart';
import '../../support/withholding_core.dart';

/// A phone-sized window.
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
  final String? labelId;

  Card get card => Card(
    id: id,
    title: id,
    preview: const CardPreview(lines: [], tickedCount: 0, truncated: false),
    pinned: pinned,
    archived: archived,
    colour: null,
    labels: const [],
    showsCheckboxes: false,
    attachments: const [],
  );
}

/// A core small enough to read, as `notes_list_selection_test.dart` has
/// it, with the manual order kept as the list's own order and a
/// `MoveNote` that puts a note after its previous neighbour, or before
/// its next.
///
/// Which notes a filter admits and the pinned-first order are this
/// fake's, standing in for the core's; the screen under test decides
/// neither. A label's view holds its archived notes last, pinned or not,
/// and counts them, and the trash holds the trashed notes with no Pinned
/// section, as the core does.
final class _Keep {
  _Keep(this.notes, {this.sort = const ViewSort.manual()});

  final List<_Note> notes;
  final ViewSort sort;

  /// Notes whose every write is refused.
  final refusing = <String>{};

  /// Notes whose move fails with `CoreUnavailable(stopped)`, as the
  /// bridge fails a command once the core is gone.
  final throwingOn = <String>{};

  final labels = const [
    Label(id: 'l-work', name: 'Work', trashed: false, aliases: []),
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

  Reply _answer(Command command) => switch (command) {
    Command_Settings() => Reply.settings(
      settings: Settings(
        account: const AccountSettings(
          snapshotCadenceSeconds: 60,
          recoveryKitSaved: true,
        ),
        device: DeviceSettings(noteSort: sort, noteLayout: NoteLayout.grid),
      ),
    ),
    Command_Labels() => Reply.labels(labels: labels),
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
    Command_MoveNote(:final noteId, :final previousNoteId, :final nextNoteId) =>
      _move(noteId, previousNoteId, nextNoteId),
    _ => const Reply.done(),
  };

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

  Reply _move(String noteId, String? previous, String? next) {
    if (refusing.contains(noteId)) {
      return Reply.refused(failure: Failure.noSuchNote(noteId: noteId));
    }
    if (throwingOn.contains(noteId)) throw _stopped;
    final note = notes.firstWhere((note) => note.id == noteId);
    notes.remove(note);
    final at = previous != null
        ? notes.indexWhere((note) => note.id == previous) + 1
        : notes.indexWhere((note) => note.id == next);
    notes.insert(at < 0 ? notes.length : at, note);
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

  List<Command_MoveNote> get moves =>
      core.commands.whereType<Command_MoveNote>().toList();

  /// Commands sent since [from], by type.
  List<T> sentSince<T extends Command>(int from) =>
      core.commands.skip(from).whereType<T>().toList();
}

Future<void> _pump(WidgetTester tester, _Keep keep) =>
    _pumpOver(tester, keep.core);

Future<void> _pumpOver(WidgetTester tester, CoreClient core) async {
  tester.view.physicalSize = _screen;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  if (core is FakeCoreClient) {
    await CoreHarness(core: core).pump(
      tester,
      (core) => NotesListScreen(
        core: core,
        onAccount: () async {},
        onSettings: () async {},
      ),
    );
    return;
  }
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

/// [id]'s title in the list, never the copy in the hand.
Finder _inList(String id) =>
    find.descendant(of: find.byType(CustomScrollView), matching: find.text(id));

/// Where [id]'s card is drawn in the list.
Rect _slotOf(WidgetTester tester, String id) => tester.getRect(
  find.ancestor(of: _inList(id), matching: find.byType(NoteCard)),
);

double _opacityOf(WidgetTester tester, String id) => tester
    .widget<Opacity>(
      find.ancestor(of: _inList(id), matching: find.byType(Opacity)).first,
    )
    .opacity;

bool _isSelected(WidgetTester tester, String id) => tester
    .widget<NoteCard>(
      find.ancestor(of: _inList(id), matching: find.byType(NoteCard)),
    )
    .selected;

/// How high every card on screen stands, the list's and the copy in
/// the hand alike.
List<double?> _elevationsOnScreen(WidgetTester tester) => [
  for (final card in tester.widgetList<material.Card>(_cards)) card.elevation,
];

/// How high the list's own cards stand, never the copy in the hand.
List<double?> _elevationsInList(WidgetTester tester) => [
  for (final card in tester.widgetList<material.Card>(
    find.descendant(of: find.byType(CustomScrollView), matching: _cards),
  ))
    card.elevation,
];

final _cards = find.byType(material.Card);

/// The upper half of [rect]: a card dropped there goes before it.
Offset _upperHalfOf(Rect rect) => rect.topCenter.translate(0, rect.height / 4);

/// Holds [id] past the long-press timeout and moves it past the slop,
/// which lifts it.
Future<TestGesture> _lift(WidgetTester tester, String id) async {
  final gesture = await tester.startGesture(tester.getCenter(_inList(id)));
  await tester.pump(kLongPressTimeout + const Duration(milliseconds: 50));
  await gesture.moveBy(const Offset(0, kTouchSlop + 2));
  await tester.pump();
  return gesture;
}

/// Moves the finger to [to] and lets the cards finish stepping aside.
Future<void> _carryTo(
  WidgetTester tester,
  TestGesture gesture,
  Offset to,
) async {
  await gesture.moveTo(to);
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 200));
}

Future<void> _drop(WidgetTester tester, TestGesture gesture) async {
  await gesture.up();
  await tester.pumpAndSettle();
}

/// Lifts [id], carries it to [to] and drops it there.
Future<void> _dragTo(WidgetTester tester, String id, Offset to) async {
  final gesture = await _lift(tester, id);
  await _carryTo(tester, gesture, to);
  await _drop(tester, gesture);
}

Command_MoveNote _moveOf(String id, String? previous, String? next) =>
    Command_MoveNote(noteId: id, previousNoteId: previous, nextNoteId: next);

List<_Note> _others(List<String> ids) => [for (final id in ids) _Note(id)];

List<_Note> _pinned(List<String> ids) => [
  for (final id in ids) _Note(id, pinned: true),
];

void main() {
  group('a drop names its neighbours', () {
    testWidgets('a drop between d and e sends one move naming d and e', (
      tester,
    ) async {
      final keep = _Keep(_others(['d', 'e', 'f', 'g', 'h']));
      await _pump(tester, keep);

      await _dragTo(tester, 'f', _upperHalfOf(_slotOf(tester, 'e')));

      check(keep.moves).deepEquals([_moveOf('f', 'd', 'e')]);
    });

    testWidgets('the neighbours come from the section: at the head of '
        'Others no pinned card is named previous', (tester) async {
      final keep = _Keep([
        ..._pinned(['a', 'b']),
        ..._others(['d', 'e', 'f', 'g', 'h']),
      ]);
      await _pump(tester, keep);

      await _dragTo(tester, 'g', _upperHalfOf(_slotOf(tester, 'd')));

      check(keep.moves).deepEquals([_moveOf('g', null, 'd')]);
    });

    testWidgets("a drop past Others' last card names no next card", (
      tester,
    ) async {
      final keep = _Keep([
        ..._pinned(['a', 'b']),
        ..._others(['d', 'e', 'f', 'g', 'h']),
      ]);
      await _pump(tester, keep);
      final below = _slotOf(tester, 'h').bottomCenter.translate(0, 60);

      await _dragTo(tester, 'd', below);

      check(keep.moves).deepEquals([_moveOf('d', 'h', null)]);
    });

    testWidgets('a drop at the head of Pinned names no previous card', (
      tester,
    ) async {
      final keep = _Keep([
        ..._pinned(['a', 'b', 'c']),
        ..._others(['d', 'e']),
      ]);
      await _pump(tester, keep);

      await _dragTo(tester, 'c', _upperHalfOf(_slotOf(tester, 'a')));

      check(keep.moves).deepEquals([_moveOf('c', null, 'a')]);
    });

    testWidgets('a pinned card carried over Others lands at the tail of '
        'Pinned, and nothing unpins', (tester) async {
      final keep = _Keep([
        ..._pinned(['a', 'b', 'c']),
        ..._others(['d', 'e']),
      ]);
      await _pump(tester, keep);

      await _dragTo(tester, 'a', _upperHalfOf(_slotOf(tester, 'e')));

      check(keep.moves).deepEquals([_moveOf('a', 'c', null)]);
      check(keep.core.commands.whereType<Command_SetPinned>()).isEmpty();
    });

    testWidgets('an Others card carried over Pinned moves no pinned card, '
        'pins nothing, and lands at the head of Others', (tester) async {
      final keep = _Keep([
        ..._pinned(['a', 'b']),
        ..._others(['d', 'e', 'f', 'g', 'h']),
      ]);
      await _pump(tester, keep);
      final a = _slotOf(tester, 'a');
      final b = _slotOf(tester, 'b');

      final gesture = await _lift(tester, 'f');
      // Over b, level with e: the right-hand column of Pinned.
      await _carryTo(tester, gesture, b.center);
      check(_slotOf(tester, 'a')).equals(a);
      check(_slotOf(tester, 'b')).equals(b);
      await _drop(tester, gesture);

      check(keep.moves).deepEquals([_moveOf('f', null, 'd')]);
      check(keep.core.commands.whereType<Command_SetPinned>()).isEmpty();
    });

    testWidgets('a drop back on its own slot sends nothing', (tester) async {
      final keep = _Keep(_others(['d', 'e', 'f', 'g', 'h']));
      await _pump(tester, keep);
      final home = _slotOf(tester, 'f');

      final gesture = await _lift(tester, 'f');
      await _carryTo(tester, gesture, home.center.translate(10, 12));
      await _drop(tester, gesture);

      check(keep.moves).isEmpty();
    });
  });

  group('while a card is in the hand', () {
    testWidgets('its slot paints nothing and e steps into the slot it left', (
      tester,
    ) async {
      final keep = _Keep(_others(['d', 'e', 'f', 'g', 'h']));
      await _pump(tester, keep);
      final slotOfF = _slotOf(tester, 'f');

      final gesture = await _lift(tester, 'f');
      await _carryTo(tester, gesture, _upperHalfOf(_slotOf(tester, 'e')));

      check(_opacityOf(tester, 'f')).equals(0);
      check(_slotOf(tester, 'e').topLeft).equals(slotOfF.topLeft);
      await _drop(tester, gesture);
    });

    testWidgets('the copy in the hand casts a shadow and no card in the '
        'list does', (tester) async {
      final keep = _Keep(_others(['d', 'e', 'f', 'g', 'h']));
      await _pump(tester, keep);

      final gesture = await _lift(tester, 'f');
      await _carryTo(tester, gesture, _upperHalfOf(_slotOf(tester, 'e')));

      check(_elevationsInList(tester)).every((it) => it.equals(0));
      check(_elevationsOnScreen(tester).where((it) => it != 0)).deepEquals([6]);
      await _drop(tester, gesture);
    });

    testWidgets('the drag survives the section re-packing several times', (
      tester,
    ) async {
      final keep = _Keep(_others(['d', 'e', 'f', 'g', 'h']));
      await _pump(tester, keep);
      final d = _slotOf(tester, 'd');
      final e = _slotOf(tester, 'e');
      final h = _slotOf(tester, 'h');

      final gesture = await _lift(tester, 'f');
      await _carryTo(tester, gesture, _upperHalfOf(e));
      await _carryTo(tester, gesture, _upperHalfOf(d));
      await _carryTo(tester, gesture, h.bottomCenter.translate(0, 60));
      await _carryTo(tester, gesture, _upperHalfOf(e));
      await _drop(tester, gesture);

      check(keep.moves).deepEquals([_moveOf('f', 'd', 'e')]);
    });

    testWidgets('a change raised mid-drag moves nothing until the drop', (
      tester,
    ) async {
      final keep = _Keep(_others(['d', 'e', 'f', 'g', 'h']));
      await _pump(tester, keep);
      final gesture = await _lift(tester, 'f');
      final sent = keep.core.commands.length;

      keep.notes.firstWhere((note) => note.id == 'h').trashed = true;
      keep.changedElsewhere();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));

      expect(_inList('h'), findsOneWidget);
      check(keep.sentSince<Command_ViewCount>(sent)).isEmpty();

      await _drop(tester, gesture);
      expect(_inList('h'), findsNothing);
    });

    testWidgets('the list scrolls while the card is held at the bottom '
        'edge, and the drop names cards from below the fold', (tester) async {
      final ids = [for (var index = 0; index < 60; index++) 'n$index'];
      final keep = _Keep(_others(ids));
      await _pump(tester, keep);
      final first = _slotOf(tester, 'n0');
      final fold = _screen.height;
      final scrollable = tester.state<ScrollableState>(
        find.byType(Scrollable).first,
      );

      final gesture = await _lift(tester, 'n0');
      await gesture.moveTo(Offset(first.center.dx, _screen.height - 10));
      for (var frame = 0; frame < 60; frame++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      await _carryTo(tester, gesture, Offset(first.center.dx, 600));
      await tester.pump(const Duration(milliseconds: 100));
      final scrolled = scrollable.position.pixels;
      await _drop(tester, gesture);

      check(scrolled).isGreaterThan(0);
      final move = keep.moves.single;
      final previous = ids.indexOf(move.previousNoteId!);
      // Two columns of equal cards: a card's row is half its index.
      check(first.top + (previous ~/ 2) * first.height).isGreaterThan(fold);
      check(ids.indexOf(move.nextNoteId!)).equals(previous + 1);
    });
  });

  testWidgets('a pinned card carried far down the list still drops, at '
      'the tail of Pinned, and the list is live again', (tester) async {
    final keep = _Keep([
      ..._pinned(['a', 'b']),
      ..._others([for (var index = 0; index < 60; index++) 'n$index']),
    ]);
    await _pump(tester, keep);
    final a = _slotOf(tester, 'a');

    final gesture = await _lift(tester, 'a');
    await gesture.moveTo(Offset(a.center.dx, _screen.height - 10));
    for (var frame = 0; frame < 60; frame++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    await _carryTo(tester, gesture, Offset(a.center.dx, 600));
    await _drop(tester, gesture);

    check(keep.moves).deepEquals([_moveOf('a', 'b', null)]);
    keep.notes.firstWhere((note) => note.id == 'n59').trashed = true;
    keep.changedElsewhere();
    await tester.pumpAndSettle();
    expect(_inList('n59'), findsNothing);
  });

  group('after the drop', () {
    testWidgets('the card stays where it was let go until the answer', (
      tester,
    ) async {
      final keep = _Keep(_others(['d', 'e', 'f', 'g', 'h']));
      final withheld = WithholdingCore(
        keep.core,
        withholds: (command) => command is Command_MoveNote,
      );
      await _pumpOver(tester, withheld);
      final e = _slotOf(tester, 'e');

      final gesture = await _lift(tester, 'f');
      await _carryTo(tester, gesture, _upperHalfOf(e));
      await gesture.up();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));

      check(_slotOf(tester, 'f').topLeft).equals(e.topLeft);

      withheld.release();
      await tester.pumpAndSettle();
      check(_slotOf(tester, 'f').topLeft).equals(e.topLeft);
    });

    testWidgets('no card on screen casts a shadow', (tester) async {
      final keep = _Keep(_others(['d', 'e', 'f', 'g', 'h']));
      await _pump(tester, keep);

      await _dragTo(tester, 'f', _upperHalfOf(_slotOf(tester, 'e')));

      check(_elevationsOnScreen(tester)).every((it) => it.equals(0));
    });

    testWidgets('a refused move puts the card back and says so, and the '
        'list is live again', (tester) async {
      final keep = _Keep(_others(['d', 'e', 'f', 'g', 'h']))..refusing.add('f');
      await _pump(tester, keep);
      final home = _slotOf(tester, 'f');

      await _dragTo(tester, 'f', _upperHalfOf(_slotOf(tester, 'e')));

      check(_slotOf(tester, 'f').topLeft).equals(home.topLeft);
      expect(
        find.text('That note could not be moved. Try again.'),
        findsOneWidget,
      );
      keep.notes.firstWhere((note) => note.id == 'h').trashed = true;
      keep.changedElsewhere();
      await tester.pumpAndSettle();
      expect(_inList('h'), findsNothing);
    });
  });

  group('a drag that ends otherwise', () {
    testWidgets('a cancel mid-drag drops the card nowhere and leaves the '
        'list live', (tester) async {
      final keep = _Keep(_others(['d', 'e', 'f', 'g', 'h']));
      await _pump(tester, keep);
      final home = _slotOf(tester, 'f');

      final gesture = await _lift(tester, 'f');
      await _carryTo(tester, gesture, _upperHalfOf(_slotOf(tester, 'e')));
      await gesture.cancel();
      await tester.pumpAndSettle();

      expect(find.text('f'), findsOneWidget);
      check(_slotOf(tester, 'f').topLeft).equals(home.topLeft);
      check(_opacityOf(tester, 'f')).equals(1);
      check(keep.moves).isEmpty();
      keep.notes.firstWhere((note) => note.id == 'h').trashed = true;
      keep.changedElsewhere();
      await tester.pumpAndSettle();
      expect(_inList('h'), findsNothing);
    });

    testWidgets('a cancel mid-drag leaves no card with a shadow', (
      tester,
    ) async {
      final keep = _Keep(_others(['d', 'e', 'f', 'g', 'h']));
      await _pump(tester, keep);

      final gesture = await _lift(tester, 'f');
      await _carryTo(tester, gesture, _upperHalfOf(_slotOf(tester, 'e')));
      await gesture.cancel();
      await tester.pumpAndSettle();

      check(_elevationsOnScreen(tester)).every((it) => it.equals(0));
    });

    testWidgets('no card lifts while a drop is waiting for its answer', (
      tester,
    ) async {
      final keep = _Keep(_others(['d', 'e', 'f', 'g', 'h']));
      final withheld = WithholdingCore(
        keep.core,
        withholds: (command) => command is Command_MoveNote,
      );
      await _pumpOver(tester, withheld);
      final gesture = await _lift(tester, 'f');
      await _carryTo(tester, gesture, _upperHalfOf(_slotOf(tester, 'e')));
      await gesture.up();
      await tester.pump();

      final second = await _lift(tester, 'h');
      await _carryTo(tester, second, _upperHalfOf(_slotOf(tester, 'd')));

      expect(find.text('h'), findsOneWidget);
      check(_opacityOf(tester, 'h')).equals(1);
      check(_isSelected(tester, 'h')).isTrue();
      await second.up();
      await tester.pump();
      check(keep.moves).deepEquals([_moveOf('f', 'd', 'e')]);

      withheld.release();
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Cancel selection'));
      await tester.pumpAndSettle();
      await _dragTo(tester, 'h', _upperHalfOf(_slotOf(tester, 'd')));
      check(
        keep.moves,
      ).deepEquals([_moveOf('f', 'd', 'e'), _moveOf('h', null, 'd')]);
    });

    testWidgets('a move that meets a stopped core says so and leaves the '
        'list live', (tester) async {
      final keep = _Keep(_others(['d', 'e', 'f', 'g', 'h']))
        ..throwingOn.add('f');
      await _pump(tester, keep);

      await _dragTo(tester, 'f', _upperHalfOf(_slotOf(tester, 'e')));

      expect(
        find.text('The app could not reach its own core. Try again.'),
        findsOneWidget,
      );
      keep.notes.firstWhere((note) => note.id == 'h').trashed = true;
      keep.changedElsewhere();
      await tester.pumpAndSettle();
      expect(_inList('h'), findsNothing);
    });

    testWidgets('two moves inside one frame are read against the layout '
        'on screen', (tester) async {
      final keep = _Keep(_others(['d', 'e', 'f', 'g', 'h']));
      await _pump(tester, keep);
      final home = _slotOf(tester, 'f');
      final e = _slotOf(tester, 'e');

      final gesture = await _lift(tester, 'f');
      // No frame between the two: the second is read against the layout
      // still drawn, in which f's own slot is where it was.
      await gesture.moveTo(_upperHalfOf(e));
      await gesture.moveTo(_upperHalfOf(home));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      await _drop(tester, gesture);

      check(keep.moves).isEmpty();
    });

    testWidgets('a redraw in flight at the lift lands mid-drag, and the '
        'drop names neighbours from the section as it is then', (tester) async {
      final keep = _Keep(_others(['d', 'e', 'f', 'g', 'h']));
      var holdWindows = false;
      final withheld = WithholdingCore(
        keep.core,
        withholds: (command) => holdWindows && command is Command_ViewWindow,
      );
      await _pumpOver(tester, withheld);
      final d = _slotOf(tester, 'd');
      holdWindows = true;
      // Another device pins d; its redraw is out when f is lifted.
      keep.notes.firstWhere((note) => note.id == 'd').pinned = true;
      keep.changedElsewhere();
      await tester.pump();

      final gesture = await _lift(tester, 'f');
      await _carryTo(tester, gesture, _upperHalfOf(d));
      withheld.release();
      await tester.pump();
      await _drop(tester, gesture);

      check(keep.moves).deepEquals([_moveOf('f', null, 'e')]);
    });
  });

  group('a redraw that lands mid-drag', () {
    /// The screen over [keep], with every window withheld from the
    /// moment [change] is made elsewhere until the answer is released:
    /// a redraw already out when the card is lifted.
    Future<WithholdingCore> pumpWithARedrawOut(
      WidgetTester tester,
      _Keep keep,
    ) async {
      var holdWindows = false;
      final withheld = WithholdingCore(
        keep.core,
        withholds: (command) => holdWindows && command is Command_ViewWindow,
      );
      await _pumpOver(tester, withheld);
      holdWindows = true;
      return withheld;
    }

    Future<void> startRedraw(WidgetTester tester, _Keep keep) async {
      keep.changedElsewhere();
      await tester.pump();
    }

    testWidgets('a card dropped on its own slot sends nothing after one '
        'before it was pinned elsewhere', (tester) async {
      final keep = _Keep(_others(['d', 'e', 'f', 'g', 'h']));
      final withheld = await pumpWithARedrawOut(tester, keep);
      final home = _slotOf(tester, 'f');
      keep.notes.firstWhere((note) => note.id == 'd').pinned = true;
      await startRedraw(tester, keep);

      final gesture = await _lift(tester, 'f');
      await _carryTo(tester, gesture, home.center.translate(10, 12));
      withheld.release();
      await tester.pump();
      await _drop(tester, gesture);

      check(keep.moves).isEmpty();
    });

    testWidgets('a neighbour pinned elsewhere is skipped for the next card '
        'beyond it', (tester) async {
      final keep = _Keep(_others(['d', 'e', 'f', 'g', 'h']));
      final withheld = await pumpWithARedrawOut(tester, keep);
      final e = _slotOf(tester, 'e');
      keep.notes.firstWhere((note) => note.id == 'e').pinned = true;
      await startRedraw(tester, keep);

      final gesture = await _lift(tester, 'f');
      await _carryTo(tester, gesture, _upperHalfOf(e));
      withheld.release();
      await tester.pump();
      await _drop(tester, gesture);

      check(keep.moves).deepEquals([_moveOf('f', 'd', 'g')]);
    });

    testWidgets('a previous neighbour pinned elsewhere is skipped, and the '
        'card goes to the head of the section', (tester) async {
      final keep = _Keep(_others(['d', 'e', 'f', 'g', 'h']));
      final withheld = await pumpWithARedrawOut(tester, keep);
      final e = _slotOf(tester, 'e');
      keep.notes.firstWhere((note) => note.id == 'd').pinned = true;
      await startRedraw(tester, keep);

      final gesture = await _lift(tester, 'f');
      await _carryTo(tester, gesture, _upperHalfOf(e));
      withheld.release();
      await tester.pump();
      await _drop(tester, gesture);

      check(keep.moves).deepEquals([_moveOf('f', null, 'e')]);
    });

    testWidgets('the dropped card is held at the gap until the answer, '
        'over the section as it is after a card left', (tester) async {
      final keep = _Keep(_others(['d', 'e', 'f', 'g', 'h']));
      var holdWindows = false;
      final windows = WithholdingCore(
        keep.core,
        withholds: (command) => holdWindows && command is Command_ViewWindow,
      );
      final moves = WithholdingCore(
        windows,
        withholds: (command) => command is Command_MoveNote,
      );
      await _pumpOver(tester, moves);
      final d = _slotOf(tester, 'd');
      holdWindows = true;
      keep.notes.firstWhere((note) => note.id == 'h').pinned = true;
      await startRedraw(tester, keep);

      final gesture = await _lift(tester, 'f');
      await _carryTo(tester, gesture, _upperHalfOf(d));
      windows.release();
      await tester.pump();
      await gesture.up();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));

      check(keep.moves).deepEquals([_moveOf('f', null, 'd')]);
      final f = _slotOf(tester, 'f');
      check(f.top).equals(_slotOf(tester, 'd').top);
      check(f.left).isLessThan(_slotOf(tester, 'd').left);
      moves.release();
      await tester.pumpAndSettle();
    });

    testWidgets('a card dropped between two neighbours a redraw swapped '
        'stands right after the previous one the person saw', (tester) async {
      final keep = _Keep(_others(['d', 'e', 'f', 'g', 'h']));
      var holdWindows = false;
      final windows = WithholdingCore(
        keep.core,
        withholds: (command) => holdWindows && command is Command_ViewWindow,
      );
      final moves = WithholdingCore(
        windows,
        withholds: (command) => command is Command_MoveNote,
      );
      await _pumpOver(tester, moves);
      final slots = [
        for (final id in ['d', 'e', 'f']) _slotOf(tester, id),
      ];
      holdWindows = true;
      // Another device moves e before d: the section is now e d f g h.
      final e = keep.notes.firstWhere((note) => note.id == 'e');
      keep.notes
        ..remove(e)
        ..insert(0, e);
      await startRedraw(tester, keep);

      final gesture = await _lift(tester, 'h');
      await _carryTo(tester, gesture, _upperHalfOf(slots[1]));
      windows.release();
      await tester.pump();
      await gesture.up();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));

      void checkHeldAfterD() {
        check(_slotOf(tester, 'e').topLeft).equals(slots[0].topLeft);
        check(_slotOf(tester, 'd').topLeft).equals(slots[1].topLeft);
        check(_slotOf(tester, 'h').topLeft).equals(slots[2].topLeft);
      }

      checkHeldAfterD();
      moves.release();
      await tester.pumpAndSettle();
      checkHeldAfterD();
      check(keep.moves).length.equals(1);
    });

    testWidgets('a dragged card that left the section mid-drag moves '
        'nothing', (tester) async {
      final keep = _Keep(_others(['d', 'e', 'f', 'g', 'h']));
      final withheld = await pumpWithARedrawOut(tester, keep);
      final d = _slotOf(tester, 'd');
      keep.notes.firstWhere((note) => note.id == 'f').pinned = true;
      await startRedraw(tester, keep);

      final gesture = await _lift(tester, 'f');
      await _carryTo(tester, gesture, _upperHalfOf(d));
      withheld.release();
      await tester.pump();
      await _drop(tester, gesture);

      check(keep.moves).isEmpty();
      check(tester.takeException()).isNull();
    });
  });

  testWidgets('a cancel near the bottom edge stops the scroll', (tester) async {
    final keep = _Keep(_others([for (var i = 0; i < 60; i++) 'n$i']));
    await _pump(tester, keep);
    final first = _slotOf(tester, 'n0');
    final scrollable = tester.state<ScrollableState>(
      find.byType(Scrollable).first,
    );

    final gesture = await _lift(tester, 'n0');
    // Past the edge, so the card overhangs it by far more than one step.
    await gesture.moveTo(Offset(first.center.dx, _screen.height + 200));
    for (var frame = 0; frame < 5; frame++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    await gesture.cancel();
    await tester.pump(const Duration(milliseconds: 50));
    final atCancel = scrollable.position.pixels;
    await tester.pumpAndSettle();

    check(atCancel).isGreaterThan(0);
    check(scrollable.position.pixels).isLessThan(atCancel + 21);
  });

  group('where no card drags', () {
    Future<void> pressAndCarry(WidgetTester tester, String id) async {
      final to = _upperHalfOf(_slotOf(tester, 'd'));
      await _dragTo(tester, id, to);
    }

    testWidgets('under Last edited the press selects and nothing moves', (
      tester,
    ) async {
      final keep = _Keep(
        _others(['d', 'e', 'f']),
        sort: const ViewSort.lastEdited(oldestFirst: false),
      );
      await _pump(tester, keep);

      await pressAndCarry(tester, 'f');

      check(_isSelected(tester, 'f')).isTrue();
      check(keep.moves).isEmpty();
    });

    testWidgets('in the archive the press selects and nothing moves', (
      tester,
    ) async {
      final keep = _Keep([
        for (final id in ['d', 'e', 'f']) _Note(id, archived: true),
      ]);
      await _pump(tester, keep);
      await tester.tap(find.byTooltip('Open navigation menu'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Archive'));
      await tester.pumpAndSettle();

      await pressAndCarry(tester, 'f');

      check(_isSelected(tester, 'f')).isTrue();
      check(keep.moves).isEmpty();
    });

    testWidgets('in a label view the press selects and nothing moves', (
      tester,
    ) async {
      final keep = _Keep([
        for (final id in ['d', 'e', 'f']) _Note(id, labelId: 'l-work'),
      ]);
      await _pump(tester, keep);
      await tester.tap(find.byTooltip('Open navigation menu'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Work'));
      await tester.pumpAndSettle();

      await pressAndCarry(tester, 'f');

      check(_isSelected(tester, 'f')).isTrue();
      check(keep.moves).isEmpty();
    });
  });

  group('the selection', () {
    testWidgets('a drag ends the selection its press made', (tester) async {
      final keep = _Keep(_others(['d', 'e', 'f']));
      await _pump(tester, keep);

      final gesture = await _lift(tester, 'f');

      expect(find.byTooltip('Cancel selection'), findsNothing);
      await _drop(tester, gesture);
      check(_isSelected(tester, 'f')).isFalse();
    });

    testWidgets('a press that does not move still selects', (tester) async {
      final keep = _Keep(_others(['d', 'e', 'f']));
      await _pump(tester, keep);

      await tester.longPress(_inList('f'));
      await tester.pumpAndSettle();

      check(_isSelected(tester, 'f')).isTrue();
      expect(find.byTooltip('Cancel selection'), findsOneWidget);
      check(keep.moves).isEmpty();
    });

    testWidgets('a held card that has not moved is selected, not lifted', (
      tester,
    ) async {
      final keep = _Keep(_others(['d', 'e', 'f']));
      await _pump(tester, keep);

      final gesture = await tester.startGesture(tester.getCenter(_inList('f')));
      await tester.pump(kLongPressTimeout + const Duration(milliseconds: 50));

      check(_isSelected(tester, 'f')).isTrue();
      check(_elevationsOnScreen(tester)).every((it) => it.equals(0));
      await gesture.up();
      await tester.pumpAndSettle();
    });
  });
}
