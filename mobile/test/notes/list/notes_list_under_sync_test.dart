import 'package:checks/checks.dart';
import 'package:flutter/material.dart' hide Card;
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/core/core_bindings.dart';
import 'package:keepclone/core/core_sync.dart';
import 'package:keepclone/notes/list/notes_list_screen.dart';
import 'package:keepclone/notes/list/widgets/note_card.dart';
import 'package:keepclone/sync/sync_presence.dart';
import 'package:keepclone/sync/sync_running.dart';
import 'package:keepclone/sync/widgets/sync_status_action.dart';

import '../../support/fake_core_client.dart';
import '../../sync/status_fixture.dart';

/// The list with sync running over it, and the routes its sync surfaces
/// push: nothing is asked of the list's view while one covers it, and
/// the view drains once when the list is in sight again.
void main() {
  group('under the sync screen from the indicator', () {
    testWidgets('a ViewChanged asks the core nothing', (tester) async {
      final account = _Account(cards: [_card('a')]);
      await account.pump(tester);
      await _openTheSyncScreen(tester);
      final asked = account.viewReads;

      await account.changeTheView(tester, times: 3);

      check(account.viewReads).equals(asked);
    });

    testWidgets('leaving it draws what arrived, once', (tester) async {
      final account = _Account(cards: [_card('a')]);
      await account.pump(tester);
      await _openTheSyncScreen(tester);
      final asked = account.viewReads;
      account.cards = [_card('a'), _card('b')];
      await account.changeTheView(tester, times: 3);

      await tester.pageBack();
      await tester.pumpAndSettle();

      check(account.viewReads - asked).equals(2);
      expect(find.byType(NoteCard), findsNWidgets(2));
    });

    testWidgets('the same from the trash\'s indicator', (tester) async {
      final account = _Account(cards: [_card('a')]);
      await account.pump(tester);
      await tester.tap(find.byTooltip('Open navigation menu'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Trash'));
      await tester.pumpAndSettle();
      await _openTheSyncScreen(tester);
      final asked = account.viewReads;
      account.cards = [_card('a'), _card('b')];

      await account.changeTheView(tester, times: 3);
      check(account.viewReads).equals(asked);

      await tester.pageBack();
      await tester.pumpAndSettle();

      check(account.viewReads - asked).equals(2);
      expect(find.byType(NoteCard), findsNWidgets(2));
    });

    testWidgets('a LabelsChanged heard under it is read once on return', (
      tester,
    ) async {
      final account = _Account(cards: [_card('a')]);
      await account.pump(tester);
      await _openTheSyncScreen(tester);
      final read = account.labelReads;

      account.core.raise(const CoreEvent.labelsChanged());
      await tester.pump();
      account.core.raise(const CoreEvent.labelsChanged());
      await tester.pump();
      check(account.labelReads).equals(read);

      await tester.pageBack();
      await tester.pumpAndSettle();

      check(account.labelReads - read).equals(1);
    });
  });

  testWidgets('an editor opened from the sync screen keeps the list paused '
      'until the sync screen is left', (tester) async {
    final account = _Account(
      cards: [_card('a')],
      status: aStatus(lastSyncedAt: 1, notesWithPicturesOwed: const ['a']),
    );
    await account.pump(tester);
    await _openTheSyncScreen(tester);
    await tester.tap(find.text('Open note'));
    await tester.pumpAndSettle();
    final asked = account.viewReads;
    account.cards = [_card('a'), _card('b')];

    await account.changeTheView(tester, times: 3);
    check(account.viewReads).equals(asked);

    await tester.pageBack();
    await tester.pumpAndSettle();
    await account.changeTheView(tester, times: 1);
    check(account.viewReads).equals(asked);

    await tester.pageBack();
    await tester.pumpAndSettle();

    check(account.viewReads - asked).equals(2);
    expect(find.byType(NoteCard), findsNWidgets(2));
  });

  testWidgets('under the sync screen from the systemic-hold banner, nothing '
      'is asked, and leaving it draws once', (tester) async {
    final account = _Account(
      cards: [_card('a')],
      status: aStatus(
        health: Health.broken,
        severity: Severity.systemic,
        systemicRemedy: Remedy.report,
      ),
    );
    await account.pump(tester);
    await tester.tap(find.text('See what is held'));
    await tester.pumpAndSettle();
    expect(find.text('Sync'), findsOneWidget);
    final asked = account.viewReads;
    account.cards = [_card('a'), _card('b')];

    await account.changeTheView(tester, times: 3);
    check(account.viewReads).equals(asked);

    await tester.pageBack();
    await tester.pumpAndSettle();

    check(account.viewReads - asked).equals(2);
    expect(find.byType(NoteCard), findsNWidgets(2));
  });

  testWidgets('under the copy review from the copy notice, nothing is '
      'asked, and leaving it draws once', (tester) async {
    final account = _Account(
      cards: [_card('a')],
      notices: const [
        Notice(noteId: 'note-1', copyId: 'copy-1', cause: NoticeCause.horizon),
      ],
    );
    await account.pump(tester);
    await tester.tap(find.text('Review'));
    await tester.pumpAndSettle();
    final asked = account.viewReads;
    account.cards = [_card('a'), _card('b')];

    await account.changeTheView(tester, times: 3);
    check(account.viewReads).equals(asked);

    await tester.pageBack();
    await tester.pumpAndSettle();

    check(account.viewReads - asked).equals(2);
    expect(find.byType(NoteCard), findsNWidgets(2));
  });
}

Future<void> _openTheSyncScreen(WidgetTester tester) async {
  await tester.tap(find.byType(SyncStatusAction));
  await tester.pumpAndSettle();
  expect(find.text('Sync'), findsOneWidget);
}

Card _card(String id) => Card(
  id: id,
  title: id,
  preview: const CardPreview(lines: [], tickedCount: 0, truncated: false),
  pinned: false,
  archived: false,
  labels: const [],
  showsCheckboxes: false,
  attachments: const [],
);

/// A core holding one account's notes with sync running over them: the
/// list's view, the status and notices the sync surfaces read, and the
/// notes an editor or the copy review opens.
///
/// It refuses what the core refuses: a view it never opened or has
/// closed, and a note read that was not opened first.
final class _Account {
  _Account({required this.cards, Status? status, this.notices = const []})
    : status = status ?? aStatus(lastSyncedAt: 1);

  List<Card> cards;
  final Status status;
  final List<Notice> notices;

  var _opened = 0;
  final _openViews = <String>{};
  final _openNotes = <String>{};

  late final core = FakeCoreClient(answering: _answer);

  late final presence = SyncPresence(core: core, syncNow: core.syncNow);

  /// How many `ViewCount`s and `ViewWindow`s the list has sent.
  int get viewReads =>
      core.commands.whereType<Command_ViewCount>().length +
      core.commands.whereType<Command_ViewWindow>().length;

  /// How many `Labels` reads have been sent.
  int get labelReads => core.commands.whereType<Command_Labels>().length;

  String get _viewId => 'view-$_opened';

  Future<void> pump(WidgetTester tester) async {
    tester.view.physicalSize = const Size(400, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    addTearDown(core.close);
    addTearDown(presence.dispose);
    await presence.read();
    await tester.pumpWidget(
      MaterialApp(
        home: SyncPresenceScope(
          notifier: presence,
          child: NotesListScreen(
            core: core,
            onAccount: () async {},
            onSettings: () async {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  /// What a keystroke in an editor, or a pass landing, raises for the
  /// list's view: one `ViewChanged` each time.
  Future<void> changeTheView(WidgetTester tester, {required int times}) async {
    for (var change = 0; change < times; change++) {
      core.raise(
        CoreEvent.viewChanged(
          viewId: _viewId,
          from: 0,
          to: cards.length,
          origin: const Origin.local(commandId: 1),
        ),
      );
      await tester.pump();
    }
  }

  Reply _answer(Command command) => switch (command) {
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
    Command_OpenView() => _openView(),
    Command_CloseView(:final viewId) => _closeView(viewId),
    Command_ViewCount(:final viewId) =>
      _gone(viewId) ??
          Reply.counted(count: cards.length, pinnedCount: 0, archivedCount: 0),
    Command_ViewWindow(:final viewId, :final offset, :final count) =>
      _gone(viewId) ??
          Reply.window(
            cards: cards.skip(offset).take(count).toList(growable: false),
          ),
    Command_Labels() => const Reply.labels(labels: []),
    Command_TrashWindow() => const Reply.trashWindow(days: 7),
    Command_Status() => Reply.status(status: status),
    Command_Notices() => Reply.notices(notices: notices),
    Command_Schedule() => const Reply.schedule(
      schedule: Schedule(passInFlight: false),
    ),
    Command_HeldRows() => const Reply.heldRows(held: [], quarantined: []),
    Command_OpenNote(:final noteId) => _openNote(noteId),
    Command_CloseNote(:final noteId) => _closeNote(noteId),
    Command_Note(:final noteId) when !_openNotes.contains(noteId) =>
      Reply.refused(failure: Failure.noteNotOpen(noteId: noteId)),
    Command_Note() => Reply.noteRead(note: aNote()),
    _ => const Reply.done(),
  };

  Reply _openView() {
    final viewId = 'view-${++_opened}';
    _openViews.add(viewId);
    return Reply.viewOpened(viewId: viewId);
  }

  Reply _closeView(String viewId) {
    _openViews.remove(viewId);
    return const Reply.viewClosed();
  }

  Reply? _gone(String viewId) => _openViews.contains(viewId)
      ? null
      : Reply.refused(failure: Failure.noSuchView(viewId: viewId));

  Reply _openNote(String noteId) {
    _openNotes.add(noteId);
    return const Reply.done();
  }

  Reply _closeNote(String noteId) {
    _openNotes.remove(noteId);
    return const Reply.done();
  }
}
