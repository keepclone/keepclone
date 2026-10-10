import 'package:checks/checks.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart' hide Card;
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/core/core_bindings.dart';
import 'package:keepclone/core/core_client.dart';
import 'package:keepclone/notes/labels/labels_screen.dart';
import 'package:keepclone/notes/list/notes_list_screen.dart';
import 'package:keepclone/notes/list/widgets/note_card.dart';
import 'package:keepclone/notes/list/widgets/read_refused_banner.dart';
import 'package:keepclone/notes/list/widgets/selection_app_bar.dart';
import 'package:keepclone/shared/trouble_panel.dart';

import '../../support/core_harness.dart';
import '../../support/fake_core_client.dart';
import '../../support/withholding_core.dart';
import '../editor/note_fixture.dart';

/// A phone-sized window, so two columns are narrow and a handful of
/// cards runs past the bottom.
const _screen = Size(400, 700);

Card _card(String id, {String? title, int lines = 1, bool pinned = false}) =>
    Card(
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
      pinned: pinned,
      archived: false,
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

  /// This device's layout: what `Settings` answers and `SetNoteLayout`
  /// stores, so a screen opened again reads what the last one chose.
  NoteLayout layout = NoteLayout.grid;

  /// A layout will not be stored.
  var refusingLayout = false;

  /// A sort will not be stored.
  var refusingSort = false;

  var viewId = 'view-1';

  /// The account's labels, which a rename on the labels screen changes.
  List<Label> labels = const [];

  /// The device's settings will not be read, which is the one failure
  /// that happens before a view is ever asked for.
  var refusingSettings = false;

  /// What `ViewCount` is refused with, or null to answer it.
  Failure? refusingCount;

  late final core = FakeCoreClient(
    answering: (command) => switch (command) {
      Command_Settings() when refusingSettings => const Reply.refused(
        failure: Failure.internal(message: 'no settings'),
      ),
      Command_Settings() => Reply.settings(
        settings: Settings(
          account: const AccountSettings(
            snapshotCadenceSeconds: 60,
            recoveryKitSaved: true,
          ),
          device: DeviceSettings(noteSort: sort, noteLayout: layout),
        ),
      ),
      Command_SetNoteLayout() when refusingLayout => const Reply.refused(
        failure: Failure.internal(message: 'no layout'),
      ),
      Command_SetNoteLayout(layout: final chosen) => _storeLayout(chosen),
      Command_SetNoteSort() when refusingSort => const Reply.refused(
        failure: Failure.internal(message: 'no sort'),
      ),
      Command_OpenView() => Reply.viewOpened(viewId: viewId),
      Command_ViewCount() when refusingCount != null => Reply.refused(
        failure: refusingCount!,
      ),
      Command_ViewCount() => Reply.counted(
        count: cards.length,
        pinnedCount: pinned,
        archivedCount: 0,
      ),
      Command_ViewWindow(:final offset, :final count) => Reply.window(
        cards: cards.skip(offset).take(count).toList(growable: false),
      ),
      Command_CreateNote() => const Reply.noteCreated(noteId: 'made-1'),
      Command_Note() => Reply.noteRead(note: noteSaying('')),
      Command_Labels() => Reply.labels(labels: labels),
      Command_RenameLabel(:final labelId, :final name) => _rename(
        labelId,
        name,
      ),
      Command_TrashLabel(:final labelId) => _announced(
        () => _trashLabel(labelId),
      ),
      Command_RestoreLabel(:final labelId) => _announced(
        () => _restoreLabel(labelId),
      ),
      Command_PurgeLabel(:final labelId) => _announced(
        () => _purgeLabel(labelId),
      ),
      Command_TrashWindow() => const Reply.trashWindow(days: 7),
      _ => const Reply.done(),
    },
  );
}

extension on _Account {
  Reply _storeLayout(NoteLayout chosen) {
    layout = chosen;
    return const Reply.done();
  }

  /// What another device trashing [labelId] leaves behind once pulled:
  /// the entry, marked. The event the pass raises is the test's to
  /// send, with [announce].
  void trashElsewhere(String labelId) => _trashLabel(labelId);

  /// What another device deleting [labelId] for good leaves behind.
  void purgeElsewhere(String labelId) => _purgeLabel(labelId);

  /// What a pull merging [labelId] into another device's label of the
  /// same name leaves behind: the survivor [into], naming [labelId]
  /// among its aliases, in [labelId]'s place.
  void mergeElsewhere(
    String labelId, {
    required String into,
    required String named,
    bool trashed = false,
  }) {
    labels = [
      for (final label in labels)
        label.id == labelId
            ? Label(id: into, name: named, trashed: trashed, aliases: [labelId])
            : label,
    ];
  }

  /// The event a pass that moved the labels raises.
  void announce() => core.raise(const CoreEvent.labelsChanged());

  /// A label command the core took raises `LabelsChanged` before it
  /// answers, as the bridge orders them.
  Reply _announced(void Function() write) {
    write();
    core.raisesNext.add(const CoreEvent.labelsChanged());
    return const Reply.done();
  }

  void _trashLabel(String labelId) => _markTrashed(labelId, trashed: true);

  void _restoreLabel(String labelId) => _markTrashed(labelId, trashed: false);

  void _markTrashed(String labelId, {required bool trashed}) {
    labels = [
      for (final label in labels)
        label.id == labelId
            ? Label(
                id: label.id,
                name: label.name,
                trashed: trashed,
                aliases: label.aliases,
              )
            : label,
    ];
  }

  void _purgeLabel(String labelId) {
    labels = [
      for (final label in labels)
        if (label.id != labelId) label,
    ];
  }

  Reply _rename(String labelId, String name) {
    labels = [
      for (final label in labels)
        label.id == labelId
            ? Label(
                id: label.id,
                name: name,
                trashed: label.trashed,
                aliases: label.aliases,
              )
            : label,
    ];
    return const Reply.done();
  }
}

Future<void> _pump(WidgetTester tester, _Account account) async {
  tester.view.physicalSize = _screen;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await CoreHarness(core: account.core).pump(
    tester,
    (core) => NotesListScreen(
      core: core,
      onAccount: () async {},
      onSettings: () async {},
    ),
  );
}

double _cardWidth(WidgetTester tester) =>
    tester.getSize(find.byType(NoteCard).first).width;

/// The screen over [core], pumped once: a spinner turns while the
/// settings are held, so it never settles.
Future<void> _pumpUnsettled(WidgetTester tester, CoreClient core) async {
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
  await tester.pump();
}

/// Opens the drawer and taps [entry], without waiting to settle: the
/// first frame starts each animation and the second ends it.
Future<void> _chooseUnsettled(WidgetTester tester, String entry) async {
  await tester.tap(find.byTooltip('Open navigation menu'));
  await tester.pump();
  await tester.pump(const Duration(seconds: 1));
  await tester.tap(find.text(entry));
  await tester.pump();
  await tester.pump(const Duration(seconds: 1));
}

/// The sort every `OpenView` sent so far carried.
Iterable<ViewSort> _sortsOpened(FakeCoreClient core) =>
    core.commands.whereType<Command_OpenView>().map((open) => open.sort);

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

  testWidgets('a card the core counts under Others is drawn under Others '
      'even when its own pinned flag is set', (tester) async {
    // The core counts one card pinned and the second carries the flag
    // anyway. Where the list splits is the count, never the flag.
    final account = _Account(
      cards: [_card('a', pinned: true), _card('b', pinned: true), _card('c')],
      pinned: 1,
    );

    await _pump(tester, account);

    double top(String text) => tester.getTopLeft(find.text(text)).dy;
    check(top('Pinned')).isLessThan(top('a'));
    check(top('a')).isLessThan(top('Others'));
    check(top('Others')).isLessThan(top('b'));
    check(top('Others')).isLessThan(top('c'));
  });

  testWidgets('and no header at all when nothing is pinned', (tester) async {
    final account = _Account(cards: [_card('a'), _card('b')]);

    await _pump(tester, account);

    expect(find.text('Pinned'), findsNothing);
    expect(find.text('Others'), findsNothing);
  });

  testWidgets('and only Pinned when every note is pinned', (tester) async {
    final account = _Account(cards: [_card('a'), _card('b')], pinned: 2);

    await _pump(tester, account);

    expect(find.text('Pinned'), findsOneWidget);
    expect(find.text('Others'), findsNothing);
    expect(find.byType(NoteCard), findsNWidgets(2));
    expect(find.text('a'), findsOneWidget);
    expect(find.text('b'), findsOneWidget);
  });

  group('a read of the list that is refused', () {
    const fault = Failure.internal(message: 'a row that does not read');
    const sentence = 'Your notes could not be read. Try again.';

    /// The core says the view moved, and the read that follows is
    /// refused: what a refresh of a list already drawn meets.
    Future<void> refusedOnRefresh(WidgetTester tester, _Account account) async {
      account.refusingCount = fault;
      account.core.raise(
        CoreEvent.viewChanged(
          viewId: account.viewId,
          from: 0,
          to: account.cards.length,
          origin: const Origin.remote(),
        ),
      );
      await tester.pumpAndSettle();
    }

    testWidgets('over notes held shows them, and says so above them', (
      tester,
    ) async {
      final account = _Account(cards: [_card('a'), _card('b')]);
      await _pump(tester, account);

      await refusedOnRefresh(tester, account);

      expect(find.byType(NoteCard), findsNWidgets(2));
      expect(find.byType(TroublePanel), findsNothing);
      expect(find.widgetWithText(ReadRefusedBanner, sentence), findsOneWidget);
      check(
        tester.getTopLeft(find.byType(ReadRefusedBanner)).dy,
      ).isLessThan(tester.getTopLeft(find.text('a')).dy);
    });

    testWidgets('and its Try again draws the list and takes the banner '
        'down', (tester) async {
      final account = _Account(cards: [_card('a'), _card('b')]);
      await _pump(tester, account);
      await refusedOnRefresh(tester, account);
      account
        ..refusingCount = null
        ..cards = [_card('a'), _card('b'), _card('c')];

      await tester.tap(find.widgetWithText(TextButton, 'Try again'));
      await tester.pumpAndSettle();

      expect(find.byType(ReadRefusedBanner), findsNothing);
      expect(find.byType(NoteCard), findsNWidgets(3));
    });

    testWidgets('with nothing held shows the panel, and not the empty '
        'account', (tester) async {
      final account = _Account(cards: [_card('a')])..refusingCount = fault;

      await _pump(tester, account);

      expect(find.widgetWithText(TroublePanel, sentence), findsOneWidget);
      expect(find.byType(ReadRefusedBanner), findsNothing);
      expect(find.text('No notes yet'), findsNothing);
    });

    testWidgets('names its Try again for a screen reader, and fits at '
        'font scale 2', (tester) async {
      final semantics = tester.ensureSemantics();
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final account = _Account(cards: [_card('a'), _card('b')]);
      await _pump(tester, account);

      await refusedOnRefresh(tester, account);

      check(tester.takeException()).isNull();
      expect(
        tester.getSemantics(find.widgetWithText(TextButton, 'Try again')),
        isSemantics(label: 'Try again', isButton: true, hasTapAction: true),
      );
      semantics.dispose();
    });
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

  testWidgets('a retried settings read opens in the layout it answers', (
    tester,
  ) async {
    final account = _Account(cards: [_card('a')])
      ..refusingSettings = true
      ..layout = NoteLayout.list;
    await _pump(tester, account);
    account.refusingSettings = false;

    await tester.tap(find.text('Try again'));
    await tester.pumpAndSettle();

    check(_cardWidth(tester)).isGreaterThan(_screen.width / 2);
    expect(find.byTooltip('Grid view'), findsOneWidget);
  });

  group('before this device\'s settings are read', () {
    testWidgets('a destination chosen after the read failed opens under '
        'the device\'s sort once a retry has answered', (tester) async {
      final account = _Account(cards: [_card('a')])
        ..sort = const ViewSort.title(zToA: false)
        ..refusingSettings = true;
      await _pump(tester, account);

      await tester.tap(find.byTooltip('Open navigation menu'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Archive'));
      await tester.pumpAndSettle();
      expect(find.widgetWithText(AppBar, 'Archive'), findsOneWidget);
      account.refusingSettings = false;
      await tester.tap(find.text('Try again'));
      await tester.pumpAndSettle();

      check(
        _sortsOpened(account.core),
      ).deepEquals([const ViewSort.title(zToA: false)]);
      check(
        account.core.commands.whereType<Command_OpenView>().single.filter,
      ).equals(const ViewFilter.archive());
      expect(find.widgetWithText(AppBar, 'Archive'), findsOneWidget);
    });

    testWidgets('a destination chosen while the read is out opens under '
        'the device\'s sort when it answers', (tester) async {
      final account = _Account(cards: [_card('a')])
        ..sort = const ViewSort.title(zToA: false);
      final held = WithholdingCore(
        account.core,
        withholds: (command) => command is Command_Settings,
      );
      await _pumpUnsettled(tester, held);

      await _chooseUnsettled(tester, 'Archive');
      held.release();
      await tester.pumpAndSettle();

      check(
        _sortsOpened(account.core),
      ).deepEquals([const ViewSort.title(zToA: false)]);
      check(
        account.core.commands.whereType<Command_OpenView>().single.filter,
      ).equals(const ViewFilter.archive());
      expect(find.widgetWithText(AppBar, 'Archive'), findsOneWidget);
    });

    testWidgets('the sort control opens no sheet and writes nothing', (
      tester,
    ) async {
      final account = _Account(cards: [_card('a')]);
      final held = WithholdingCore(
        account.core,
        withholds: (command) => command is Command_Settings,
      );
      await _pumpUnsettled(tester, held);

      await tester.tap(find.byTooltip('Sort order'));
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));

      expect(find.text('Title'), findsNothing);
      held.release();
      await tester.pumpAndSettle();
      check(account.core.commands.whereType<Command_SetNoteSort>()).isEmpty();
    });

    testWidgets('the column toggle writes nothing', (tester) async {
      final account = _Account(cards: [_card('a')]);
      final held = WithholdingCore(
        account.core,
        withholds: (command) => command is Command_Settings,
      );
      await _pumpUnsettled(tester, held);

      await tester.tap(find.byTooltip('List view'));
      await tester.pump(const Duration(seconds: 1));
      held.release();
      await tester.pumpAndSettle();

      check(account.core.commands.whereType<Command_SetNoteLayout>()).isEmpty();
      expect(find.byTooltip('List view'), findsOneWidget);
    });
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

  testWidgets('the list opens in the layout this device carries', (
    tester,
  ) async {
    final account = _Account(
      cards: [for (var index = 0; index < 6; index++) _card('n$index')],
    )..layout = NoteLayout.list;

    await _pump(tester, account);

    check(_cardWidth(tester)).isGreaterThan(_screen.width / 2);
    expect(find.byTooltip('Grid view'), findsOneWidget);
  });

  testWidgets('the column toggle stores the other layout, once, and '
      'lays the list out in it', (tester) async {
    final account = _Account(
      cards: [for (var index = 0; index < 6; index++) _card('n$index')],
    );
    await _pump(tester, account);
    final twoColumns = _cardWidth(tester);
    final from = account.core.commands.length;

    await tester.tap(find.byTooltip('List view'));
    await tester.pumpAndSettle();

    final sent = account.core.commands.skip(from);
    check(
      sent.whereType<Command_SetNoteLayout>().single.layout,
    ).equals(NoteLayout.list);
    check(_cardWidth(tester)).isGreaterThan(twoColumns);
    expect(find.byTooltip('Grid view'), findsOneWidget);
  });

  testWidgets('a layout the core will not store leaves the list as it '
      'was, and says so', (tester) async {
    final account = _Account(
      cards: [for (var index = 0; index < 6; index++) _card('n$index')],
    )..refusingLayout = true;
    await _pump(tester, account);
    final narrow = _cardWidth(tester);

    await tester.tap(find.byTooltip('List view'));
    await tester.pumpAndSettle();

    check(_cardWidth(tester)).equals(narrow);
    expect(find.byTooltip('List view'), findsOneWidget);
    expect(
      find.text('The layout could not be changed. Try again.'),
      findsOneWidget,
    );
  });

  testWidgets('after a refused layout the toggle stores the next one', (
    tester,
  ) async {
    final account = _Account(
      cards: [for (var index = 0; index < 6; index++) _card('n$index')],
    )..refusingLayout = true;
    await _pump(tester, account);
    await tester.tap(find.byTooltip('List view'));
    await tester.pumpAndSettle();
    account.refusingLayout = false;

    await tester.tap(find.byTooltip('List view'));
    await tester.pumpAndSettle();

    check(account.layout).equals(NoteLayout.list);
    check(_cardWidth(tester)).isGreaterThan(_screen.width / 2);
  });

  testWidgets('a sort the core will not store says so, and leaves the '
      'sort in force and the view as they were', (tester) async {
    final account = _Account(cards: [_card('a')])
      ..sort = const ViewSort.lastEdited(oldestFirst: false)
      ..refusingSort = true;
    await _pump(tester, account);
    final from = account.core.commands.length;

    await tester.tap(find.byTooltip('Sort order'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Title'));
    await tester.pumpAndSettle();

    final sent = account.core.commands.skip(from);
    check(
      sent.whereType<Command_SetNoteSort>().single.sort,
    ).equals(const ViewSort.title(zToA: false));
    expect(
      find.text('The sort could not be changed. Try again.'),
      findsOneWidget,
    );
    check(sent.whereType<Command_CloseView>()).isEmpty();
    check(sent.whereType<Command_OpenView>()).isEmpty();
    // The sheet marks the sort in force with the only arrow it draws.
    await tester.tap(find.byTooltip('Sort order'));
    await tester.pumpAndSettle();
    expect(find.byTooltip('Sort oldest first'), findsOneWidget);
    expect(find.byTooltip('Sort Z to A'), findsNothing);
  });

  testWidgets('the layout chosen is the one the list opens in next', (
    tester,
  ) async {
    final account = _Account(
      cards: [for (var index = 0; index < 6; index++) _card('n$index')],
    );
    await _pump(tester, account);
    await tester.tap(find.byTooltip('List view'));
    await tester.pumpAndSettle();

    await tester.pumpWidget(const SizedBox.shrink());
    await _pump(tester, account);

    check(_cardWidth(tester)).isGreaterThan(_screen.width / 2);
    expect(find.byTooltip('Grid view'), findsOneWidget);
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
    expect(find.text('Title'), findsOneWidget);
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

  group('the drawer\'s screens', () {
    Future<void> openTheDrawerAndTap(WidgetTester tester, String tile) async {
      await tester.tap(find.byTooltip('Open navigation menu'));
      await tester.pumpAndSettle();
      await tester.tap(find.text(tile));
      await tester.pumpAndSettle();
    }

    bool createRowFocused(WidgetTester tester) => tester
        .widget<TextField>(find.byKey(const ValueKey('create-label-field')))
        .focusNode!
        .hasFocus;

    testWidgets('a label renamed there is the title on return', (tester) async {
      final account = _Account(cards: [_card('a')])
        ..labels = const [
          Label(id: 'l-work', name: 'Work', trashed: false, aliases: []),
        ];
      await _pump(tester, account);
      await openTheDrawerAndTap(tester, 'Work');
      expect(
        find.descendant(of: find.byType(AppBar), matching: find.text('Work')),
        findsOneWidget,
      );

      await openTheDrawerAndTap(tester, 'Edit');
      await tester.tap(find.bySemanticsLabel('Rename Work'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('rename-label-field')),
        'Job',
      );
      await tester.tap(find.byTooltip('Done'));
      await tester.pumpAndSettle();
      await tester.pageBack();
      await tester.pumpAndSettle();

      expect(
        find.descendant(of: find.byType(AppBar), matching: find.text('Job')),
        findsOneWidget,
      );
    });

    Finder inTheAppBar(String title) =>
        find.descendant(of: find.byType(AppBar), matching: find.text(title));

    Future<void> confirm(WidgetTester tester, String action) async {
      await tester.tap(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.text(action),
        ),
      );
      await tester.pumpAndSettle();
    }

    /// Deletes [name] from the labels screen, which is open.
    Future<void> trashThere(WidgetTester tester, String name) async {
      await tester.tap(find.bySemanticsLabel('Rename $name'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Delete'));
      await tester.pumpAndSettle();
      await confirm(tester, 'Delete');
    }

    bool drawerMarks(WidgetTester tester, String destination) => tester
        .widget<ListTile>(
          find.ancestor(
            of: find.descendant(
              of: find.byType(Drawer),
              matching: find.text(destination),
            ),
            matching: find.byType(ListTile),
          ),
        )
        .selected;

    /// The notes view, by its title, the filter it was last opened
    /// under and the drawer's mark.
    Future<void> checkHome(WidgetTester tester, _Account account) async {
      expect(inTheAppBar('Notes'), findsOneWidget);
      check(
        account.core.commands.whereType<Command_OpenView>().last.filter,
      ).equals(const ViewFilter.notes());
      if (find.byType(Drawer).evaluate().isEmpty) {
        await tester.tap(find.byTooltip('Open navigation menu'));
        await tester.pumpAndSettle();
      }
      check(drawerMarks(tester, 'Notes')).isTrue();
    }

    _Account withWorkShowing() =>
        _Account(cards: [_card('a')])
          ..labels = const [
            Label(id: 'l-work', name: 'Work', trashed: false, aliases: []),
            Label(id: 'l-home', name: 'Home', trashed: false, aliases: []),
          ];

    testWidgets('trashing the label on view sends the list home on '
        'return', (tester) async {
      final account = withWorkShowing();
      await _pump(tester, account);
      await openTheDrawerAndTap(tester, 'Work');

      await openTheDrawerAndTap(tester, 'Edit');
      await trashThere(tester, 'Work');
      await tester.pageBack();
      await tester.pumpAndSettle();

      await checkHome(tester, account);
      expect(find.byType(SnackBar), findsNothing);
    });

    testWidgets('deleting it for good does the same', (tester) async {
      final account = withWorkShowing();
      await _pump(tester, account);
      await openTheDrawerAndTap(tester, 'Work');

      await openTheDrawerAndTap(tester, 'Edit');
      await trashThere(tester, 'Work');
      await tester.tap(find.bySemanticsLabel('Delete Work forever'));
      await tester.pumpAndSettle();
      await confirm(tester, 'Delete forever');
      await tester.pageBack();
      await tester.pumpAndSettle();

      await checkHome(tester, account);
    });

    testWidgets('deleting another label leaves the view where it is', (
      tester,
    ) async {
      final account = withWorkShowing();
      await _pump(tester, account);
      await openTheDrawerAndTap(tester, 'Work');
      final opened = account.core.commands.whereType<Command_OpenView>();
      final openedBefore = opened.length;

      await openTheDrawerAndTap(tester, 'Edit');
      await trashThere(tester, 'Home');
      await tester.pageBack();
      await tester.pumpAndSettle();

      expect(inTheAppBar('Work'), findsOneWidget);
      check(opened.length).equals(openedBefore);
    });

    testWidgets('a label trashed elsewhere sends its view home when the '
        'drawer opens', (tester) async {
      final account = withWorkShowing();
      await _pump(tester, account);
      await openTheDrawerAndTap(tester, 'Work');

      account.trashElsewhere('l-work');
      await tester.tap(find.byTooltip('Open navigation menu'));
      await tester.pumpAndSettle();

      await checkHome(tester, account);
      expect(find.byType(SnackBar), findsNothing);
    });

    /// The notes view by its title and the filter it was last opened
    /// under, asked without opening the drawer, whose opening reads
    /// the labels itself.
    void checkHomeWithTheDrawerShut(_Account account) {
      expect(find.byType(Drawer), findsNothing);
      expect(inTheAppBar('Notes'), findsOneWidget);
      check(
        account.core.commands.whereType<Command_OpenView>().last.filter,
      ).equals(const ViewFilter.notes());
    }

    testWidgets('a label trashed elsewhere sends its view home on '
        'LabelsChanged, the drawer shut', (tester) async {
      final account = withWorkShowing();
      await _pump(tester, account);
      await openTheDrawerAndTap(tester, 'Work');

      account
        ..trashElsewhere('l-work')
        ..announce();
      await tester.pumpAndSettle();

      checkHomeWithTheDrawerShut(account);
      expect(find.byType(SnackBar), findsNothing);
    });

    testWidgets('a label deleted for good elsewhere does the same', (
      tester,
    ) async {
      final account = withWorkShowing();
      await _pump(tester, account);
      await openTheDrawerAndTap(tester, 'Work');

      account
        ..purgeElsewhere('l-work')
        ..announce();
      await tester.pumpAndSettle();

      checkHomeWithTheDrawerShut(account);
    });

    testWidgets('a label merged elsewhere re-opens its view on the '
        'survivor, under its name and mark', (tester) async {
      final account = withWorkShowing();
      await _pump(tester, account);
      await openTheDrawerAndTap(tester, 'Work');
      final opened = account.core.commands.whereType<Command_OpenView>();
      final openedBefore = opened.length;

      account
        ..mergeElsewhere('l-work', into: 'l-0', named: 'WORK')
        ..announce();
      await tester.pumpAndSettle();

      expect(inTheAppBar('WORK'), findsOneWidget);
      check(opened.length).equals(openedBefore + 1);
      check(opened.last.filter).equals(const ViewFilter.label(labelId: 'l-0'));
      expect(find.byType(SnackBar), findsNothing);
      await tester.tap(find.byTooltip('Open navigation menu'));
      await tester.pumpAndSettle();
      check(drawerMarks(tester, 'WORK')).isTrue();
      check(drawerMarks(tester, 'Notes')).isFalse();
    });

    testWidgets('a label merged into one in the label trash sends its '
        'view home', (tester) async {
      final account = withWorkShowing();
      await _pump(tester, account);
      await openTheDrawerAndTap(tester, 'Work');

      account
        ..mergeElsewhere('l-work', into: 'l-0', named: 'WORK', trashed: true)
        ..announce();
      await tester.pumpAndSettle();

      checkHomeWithTheDrawerShut(account);
    });

    testWidgets('LabelsChanged for another label leaves the view where it '
        'is', (tester) async {
      final account = withWorkShowing();
      await _pump(tester, account);
      await openTheDrawerAndTap(tester, 'Work');
      final opened = account.core.commands.whereType<Command_OpenView>();
      final openedBefore = opened.length;

      account
        ..trashElsewhere('l-home')
        ..announce();
      await tester.pumpAndSettle();

      expect(inTheAppBar('Work'), findsOneWidget);
      check(opened.length).equals(openedBefore);
    });

    testWidgets('a label trashed and restored on the labels screen keeps '
        'its view on return', (tester) async {
      final account = withWorkShowing();
      await _pump(tester, account);
      await openTheDrawerAndTap(tester, 'Work');
      final opened = account.core.commands.whereType<Command_OpenView>();
      final openedBefore = opened.length;

      await openTheDrawerAndTap(tester, 'Edit');
      await trashThere(tester, 'Work');
      await tester.tap(find.bySemanticsLabel('Restore Work'));
      await tester.pumpAndSettle();
      await tester.pageBack();
      await tester.pumpAndSettle();

      expect(inTheAppBar('Work'), findsOneWidget);
      check(opened.length).equals(openedBefore);
    });

    testWidgets('a label trashed elsewhere while a note is open sends its '
        'view home on return', (tester) async {
      final account = withWorkShowing();
      await _pump(tester, account);
      await openTheDrawerAndTap(tester, 'Work');
      final opened = account.core.commands.whereType<Command_OpenView>();
      await tester.tap(find.byType(FloatingActionButton));
      await tester.pumpAndSettle();
      final openedUnderTheEditor = opened.length;

      account
        ..trashElsewhere('l-work')
        ..announce();
      await tester.pumpAndSettle();
      check(opened.length).equals(openedUnderTheEditor);
      await tester.pageBack();
      await tester.pumpAndSettle();

      checkHomeWithTheDrawerShut(account);
    });

    testWidgets('Edit lands on an idle labels screen', (tester) async {
      await _pump(tester, _Account(cards: [_card('a')]));

      await openTheDrawerAndTap(tester, 'Edit');

      expect(find.byType(LabelsScreen), findsOneWidget);
      check(createRowFocused(tester)).isFalse();
    });

    testWidgets('Create new label lands on a focused create row', (
      tester,
    ) async {
      await _pump(tester, _Account(cards: [_card('a')]));

      await openTheDrawerAndTap(tester, 'Create new label');

      expect(find.byType(LabelsScreen), findsOneWidget);
      check(createRowFocused(tester)).isTrue();
    });
  });

  group('the trash, as a destination', () {
    Future<void> choose(WidgetTester tester, String title) async {
      await tester.tap(find.byTooltip('Open navigation menu'));
      await tester.pumpAndSettle();
      await tester.tap(
        find.descendant(of: find.byType(Drawer), matching: find.text(title)),
      );
      await tester.pumpAndSettle();
    }

    Finder titled(String title) =>
        find.descendant(of: find.byType(AppBar), matching: find.text(title));

    testWidgets('Trash shows in place, under the menu button, titled '
        'Trash, re-opened under the device\'s sort', (tester) async {
      final account = _Account(cards: [_card('a')])
        ..sort = const ViewSort.title(zToA: false);
      await _pump(tester, account);
      account.viewId = 'view-trash';

      await choose(tester, 'Trash');

      expect(find.byTooltip('Open navigation menu'), findsOneWidget);
      expect(find.byType(BackButton), findsNothing);
      expect(titled('Trash'), findsOneWidget);
      check(account.core.commands.whereType<Command_OpenView>().last).equals(
        const Command.openView(
              sort: ViewSort.title(zToA: false),
              filter: ViewFilter.trash(),
            )
            as Command_OpenView,
      );
      check(
        account.core.commands.whereType<Command_CloseView>().single.viewId,
      ).equals('view-1');
    });

    testWidgets('the trash is drawn in the layout chosen under Notes', (
      tester,
    ) async {
      final account = _Account(cards: [_card('a'), _card('b')]);
      await _pump(tester, account);
      await tester.tap(find.byTooltip('List view'));
      await tester.pumpAndSettle();

      await choose(tester, 'Trash');

      check(_cardWidth(tester)).isGreaterThan(_screen.width / 2);
    });

    testWidgets('under Trash there is no plus and a long press selects '
        'nothing; Notes brings the plus back', (tester) async {
      final account = _Account(cards: [_card('a')]);
      await _pump(tester, account);
      await choose(tester, 'Trash');

      expect(find.byTooltip('New note'), findsNothing);
      final press = await tester.startGesture(tester.getCenter(find.text('a')));
      await tester.pump(kLongPressTimeout + const Duration(milliseconds: 50));
      expect(find.byType(SelectionAppBar), findsNothing);
      expect(titled('Trash'), findsOneWidget);
      await press.cancel();
      await tester.pumpAndSettle();

      await choose(tester, 'Notes');

      check(
        account.core.commands.whereType<Command_OpenView>().last.filter,
      ).equals(const ViewFilter.notes());
      expect(titled('Notes'), findsOneWidget);
      expect(find.byTooltip('New note'), findsOneWidget);
    });
  });
}
