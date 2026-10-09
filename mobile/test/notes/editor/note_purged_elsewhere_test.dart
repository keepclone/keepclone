import 'dart:async';

import 'package:checks/checks.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/core/core_bindings.dart';
import 'package:keepclone/core/core_client.dart';
import 'package:keepclone/notes/editor/note_editor_screen.dart';
import 'package:keepclone/sync/copy_review_screen.dart';
import 'package:keepclone/sync/copy_words.dart';
import 'package:keepclone/sync/sync_running.dart';
import 'package:keepclone/sync/sync_screen.dart';
import 'package:keepclone/sync/widgets/run_covered.dart';
import 'package:keepclone/sync/widgets/sync_banners.dart';
import 'package:keepclone/sync/widgets/sync_status_action.dart';

import '../../support/fake_core_client.dart';
import '../../sync/covering_run.dart';
import '../../sync/fake_timers.dart';
import '../../sync/status_fixture.dart';
import 'note_fixture.dart';

const _noteId = 'note-1';
const _copyId = 'copy-1';

const _deleted = 'This note was deleted forever.';
const _deletedAndLost =
    'This note was deleted forever. What you typed last could not be kept.';

/// The copy a pass kept of what this device owed on the purged note.
const _notice = Notice(
  noteId: _noteId,
  copyId: _copyId,
  cause: NoticeCause.deletedElsewhere,
);

/// An editor open over the list, as the app has it: the list under
/// `SyncRunning`, the editor pushed above it, and another device's
/// delete-forever reaching this one through a pass.
void main() {
  testWidgets('a pass that purged the open note closes the editor onto the '
      'list, which says so and leads to the copy', (tester) async {
    final world = _World(body: 'milk');
    await world.openTheNote(tester);

    await world.passPurges(tester, keepingACopy: true);

    expect(find.byType(NoteEditorScreen), findsNothing);
    expect(find.text(_deleted), findsOneWidget);
    expect(
      find.text(copyNoticeSentence(NoticeCause.deletedElsewhere)),
      findsOneWidget,
    );
    check(world.goneAnswersLeft).equals(19);
    check(world.closes).equals(1);
    await tester.tap(find.text(reviewLabel));
    await tester.pumpAndSettle();
    expect(find.byType(CopyReviewScreen), findsOneWidget);
  });

  testWidgets('a pass that purged a note opened from the sync screen closes '
      'the editor onto that screen, which leads to the copy through the '
      "list's run", (tester) async {
    final run = CoveringRun();
    final world = _World(body: 'milk', status: _tooLargeHere);
    await world.openTheNoteFromTheSyncScreen(tester, run: run.call);

    await world.passPurges(tester, keepingACopy: true);

    expect(find.byType(NoteEditorScreen), findsNothing);
    expect(find.byType(SyncScreen), findsOneWidget);
    expect(find.text(_deleted), findsOneWidget);
    expect(
      find.text(copyNoticeSentence(NoticeCause.deletedElsewhere)),
      findsOneWidget,
    );
    await tester.tap(find.text(reviewLabel));
    await tester.pumpAndSettle();
    expect(find.byType(CopyReviewScreen), findsOneWidget);
    check(run.runs, because: 'the sync screen, then the review').equals(2);
  });

  testWidgets('a note nothing was owed on closes with the sentence alone', (
    tester,
  ) async {
    final world = _World(body: 'milk');
    await world.openTheNote(tester);

    await world.passPurges(tester, keepingACopy: false);

    expect(find.byType(NoteEditorScreen), findsNothing);
    expect(find.text(_deleted), findsOneWidget);
    expect(find.text(reviewLabel), findsNothing);
  });

  testWidgets('a sheet open over the editor closes with it, and nothing is '
      'sent from it', (tester) async {
    final world = _World(body: 'milk');
    await world.openTheNote(tester);
    await tester.tap(find.bySemanticsLabel('More'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Labels'));
    await tester.pumpAndSettle();
    expect(find.text('Label note'), findsOneWidget);

    await world.passPurges(tester, keepingACopy: false);

    expect(find.text('Label note'), findsNothing);
    expect(find.byType(NoteEditorScreen), findsNothing);
    expect(find.text('write a note'), findsOneWidget);
    check(world.sent<Command_AddLabel>()).isEmpty();
    check(world.sent<Command_Trash>()).isEmpty();
  });

  group('what was typed into the pass is said to be lost', () {
    testWidgets('a character refused behind the pass adds the second '
        'clause', (tester) async {
      final world = _World(body: 'milk');
      await world.openTheNote(tester);

      world.client.withholding = (command) => command is Command_Edit;
      world.purge();
      await tester.enterText(find.byType(TextField).last, 'milk!');
      world.raisePass(keepingACopy: true);
      world.client.release();
      await tester.pumpAndSettle();

      expect(find.byType(NoteEditorScreen), findsNothing);
      expect(find.text(_deletedAndLost), findsOneWidget);
      check(world.goneAnswersLeft).equals(19);
    });

    testWidgets('nothing typed, nothing said about it', (tester) async {
      final world = _World(body: 'milk');
      await world.openTheNote(tester);

      await world.passPurges(tester, keepingACopy: true);

      expect(find.text(_deletedAndLost), findsNothing);
      expect(find.text(_deleted), findsOneWidget);
    });
  });

  testWidgets('a note this screen made that is gone is closed, not '
      'discarded', (tester) async {
    final world = _World();
    await world.openTheNote(tester, justCreated: true);

    await world.passPurges(tester, keepingACopy: false);

    expect(find.text('Empty note discarded'), findsNothing);
    expect(find.text(_deleted), findsOneWidget);
    check(world.sent<Command_Trash>()).isEmpty();
    check(world.closes).equals(1);
  });

  group('a way out already under way when the note is found gone', () {
    testWidgets('back pressed while the reopen is out leaves the list '
        'standing', (tester) async {
      final world = _World(body: 'milk');
      await world.openTheNote(tester);
      await world.passPurgesWhileTheReopenIsHeld(tester);

      await tester.pageBack();
      await tester.pump();
      check(world.sent<Command_CloseNote>()).length.equals(1);

      await world.answerInTurn(tester);

      expect(find.byType(NoteEditorScreen), findsNothing);
      expect(find.text('write a note'), findsOneWidget);
      expect(find.text(_deleted), findsOneWidget);
    });

    testWidgets('a trash confirmed while the reopen is out leaves the list '
        'standing', (tester) async {
      final world = _World(body: 'milk');
      await world.openTheNote(tester);
      await world.passPurgesWhileTheReopenIsHeld(tester);

      await tester.tap(find.bySemanticsLabel('More'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(ListTile, 'Delete'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(TextButton, 'Delete'));
      await tester.pump();
      check(world.sent<Command_CloseNote>()).length.equals(1);

      await world.answerInTurn(tester);

      expect(find.byType(NoteEditorScreen), findsNothing);
      expect(find.text('write a note'), findsOneWidget);
      expect(find.text(_deleted), findsOneWidget);
    });

    testWidgets('a delete forever confirmed while the reopen is out leaves '
        'the list standing', (tester) async {
      final world = _World(body: 'milk')..trashedAt = 1;
      await world.openTheNote(tester);
      await world.passPurgesWhileTheReopenIsHeld(tester);

      await tester.tap(find.bySemanticsLabel('More'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Delete forever'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(TextButton, 'Delete forever'));
      await tester.pump();
      check(world.sent<Command_CloseNote>()).length.equals(1);

      await world.answerInTurn(tester);

      expect(find.byType(NoteEditorScreen), findsNothing);
      expect(find.text('write a note'), findsOneWidget);
      expect(find.text(_deleted), findsOneWidget);
    });
  });

  testWidgets('a note gone whose CloseNote meets a core that has stopped '
      'closes the same way, and nothing escapes', (tester) async {
    final world = _World(body: 'milk');
    await world.openTheNote(tester);
    world.stopsAtTheClose = true;

    await world.passPurges(tester, keepingACopy: false);

    expect(find.byType(NoteEditorScreen), findsNothing);
    expect(find.text(_deleted), findsOneWidget);
    check(world.closes).equals(1);
  });

  testWidgets('a note gone before its first read closes the same way', (
    tester,
  ) async {
    final world = _World(body: 'milk')..purge();

    await world.openTheNote(tester);

    expect(find.byType(NoteEditorScreen), findsNothing);
    expect(find.text(_deleted), findsOneWidget);
    check(world.goneAnswersLeft).equals(19);
    check(world.closes).equals(1);
  });
}

/// A status naming the note as one holding a picture too large for the
/// server, so the sync screen has a card with "Open note" on it.
final _tooLargeHere = aStatus(
  lastSyncedAt: 1,
  notesWithPicturesTooLarge: const [
    NoteWithPicturesTooLarge(noteId: _noteId, pictureCount: 1),
  ],
);

/// The core under the list and the editor, as one account holds them.
final class _World {
  _World({this.body = '', Status? status})
    : status = status ?? aStatus(lastSyncedAt: 1);

  final String body;

  /// What the core answers for `Status`.
  final Status status;

  /// The trash stamp the note reads with, or null for a live note.
  int? trashedAt;
  final timers = FakeTimers();
  var _notices = <Notice>[];
  var _held = false;
  var _purged = false;

  /// How many more `NoSuchNote` refusals opening the purged note gets.
  /// A bound, not a behaviour: an editor that kept asking fails on the
  /// count instead of spinning the test for ever. Past it the note
  /// opens and its read answers a reply no read can have, which ends
  /// any loop as trouble.
  var goneAnswersLeft = 20;

  /// Whether the core's actor stops at the next `CloseNote`: that
  /// command and every one after it throws `CoreUnavailable(stopped)`
  /// where its reply would be, as the bridge's typed calls meet it.
  var stopsAtTheClose = false;
  var _stopped = false;

  late final FakeCoreClient core = FakeCoreClient(answering: _answer);
  late final _Withholding client = _Withholding(core);

  int get closes => sent<Command_CloseNote>().length;

  Iterable<T> sent<T extends Command>() => core.commands.whereType<T>();

  /// What the pass that pulled the delete does to this device: the note
  /// is gone, and the session over it with it.
  void purge() {
    _purged = true;
    _held = false;
  }

  /// What that pass raises, in the order it raises it: the note moved,
  /// then — where this device owed an edit of it — the copy's notice.
  void raisePass({required bool keepingACopy}) {
    core.raise(
      const CoreEvent.noteChanged(noteId: _noteId, origin: Origin.remote()),
    );
    if (keepingACopy) {
      _notices = [_notice];
      core.raise(const CoreEvent.noticeRaised(notice: _notice));
    }
  }

  /// The pass purges the note, and the reopen its refused read asks for
  /// is sent and not yet answered; `CloseNote` is held from here too,
  /// so a way out taken now waits behind the reopen, as over the bridge.
  Future<void> passPurgesWhileTheReopenIsHeld(WidgetTester tester) async {
    client.withholding = (command) =>
        command is Command_OpenNote || command is Command_CloseNote;
    purge();
    raisePass(keepingACopy: false);
    await tester.pump();
    check(client.holding).equals(1);
  }

  /// Answers what is held one at a time, oldest first, with a frame
  /// between each — the editor's exit animation is still running when
  /// the second lands.
  Future<void> answerInTurn(WidgetTester tester) async {
    while (client.holding > 0) {
      client.releaseOldest();
      await tester.pump();
    }
    client.release();
    await tester.pumpAndSettle();
  }

  Future<void> passPurges(
    WidgetTester tester, {
    required bool keepingACopy,
  }) async {
    purge();
    raisePass(keepingACopy: keepingACopy);
    await tester.pumpAndSettle();
  }

  Future<void> openTheNote(
    WidgetTester tester, {
    bool justCreated = false,
  }) async {
    await _pumpTheList(tester, _List(core: client, justCreated: justCreated));
    await tester.tap(find.text('write a note'));
    await tester.pumpAndSettle();
  }

  /// The indicator, then the sync screen's "Open note" on the note's
  /// card, with [run] as the list's.
  Future<void> openTheNoteFromTheSyncScreen(
    WidgetTester tester, {
    required RunCovered run,
  }) async {
    await _pumpTheList(tester, _List(core: client, run: run));
    await tester.tap(find.byType(SyncStatusAction));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Open note'));
    await tester.pumpAndSettle();
    expect(find.byType(NoteEditorScreen), findsOneWidget);
  }

  Future<void> _pumpTheList(WidgetTester tester, _List list) async {
    addTearDown(core.close);
    await tester.pumpWidget(
      MaterialApp(
        home: SyncRunning(
          core: client,
          now: () => timers.now,
          armTimer: timers.arm,
          child: list,
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  static const _notOpen = Reply.refused(
    failure: Failure.noteNotOpen(noteId: _noteId),
  );

  Reply _answer(Command command) {
    _stopped = _stopped || (stopsAtTheClose && command is Command_CloseNote);
    if (_stopped) {
      throw const CoreUnavailable(
        kind: CoreUnavailableKind.stopped,
        message: 'the thread that owned the session is gone',
      );
    }
    return _answering(command);
  }

  Reply _answering(Command command) => switch (command) {
    Command_Status() => Reply.status(status: status),
    Command_Notices() => Reply.notices(notices: _notices),
    Command_HeldRows() => const Reply.heldRows(held: [], quarantined: []),
    Command_Schedule() => const Reply.schedule(
      schedule: Schedule(passInFlight: false),
    ),
    Command_OpenNote(:final noteId) when noteId == _noteId => _open(),
    Command_CloseNote(:final noteId) when noteId == _noteId => _close(),
    Command_Note(:final noteId) when noteId == _noteId => _read(),
    Command_Note() => Reply.noteRead(note: aNote(body: 'milk!')),
    Command_Edit() || Command_HoldCaret() when _purged && !_held => _notOpen,
    Command_Edit() => const Reply.edited(
      changed: true,
      automatic: false,
      canUndo: true,
      canRedo: false,
    ),
    Command_HoldCaret() => const Reply.caretHeld(anchorId: 1),
    Command_ResolveCaret() => const Reply.refused(
      failure: Failure.noSuchAnchor(anchorId: 1),
    ),
    Command_TrashWindow() => const Reply.trashWindow(days: 30),
    Command_Labels() => const Reply.labels(labels: []),
    Command_LabelsCarried() => const Reply.labelsCarried(labels: []),
    _ => const Reply.done(),
  };

  Reply _open() {
    if (_purged && goneAnswersLeft > 0) {
      goneAnswersLeft -= 1;
      return const Reply.refused(failure: Failure.noSuchNote(noteId: _noteId));
    }
    _held = true;
    return const Reply.done();
  }

  Reply _close() {
    _held = false;
    return const Reply.done();
  }

  Reply _read() {
    if (!_held) return _notOpen;
    if (_purged) return const Reply.done();
    return Reply.noteRead(note: noteSaying(body, trashedAt: trashedAt));
  }
}

/// The list, reduced to what this needs: the indicator, the banners'
/// sliver and a way to push the editor the way the list does.
class _List extends StatelessWidget {
  const _List({
    required this.core,
    this.justCreated = false,
    this.run = justRun,
  });

  final CoreClient core;
  final bool justCreated;

  /// How the list runs a route a sync surface pushes over it.
  final RunCovered run;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(actions: [SyncStatusAction(runCovered: run)]),
      body: CustomScrollView(
        slivers: [
          SyncBanners(runCovered: run),
          SliverToBoxAdapter(
            child: Builder(
              builder: (context) => FilledButton(
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => NoteEditorScreen(
                      core: core,
                      noteId: _noteId,
                      justCreated: justCreated,
                    ),
                  ),
                ),
                child: const Text('write a note'),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// The shared fake with the answers [withholding] names held back, each
/// answered as the core stood when it was sent: a keystroke sent while
/// a pass runs is answered after the pass has raised what it raises,
/// and a command queued behind a reopen is answered after it.
final class _Withholding implements CoreClient {
  _Withholding(this.inner);

  final FakeCoreClient inner;

  /// Which commands have their answer held. Nothing, by default.
  bool Function(Command command) withholding = _nothing;
  final _gates = <Completer<void>>[];

  /// How many answers are held.
  int get holding => _gates.length;

  /// Lets every held answer through and holds nothing more.
  void release() {
    withholding = _nothing;
    for (final gate in _gates) {
      gate.complete();
    }
    _gates.clear();
  }

  /// Lets the oldest held answer through, as the core answers in the
  /// order it was asked.
  void releaseOldest() => _gates.removeAt(0).complete();

  @override
  Stream<CoreEvent> get events => inner.events;

  @override
  Sent send(Command command) {
    final sent = inner.send(command);
    if (!withholding(command)) {
      return sent;
    }
    final gate = Completer<void>();
    _gates.add(gate);
    return Sent(sent.commandId, gate.future.then((_) => sent.reply));
  }

  static bool _nothing(Command command) => false;
}
