import 'package:checks/checks.dart';
import 'package:flutter/material.dart' hide Card;
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/core/core_bindings.dart';
import 'package:keepclone/notes/list/notes_list_screen.dart';
import 'package:keepclone/notes/list/widgets/note_card.dart';

import '../../support/core_harness.dart';
import '../../support/fake_core_client.dart';

/// A phone-sized window, so two columns are narrow and a handful of
/// cards runs past the bottom.
const _screen = Size(400, 700);

Card _card(String id, {String? title, int lines = 1}) => Card(
  id: id,
  title: title ?? id,
  preview: CardPreview(
    lines: [
      for (var line = 0; line < lines; line++)
        PreviewLine(
          runs: [
            PreviewRun(
              text: 'line $line of $id',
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
  labels: const [],
  showsCheckboxes: false,
  attachments: const [],
);

/// A core answering one view of [cards], with [pinned] of them leading.
final class _Account {
  _Account({required this.cards, this.pinned = 0});

  List<Card> cards;
  int pinned;
  ViewSort sort = const ViewSort.manual();

  var viewId = 'view-1';

  /// The device's settings will not be read, which is the one failure
  /// that happens before a view is ever asked for.
  var refusingSettings = false;

  late final core = FakeCoreClient(
    answering: (command) => switch (command) {
      Command_Settings() when refusingSettings => const Reply.refused(
        failure: Failure.internal(message: 'no settings'),
      ),
      Command_Settings() => Reply.settings(
        settings: Settings(
          account: const AccountSettings(
            trashWindowDays: 7,
            snapshotCadenceSeconds: 60,
            recoveryKitSaved: true,
          ),
          device: DeviceSettings(noteSort: sort),
        ),
      ),
      Command_OpenView() => Reply.viewOpened(viewId: viewId),
      Command_ViewCount() => Reply.counted(
        count: cards.length,
        pinnedCount: pinned,
      ),
      Command_ViewWindow(:final offset, :final count) => Reply.window(
        cards: cards.skip(offset).take(count).toList(growable: false),
      ),
      Command_CreateNote() => const Reply.noteCreated(noteId: 'made-1'),
      _ => const Reply.done(),
    },
  );
}

Future<void> _pump(WidgetTester tester, _Account account) async {
  tester.view.physicalSize = _screen;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await CoreHarness(
    core: account.core,
  ).pump(tester, (core) => NotesListScreen(core: core, onAccount: () async {}));
}

void main() {
  testWidgets('an empty account says so and asks for no window', (
    tester,
  ) async {
    final account = _Account(cards: const []);

    await _pump(tester, account);

    expect(find.text('No notes yet'), findsOneWidget);
    check(account.core.commands.whereType<Command_ViewWindow>()).isEmpty();
  });

  testWidgets('the view is opened under the sort the device carries', (
    tester,
  ) async {
    final account = _Account(cards: [_card('a')])
      ..sort = const ViewSort.title(zToA: true);

    await _pump(tester, account);

    check(account.core.commands.whereType<Command_OpenView>().single).equals(
      const Command.openView(
            sort: ViewSort.title(zToA: true),
            filter: ViewFilter.notes(),
          )
          as Command_OpenView,
    );
  });

  testWidgets('the screen going closes the view', (tester) async {
    final account = _Account(cards: [_card('a')]);
    await _pump(tester, account);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();

    check(
      account.core.commands.whereType<Command_CloseView>().length,
    ).equals(1);
  });

  testWidgets('Pinned and Others come from the core\'s count', (tester) async {
    final account = _Account(
      cards: [_card('a'), _card('b'), _card('c')],
      pinned: 1,
    );

    await _pump(tester, account);

    expect(find.text('Pinned'), findsOneWidget);
    expect(find.text('Others'), findsOneWidget);
    // Three cards, each drawn once: a section indexing the whole list
    // instead of its own slice would repeat the pinned one.
    expect(find.byType(NoteCard), findsNWidgets(3));
    expect(find.text('a'), findsOneWidget);
  });

  testWidgets('and no header at all when nothing is pinned', (tester) async {
    final account = _Account(cards: [_card('a'), _card('b')]);

    await _pump(tester, account);

    expect(find.text('Pinned'), findsNothing);
    expect(find.text('Others'), findsNothing);
  });

  testWidgets('settings that would not answer leave no view asked for', (
    tester,
  ) async {
    final account = _Account(cards: [_card('a')])..refusingSettings = true;

    await _pump(tester, account);

    expect(
      find.text("This device's settings could not be read."),
      findsOneWidget,
    );
    check(account.core.commands.whereType<Command_OpenView>()).isEmpty();
  });

  testWidgets('and the notes are drawn once a retry has answered', (
    tester,
  ) async {
    final account = _Account(cards: [_card('a')])..refusingSettings = true;
    await _pump(tester, account);
    account.refusingSettings = false;

    await tester.tap(find.text('Try again'));
    await tester.pumpAndSettle();

    expect(find.byType(NoteCard), findsOneWidget);
    expect(
      find.text("This device's settings could not be read."),
      findsNothing,
    );
  });

  testWidgets('the packed height is what the sliver reports', (tester) async {
    // The builder delegate declines to estimate, so the grid falls back
    // to the layout's own extent. Scrolling past the end therefore
    // stops with the last card flush rather than over a guessed gap.
    final account = _Account(
      cards: [
        for (var index = 0; index < 40; index++) _card('n$index', lines: 5),
      ],
    );
    await _pump(tester, account);
    final scroll = tester.widget<CustomScrollView>(
      find.byType(CustomScrollView),
    );
    final position = scroll.controller!.position;
    check(position.maxScrollExtent).isGreaterThan(0);

    position.jumpTo(position.maxScrollExtent);
    await tester.pumpAndSettle();

    check(find.byType(NoteCard).evaluate()).isNotEmpty();
    final last = tester.getRect(find.byType(NoteCard).last);
    final viewport = tester.getRect(find.byType(CustomScrollView));
    check(last.bottom).isLessOrEqual(viewport.bottom + 0.5);
    check(last.bottom).isGreaterThan(viewport.bottom - 40);
  });

  testWidgets('a view that shrank leaves the person at the new end', (
    tester,
  ) async {
    // The extent moves under the position, and Material's own physics
    // enforce the new boundary rather than dropping to zero.
    final account = _Account(
      cards: [
        for (var index = 0; index < 40; index++) _card('n$index', lines: 5),
      ],
    );
    await _pump(tester, account);
    final scroll = tester.widget<CustomScrollView>(
      find.byType(CustomScrollView),
    );
    final position = scroll.controller!.position;
    position.jumpTo(position.maxScrollExtent);
    await tester.pumpAndSettle();
    final wasAtTheEnd = position.maxScrollExtent;
    check(position.pixels).isGreaterThan(0);

    account.cards = account.cards.take(20).toList(growable: false);
    account.core.raise(
      const CoreEvent.viewChanged(
        viewId: 'view-1',
        from: 20,
        to: 40,
        origin: Origin.remote(),
      ),
    );
    await tester.pumpAndSettle();

    // Read back off the live scroll view: what the person is looking at
    // is whatever position the screen is driving now.
    final after = tester
        .widget<CustomScrollView>(find.byType(CustomScrollView))
        .controller!
        .position;
    check(find.byType(NoteCard).evaluate()).isNotEmpty();
    check(after.pixels).equals(after.maxScrollExtent);
    check(after.pixels).isGreaterThan(0);
    check(after.maxScrollExtent).isLessThan(wasAtTheEnd);
  });

  testWidgets('the column toggle is the shell\'s and asks the core '
      'nothing', (tester) async {
    final account = _Account(
      cards: [for (var index = 0; index < 6; index++) _card('n$index')],
    );
    await _pump(tester, account);
    final wide = tester.getSize(find.byType(NoteCard).first).width;
    final sent = account.core.commands.length;

    await tester.tap(find.byTooltip('List view'));
    await tester.pumpAndSettle();

    check(
      tester.getSize(find.byType(NoteCard).first).width,
    ).isGreaterThan(wide);
    check(account.core.commands.length).equals(sent);
  });

  testWidgets('the plus makes a note and opens the editor on it', (
    tester,
  ) async {
    final account = _Account(cards: const []);
    await _pump(tester, account);

    await tester.tap(find.byType(FloatingActionButton));
    await tester.pumpAndSettle();

    check(
      account.core.commands.whereType<Command_CreateNote>().length,
    ).equals(1);
    expect(find.text('No notes yet'), findsNothing);
  });

  testWidgets('the list asks for nothing while a route is on top of it', (
    tester,
  ) async {
    final account = _Account(cards: [_card('a')]);
    await _pump(tester, account);
    await tester.tap(find.byType(FloatingActionButton));
    await tester.pumpAndSettle();
    final sent = account.core.commands.length;

    for (var keystroke = 0; keystroke < 3; keystroke++) {
      account.core.raise(
        const CoreEvent.viewChanged(
          viewId: 'view-1',
          from: 0,
          to: 1,
          origin: Origin.local(commandId: 1),
        ),
      );
      await tester.pump();
    }

    check(account.core.commands.length).equals(sent);
  });

  testWidgets('and is fresh when that route is left', (tester) async {
    final account = _Account(cards: [_card('a')]);
    await _pump(tester, account);
    await tester.tap(find.byType(FloatingActionButton));
    await tester.pumpAndSettle();
    account.cards = [_card('a'), _card('b')];
    account.core.raise(
      const CoreEvent.viewChanged(
        viewId: 'view-1',
        from: 1,
        to: 2,
        origin: Origin.local(commandId: 1),
      ),
    );
    await tester.pump();

    await tester.pageBack();
    await tester.pumpAndSettle();

    expect(find.byType(NoteCard), findsNWidgets(2));
  });
}
