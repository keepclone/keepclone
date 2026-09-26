import 'package:checks/checks.dart';
import 'package:flutter/material.dart' hide Card;
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/core/core_bindings.dart';
import 'package:keepclone/notes/editor/note_editor_screen.dart';
import 'package:keepclone/notes/list/layout/note_card_metrics.dart';
import 'package:keepclone/notes/list/notes_list_screen.dart';
import 'package:keepclone/notes/list/widgets/note_card.dart';
import 'package:keepclone/notes/pictures/attachment_tile.dart';
import 'package:keepclone/sync/sync_presence.dart';
import 'package:keepclone/sync/sync_running.dart';

import '../../support/fake_core_client.dart';
import '../../sync/status_fixture.dart';
import '../editor/note_fixture.dart';

const _screen = Size(400, 700);

/// A core with one note holding one picture: the list's view of it as
/// a card, the editor's as a note, and the account's state.
final class _Account {
  _Account({
    required this.delivery,
    this.accountState = AccountState.ok,
    this.hashes = const ['p1'],
  });

  Delivery delivery;
  AccountState accountState;

  /// The pictures the core hands the card, in order.
  List<String> hashes;

  CardAttachment get _picture => pictureOf('p1', delivery: delivery);

  Card get card => Card(
    id: 'note-1',
    title: 'Holiday',
    preview: const CardPreview(lines: [], tickedCount: 0, truncated: false),
    pinned: false,
    archived: false,
    labels: const [],
    showsCheckboxes: false,
    attachments: [
      for (final hash in hashes) pictureOf(hash, delivery: delivery),
    ],
  );

  late final core = FakeCoreClient(
    answering: (command) => switch (command) {
      Command_Settings() => const Reply.settings(
        settings: Settings(
          account: AccountSettings(
            trashWindowDays: 7,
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
      Command_ViewCount() => const Reply.counted(
        count: 1,
        pinnedCount: 0,
        archivedCount: 0,
      ),
      Command_ViewWindow() => Reply.window(cards: [card]),
      Command_Note() => Reply.noteRead(
        note: noteSaying('', title: 'Holiday', attachments: [_picture]),
      ),
      Command_AttachmentBytes(:final hash) => Reply.refused(
        failure: Failure.blobNotYetStored(hash: hash),
      ),
      Command_Status() => Reply.status(
        status: aStatus(accountState: accountState),
      ),
      _ => const Reply.done(),
    },
  );
}

/// The list as the open phase draws it: under the presence
/// `SyncRunning` publishes, which is inside `home` and so under no
/// route the list pushes.
Future<SyncPresence> _pump(WidgetTester tester, _Account account) async {
  tester.view.physicalSize = _screen;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  addTearDown(imageCache.clear);
  final presence = SyncPresence(core: account.core, passNow: () async {});
  await presence.readStatus();
  await tester.pumpWidget(
    MaterialApp(
      home: SyncPresenceScope(
        notifier: presence,
        child: NotesListScreen(
          core: account.core,
          onAccount: () async {},
          onSettings: () async {},
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  addTearDown(account.core.close);
  return presence;
}

void main() {
  testWidgets('a card wears the mark of a picture not uploaded yet', (
    tester,
  ) async {
    await _pump(tester, _Account(delivery: Delivery.owed));

    expect(find.byType(AttachmentTile), findsOneWidget);
    expect(find.bySemanticsLabel('Not uploaded yet'), findsOneWidget);
  });

  testWidgets('the card changing in the view moves its mark', (tester) async {
    final account = _Account(delivery: Delivery.owed);
    await _pump(tester, account);
    final before = tester.getSize(find.byType(AttachmentTile));

    account.delivery = Delivery.delivered;
    account.core.raise(
      const CoreEvent.viewChanged(
        viewId: 'view-1',
        from: 0,
        to: 1,
        origin: Origin.remote(),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.bySemanticsLabel('Not uploaded yet'), findsNothing);
    check(tester.getSize(find.byType(AttachmentTile))).equals(before);
  });

  testWidgets('a card handed one picture fewer draws the others only, at '
      'the height the metrics predict', (tester) async {
    final account = _Account(
      delivery: Delivery.delivered,
      hashes: const ['p1', 'p2', 'p3'],
    );
    await _pump(tester, account);
    expect(find.byType(AttachmentTile), findsNWidgets(3));

    account.hashes = const ['p1', 'p2'];
    account.core.raise(
      const CoreEvent.viewChanged(
        viewId: 'view-1',
        from: 0,
        to: 1,
        origin: Origin.remote(),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byType(AttachmentTile), findsNWidgets(2));
    final drawn = tester.getSize(find.byType(NoteCard));
    final metrics = NoteCardMetrics.of(
      tester.element(find.byType(NoteCard)),
      columnWidth: drawn.width,
    );
    check(drawn.height).equals(metrics.heightOf(account.card));
  });

  testWidgets('the waiting mark reaches the editor the list pushes', (
    tester,
  ) async {
    await _pump(
      tester,
      _Account(delivery: Delivery.owed, accountState: AccountState.full),
    );
    expect(
      find.bySemanticsLabel('Not uploaded yet, waiting for space'),
      findsOneWidget,
    );

    await tester.tap(find.text('Holiday'));
    await tester.pumpAndSettle();

    expect(find.byType(NoteEditorScreen), findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(NoteEditorScreen),
        matching: find.bySemanticsLabel('Not uploaded yet, waiting for space'),
      ),
      findsOneWidget,
    );
  });
  testWidgets('a status the presence publishes after a note was opened '
      'does not rebuild the list', (tester) async {
    final account = _Account(delivery: Delivery.owed);
    final presence = await _pump(tester, account);
    await tester.tap(find.text('Holiday'));
    await tester.pumpAndSettle();
    await tester.pageBack();
    await tester.pumpAndSettle();
    final list = tester.element(find.byType(NotesListScreen));
    final rebuilt = <Element>[];
    debugOnRebuildDirtyWidget = (element, _) => rebuilt.add(element);
    addTearDown(() => debugOnRebuildDirtyWidget = null);

    account.accountState = AccountState.full;
    await presence.readStatus();
    await tester.pump();

    check(rebuilt).not((it) => it.contains(list));
    expect(
      find.bySemanticsLabel('Not uploaded yet, waiting for space'),
      findsOneWidget,
    );
  });
}
