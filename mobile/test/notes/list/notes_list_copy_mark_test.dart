import 'package:flutter/material.dart' hide Card;
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/core/core_bindings.dart';
import 'package:keepclone/core/core_sync.dart';
import 'package:keepclone/notes/list/notes_list_screen.dart';
import 'package:keepclone/notes/list/widgets/note_card.dart';
import 'package:keepclone/sync/copy_words.dart';
import 'package:keepclone/sync/sync_presence.dart';
import 'package:keepclone/sync/sync_running.dart';

import '../../support/fake_core_client.dart';
import '../../sync/status_fixture.dart';

const _notice = Notice(
  noteId: 'note-1',
  copyId: 'copy-1',
  cause: NoticeCause.horizon,
);

final _keptCopy = NoteCardGeometry.copyNoticeWords(CardCopyNotice.keptCopy);
final _hasKeptCopy = NoteCardGeometry.copyNoticeWords(
  CardCopyNotice.hasKeptCopy,
);

/// The copy marks on the list's cards (ADR-0027), with the banner over
/// them: they last as long as the notice, whatever the banner does.
void main() {
  testWidgets('the copy says it is a kept copy, its note that it has one, '
      'and another note says neither', (tester) async {
    final account = _Account(notices: const [_notice]);

    await account.pump(tester);

    _expectMark('copy-1', _keptCopy);
    _expectMark('note-1', _hasKeptCopy);
    _expectUnmarked('other');
  });

  testWidgets('Not now leaves both marks', (tester) async {
    final account = _Account(notices: const [_notice]);
    await account.pump(tester);

    await tester.tap(find.text(notNowLabel));
    await tester.pumpAndSettle();

    expect(find.text(copyNoticeSentence(NoticeCause.horizon)), findsNothing);
    _expectMark('copy-1', _keptCopy);
    _expectMark('note-1', _hasKeptCopy);
  });

  testWidgets('Keep both takes both marks away', (tester) async {
    final account = _Account(notices: const [_notice]);
    await account.pump(tester);
    await tester.tap(find.text(reviewLabel));
    await tester.pumpAndSettle();

    await tester.tap(find.text(keepBothLabel));
    await tester.pumpAndSettle();

    _expectUnmarked('copy-1');
    _expectUnmarked('note-1');
    expect(find.byType(NoteCard), findsNWidgets(3));
  });

  testWidgets('a device with no notice marks no card', (tester) async {
    final account = _Account();

    await account.pump(tester);

    _expectUnmarked('copy-1');
    _expectUnmarked('note-1');
  });
}

Finder _cardOf(String noteId) =>
    find.ancestor(of: find.text(noteId), matching: find.byType(NoteCard));

void _expectMark(String noteId, String words) => expect(
  find.descendant(of: _cardOf(noteId), matching: find.text(words)),
  findsOneWidget,
);

void _expectUnmarked(String noteId) {
  for (final words in [_keptCopy, _hasKeptCopy]) {
    expect(
      find.descendant(of: _cardOf(noteId), matching: find.text(words)),
      findsNothing,
    );
  }
}

/// A core holding three notes — a copy, the note it was made from, and
/// another — that answers each card's mark from the notices it holds,
/// as the core does, and ends a notice as the core does: the view moves
/// though no note was written.
final class _Account {
  _Account({List<Notice> notices = const []}) : notices = [...notices];

  List<Notice> notices;
  final _ids = const ['copy-1', 'note-1', 'other'];

  var _opened = 0;
  final _openViews = <String>{};

  late final core = FakeCoreClient(answering: _answer);

  late final presence = SyncPresence(core: core, syncNow: core.syncNow);

  List<Card> get _cards => [for (final id in _ids) _card(id)];

  Card _card(String id) => Card(
    id: id,
    title: id,
    preview: const CardPreview(lines: [], tickedCount: 0, truncated: false),
    pinned: false,
    archived: false,
    labels: const [],
    showsCheckboxes: false,
    attachments: const [],
    copyNotice: _markOf(id),
  );

  CardCopyNotice? _markOf(String id) {
    if (notices.any((notice) => notice.copyId == id)) {
      return CardCopyNotice.keptCopy;
    }
    if (notices.any((notice) => notice.noteId == id)) {
      return CardCopyNotice.hasKeptCopy;
    }
    return null;
  }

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
    Command_OpenView() => _openView(),
    Command_CloseView(:final viewId) => _closeView(viewId),
    Command_ViewCount() => Reply.counted(
      count: _ids.length,
      pinnedCount: 0,
      archivedCount: 0,
    ),
    Command_ViewWindow(:final offset, :final count) => Reply.window(
      cards: _cards.skip(offset).take(count).toList(growable: false),
    ),
    Command_Labels() => const Reply.labels(labels: []),
    Command_Status() => Reply.status(status: aStatus(lastSyncedAt: 1)),
    Command_Notices() => Reply.notices(notices: notices),
    Command_Schedule() => const Reply.schedule(
      schedule: Schedule(passInFlight: false),
    ),
    Command_HeldRows() => const Reply.heldRows(held: [], quarantined: []),
    Command_Note() => Reply.noteRead(note: aNote()),
    Command_AcknowledgeNotice(:final copyId) => _acknowledge(copyId),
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

  /// The notice ends, and every open view says its cards moved, as the
  /// core's does when the notices it draws against change.
  Reply _acknowledge(String copyId) {
    notices = [
      for (final notice in notices)
        if (notice.copyId != copyId) notice,
    ];
    for (final viewId in _openViews) {
      core.raisesNext.add(
        CoreEvent.viewChanged(
          viewId: viewId,
          from: 0,
          to: _ids.length,
          origin: Origin.local(commandId: core.commands.length),
        ),
      );
    }
    return const Reply.done();
  }
}
