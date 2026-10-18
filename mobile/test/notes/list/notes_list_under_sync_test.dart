import 'package:checks/checks.dart';
import 'package:flutter/material.dart' hide Card;
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/core/core_bindings.dart';
import 'package:keepclone/core/core_client.dart';
import 'package:keepclone/core/core_sync.dart';
import 'package:keepclone/notes/list/notes_list_screen.dart';
import 'package:keepclone/notes/list/widgets/note_card.dart';
import 'package:keepclone/notes/list/widgets/read_refused_banner.dart';
import 'package:keepclone/sync/sync_presence.dart';
import 'package:keepclone/sync/sync_running.dart';
import 'package:keepclone/sync/widgets/sync_status_action.dart';

import '../../support/fake_core_client.dart';
import '../../support/withholding_core.dart';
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

  for (final banner in _banners) {
    group('${banner.name} stands over every view and state:', () {
      _Account anAccount({List<Card> cards = const []}) => _Account(
        cards: cards,
        status: banner.status,
        notices: banner.notices,
        labels: const [_work],
      );

      testWidgets('an empty Notes, above "No notes yet"', (tester) async {
        await anAccount().pump(tester);

        _standsAbove(tester, banner.says, find.text('No notes yet'));
      });

      testWidgets('an empty Archive, above its sentence', (tester) async {
        await anAccount().pump(tester);

        await _goTo(tester, 'Archive');

        _standsAbove(tester, banner.says, find.text('Nothing in Archive'));
      });

      testWidgets('an empty label view, above its sentence', (tester) async {
        await anAccount().pump(tester);

        await _goTo(tester, 'Work');

        _standsAbove(tester, banner.says, find.text('Nothing in Work'));
      });

      testWidgets('the trash without notes, above the window line', (
        tester,
      ) async {
        await anAccount().pump(tester);

        await _goTo(tester, 'Trash');

        _standsAbove(tester, banner.says, _windowLine);
        expect(find.text('Nothing in Trash'), findsOneWidget);
      });

      testWidgets('the trash with notes, above the window line', (
        tester,
      ) async {
        await anAccount(cards: [_card('a')]).pump(tester);

        await _goTo(tester, 'Trash');

        _standsAbove(tester, banner.says, _windowLine);
        expect(find.byType(NoteCard), findsOneWidget);
      });

      testWidgets('a view opening, above the spinner', (tester) async {
        final account = anAccount(cards: [_card('a')])..holdsOpens = true;
        await account.pump(tester, settle: false);

        _standsAbove(
          tester,
          banner.says,
          find.byType(CircularProgressIndicator),
        );
        await account.letTheOpenThrough(tester);
      });

      testWidgets('a view that could not be read, with no notes held, '
          'above its panel', (tester) async {
        final account = anAccount(cards: [_card('a')])..refusingOpen = _fault;

        await account.pump(tester);

        _standsAbove(tester, banner.says, find.text(_unread));
        expect(find.text('Try again'), findsOneWidget);
      });

      testWidgets('settings that could not be read, above their panel', (
        tester,
      ) async {
        final account = anAccount(cards: [_card('a')])..refusingSettings = true;

        await account.pump(tester);

        _standsAbove(tester, banner.says, find.text(_settingsUnread));
        expect(find.text('Try again'), findsOneWidget);
      });
    });
  }

  group('a banner\'s route from an empty view pauses the list', () {
    testWidgets('the systemic hold\'s sync screen', (tester) async {
      final account = _Account(cards: const [], status: _held);
      await account.pump(tester);
      await tester.tap(find.text('See what is held'));
      await tester.pumpAndSettle();
      expect(find.text('Sync'), findsOneWidget);

      await _drainsOnceOnReturn(tester, account);
    });

    testWidgets('the copy notice\'s review', (tester) async {
      final account = _Account(cards: const [], notices: const [_notice]);
      await account.pump(tester);
      await tester.tap(find.text('Review'));
      await tester.pumpAndSettle();

      await _drainsOnceOnReturn(tester, account);
    });
  });

  group('over notes', () {
    testWidgets('the banners stand above the first card', (tester) async {
      await _Account(cards: [_card('a')], status: _held).pump(tester);

      _standsAbove(tester, find.text('See what is held'), find.text('a'));
    });

    testWidgets('a failed read\'s banner stands above the sync banners', (
      tester,
    ) async {
      final account = _Account(cards: [_card('a')], status: _held);
      await account.pump(tester);

      await account.refuseTheNextRead(tester);

      final refused = tester.getRect(find.byType(ReadRefusedBanner));
      check(refused.bottom).isLessOrEqual(_top(tester, _holdBanner));
      _standsAbove(tester, find.text('See what is held'), find.text('a'));
    });

    testWidgets('and in the trash, above them and the window line', (
      tester,
    ) async {
      final account = _Account(cards: [_card('a')], status: _held);
      await account.pump(tester);
      await _goTo(tester, 'Trash');

      await account.refuseTheNextRead(tester);

      final refused = tester.getRect(find.byType(ReadRefusedBanner));
      check(refused.bottom).isLessOrEqual(_top(tester, _holdBanner));
      _standsAbove(tester, find.text('See what is held'), _windowLine);
    });
  });

  testWidgets('an empty view on a sideways phone at the largest text, under '
      'the copy notice and a panel, lays out and its Try again is '
      'reached', (tester) async {
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final account = _Account(cards: const [], notices: const [_notice])
      ..refusingSettings = true;
    await account.pump(tester, size: const Size(800, 360));
    check(tester.takeException()).isNull();
    final asked = account.settingsReads;

    await tester.ensureVisible(find.text('Try again'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Try again'));
    await tester.pumpAndSettle();

    check(account.settingsReads).equals(asked + 1);
    check(tester.takeException()).isNull();
  });
}

const _work = Label(id: 'l-work', name: 'Work', trashed: false, aliases: []);

const _notice = Notice(
  noteId: 'note-1',
  copyId: 'copy-1',
  cause: NoticeCause.horizon,
);

final _held = aStatus(
  health: Health.broken,
  severity: Severity.systemic,
  systemicRemedy: Remedy.report,
);

/// Each of the three banners, the status or the notices that call for
/// it, and words only it says. Update required and a hold never show
/// together, so each case carries one.
final _banners = [
  (
    name: 'update required',
    status: aStatus(
      lastSyncedAt: 1,
      accountState: AccountState.upgradeRequired,
    ),
    notices: const <Notice>[],
    says: find.textContaining('too old for your server'),
  ),
  (
    name: 'a systemic hold',
    status: _held,
    notices: const <Notice>[],
    says: find.text('See what is held'),
  ),
  (
    name: 'a copy notice',
    status: aStatus(lastSyncedAt: 1),
    notices: const [_notice],
    says: find.text('Review'),
  ),
];

const _fault = Failure.internal(message: 'a row that does not read');
const _unread = 'Your notes could not be read. Try again.';
const _settingsUnread = "This device's settings could not be read.";

final _windowLine = find.textContaining('deleted after');

final _holdBanner = find.ancestor(
  of: find.text('See what is held'),
  matching: find.byType(MaterialBanner),
);

double _top(WidgetTester tester, Finder finder) => tester.getTopLeft(finder).dy;

/// The one banner that [says] shows, wholly above [content].
void _standsAbove(WidgetTester tester, Finder says, Finder content) {
  final banner = find.ancestor(of: says, matching: find.byType(MaterialBanner));
  expect(banner, findsOneWidget);
  expect(content, findsOneWidget);
  check(tester.getRect(banner).bottom).isLessOrEqual(_top(tester, content));
}

Future<void> _goTo(WidgetTester tester, String destination) async {
  await tester.tap(find.byTooltip('Open navigation menu'));
  await tester.pumpAndSettle();
  await tester.tap(find.text(destination));
  await tester.pumpAndSettle();
}

/// Under a route a banner pushed: nothing is asked while it covers the
/// list, and leaving it draws what arrived, once.
Future<void> _drainsOnceOnReturn(WidgetTester tester, _Account account) async {
  final asked = account.viewReads;
  account.cards = [_card('a'), _card('b')];

  await account.changeTheView(tester, times: 3);
  check(account.viewReads).equals(asked);

  await tester.pageBack();
  await tester.pumpAndSettle();

  check(account.viewReads - asked).equals(2);
  expect(find.byType(NoteCard), findsNWidgets(2));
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
  _Account({
    required this.cards,
    Status? status,
    this.notices = const [],
    this.labels = const [],
  }) : status = status ?? aStatus(lastSyncedAt: 1);

  List<Card> cards;
  final Status status;
  final List<Notice> notices;
  final List<Label> labels;

  /// `Settings` is refused, so the list opens no view.
  var refusingSettings = false;

  /// `OpenView` is refused with this, so no note is ever held.
  Failure? refusingOpen;

  /// `ViewCount` is refused with this: a refresh over notes held fails.
  Failure? refusingCount;

  /// The list's `OpenView`s are answered only once
  /// [letTheOpenThrough]; the sync presence reads past them.
  var holdsOpens = false;

  var _opened = 0;
  final _openViews = <String>{};
  final _openNotes = <String>{};

  late final core = FakeCoreClient(answering: _answer);

  late final _withheld = WithholdingCore(
    core,
    withholds: (command) => command is Command_OpenView,
  );

  late final presence = SyncPresence(core: core, syncNow: core.syncNow);

  /// How many `ViewCount`s and `ViewWindow`s the list has sent.
  int get viewReads =>
      core.commands.whereType<Command_ViewCount>().length +
      core.commands.whereType<Command_ViewWindow>().length;

  /// How many `Labels` reads have been sent.
  int get labelReads => core.commands.whereType<Command_Labels>().length;

  /// How many `Settings` reads have been sent.
  int get settingsReads => core.commands.whereType<Command_Settings>().length;

  String get _viewId => 'view-$_opened';

  /// Pumps the list on a phone of [size], upright by default. Unsettled,
  /// it draws the first frames only: a spinner never settles.
  Future<void> pump(
    WidgetTester tester, {
    Size size = const Size(400, 900),
    bool settle = true,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    addTearDown(core.close);
    addTearDown(presence.dispose);
    await presence.read();
    final CoreClient listCore = holdsOpens ? _withheld : core;
    await tester.pumpWidget(
      MaterialApp(
        home: SyncPresenceScope(
          notifier: presence,
          child: NotesListScreen(
            core: listCore,
            onAccount: () async {},
            onSettings: () async {},
          ),
        ),
      ),
    );
    if (!settle) {
      await tester.pump();
      await tester.pump();
      return;
    }
    await tester.pumpAndSettle();
  }

  /// Answers the `OpenView`s held back, and every one after.
  Future<void> letTheOpenThrough(WidgetTester tester) async {
    _withheld.release();
    await tester.pumpAndSettle();
  }

  /// Refuses the read that follows the next change of the view: a
  /// refresh over the notes held.
  Future<void> refuseTheNextRead(WidgetTester tester) async {
    refusingCount = const Failure.internal(message: 'a refresh refused');
    await changeTheView(tester, times: 1);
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
    Command_Settings() when refusingSettings => const Reply.refused(
      failure: Failure.internal(message: 'no settings'),
    ),
    Command_OpenView() when refusingOpen != null => Reply.refused(
      failure: refusingOpen!,
    ),
    Command_ViewCount() when refusingCount != null => Reply.refused(
      failure: refusingCount!,
    ),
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
    Command_ViewCount(:final viewId) =>
      _gone(viewId) ??
          Reply.counted(count: cards.length, pinnedCount: 0, archivedCount: 0),
    Command_ViewWindow(:final viewId, :final offset, :final count) =>
      _gone(viewId) ??
          Reply.window(
            cards: cards.skip(offset).take(count).toList(growable: false),
          ),
    Command_Labels() => Reply.labels(labels: labels),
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
