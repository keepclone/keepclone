import 'package:checks/checks.dart';
import 'package:flutter/material.dart' hide Card;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/core/core_bindings.dart';
import 'package:keepclone/notes/editor/note_editor_screen.dart';
import 'package:keepclone/notes/list/notes_list_screen.dart';
import 'package:keepclone/notes/list/trash_view.dart';
import 'package:keepclone/notes/list/widgets/note_card.dart';

import '../../support/fake_core_client.dart';
import '../editor/note_fixture.dart';

/// A phone-sized window, tall enough that the drawer is drawn whole.
const _screen = Size(400, 900);

/// One note as this test's core keeps it.
final class _Note {
  const _Note(this.id, {this.archived = false, this.labelId});

  final String id;
  final bool archived;
  final String? labelId;

  Card get card => Card(
    id: id,
    title: id,
    preview: const CardPreview(lines: [], tickedCount: 0, truncated: false),
    pinned: false,
    archived: archived,
    labels: const [],
    showsCheckboxes: false,
    attachments: const [],
  );
}

/// A core with an unlabelled note and one under the label Work, both in
/// Notes, and the Work one in Work's view as well; one note in Archive;
/// and an empty trash. Which notes a filter admits is this fake's,
/// standing in for the core's: Notes holds every unarchived note,
/// labelled or not. The screen decides nothing about it.
final class _Keep {
  static const _notes = [
    _Note('in notes'),
    _Note('in archive', archived: true),
    _Note('at work', labelId: 'l-work'),
  ];

  var _opened = 0;
  final _filters = <String, ViewFilter>{};

  late final core = FakeCoreClient(answering: _answer);

  /// The filter of the view the screen last opened.
  ViewFilter get lastFilter =>
      core.commands.whereType<Command_OpenView>().last.filter;

  List<_Note> _in(ViewFilter filter) => [
    for (final note in _notes)
      if (switch (filter) {
        ViewFilter_Notes() => !note.archived,
        ViewFilter_Archive() => note.archived,
        ViewFilter_Label(:final labelId) => note.labelId == labelId,
        ViewFilter_Trash() => false,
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
    Command_Labels() => const Reply.labels(
      labels: [Label(id: 'l-work', name: 'Work', trashed: false, aliases: [])],
    ),
    Command_TrashWindow() => const Reply.trashWindow(days: 30),
    Command_OpenView(:final filter) => _open(filter),
    Command_CloseView() => const Reply.viewClosed(),
    Command_Note() => Reply.noteRead(note: noteSaying('')),
    Command_ViewCount(:final viewId) => Reply.counted(
      count: _in(_filters[viewId]!).length,
      pinnedCount: 0,
      archivedCount: 0,
    ),
    Command_ViewWindow(:final viewId, :final offset, :final count) =>
      Reply.window(
        cards: [
          for (final note in _in(_filters[viewId]!).skip(offset).take(count))
            note.card,
        ],
      ),
    _ => const Reply.done(),
  };

  Reply _open(ViewFilter filter) {
    final viewId = 'view-${++_opened}';
    _filters[viewId] = filter;
    return Reply.viewOpened(viewId: viewId);
  }
}

/// The list pushed over a host, so leaving the screen has somewhere to
/// go and can be seen.
Future<void> _pump(WidgetTester tester, _Keep keep) async {
  tester.view.physicalSize = _screen;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  addTearDown(keep.core.close);
  final list = NotesListScreen(
    core: keep.core,
    onAccount: () async {},
    onSettings: () async {},
  );
  await tester.pumpWidget(MaterialApp(home: _Host(screen: list)));
  await tester.tap(find.text('open the list'));
  await tester.pumpAndSettle();
}

/// What the app told Android over the platform channel: each
/// `setFrameworkHandlesBack` in order, and whether it asked to be
/// closed.
final class _Android {
  final handlesBack = <bool>[];
  var popped = false;

  /// The answer Android acts on at the next back: false finishes the
  /// activity without Flutter hearing the back at all.
  bool get lastHandlesBack => handlesBack.last;

  Future<Object?> heard(MethodCall call) async {
    switch (call.method) {
      case 'SystemNavigator.setFrameworkHandlesBack':
        handlesBack.add(call.arguments as bool);
      case 'SystemNavigator.pop':
        popped = true;
    }
    return null;
  }
}

/// The list as the app's first route, as `main.dart` puts it, with the
/// lifecycle resumed: `WidgetsApp` tells the platform nothing before
/// it knows one. The binding resets the lifecycle after each test.
Future<_Android> _pumpFirst(WidgetTester tester, _Keep keep) async {
  tester.view.physicalSize = _screen;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  addTearDown(keep.core.close);
  final android = _Android();
  final messenger = tester.binding.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(SystemChannels.platform, android.heard);
  addTearDown(
    () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
  );
  tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  await tester.pumpWidget(
    MaterialApp(
      home: NotesListScreen(
        core: keep.core,
        onAccount: () async {},
        onSettings: () async {},
      ),
    ),
  );
  await tester.pumpAndSettle();
  return android;
}

class _Host extends StatelessWidget {
  const _Host({required this.screen});

  final Widget screen;

  @override
  Widget build(BuildContext context) => Scaffold(
    body: Center(
      child: FilledButton(
        onPressed: () => Navigator.of(
          context,
        ).push(MaterialPageRoute<void>(builder: (_) => screen)),
        child: const Text('open the list'),
      ),
    ),
  );
}

Future<void> _openTheDrawer(WidgetTester tester) async {
  await tester.tap(find.byTooltip('Open navigation menu'));
  await tester.pumpAndSettle();
}

/// Opens the drawer and chooses the destination titled [title].
Future<void> _choose(WidgetTester tester, String title) async {
  await _openTheDrawer(tester);
  await tester.tap(_inTheDrawer(title));
  await tester.pumpAndSettle();
}

/// The system back, as Android sends it.
Future<void> _back(WidgetTester tester) async {
  await tester.binding.handlePopRoute();
  await tester.pumpAndSettle();
}

Finder _inTheDrawer(String title) =>
    find.descendant(of: find.byType(Drawer), matching: find.text(title));

Finder _barTitled(String title) =>
    find.descendant(of: find.byType(AppBar), matching: find.text(title));

bool _markedInTheDrawer(WidgetTester tester, String title) => tester
    .widget<ListTile>(
      find.ancestor(of: _inTheDrawer(title), matching: find.byType(ListTile)),
    )
    .selected;

Future<void> _select(WidgetTester tester, String id) async {
  await tester.longPress(find.text(id));
  await tester.pumpAndSettle();
}

void _checkNothingSelected(WidgetTester tester, String id) {
  final card = tester.widget<NoteCard>(
    find.ancestor(of: find.text(id), matching: find.byType(NoteCard)),
  );
  check(card.selected).isFalse();
  expect(find.byTooltip('Cancel selection'), findsNothing);
}

/// Notes, as a person sees it: the title, the plus, its notes labelled
/// or not, the view under the notes filter, and the drawer's mark on it.
Future<void> _checkShowsNotes(WidgetTester tester, _Keep keep) async {
  expect(_barTitled('Notes'), findsOneWidget);
  expect(find.byTooltip('New note'), findsOneWidget);
  expect(find.text('in notes'), findsOneWidget);
  expect(find.text('at work'), findsOneWidget);
  check(keep.lastFilter).equals(const ViewFilter.notes());
  await _openTheDrawer(tester);
  check(_markedInTheDrawer(tester, 'Notes')).isTrue();
}

void _checkLeftTheScreen() {
  expect(find.byType(NotesListScreen), findsNothing);
  expect(find.text('open the list'), findsOneWidget);
}

void main() {
  group('the system back', () {
    testWidgets('from Archive shows Notes', (tester) async {
      final keep = _Keep();
      await _pump(tester, keep);
      await _choose(tester, 'Archive');

      await _back(tester);

      expect(_barTitled('Archive'), findsNothing);
      await _checkShowsNotes(tester, keep);
    });

    testWidgets("from a label's view shows Notes", (tester) async {
      final keep = _Keep();
      await _pump(tester, keep);
      await _choose(tester, 'Work');

      await _back(tester);

      expect(_barTitled('Work'), findsNothing);
      await _checkShowsNotes(tester, keep);
    });

    testWidgets('from Trash shows Notes, and the trash bar goes', (
      tester,
    ) async {
      final keep = _Keep();
      await _pump(tester, keep);
      await _choose(tester, 'Trash');

      await _back(tester);

      expect(find.byType(TrashAppBar), findsNothing);
      expect(find.textContaining('Notes in Trash are deleted'), findsNothing);
      await _checkShowsNotes(tester, keep);
    });

    testWidgets('from Notes leaves the screen', (tester) async {
      final keep = _Keep();
      await _pump(tester, keep);

      await _back(tester);

      _checkLeftTheScreen();
    });

    testWidgets('twice from Archive leaves the screen', (tester) async {
      final keep = _Keep();
      await _pump(tester, keep);
      await _choose(tester, 'Archive');

      await _back(tester);
      await _back(tester);

      _checkLeftTheScreen();
    });

    testWidgets('from the editor opened on Archive shows Archive', (
      tester,
    ) async {
      final keep = _Keep();
      await _pump(tester, keep);
      await _choose(tester, 'Archive');
      await tester.tap(find.text('in archive'));
      await tester.pumpAndSettle();
      expect(find.byType(NoteEditorScreen), findsOneWidget);

      await _back(tester);

      expect(find.byType(NoteEditorScreen), findsNothing);
      expect(_barTitled('Archive'), findsOneWidget);
      check(keep.lastFilter).equals(const ViewFilter.archive());
    });

    testWidgets('with the drawer open on Archive closes the drawer, and the '
        'next one shows Notes', (tester) async {
      final keep = _Keep();
      await _pump(tester, keep);
      await _choose(tester, 'Archive');
      await _openTheDrawer(tester);

      await _back(tester);

      expect(find.byType(Drawer), findsNothing);
      expect(_barTitled('Archive'), findsOneWidget);
      check(keep.lastFilter).equals(const ViewFilter.archive());
      await _back(tester);
      await _checkShowsNotes(tester, keep);
    });

    testWidgets('with the drawer open on Notes closes the drawer and stays', (
      tester,
    ) async {
      final keep = _Keep();
      await _pump(tester, keep);
      await _openTheDrawer(tester);

      await _back(tester);

      expect(find.byType(Drawer), findsNothing);
      expect(find.byType(NotesListScreen), findsOneWidget);
      expect(_barTitled('Notes'), findsOneWidget);
    });

    testWidgets('with a selection open on Archive clears it, and the next '
        'one shows Notes', (tester) async {
      final keep = _Keep();
      await _pump(tester, keep);
      await _choose(tester, 'Archive');
      await _select(tester, 'in archive');

      await _back(tester);

      _checkNothingSelected(tester, 'in archive');
      expect(_barTitled('Archive'), findsOneWidget);
      await _back(tester);
      await _checkShowsNotes(tester, keep);
    });

    testWidgets("with a selection open on a label's view clears it, and the "
        'next one shows Notes', (tester) async {
      final keep = _Keep();
      await _pump(tester, keep);
      await _choose(tester, 'Work');
      await _select(tester, 'at work');

      await _back(tester);

      _checkNothingSelected(tester, 'at work');
      expect(_barTitled('Work'), findsOneWidget);
      await _back(tester);
      await _checkShowsNotes(tester, keep);
    });
  });

  group('what Android is told, with the list as the first route', () {
    testWidgets('on Notes, an open drawer keeps back in the app, and back '
        'closes it and hands back to Android', (tester) async {
      final keep = _Keep();
      final android = await _pumpFirst(tester, keep);
      check(android.lastHandlesBack).isFalse();

      await _openTheDrawer(tester);

      check(android.lastHandlesBack).isTrue();
      await _back(tester);
      expect(find.byType(Drawer), findsNothing);
      expect(_barTitled('Notes'), findsOneWidget);
      check(android.popped).isFalse();
      check(android.lastHandlesBack).isFalse();
    });

    testWidgets('on Notes, a drawer dragged open from the edge keeps back '
        'in the app', (tester) async {
      final keep = _Keep();
      final android = await _pumpFirst(tester, keep);

      await tester.dragFrom(const Offset(4, 450), const Offset(300, 0));
      await tester.pumpAndSettle();

      expect(find.byType(Drawer), findsOneWidget);
      check(android.lastHandlesBack).isTrue();
    });

    for (final title in ['Archive', 'Trash', 'Work']) {
      testWidgets('on $title, an open drawer keeps back in the app, and '
          'after back closes it $title stays and so does back', (tester) async {
        final keep = _Keep();
        final android = await _pumpFirst(tester, keep);
        await _choose(tester, title);
        await _openTheDrawer(tester);

        check(android.lastHandlesBack).isTrue();
        await _back(tester);

        expect(find.byType(Drawer), findsNothing);
        expect(_barTitled(title), findsOneWidget);
        check(android.lastHandlesBack).isTrue();
      });
    }

    testWidgets('on Notes with a selection open, back stays in the app', (
      tester,
    ) async {
      final keep = _Keep();
      final android = await _pumpFirst(tester, keep);

      await _select(tester, 'in notes');

      check(android.lastHandlesBack).isTrue();
    });

    testWidgets('on Notes with the drawer shut and nothing selected, back '
        'closes the app', (tester) async {
      final keep = _Keep();
      final android = await _pumpFirst(tester, keep);

      await _back(tester);

      check(android.lastHandlesBack).isFalse();
      check(android.popped).isTrue();
    });

    testWidgets('the list can go while its drawer is open', (tester) async {
      final keep = _Keep();
      await _pumpFirst(tester, keep);
      await _openTheDrawer(tester);

      await tester.pumpWidget(const SizedBox());

      check(tester.takeException()).isNull();
    });
  });
}
