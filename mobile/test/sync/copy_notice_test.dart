import 'dart:async';

import 'package:checks/checks.dart';
import 'package:flutter/material.dart' hide Card;
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/core/core_bindings.dart' hide Card;
import 'package:keepclone/core/core_client.dart';
import 'package:keepclone/core/core_sync.dart';
import 'package:keepclone/sync/copy_review_screen.dart';
import 'package:keepclone/sync/copy_words.dart';
import 'package:keepclone/sync/sync_presence.dart';
import 'package:keepclone/sync/sync_running.dart';
import 'package:keepclone/sync/widgets/sync_banners.dart';

import '../support/fake_core_client.dart';
import 'status_fixture.dart';

/// What a refusal carries, so a screen that rendered one would show it.
const _poison = 'correct-horse-battery-staple';

const _notice = Notice(
  noteId: 'note-1',
  copyId: 'copy-1',
  cause: NoticeCause.horizon,
);

/// The same copy, kept because the note was deleted for good on another
/// device while this one owed an edit of it.
const _deletedElsewhere = Notice(
  noteId: 'note-1',
  copyId: 'copy-1',
  cause: NoticeCause.deletedElsewhere,
);

void main() {
  group('the banner over the list', () {
    testWidgets('a notice already unacknowledged at mount raises it', (
      tester,
    ) async {
      final world = _World(notices: const [_notice]);

      await world.pumpList(tester);

      expect(
        find.text(copyNoticeSentence(NoticeCause.horizon)),
        findsOneWidget,
      );
    });

    testWidgets('a NoticeRaised on the stream raises it without a reload', (
      tester,
    ) async {
      final world = _World();
      await world.pumpList(tester);
      expect(find.text(copyNoticeSentence(NoticeCause.horizon)), findsNothing);

      world.notices = const [_notice];
      await world.presence.readNotices();
      await tester.pump();

      expect(
        find.text(copyNoticeSentence(NoticeCause.horizon)),
        findsOneWidget,
      );
    });

    testWidgets('Not now hides it for this run and tells the core '
        'nothing', (tester) async {
      final world = _World(notices: const [_notice]);
      await world.pumpList(tester);

      await tester.tap(find.text(notNowLabel));
      await tester.pump();

      expect(find.text(copyNoticeSentence(NoticeCause.horizon)), findsNothing);
      check(
        world.core.commands.whereType<Command_AcknowledgeNotice>(),
        because: 'acknowledging destroys the only record of the copy',
      ).isEmpty();
      check(world.core.commands.whereType<Command_Trash>()).isEmpty();
    });

    testWidgets('Review opens the copy beside the note', (tester) async {
      final world = _World(
        notices: const [_notice],
        notes: {'copy-1': aNote(), 'note-1': aNote()},
      );
      await world.pumpList(tester);

      await tester.tap(find.text(reviewLabel));
      await tester.pumpAndSettle();

      expect(find.byType(CopyReviewScreen), findsOneWidget);
      expect(find.text(copyHeading), findsOneWidget);
      expect(find.text(accountHeading), findsOneWidget);
    });
  });

  group('what happened, said by cause', () {
    testWidgets('a copy of a note deleted elsewhere says so over the list, '
        'and not that the device was away', (tester) async {
      final world = _World(notices: const [_deletedElsewhere]);

      await world.pumpList(tester);

      expect(
        find.text(copyNoticeSentence(NoticeCause.deletedElsewhere)),
        findsOneWidget,
      );
      expect(find.text(copyNoticeSentence(NoticeCause.horizon)), findsNothing);
    });

    testWidgets('its review says the note was deleted and shows the copy '
        'alone', (tester) async {
      final world = _World(
        notices: const [_deletedElsewhere],
        notes: {'copy-1': aNote(body: 'only mine')},
      );

      await world.pumpReview(tester, notice: _deletedElsewhere);

      expect(
        find.text(copyReviewLead(NoticeCause.deletedElsewhere)),
        findsOneWidget,
      );
      expect(
        find.text(copySubheading(NoticeCause.deletedElsewhere)),
        findsOneWidget,
      );
      expect(find.text(copyReviewLead(NoticeCause.horizon)), findsNothing);
      expect(find.text(copyAloneExplanation), findsOneWidget);
      expect(find.text('only mine'), findsOneWidget);
      expect(find.text(keepBothLabel), findsOneWidget);
    });

    testWidgets('a horizon copy keeps its own words', (tester) async {
      final world = _World(
        notices: const [_notice],
        notes: {'copy-1': aNote(), 'note-1': aNote()},
      );

      await world.pumpReview(tester);

      expect(find.text(copyReviewLead(NoticeCause.horizon)), findsOneWidget);
      expect(find.text(copySubheading(NoticeCause.horizon)), findsOneWidget);
      expect(
        find.text(copyReviewLead(NoticeCause.deletedElsewhere)),
        findsNothing,
      );
    });
  });

  group('the review', () {
    testWidgets('it shows both sides, read from the core itself', (
      tester,
    ) async {
      final world = _World(
        notes: {
          'copy-1': aNote(title: 'Shopping', body: 'milk and eggs'),
          'note-1': aNote(title: 'Shopping', body: 'milk'),
        },
      );

      await world.pumpReview(tester);

      expect(find.text('milk and eggs'), findsOneWidget);
      expect(find.text('milk'), findsOneWidget);
      check(
        world.core.commands,
      ).contains(const Command.openNote(noteId: 'copy-1'));
      check(
        world.core.commands,
      ).contains(const Command.openNote(noteId: 'note-1'));
    });

    testWidgets('Keep both acknowledges the notice and leaves', (tester) async {
      final world = _World(
        notices: const [_notice],
        notes: {'copy-1': aNote(), 'note-1': aNote()},
      );
      await world.pumpReview(tester);

      await tester.tap(find.text(keepBothLabel));
      await tester.pumpAndSettle();

      check(
        world.core.commands,
      ).contains(const Command.acknowledgeNotice(copyId: 'copy-1'));
      check(world.core.commands.whereType<Command_Trash>()).isEmpty();
      expect(find.byType(CopyReviewScreen), findsNothing);
    });

    testWidgets('Delete the copy trashes it and then acknowledges, in that '
        'order', (tester) async {
      final world = _World(
        notices: const [_notice],
        notes: {'copy-1': aNote(), 'note-1': aNote()},
      );
      await world.pumpReview(tester);

      await tester.tap(find.text(deleteTheCopyLabel));
      await tester.pumpAndSettle();

      final trashed = world.core.commands.indexOf(
        const Command.trash(noteId: 'copy-1'),
      );
      final acknowledged = world.core.commands.indexOf(
        const Command.acknowledgeNotice(copyId: 'copy-1'),
      );
      check(trashed).isGreaterOrEqual(0);
      check(trashed).isLessThan(acknowledged);
      check(
        world.core.commands,
        because: "ADR-0013's window is the undo",
      ).not((it) => it.contains(const Command.deleteForever(noteId: 'copy-1')));
    });

    testWidgets('a note that is no longer there leaves the copy and one '
        'way out', (tester) async {
      final world = _World(notes: {'copy-1': aNote(body: 'only mine')});

      await world.pumpReview(tester);

      expect(find.text('only mine'), findsOneWidget);
      expect(find.text(copyAloneExplanation), findsOneWidget);
      expect(find.text(keepBothLabel), findsOneWidget);
      expect(find.text(deleteTheCopyLabel), findsNothing);
    });

    testWidgets('where the copy stands alone, Keep both promises no second '
        'note', (tester) async {
      final world = _World(notes: {'copy-1': aNote(body: 'only mine')});

      await world.pumpReview(tester);

      expect(find.text(keepTheCopyExplanation), findsOneWidget);
      expect(find.text(keepBothExplanation), findsNothing);
    });

    testWidgets('a note in the trash leaves the copy and Keep both only, '
        'and says the note is in the trash', (tester) async {
      final world = _World(
        notes: {
          'copy-1': aNote(body: 'only mine'),
          'note-1': aNote(body: 'theirs', trashedAt: 1700000000),
        },
      );

      await world.pumpReview(tester);

      expect(find.text('only mine'), findsOneWidget);
      expect(find.text('theirs'), findsNothing);
      expect(find.text(copyOfTrashedNoteExplanation), findsOneWidget);
      expect(
        find.text(copyAloneExplanation),
        reason: 'the note is one tap away, in the trash',
        findsNothing,
      );
      expect(find.text(keepBothLabel), findsOneWidget);
      expect(find.text(keepTheCopyExplanation), findsOneWidget);
      expect(find.text(deleteTheCopyLabel), findsNothing);
    });

    testWidgets('a live note beside a live copy offers the comparison and '
        'both outcomes', (tester) async {
      final world = _World(
        notes: {
          'copy-1': aNote(body: 'mine'),
          'note-1': aNote(body: 'theirs'),
        },
      );

      await world.pumpReview(tester);

      expect(find.text('mine'), findsOneWidget);
      expect(find.text('theirs'), findsOneWidget);
      expect(find.text(keepBothExplanation), findsOneWidget);
      expect(find.text(deleteTheCopyLabel), findsOneWidget);
      expect(find.text(copyOfTrashedNoteExplanation), findsNothing);
      expect(find.text(copyAloneExplanation), findsNothing);
    });

    testWidgets('a copy in the trash leaves the notice and the way to stop '
        'it coming back', (tester) async {
      final world = _World(
        notes: {
          'copy-1': aNote(body: 'mine', trashedAt: 1700000000),
          'note-1': aNote(body: 'theirs'),
        },
      );

      await world.pumpReview(tester);

      expect(find.text(copyIsGoneExplanation), findsOneWidget);
      expect(find.text(dismissTheNoticeLabel), findsOneWidget);
      expect(find.text('mine'), findsNothing);
      expect(find.text(deleteTheCopyLabel), findsNothing);
    });

    testWidgets('a note trashed on another device while the review is open '
        'takes Delete the copy away', (tester) async {
      final world = _World(notes: {'copy-1': aNote(), 'note-1': aNote()});
      await world.pumpReview(tester);
      expect(find.text(deleteTheCopyLabel), findsOneWidget);

      await world.changeElsewhere(
        tester,
        'note-1',
        aNote(trashedAt: 1700000000),
      );

      expect(find.text(deleteTheCopyLabel), findsNothing);
      expect(find.text(copyOfTrashedNoteExplanation), findsOneWidget);
    });

    testWidgets('a copy trashed on another device while the review is open '
        'leaves the notice alone', (tester) async {
      final world = _World(notes: {'copy-1': aNote(), 'note-1': aNote()});
      await world.pumpReview(tester);

      await world.changeElsewhere(
        tester,
        'copy-1',
        aNote(trashedAt: 1700000000),
      );

      expect(find.text(copyIsGoneExplanation), findsOneWidget);
      expect(find.text(deleteTheCopyLabel), findsNothing);
    });

    testWidgets('a note trashed and restored elsewhere ends on the restored '
        'note, whichever read answers last', (tester) async {
      final world = _World(notes: {'copy-1': aNote(), 'note-1': aNote()});
      await world.pumpReview(tester);
      world.replies.holdNext(const Command.note(noteId: 'note-1'));

      await world.changeElsewhere(
        tester,
        'note-1',
        aNote(trashedAt: 1700000000),
      );
      await world.changeElsewhere(tester, 'note-1', aNote());
      await world.replies.release(tester);

      expect(find.text(deleteTheCopyLabel), findsOneWidget);
      expect(find.text(copyOfTrashedNoteExplanation), findsNothing);
    });

    testWidgets('a remote change after the review is closed opens neither '
        'note again', (tester) async {
      final world = _World(
        notices: const [_notice],
        notes: {'copy-1': aNote(), 'note-1': aNote()},
      );
      await world.pumpReview(tester);
      await tester.tap(find.text(keepBothLabel));
      await tester.pumpAndSettle();
      final opensBefore = world.opens;

      await world.changeElsewhere(tester, 'note-1', aNote());

      check(
        world.opens,
        because: 'a session opened here is one nothing closes',
      ).equals(opensBefore);
    });

    testWidgets('a read still under way when the review is closed opens '
        'nothing after it', (tester) async {
      final world = _World(
        notices: const [_notice],
        notes: {'copy-1': aNote(), 'note-1': aNote()},
      );
      await world.pumpReview(tester);
      world.replies.holdNext(const Command.note(noteId: 'copy-1'));
      await world.changeElsewhere(tester, 'note-1', aNote());
      await tester.tap(find.text(keepBothLabel));
      await tester.pumpAndSettle();
      final opensBefore = world.opens;

      await world.replies.release(tester);

      check(
        world.opens,
        because: 'a session opened here is one nothing closes',
      ).equals(opensBefore);
    });

    testWidgets('a note still opening when the review is closed is closed '
        'once it opens', (tester) async {
      final world = _World(
        notices: const [_notice],
        notes: {'copy-1': aNote(), 'note-1': aNote()},
      );
      await world.pumpReview(tester);
      world.replies.holdNext(const Command.openNote(noteId: 'copy-1'));
      await world.changeElsewhere(tester, 'note-1', aNote());
      await tester.tap(find.text(keepBothLabel));
      await tester.pumpAndSettle();

      await world.replies.release(tester);

      check(
        world.core.commands,
      ).last.equals(const Command.closeNote(noteId: 'copy-1'));
      check(world.opens, because: 'nothing reads on after it').equals(3);
    });

    testWidgets('a note the core will not answer for is not read as a note '
        'that is gone', (tester) async {
      final world = _World(
        notices: const [_notice],
        notes: {'copy-1': aNote(body: 'only mine')},
        unreadable: const {'note-1'},
      );

      await world.pumpReview(tester);

      expect(find.text(couldNotReadTheNote), findsOneWidget);
      expect(
        find.text(couldNotReadTheCopy),
        reason: 'the copy is the read that worked',
        findsNothing,
      );
      expect(
        find.text(copyAloneExplanation),
        reason: 'nobody said the note is gone',
        findsNothing,
      );
      expect(
        find.text(keepBothLabel),
        reason: 'an acknowledgement cannot be taken back',
        findsNothing,
      );
      for (final text in tester.widgetList<Text>(find.byType(Text))) {
        check(text.data ?? '').not((it) => it.contains(_poison));
      }
    });

    testWidgets('a copy the core will not answer for is said of the copy, '
        'not of the note', (tester) async {
      final world = _World(
        notices: const [_notice],
        notes: {'note-1': aNote()},
        unreadable: const {'copy-1'},
      );

      await world.pumpReview(tester);

      expect(find.text(couldNotReadTheCopy), findsOneWidget);
      expect(
        find.text(copyIsGoneExplanation),
        reason: 'nobody said the copy is gone',
        findsNothing,
      );
    });

    testWidgets('a copy that is gone leaves the notice, and the way to stop '
        'it coming back', (tester) async {
      final world = _World(
        notices: const [_notice],
        notes: {'note-1': aNote()},
      );

      await world.pumpReview(tester);
      expect(find.text(copyIsGoneExplanation), findsOneWidget);

      await tester.tap(find.text(dismissTheNoticeLabel));
      await tester.pumpAndSettle();

      check(
        world.core.commands,
        because: 'a notice nothing acknowledges is raised at every launch',
      ).contains(const Command.acknowledgeNotice(copyId: 'copy-1'));
      check(world.core.commands.whereType<Command_Trash>()).isEmpty();
    });

    testWidgets('both sessions are closed when the screen is popped', (
      tester,
    ) async {
      final world = _World(
        notices: const [_notice],
        notes: {'copy-1': aNote(), 'note-1': aNote()},
      );
      await world.pumpReview(tester);

      await tester.tap(find.text(keepBothLabel));
      await tester.pumpAndSettle();

      check(
        world.core.commands,
      ).contains(const Command.closeNote(noteId: 'copy-1'));
      check(
        world.core.commands,
      ).contains(const Command.closeNote(noteId: 'note-1'));
    });

    testWidgets('a refused acknowledgement is said, and the screen stays', (
      tester,
    ) async {
      final world = _World(
        notices: const [_notice],
        notes: {'copy-1': aNote(), 'note-1': aNote()},
        refusingAcknowledge: true,
      );
      await world.pumpReview(tester);

      await tester.tap(find.text(keepBothLabel));
      await tester.pumpAndSettle();

      expect(
        find.text('This copy has already been dealt with.'),
        findsOneWidget,
      );
      expect(find.byType(CopyReviewScreen), findsOneWidget);
    });
  });
}

final class _World {
  _World({
    this.notices = const [],
    Map<String, Note> notes = const {},
    this.refusingAcknowledge = false,
    this.unreadable = const {},
  }) : notes = {...notes};

  List<Notice> notices;

  /// What the core answers for each note; a test changes an entry to
  /// stand for another device's edit.
  final Map<String, Note> notes;
  final bool refusingAcknowledge;

  /// The notes the core will not answer for at all — not "no such
  /// note", which is a different fact and a different screen.
  final Set<String> unreadable;
  final _open = <String>{};

  late final FakeCoreClient core = FakeCoreClient(
    answering: (command) => switch (command) {
      Command_Status() => Reply.status(status: aStatus(lastSyncedAt: 1)),
      Command_Notices() => Reply.notices(notices: notices),
      Command_Schedule() => const Reply.schedule(schedule: Schedule()),
      Command_OpenNote(:final noteId) => _open_(noteId),
      Command_Note(:final noteId) => _read(noteId),
      Command_AcknowledgeNotice() when refusingAcknowledge =>
        const Reply.refused(failure: Failure.noSuchNotice(copyId: 'copy-1')),
      Command_AcknowledgeNotice(:final copyId) => _acknowledge(copyId),
      _ => const Reply.done(),
    },
  );

  /// What the screen talks to: [core], with one reply that can be held.
  late final _HeldReply replies = _HeldReply(core);

  late final SyncPresence presence = SyncPresence(
    core: replies,
    passNow: core.syncPass,
  );

  Reply _open_(String noteId) {
    if (unreadable.contains(noteId)) {
      return const Reply.refused(failure: Failure.internal(message: _poison));
    }
    if (!notes.containsKey(noteId)) {
      return Reply.refused(failure: Failure.noSuchNote(noteId: noteId));
    }
    _open.add(noteId);
    return const Reply.done();
  }

  Reply _read(String noteId) {
    final note = notes[noteId];
    if (note == null || !_open.contains(noteId)) {
      return Reply.refused(failure: Failure.noteNotOpen(noteId: noteId));
    }
    return Reply.noteRead(note: note);
  }

  /// Another device changed [noteId], as a pass that pulled it says.
  Future<void> changeElsewhere(
    WidgetTester tester,
    String noteId,
    Note note,
  ) async {
    notes[noteId] = note;
    core.raise(
      CoreEvent.noteChanged(noteId: noteId, origin: const Origin.remote()),
    );
    await tester.pumpAndSettle();
  }

  int get opens => core.commands.whereType<Command_OpenNote>().length;

  Reply _acknowledge(String copyId) {
    notices = [
      for (final notice in notices)
        if (notice.copyId != copyId) notice,
    ];
    return const Reply.done();
  }

  Future<void> _start(WidgetTester tester) async {
    addTearDown(core.close);
    addTearDown(presence.dispose);
    await presence.readStatus();
    await presence.readNotices();
  }

  /// The banner where the list hosts it.
  Future<void> pumpList(WidgetTester tester) async {
    await _start(tester);
    await tester.pumpWidget(
      MaterialApp(
        home: SyncPresenceScope(
          notifier: presence,
          child: const Scaffold(
            body: CustomScrollView(slivers: [SyncBanners()]),
          ),
        ),
      ),
    );
    await tester.pump();
  }

  /// The review screen on its own, as the banner pushes it.
  Future<void> pumpReview(
    WidgetTester tester, {
    Notice notice = _notice,
  }) async {
    await _start(tester);
    await tester.pumpWidget(
      MaterialApp(
        home: CopyReviewScreen(presence: presence, notice: notice),
      ),
    );
    await tester.pumpAndSettle();
  }
}

/// [FakeCoreClient] with one reply held back until [release].
///
/// The fake answers every command at once, so a read of the review never
/// straddles anything there. Holding one is what lets a later read finish
/// first, or the screen close mid-read, as either can over the bridge
/// while the core is busy with a pass.
final class _HeldReply implements CoreClient {
  _HeldReply(this._core);

  final FakeCoreClient _core;
  Command? _held;
  final _released = Completer<void>();

  /// The next [command] is answered as the core stands now, and the
  /// answer delivered only at [release].
  void holdNext(Command command) => _held = command;

  Future<void> release(WidgetTester tester) async {
    _released.complete();
    await tester.pumpAndSettle();
  }

  @override
  Stream<CoreEvent> get events => _core.events;

  @override
  Sent send(Command command) {
    final sent = _core.send(command);
    if (command != _held) return sent;
    _held = null;
    return Sent(sent.commandId, _released.future.then((_) => sent.reply));
  }
}
