import 'package:checks/checks.dart';
import 'package:flutter/material.dart' hide Card;
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/core/core_bindings.dart';
import 'package:keepclone/core/core_client.dart';
import 'package:keepclone/notes/list/notes_list_screen.dart';

import '../../support/fake_core_client.dart';
import '../../support/withholding_core.dart';

/// A phone-sized window: the sheet's field is typed into on it.
const _screen = Size(400, 900);

/// What the bridge fails a command with once the core is gone.
const _stopped = CoreUnavailable(
  kind: CoreUnavailableKind.stopped,
  message: 'the core is gone',
);

/// A core whose `LabelsCarried` is counted from which labels each note
/// holds, and whose label writes change that — the core's answer, as
/// this test scripts it. The screen under test counts nothing.
final class _Keep {
  _Keep(this.carrying);

  /// Each note's labels, by id; the notes are the view's cards in order.
  final Map<String, Set<String>> carrying;

  /// The labels `LabelsCarried` answers, in its order.
  final labels = <(String, String)>[
    ('l-work', 'Work'),
    ('l-home', 'Home'),
    ('l-ideas', 'Ideas'),
  ];

  /// Notes whose label writes are refused.
  final refusing = <String>{};

  /// Names `CreateLabel` refuses as in use — the core's fold, which
  /// this test stands in for and the screen does not repeat.
  final inUse = <String>{};

  var refusingTheRead = false;

  /// Label writes fail with `CoreUnavailable(stopped)`, as the bridge
  /// fails a command once the core is gone.
  var gone = false;

  late final core = FakeCoreClient(answering: _answer);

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
    // The drawer's answer, which the sheet must not be drawn from.
    Command_Labels() => const Reply.labels(
      labels: [
        Label(id: 'l-drawer', name: 'Drawer only', trashed: false, aliases: []),
      ],
    ),
    Command_OpenView() => const Reply.viewOpened(viewId: 'view-1'),
    Command_ViewCount() => Reply.counted(
      count: carrying.length,
      pinnedCount: 0,
      archivedCount: 0,
    ),
    Command_ViewWindow(:final offset, :final count) => Reply.window(
      cards: [
        for (final id in carrying.keys.skip(offset).take(count)) _card(id),
      ],
    ),
    Command_LabelsCarried(:final noteIds) => _carried(noteIds),
    Command_LabelsMatching(:final query) => _matching(query),
    Command_ActOnNotes(:final noteIds, :final action) => _actOn(
      noteIds,
      action,
    ),
    Command_CreateLabel(:final name) => _create(name),
    _ => const Reply.done(),
  };

  /// The core's batch over the label actions: every note attempted, and
  /// one `ViewChanged` for the lot when any note took it.
  Reply _actOn(List<String> noteIds, NoteAction action) {
    if (gone) throw _stopped;
    final applied = <String>[];
    final refused = <NoteRefusal>[];
    for (final noteId in noteIds) {
      if (refusing.contains(noteId)) {
        final failure = Failure.noSuchNote(noteId: noteId);
        refused.add(NoteRefusal(noteId: noteId, failure: failure));
        continue;
      }
      final held = carrying[noteId]!;
      switch (action) {
        case NoteAction_AddLabel(:final labelId):
          held.add(labelId);
        case NoteAction_RemoveLabel(:final labelId):
          held.remove(labelId);
        default:
          throw StateError('the sheet sends label actions only');
      }
      applied.add(noteId);
    }
    if (applied.isNotEmpty) {
      core.raisesNext.add(
        CoreEvent.viewChanged(
          viewId: 'view-1',
          from: 0,
          to: carrying.length,
          origin: const Origin.local(commandId: 1),
        ),
      );
    }
    return Reply.actedOnNotes(applied: applied, refused: refused);
  }

  Reply _carried(List<String> noteIds) {
    if (refusingTheRead) {
      return const Reply.refused(failure: Failure.internal(message: 'no'));
    }
    return Reply.labelsCarried(
      labels: [
        for (final (id, name) in labels)
          CarriedLabel(id: id, name: name, coverage: _coverage(id, noteIds)),
      ],
    );
  }

  /// The labels whose name contains [query]: case ignored, and `ß`
  /// read as `ss`, which is the whole of the core's fold on these names.
  Reply _matching(String query) {
    String folded(String text) => text.toLowerCase().replaceAll('ß', 'ss');
    return Reply.labels(
      labels: [
        for (final (id, name) in labels)
          if (folded(name).contains(folded(query)))
            Label(id: id, name: name, trashed: false, aliases: const []),
      ],
    );
  }

  LabelCoverage _coverage(String labelId, List<String> noteIds) {
    final count = noteIds.where((id) => carrying[id]!.contains(labelId));
    if (count.isEmpty) return LabelCoverage.none;
    return count.length == noteIds.length
        ? LabelCoverage.all
        : LabelCoverage.some;
  }

  Reply _create(String name) {
    if (inUse.contains(name)) {
      return Reply.refused(
        failure: Failure.labelNameInUse(
          name: 'Straße',
          labelId: 'label-strasse',
        ),
      );
    }
    labels.add(('l-new', name));
    return const Reply.labelCreated(labelId: 'l-new');
  }

  static Card _card(String id) => Card(
    id: id,
    title: id,
    preview: const CardPreview(lines: [], tickedCount: 0, truncated: false),
    pinned: false,
    archived: false,
    labels: const [],
    showsCheckboxes: false,
    attachments: const [],
  );

  List<T> sentSince<T extends Command>(int from) =>
      core.commands.skip(from).whereType<T>().toList();

  /// The one batch sent since [from].
  Command_ActOnNotes batchSince(int from) =>
      sentSince<Command_ActOnNotes>(from).single;

  /// Another device's write: raised now, with no command under it.
  void changedElsewhere() => core.raise(
    CoreEvent.viewChanged(
      viewId: 'view-1',
      from: 0,
      to: carrying.length,
      origin: const Origin.remote(),
    ),
  );
}

Future<void> _pump(WidgetTester tester, CoreClient core) async {
  tester.view.physicalSize = _screen;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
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

Future<void> _select(WidgetTester tester, List<String> ids) async {
  await tester.longPress(find.text(ids.first));
  await tester.pumpAndSettle();
  for (final id in ids.skip(1)) {
    await tester.tap(find.text(id));
    await tester.pumpAndSettle();
  }
}

/// Selects [ids] and opens the sheet from the bar.
Future<void> _openOver(WidgetTester tester, List<String> ids) async {
  await _select(tester, ids);
  await tester.tap(find.byTooltip('Label'));
  await tester.pumpAndSettle();
}

Finder _inSheet(Finder finder) =>
    find.descendant(of: find.byType(BottomSheet), matching: finder);

bool? _markOf(WidgetTester tester, String name) => tester
    .widget<CheckboxListTile>(
      find.ancestor(
        of: _inSheet(find.text(name)),
        matching: find.byType(CheckboxListTile),
      ),
    )
    .value;

Future<void> _tapRow(WidgetTester tester, String name) async {
  await tester.tap(_inSheet(find.text(name)));
  await tester.pumpAndSettle();
}

final _field = find.byKey(const ValueKey('label-sheet-field'));

String _fieldText(WidgetTester tester) =>
    tester.widget<TextField>(_field).controller!.text;

/// Three notes: Work on all, Home on one, Ideas on none.
_Keep _threeNotes() => _Keep({
  'a': {'l-work', 'l-home'},
  'b': {'l-work'},
  'c': {'l-work'},
});

void main() {
  testWidgets('the bar offers Label, which asks LabelsCarried over exactly '
      'the selected notes', (tester) async {
    final keep = _threeNotes();
    await _pump(tester, keep.core);
    final from = keep.core.commands.length;

    await _openOver(tester, ['a', 'c']);

    final asked = keep.sentSince<Command_LabelsCarried>(from);
    check(asked).length.equals(1);
    check(asked.single.noteIds).unorderedEquals(['a', 'c']);
    expect(find.text('Label 2 notes'), findsOneWidget);
  });

  testWidgets('the rows are what LabelsCarried answered, in its order, and '
      'not the drawer\'s labels', (tester) async {
    final keep = _threeNotes();
    await _pump(tester, keep.core);

    await _openOver(tester, ['a']);

    expect(find.text('Label note'), findsOneWidget);
    expect(_inSheet(find.text('Drawer only')), findsNothing);
    final work = tester.getTopLeft(_inSheet(find.text('Work'))).dy;
    final home = tester.getTopLeft(_inSheet(find.text('Home'))).dy;
    final ideas = tester.getTopLeft(_inSheet(find.text('Ideas'))).dy;
    check(work).isLessThan(home);
    check(home).isLessThan(ideas);
  });

  testWidgets('All takes the label off every opened note, Some and None '
      'put it on every one', (tester) async {
    final keep = _threeNotes();
    await _pump(tester, keep.core);
    await _openOver(tester, ['a', 'b', 'c']);
    check(_markOf(tester, 'Work')).equals(true);
    check(_markOf(tester, 'Home')).isNull();
    check(_markOf(tester, 'Ideas')).equals(false);

    var from = keep.core.commands.length;
    await _tapRow(tester, 'Work');
    final removed = keep.batchSince(from);
    check(removed.noteIds).unorderedEquals(['a', 'b', 'c']);
    check(
      removed.action,
    ).equals(const NoteAction.removeLabel(labelId: 'l-work'));

    for (final (name, labelId) in [('Home', 'l-home'), ('Ideas', 'l-ideas')]) {
      from = keep.core.commands.length;
      await _tapRow(tester, name);
      final added = keep.batchSince(from);
      check(added.noteIds).unorderedEquals(['a', 'b', 'c']);
      check(added.action).equals(NoteAction.addLabel(labelId: labelId));
    }
    check(_markOf(tester, 'Home')).equals(true);
    check(_markOf(tester, 'Work')).equals(false);
  });

  testWidgets('a tap refused for every note leaves the mark the core answers '
      'and says so inside the sheet', (tester) async {
    final keep = _threeNotes()..refusing.addAll(['a', 'b', 'c']);
    await _pump(tester, keep.core);
    await _openOver(tester, ['a', 'b', 'c']);

    await _tapRow(tester, 'Ideas');

    check(_markOf(tester, 'Ideas')).equals(false);
    expect(
      _inSheet(find.text('3 notes could not be labelled. Try again.')),
      findsOneWidget,
    );
    expect(find.byType(SnackBar), findsNothing);
  });

  testWidgets('a tap refused for one of three shows Some, and the next tap '
      'still acts on all three', (tester) async {
    final keep = _threeNotes()..refusing.add('b');
    await _pump(tester, keep.core);
    await _openOver(tester, ['a', 'b', 'c']);

    await _tapRow(tester, 'Ideas');

    check(_markOf(tester, 'Ideas')).isNull();
    expect(
      _inSheet(find.text('1 note could not be labelled. Try again.')),
      findsOneWidget,
    );

    keep.refusing.clear();
    final from = keep.core.commands.length;
    await _tapRow(tester, 'Ideas');

    check(keep.batchSince(from).noteIds).unorderedEquals(['a', 'b', 'c']);
    check(_markOf(tester, 'Ideas')).equals(true);
    expect(find.text('1 note could not be labelled. Try again.'), findsNothing);
  });

  testWidgets('a tap is one batch, no command per note, and the list '
      'redraws once', (tester) async {
    final keep = _threeNotes();
    await _pump(tester, keep.core);
    await _openOver(tester, ['a', 'b', 'c']);
    final from = keep.core.commands.length;

    await _tapRow(tester, 'Ideas');

    check(keep.sentSince<Command_ActOnNotes>(from)).length.equals(1);
    check(keep.sentSince<Command_AddLabel>(from)).isEmpty();
    check(keep.sentSince<Command_ViewCount>(from)).length.equals(1);
    check(keep.sentSince<Command_ViewWindow>(from)).length.equals(1);
  });

  testWidgets('a second tap while one is out sends nothing', (tester) async {
    final keep = _threeNotes();
    final core = WithholdingCore(
      keep.core,
      withholds: (command) => command is Command_ActOnNotes,
    );
    await _pump(tester, core);
    await _openOver(tester, ['a', 'b', 'c']);
    final from = keep.core.commands.length;

    await tester.tap(_inSheet(find.text('Ideas')));
    await tester.pump();
    await tester.tap(_inSheet(find.text('Home')));
    await tester.pump();
    await tester.enterText(_field, 'Errands');
    await tester.pump();
    await tester.tap(_inSheet(find.text('Create "Errands"')));
    await tester.pump();

    final sent = keep.core.commands.skip(from).toList();
    check(
      sent.whereType<Command_ActOnNotes>().map((c) => c.action),
    ).deepEquals([const NoteAction.addLabel(labelId: 'l-ideas')]);
    check(sent.whereType<Command_CreateLabel>()).isEmpty();
    core.release();
    await tester.enterText(_field, '');
    await tester.pumpAndSettle();
    check(_markOf(tester, 'Ideas')).equals(true);
  });

  testWidgets('typing narrows the rows to names containing it, case '
      'ignored, each keeping its mark, and offers to create it', (
    tester,
  ) async {
    final keep = _threeNotes();
    await _pump(tester, keep.core);
    await _openOver(tester, ['a', 'b']);

    await tester.enterText(_field, 'hO');
    await tester.pumpAndSettle();

    expect(_inSheet(find.text('Home')), findsOneWidget);
    check(_markOf(tester, 'Home')).isNull();
    expect(_inSheet(find.text('Work')), findsNothing);
    expect(_inSheet(find.text('Ideas')), findsNothing);
    expect(_inSheet(find.text('Create "hO"')), findsOneWidget);

    await tester.enterText(_field, '');
    await tester.pumpAndSettle();

    check(_markOf(tester, 'Work')).equals(true);
    expect(_inSheet(find.text('Ideas')), findsOneWidget);
    expect(_inSheet(find.textContaining('Create')), findsNothing);
  });

  testWidgets('create sends the name as typed, puts the new label on every '
      'note, reads the marks again and clears the field', (tester) async {
    final keep = _threeNotes();
    await _pump(tester, keep.core);
    await _openOver(tester, ['a', 'b']);
    final from = keep.core.commands.length;

    await tester.enterText(_field, ' Errands');
    await tester.pumpAndSettle();
    await tester.tap(_inSheet(find.text('Create " Errands"')));
    await tester.pumpAndSettle();

    final sent = keep.core.commands.skip(from).toList();
    check(sent.whereType<Command_CreateLabel>().single.name).equals(' Errands');
    final batch = sent.whereType<Command_ActOnNotes>().single;
    check(batch.noteIds).unorderedEquals(['a', 'b']);
    check(batch.action).equals(const NoteAction.addLabel(labelId: 'l-new'));
    check(
      sent.lastIndexWhere((command) => command is Command_LabelsCarried),
    ).isGreaterThan(sent.indexOf(batch));
    check(_fieldText(tester)).equals('');
    check(_markOf(tester, ' Errands')).equals(true);
  });

  testWidgets('a name the core calls in use is sent anyway, said with what '
      'was typed, kept in the field, and nothing else is sent', (tester) async {
    final keep = _threeNotes()
      ..labels.add(('l-strasse', 'Straße'))
      ..inUse.addAll(['strasse', 'work']);
    await _pump(tester, keep.core);
    await _openOver(tester, ['a']);

    for (final typed in ['strasse', 'work']) {
      final from = keep.core.commands.length;
      await tester.enterText(_field, typed);
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();

      final sent = keep.core.commands.skip(from).toList();
      check(sent.whereType<Command_CreateLabel>().single.name).equals(typed);
      check(sent.whereType<Command_ActOnNotes>()).isEmpty();
      expect(_inSheet(find.text('"$typed" already exists')), findsOneWidget);
      check(_fieldText(tester)).equals(typed);
    }
  });

  testWidgets('an empty field offers no create and its submit sends nothing', (
    tester,
  ) async {
    final keep = _threeNotes();
    await _pump(tester, keep.core);
    await _openOver(tester, ['a']);
    final from = keep.core.commands.length;

    await tester.showKeyboard(_field);
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();

    expect(_inSheet(find.textContaining('Create')), findsNothing);
    check(keep.sentSince<Command_CreateLabel>(from)).isEmpty();
  });

  testWidgets('a read that fails on the bar\'s press opens no sheet and says '
      'so on the list', (tester) async {
    final keep = _threeNotes()..refusingTheRead = true;
    await _pump(tester, keep.core);

    await _openOver(tester, ['a']);

    expect(find.byType(BottomSheet), findsNothing);
    expect(
      find.text('The labels could not be read. Try again.'),
      findsOneWidget,
    );
    expect(find.byTooltip('Cancel selection'), findsOneWidget);
  });

  testWidgets('a tap under a filter applies the row tapped, not the one at '
      'its place in the whole answer', (tester) async {
    final keep = _threeNotes();
    await _pump(tester, keep.core);
    await _openOver(tester, ['a', 'b']);
    await tester.enterText(_field, 'ide');
    await tester.pumpAndSettle();
    final from = keep.core.commands.length;

    await _tapRow(tester, 'Ideas');

    check(
      keep.batchSince(from).action,
    ).equals(const NoteAction.addLabel(labelId: 'l-ideas'));
  });

  testWidgets('after a refused tap the list is drawn again when the view '
      'changes', (tester) async {
    final keep = _threeNotes()..refusing.addAll(['a', 'b', 'c']);
    await _pump(tester, keep.core);
    await _openOver(tester, ['a', 'b', 'c']);
    await _tapRow(tester, 'Ideas');
    final from = keep.core.commands.length;

    keep.changedElsewhere();
    await tester.pumpAndSettle();

    check(keep.sentSince<Command_ViewWindow>(from)).isNotEmpty();
  });

  testWidgets('after a tap the core did not answer the list is drawn again '
      'when the view changes', (tester) async {
    final keep = _threeNotes()..gone = true;
    await _pump(tester, keep.core);
    await _openOver(tester, ['a', 'b', 'c']);
    await _tapRow(tester, 'Ideas');
    expect(
      _inSheet(find.text('The app could not reach its own core. Try again.')),
      findsOneWidget,
    );
    final from = keep.core.commands.length;

    keep.changedElsewhere();
    await tester.pumpAndSettle();

    check(keep.sentSince<Command_ViewWindow>(from)).isNotEmpty();
  });

  testWidgets('the keyboard\'s submit while a tap is out sends nothing', (
    tester,
  ) async {
    final keep = _threeNotes();
    final core = WithholdingCore(
      keep.core,
      withholds: (command) => command is Command_ActOnNotes,
    );
    await _pump(tester, core);
    await _openOver(tester, ['a', 'b', 'c']);
    await tester.enterText(_field, 'Errands');
    await tester.pump();
    final from = keep.core.commands.length;

    await tester.tap(_inSheet(find.text('Create "Errands"')));
    await tester.pump();
    await tester.showKeyboard(_field);
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pump();

    check(keep.sentSince<Command_CreateLabel>(from)).length.equals(1);
    core.release();
    await tester.pumpAndSettle();
  });

  testWidgets('a second press on Label while the read is out opens one '
      'sheet', (tester) async {
    final keep = _threeNotes();
    final core = WithholdingCore(
      keep.core,
      withholds: (command) => command is Command_LabelsCarried,
    );
    await _pump(tester, core);
    await _select(tester, ['a']);
    final from = keep.core.commands.length;

    await tester.tap(find.byTooltip('Label'));
    await tester.pump();
    await tester.tap(find.byTooltip('Label'));
    await tester.pump();
    core.release();
    await tester.pumpAndSettle();

    check(keep.sentSince<Command_LabelsCarried>(from)).length.equals(1);
    expect(find.byType(BottomSheet), findsOneWidget);
  });
}
