import 'package:checks/checks.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/core/core_bindings.dart';
import 'package:keepclone/notes/list/notes_destination.dart';
import 'package:keepclone/notes/list/widgets/notes_drawer.dart';

const _work = Label(id: 'l-work', name: 'Work', trashed: false, aliases: []);
const _old = Label(id: 'l-old', name: 'Old', trashed: true, aliases: []);
const _home = Label(id: 'l-home', name: 'Home', trashed: false, aliases: []);

/// Pumps a scaffold with the drawer open, and answers every destination
/// it was asked to show.
/// What the screen tiles asked for, by name.
final _pushed = <String>[];

Future<List<NotesDestination>> _open(
  WidgetTester tester, {
  NotesDestination showing = NotesDestination.notes,
  List<Label> labels = const [_work, _old, _home],
  bool labelsUnread = false,
}) async {
  tester.view.physicalSize = const Size(400, 1200);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final shown = <NotesDestination>[];
  _pushed.clear();
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        drawer: NotesDrawer(
          showing: showing,
          labels: labels,
          labelsUnread: labelsUnread,
          onDestination: shown.add,
          onLabels: () => _pushed.add('labels'),
          onCreateLabel: () => _pushed.add('create'),
          onSettings: () => _pushed.add('settings'),
          onAccount: () {},
        ),
        body: const SizedBox.shrink(),
      ),
    ),
  );
  tester.state<ScaffoldState>(find.byType(Scaffold)).openDrawer();
  await tester.pumpAndSettle();
  return shown;
}

bool _marked(WidgetTester tester, String title) => tester
    .widget<ListTile>(
      find.ancestor(of: find.text(title), matching: find.byType(ListTile)),
    )
    .selected;

void main() {
  testWidgets('the labels are listed in the order Labels answered', (
    tester,
  ) async {
    await _open(tester);

    final work = tester.getTopLeft(find.text('Work')).dy;
    final home = tester.getTopLeft(find.text('Home')).dy;
    check(work).isLessThan(home);
    check(home).isLessThan(tester.getTopLeft(find.text('Create new label')).dy);
  });

  testWidgets('a trashed label is in no list', (tester) async {
    await _open(tester);

    expect(find.text('Old'), findsNothing);
  });

  testWidgets('a label row shows that label, by id', (tester) async {
    final shown = await _open(tester);

    await tester.tap(find.text('Home'));
    await tester.pumpAndSettle();

    check(
      shown.single.filter,
    ).equals(const ViewFilter.label(labelId: 'l-home'));
    check(shown.single.title).equals('Home');
    expect(find.byType(Drawer), findsNothing);
  });

  testWidgets('Archive shows the archive', (tester) async {
    final shown = await _open(tester);

    await tester.tap(find.text('Archive'));
    await tester.pumpAndSettle();

    check(shown.single).equals(NotesDestination.archive);
  });

  testWidgets('Trash shows the trash, and pushes nothing', (tester) async {
    final shown = await _open(tester);

    await tester.tap(find.text('Trash'));
    await tester.pumpAndSettle();

    check(shown.single).equals(NotesDestination.trash);
    check(_pushed).isEmpty();
    expect(find.byType(Drawer), findsNothing);
  });

  testWidgets('the destination showing is the one marked', (tester) async {
    await _open(tester, showing: NotesDestination.label(_work));

    check(_marked(tester, 'Work')).isTrue();
    check(_marked(tester, 'Notes')).isFalse();
    check(_marked(tester, 'Archive')).isFalse();
    check(_marked(tester, 'Trash')).isFalse();
  });

  testWidgets('Trash is marked while the trash is showing', (tester) async {
    await _open(tester, showing: NotesDestination.trash);

    check(_marked(tester, 'Trash')).isTrue();
    check(_marked(tester, 'Notes')).isFalse();
    check(_marked(tester, 'Archive')).isFalse();
  });

  testWidgets('labels that could not be read are said, not hidden', (
    tester,
  ) async {
    await _open(tester, labels: const [], labelsUnread: true);

    expect(find.text('Your labels could not be read'), findsOneWidget);
  });

  testWidgets('Labels heads the label rows and is no tile', (tester) async {
    await _open(tester);

    final heading = find.text('Labels');
    check(
      tester.getTopLeft(heading).dy,
    ).isLessThan(tester.getTopLeft(find.text('Work')).dy);
    expect(
      find.ancestor(of: heading, matching: find.byType(ListTile)),
      findsNothing,
    );
  });

  testWidgets('tapping the Labels title opens nothing and leaves the '
      'drawer open', (tester) async {
    final shown = await _open(tester);

    await tester.tap(find.text('Labels'), warnIfMissed: false);
    await tester.pumpAndSettle();

    check(_pushed).isEmpty();
    check(shown).isEmpty();
    expect(find.byType(Drawer), findsOneWidget);
  });

  testWidgets('the Labels title is a heading to a screen reader', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    await _open(tester);

    expect(
      tester.getSemantics(find.text('Labels')),
      isSemantics(label: 'Labels', isHeader: true),
    );
    semantics.dispose();
  });

  testWidgets('the heading shows with no labels, and when they could not '
      'be read', (tester) async {
    for (final unread in [false, true]) {
      await _open(tester, labels: const [], labelsUnread: unread);

      expect(find.text('Labels'), findsOneWidget);
      expect(find.text('Edit'), findsOneWidget);
    }
  });

  testWidgets('Edit is named for what it edits', (tester) async {
    await _open(tester);

    expect(find.bySemanticsLabel('Edit labels'), findsOneWidget);
  });

  testWidgets('Help & feedback closes the drawer and says it is not built '
      'yet, over the list', (tester) async {
    final shown = await _open(tester);

    await tester.scrollUntilVisible(
      find.text('Help & feedback'),
      100,
      scrollable: find.descendant(
        of: find.byType(Drawer),
        matching: find.byType(Scrollable),
      ),
    );
    await tester.tap(find.text('Help & feedback'));
    await tester.pumpAndSettle();

    expect(find.byType(Drawer), findsNothing);
    final dialog = find.byType(AlertDialog);
    expect(
      find.descendant(of: dialog, matching: find.text('Help & feedback')),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: dialog,
        matching: find.text('This is not built yet.'),
      ),
      findsOneWidget,
    );
    check(_pushed).isEmpty();
    check(shown).isEmpty();
  });

  for (final (tile, asked) in [
    ('Edit', 'labels'),
    ('Create new label', 'create'),
    ('Settings', 'settings'),
  ]) {
    for (final showing in [
      NotesDestination.notes,
      NotesDestination.archive,
      NotesDestination.label(_work),
      NotesDestination.trash,
    ]) {
      testWidgets('$tile closes the drawer and asks for its screen, over '
          '${showing.title}', (tester) async {
        final shown = await _open(tester, showing: showing);

        await tester.scrollUntilVisible(
          find.text(tile),
          100,
          scrollable: find.descendant(
            of: find.byType(Drawer),
            matching: find.byType(Scrollable),
          ),
        );
        await tester.tap(find.text(tile));
        await tester.pumpAndSettle();

        check(_pushed).deepEquals([asked]);
        check(shown).isEmpty();
        expect(find.byType(Drawer), findsNothing);
        expect(find.byType(AlertDialog), findsNothing);
      });
    }
  }
}
