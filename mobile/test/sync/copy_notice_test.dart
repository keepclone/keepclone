import 'dart:async';

import 'package:checks/checks.dart';
import 'package:flutter/material.dart' hide Card;
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/core/core_bindings.dart' hide Card;
import 'package:keepclone/core/core_client.dart';
import 'package:keepclone/core/core_editor.dart';
import 'package:keepclone/core/core_sync.dart';
import 'package:keepclone/shared/shared_words.dart';
import 'package:keepclone/sync/copy_review_screen.dart';
import 'package:keepclone/sync/copy_words.dart';
import 'package:keepclone/sync/sync_presence.dart';
import 'package:keepclone/sync/sync_running.dart';
import 'package:keepclone/sync/sync_words.dart';
import 'package:keepclone/sync/widgets/run_covered.dart';
import 'package:keepclone/sync/widgets/sync_banners.dart';

import '../support/fake_core_client.dart';
import '../support/withholding_core.dart';
import 'covering_run.dart';
import 'status_fixture.dart';

/// What a refusal carries, so a screen that rendered one would show it.
const _poison = 'correct-horse-battery-staple';

/// What the bridge fails a command with once the core is gone.
const _stopped = CoreUnavailable(
  kind: CoreUnavailableKind.stopped,
  message: 'the core is gone',
);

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

    testWidgets('the host\'s run lasts for as long as the review is up', (
      tester,
    ) async {
      final run = CoveringRun();
      final world = _World(
        notices: const [_notice],
        notes: {'copy-1': aNote(), 'note-1': aNote()},
      );
      await world.pumpList(tester, run: run.call);

      await tester.tap(find.text(reviewLabel));
      await tester.pumpAndSettle();

      expect(find.byType(CopyReviewScreen), findsOneWidget);
      check(run.runs).equals(1);
      check(run.covering).isTrue();

      await tester.pageBack();
      await tester.pumpAndSettle();

      check(run.covering).isFalse();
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
      expect(find.text(acknowledgeCopyAloneLabel), findsOneWidget);
      expect(
        find.text(keepBothLabel),
        reason: 'there is one note, so there is no "both" to keep',
        findsNothing,
      );
      expect(
        find.text(keepTheCopyLabel),
        reason: 'the note it would be written onto is gone',
        findsNothing,
      );
    });

    testWidgets('its one button ends the notice and nothing else, and '
        'leaves without a word', (tester) async {
      final world = _World(
        notices: const [_deletedElsewhere],
        notes: {'copy-1': aNote(body: 'only mine')},
      );
      await world.pumpList(tester);
      await tester.tap(find.text(reviewLabel));
      await tester.pumpAndSettle();

      await world.choose(tester, acknowledgeCopyAloneLabel);

      check(
        world.core.commands,
      ).contains(const Command.acknowledgeNotice(copyId: 'copy-1'));
      world.checkNothingElseWritten();
      expect(find.byType(CopyReviewScreen), findsNothing);
      expect(find.byType(SnackBar), findsNothing);
      expect(
        find.text(copyNoticeSentence(NoticeCause.deletedElsewhere)),
        findsNothing,
      );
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

    for (final notice in const [_notice, _deletedElsewhere]) {
      testWidgets('beside two notes, the ${notice.cause.name} lead is '
          'followed by the choice', (tester) async {
        final world = _World(
          notices: [notice],
          notes: {'copy-1': aNote(), 'note-1': aNote()},
        );

        await world.pumpReview(tester, notice: notice);

        final said = _textsInOrder(tester);
        final lead = said.indexOf(copyReviewLead(notice.cause));
        check(lead).isGreaterOrEqual(0);
        check(said.indexOf(copyReviewChoice)).equals(lead + 1);
      });
    }

    testWidgets('beside a note that is gone, the lead names no keep-one', (
      tester,
    ) async {
      final world = _World(notes: {'copy-1': aNote(body: 'only mine')});

      await world.pumpReview(tester);

      expect(find.text(copyAloneExplanation), findsOneWidget);
      expect(find.text(copyReviewChoice), findsNothing);
    });

    testWidgets('beside a note in the trash, the lead names no keep-one', (
      tester,
    ) async {
      final world = _World(
        notes: {
          'copy-1': aNote(body: 'only mine'),
          'note-1': aNote(body: 'theirs', trashedAt: 1700000000),
        },
      );

      await world.pumpReview(tester);

      expect(find.text(copyOfTrashedNoteExplanation), findsOneWidget);
      expect(find.text(copyReviewChoice), findsNothing);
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

      await world.choose(tester, keepBothLabel);

      check(
        world.core.commands,
      ).contains(const Command.acknowledgeNotice(copyId: 'copy-1'));
      check(world.core.commands.whereType<Command_Trash>()).isEmpty();
      expect(find.byType(CopyReviewScreen), findsNothing);
    });

    testWidgets('Keep the note sends the one command that writes, for the '
        'copy, and leaves', (tester) async {
      final world = _World(
        notices: const [_notice],
        notes: {'copy-1': aNote(), 'note-1': aNote()},
      );
      await world.pumpReview(tester);

      await world.choose(tester, keepTheNoteLabel);

      check(
        world.core.commands.whereType<Command_KeepNote>(),
      ).deepEquals([const Command.keepNote(copyId: 'copy-1')]);
      check(
        world.core.commands.whereType<Command_Trash>(),
        because: 'the core trashes the copy, in the write that checks',
      ).isEmpty();
      check(
        world.core.commands.whereType<Command_AcknowledgeNotice>(),
      ).isEmpty();
      check(
        world.core.commands,
        because: "ADR-0013's window is the undo",
      ).not((it) => it.contains(const Command.deleteForever(noteId: 'copy-1')));
      expect(find.byType(CopyReviewScreen), findsNothing);
    });

    testWidgets('a note that is no longer there leaves the copy and one '
        'way out', (tester) async {
      final world = _World(notes: {'copy-1': aNote(body: 'only mine')});

      await world.pumpReview(tester);

      expect(find.text('only mine'), findsOneWidget);
      expect(find.text(copyAloneExplanation), findsOneWidget);
      expect(find.text(acknowledgeCopyAloneLabel), findsOneWidget);
      expect(find.text(keepBothLabel), findsNothing);
      expect(find.text(keepTheNoteLabel), findsNothing);
      expect(find.text(keepTheCopyLabel), findsNothing);
    });

    testWidgets('where the copy stands alone, its one button promises no '
        'second note', (tester) async {
      final world = _World(notes: {'copy-1': aNote(body: 'only mine')});

      await world.pumpReview(tester);

      expect(find.text(acknowledgeCopyAloneExplanation), findsOneWidget);
      expect(find.text(keepBothExplanation), findsNothing);
    });

    testWidgets('a note in the trash leaves the copy, Got it and the '
        'restore, and says the note is in the trash', (tester) async {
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
      expect(find.text(acknowledgeCopyAloneLabel), findsOneWidget);
      expect(find.text(acknowledgeCopyAloneExplanation), findsOneWidget);
      expect(find.text(restoreTheNoteLabel), findsOneWidget);
      expect(find.text(restoreTheNoteExplanation), findsOneWidget);
      expect(
        find.text(keepBothLabel),
        reason: 'one note is on screen, whatever the trash holds',
        findsNothing,
      );
      expect(find.text(keepTheNoteLabel), findsNothing);
      expect(
        find.text(keepTheCopyLabel),
        reason: 'writing onto a note in the trash leaves it there',
        findsNothing,
      );
    });

    testWidgets('beside a note in the trash, Got it ends the notice and '
        'leaves the note where it is', (tester) async {
      final world = _World(
        notices: const [_notice],
        notes: {
          'copy-1': aNote(body: 'only mine'),
          'note-1': aNote(body: 'theirs', trashedAt: 1700000000),
        },
      );
      await world.pumpReview(tester);

      await world.choose(tester, acknowledgeCopyAloneLabel);

      check(
        world.core.commands,
      ).contains(const Command.acknowledgeNotice(copyId: 'copy-1'));
      world.checkNothingElseWritten();
      expect(find.byType(CopyReviewScreen), findsNothing);
      expect(find.byType(SnackBar), findsNothing);
    });

    testWidgets('Restore the note sends Restore for the note, and the '
        'review stays to show both notes and the three outcomes', (
      tester,
    ) async {
      final world = _World(
        notices: const [_notice],
        notes: {
          'copy-1': aNote(body: 'only mine'),
          'note-1': aNote(body: 'theirs', trashedAt: 1700000000),
        },
      );
      await world.pumpReview(tester);

      await world.choose(tester, restoreTheNoteLabel);

      check(
        world.core.commands,
      ).contains(const Command.restore(noteId: 'note-1'));
      check(
        world.core.commands.whereType<Command_AcknowledgeNotice>(),
        because: 'the notice stands until one of the three is chosen',
      ).isEmpty();
      expect(find.byType(CopyReviewScreen), findsOneWidget);
      expect(find.text('only mine'), findsOneWidget);
      expect(find.text('theirs'), findsOneWidget);
      expect(find.text(keepBothLabel), findsOneWidget);
      expect(find.text(keepTheCopyLabel), findsOneWidget);
      expect(find.text(keepTheNoteLabel), findsOneWidget);
      expect(find.text(copyReviewChoice), findsOneWidget);
      expect(find.text(copyOfTrashedNoteExplanation), findsNothing);
      expect(
        find.text(restoreTheNoteLabel, skipOffstage: false),
        reason: 'below the screen counts too',
        findsNothing,
      );
      expect(find.text(acknowledgeCopyAloneLabel), findsNothing);
      expect(
        find.byType(SnackBar),
        reason: 'the comparison it draws is the answer',
        findsNothing,
      );
    });

    testWidgets('Restore the note is drawn under Got it', (tester) async {
      final world = _World(
        notes: {'copy-1': aNote(), 'note-1': aNote(trashedAt: 1700000000)},
      );

      await world.pumpReview(tester);

      final gotIt = tester.getTopLeft(find.text(acknowledgeCopyAloneLabel));
      final restore = tester.getTopLeft(find.text(restoreTheNoteLabel));
      check(gotIt.dy).isLessThan(restore.dy);
    });

    testWidgets('a note purged before Restore the note lands leaves the '
        'copy alone, with nothing said over it', (tester) async {
      final world = _World(
        notices: const [_notice],
        notes: {
          'copy-1': aNote(body: 'only mine'),
          'note-1': aNote(trashedAt: 1700000000),
        },
      );
      await world.pumpReview(tester);
      world.notes.remove('note-1');

      await world.choose(tester, restoreTheNoteLabel);

      check(
        world.core.commands,
      ).contains(const Command.restore(noteId: 'note-1'));
      expect(find.byType(CopyReviewScreen), findsOneWidget);
      expect(find.text(copyAloneExplanation), findsOneWidget);
      expect(find.text(acknowledgeCopyAloneLabel), findsOneWidget);
      expect(
        find.text(restoreTheNoteLabel, skipOffstage: false),
        reason: 'below the screen counts too',
        findsNothing,
      );
      expect(find.text(keepBothLabel), findsNothing);
      expect(find.byType(SnackBar), findsNothing);
    });

    testWidgets('any other refusal of Restore the note is said, and the '
        'screen stays', (tester) async {
      final world = _World(
        notices: const [_notice],
        notes: {'copy-1': aNote(), 'note-1': aNote(trashedAt: 1700000000)},
        refusingRestore: const Failure.signedOut(),
      );
      await world.pumpReview(tester);

      await world.choose(tester, restoreTheNoteLabel);

      expect(
        find.text(refusalSentenceFor(const Failure.signedOut())),
        findsOneWidget,
      );
      expect(find.byType(CopyReviewScreen), findsOneWidget);
      expect(find.text(copyOfTrashedNoteExplanation), findsOneWidget);
      check(
        tester
            .widget<OutlinedButton>(
              find.widgetWithText(OutlinedButton, restoreTheNoteLabel),
            )
            .enabled,
        because: 'it can be pressed again',
      ).isTrue();
    });

    testWidgets('a refused Restore the note after back is said on the page '
        'beneath', (tester) async {
      final world = _World(
        notices: const [_notice],
        notes: {'copy-1': aNote(), 'note-1': aNote(trashedAt: 1700000000)},
        refusingRestore: const Failure.signedOut(),
      );
      await world.pumpReview(tester);
      world.replies.holdNext(const Command.restore(noteId: 'note-1'));
      await world.choose(tester, restoreTheNoteLabel);

      tester.state<NavigatorState>(find.byType(Navigator)).pop();
      await tester.pumpAndSettle();
      await world.replies.release(tester);

      expect(find.byType(CopyReviewScreen), findsNothing);
      expect(
        find.text(refusalSentenceFor(const Failure.signedOut())),
        findsOneWidget,
      );
    });

    testWidgets('beside a note that is gone, nothing offers to restore it', (
      tester,
    ) async {
      final world = _World(notes: {'copy-1': aNote(body: 'only mine')});

      await world.pumpReview(tester);

      expect(find.text(acknowledgeCopyAloneLabel), findsOneWidget);
      expect(
        find.text(restoreTheNoteLabel, skipOffstage: false),
        reason: 'below the screen counts too',
        findsNothing,
      );
    });

    testWidgets('a live note beside a live copy offers the comparison and '
        'all three outcomes', (tester) async {
      final world = _World(
        notes: {
          'copy-1': aNote(body: 'mine'),
          'note-1': aNote(body: 'theirs'),
        },
      );

      await world.pumpReview(tester);

      expect(find.text('mine'), findsOneWidget);
      expect(find.text('theirs'), findsOneWidget);
      expect(find.text(keepBothLabel), findsOneWidget);
      expect(find.text(keepBothExplanation), findsOneWidget);
      expect(find.text(acknowledgeCopyAloneLabel), findsNothing);
      expect(find.text(keepTheCopyLabel), findsOneWidget);
      expect(find.text(keepTheCopyExplanation), findsOneWidget);
      expect(find.text(keepTheNoteLabel), findsOneWidget);
      expect(find.text(keepTheNoteExplanation), findsOneWidget);
      expect(find.text(copyOfTrashedNoteExplanation), findsNothing);
      expect(find.text(copyAloneExplanation), findsNothing);
      expect(
        find.text(restoreTheNoteLabel, skipOffstage: false),
        reason: 'below the screen counts too',
        findsNothing,
      );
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
      expect(find.text(keepTheNoteLabel), findsNothing);
    });

    testWidgets('a note trashed on another device while the review is open '
        'takes both keep-ones away', (tester) async {
      final world = _World(notes: {'copy-1': aNote(), 'note-1': aNote()});
      await world.pumpReview(tester);
      expect(find.text(keepTheNoteLabel), findsOneWidget);

      await world.changeElsewhere(
        tester,
        'note-1',
        aNote(trashedAt: 1700000000),
      );

      expect(find.text(keepTheNoteLabel), findsNothing);
      expect(find.text(keepTheCopyLabel), findsNothing);
      expect(find.text(keepBothLabel), findsNothing);
      expect(find.text(acknowledgeCopyAloneLabel), findsOneWidget);
      expect(find.text(copyOfTrashedNoteExplanation), findsOneWidget);
    });

    testWidgets('a note deleted for good on another device while the review '
        'is open leaves the copy and its one button', (tester) async {
      final world = _World(notes: {'copy-1': aNote(), 'note-1': aNote()});
      await world.pumpReview(tester);
      expect(find.text(keepBothLabel), findsOneWidget);

      world.notes.remove('note-1');
      await world.changeElsewhere(tester, 'copy-1', aNote());

      expect(find.text(copyAloneExplanation), findsOneWidget);
      expect(find.text(acknowledgeCopyAloneLabel), findsOneWidget);
      expect(find.text(keepBothLabel), findsNothing);
      expect(find.text(keepTheNoteLabel), findsNothing);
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
      expect(find.text(keepTheNoteLabel), findsNothing);
    });

    testWidgets('a note trashed and restored elsewhere ends on the restored '
        'note while the first read is still out', (tester) async {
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

      expect(find.text(keepTheNoteLabel), findsOneWidget);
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
      // Back, not Keep both: the review leaves on Keep both only once its
      // acknowledgement answers, which in send order is after the held
      // read, so the read would no longer be under way.
      await tester.pageBack();
      await tester.pumpAndSettle();
      final opensBefore = world.opens;

      await world.replies.release(tester);

      check(
        world.opens,
        because: 'a session opened here is one nothing closes',
      ).equals(opensBefore);
    });

    testWidgets('a note still opening when the review is closed is closed '
        'as the review goes, and nothing is sent once it opens', (
      tester,
    ) async {
      final world = _World(
        notices: const [_notice],
        notes: {'copy-1': aNote(), 'note-1': aNote()},
      );
      world.replies.holdNext(const Command.openNote(noteId: 'copy-1'));
      await world.pumpReviewStillReading(tester);
      await tester.pageBack();
      await tester.pumpAndSettle();
      final commands = world.core.commands;
      final sentBeforeTheAnswer = commands.length;

      await world.replies.release(tester);

      check(
        commands.indexOf(const Command.closeNote(noteId: 'copy-1')),
        because: 'a close sent after its open runs after it',
      ).isGreaterThan(
        commands.indexOf(const Command.openNote(noteId: 'copy-1')),
      );
      check(
        commands.length,
        because: 'a close sent later would end another screen\'s session',
      ).equals(sentBeforeTheAnswer);
      check(await world.readsCopy()).equals(
        const Reply.refused(failure: Failure.noteNotOpen(noteId: 'copy-1')),
      );
    });

    testWidgets('a note the review was still opening as it went stays open '
        'for the screen that opened it next', (tester) async {
      final world = _World(
        notices: const [_notice],
        notes: {'copy-1': aNote(), 'note-1': aNote()},
      );
      await world.pumpReview(tester);
      world.replies.holdNext(const Command.openNote(noteId: 'copy-1'));
      await world.changeElsewhere(tester, 'note-1', aNote());
      // Back, for the reason the test above it gives.
      await tester.pageBack();
      await tester.pumpAndSettle();

      // The editor's open, through the same client, so in send order.
      unawaited(world.replies.openNote('copy-1'));
      final editorOpenedAt = world.core.commands.length;
      await world.replies.release(tester);

      check(
        await world.readsCopy(),
        because: 'the editor\'s session, its undo and carets, is still held',
      ).isA<Reply_NoteRead>();
      check(
        world.core.commands.skip(editorOpenedAt),
      ).not((it) => it.contains(const Command.closeNote(noteId: 'copy-1')));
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
      expect(find.text(acknowledgeCopyAloneLabel), findsNothing);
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

    for (final way in _waysOut) {
      testWidgets('${way.label} over a notice already dealt with elsewhere '
          'closes the review, says so, and leaves the banner', (tester) async {
        final world = _World(notices: const [_notice], notes: way.notes());
        await world.pumpList(tester);
        await tester.tap(find.text(reviewLabel));
        await tester.pumpAndSettle();
        world.notices = const [];

        await world.choose(tester, way.label);

        expect(find.byType(CopyReviewScreen), findsNothing);
        expect(find.text(_dealtWithSentence), findsOneWidget);
        expect(find.text(copyMovedToTrash), findsNothing);
        expect(find.text(undoLabel), findsNothing);
        expect(
          find.text(copyNoticeSentence(NoticeCause.horizon)),
          findsNothing,
        );
        check(world.presence.notices).isEmpty();
      });
    }

    testWidgets('an acknowledgement refused for another reason is said, '
        'and the review stays with its ways out live', (tester) async {
      final world = _World(
        notices: const [_notice],
        notes: {'copy-1': aNote(), 'note-1': aNote()},
        refusingAcknowledge: const Failure.signedOut(),
      );
      await world.pumpReview(tester);

      await world.choose(tester, keepBothLabel);

      expect(find.text(_signedOutSentence), findsOneWidget);
      expect(find.byType(CopyReviewScreen), findsOneWidget);
      check(_pressable(tester, keepBothLabel)).isTrue();
      check(world.presence.notices).deepEquals(const [_notice]);
    });

    testWidgets('a core that does not answer the acknowledgement is said, '
        'and the review stays with its ways out live', (tester) async {
      final world = _World(
        notices: const [_notice],
        notes: {'copy-1': aNote(), 'note-1': aNote()},
        goneOnAcknowledge: true,
      );
      await world.pumpReview(tester);

      await world.choose(tester, keepBothLabel);

      expect(find.text(coreIsGone), findsOneWidget);
      expect(find.byType(CopyReviewScreen), findsOneWidget);
      check(_pressable(tester, keepBothLabel)).isTrue();
    });
  });

  group('the three outcomes', () {
    testWidgets('they read Keep both, Keep the copy, Keep the note, top to '
        'bottom', (tester) async {
      await tester.binding.setSurfaceSize(const Size(800, 1600));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final world = _World(notes: {'copy-1': aNote(), 'note-1': aNote()});

      await world.pumpReview(tester);

      final both = tester.getTopLeft(find.text(keepBothLabel)).dy;
      final copy = tester.getTopLeft(find.text(keepTheCopyLabel)).dy;
      final note = tester.getTopLeft(find.text(keepTheNoteLabel)).dy;
      check(both).isLessThan(copy);
      check(copy).isLessThan(note);
      expect(find.text(acknowledgeCopyAloneLabel), findsNothing);
    });

    testWidgets('Keep the copy sends the one command that writes, for the '
        'copy', (tester) async {
      final world = _World(
        notices: const [_notice],
        notes: {'copy-1': aNote(), 'note-1': aNote()},
      );
      await world.pumpReview(tester);

      await world.choose(tester, keepTheCopyLabel);

      check(
        world.core.commands,
      ).contains(const Command.keepCopyContent(copyId: 'copy-1'));
      check(
        world.core.commands.whereType<Command_KeepCopyContent>(),
      ).length.equals(1);
      check(
        world.core.commands.whereType<Command_Trash>(),
        because: 'the core trashes the copy; the note is never trashed',
      ).isEmpty();
      check(
        world.core.commands.whereType<Command_AcknowledgeNotice>(),
      ).isEmpty();
      check(world.core.commands.whereType<Command_Edit>()).isEmpty();
    });

    testWidgets('Keep the copy is sent while both notes are open, and both '
        'are closed after it', (tester) async {
      final world = _World(
        notices: const [_notice],
        notes: {'copy-1': aNote(), 'note-1': aNote()},
      );
      await world.pumpReview(tester);

      await world.choose(tester, keepTheCopyLabel);

      final commands = world.core.commands;
      final kept = commands.indexOf(
        const Command.keepCopyContent(copyId: 'copy-1'),
      );
      final firstClose = commands.indexWhere((it) => it is Command_CloseNote);
      check(kept).isGreaterOrEqual(0);
      check(
        firstClose,
        because: 'nothing closes before it',
      ).isGreaterThan(kept);
      check(
        commands.sublist(kept),
      ).contains(const Command.closeNote(noteId: 'copy-1'));
      check(
        commands.sublist(kept),
      ).contains(const Command.closeNote(noteId: 'note-1'));
    });

    testWidgets('after Keep the copy the review closes and says the copy '
        'went to the trash', (tester) async {
      final world = _World(
        notices: const [_notice],
        notes: {'copy-1': aNote(), 'note-1': aNote()},
      );
      await world.pumpReview(tester);

      await world.choose(tester, keepTheCopyLabel);

      expect(find.byType(CopyReviewScreen), findsNothing);
      expect(find.text(copyMovedToTrash), findsOneWidget);
    });

    testWidgets('what Keep the copy says goes away on its own', (tester) async {
      final world = _World(
        notices: const [_notice],
        notes: {'copy-1': aNote(), 'note-1': aNote()},
      );
      await world.pumpReview(tester);
      await world.choose(tester, keepTheCopyLabel);
      expect(find.text(copyMovedToTrash), findsOneWidget);

      await tester.pump(const Duration(seconds: 30));
      await tester.pumpAndSettle();

      expect(
        find.text(copyMovedToTrash),
        reason: 'an Undo left standing takes back a decision long made',
        findsNothing,
      );
    });

    testWidgets('a review left while Keep the copy is on its way still says '
        'what it did', (tester) async {
      final world = _World(
        notices: const [_notice],
        notes: {'copy-1': aNote(), 'note-1': aNote()},
      );
      await world.pumpReview(tester);
      world.replies.holdNext(const Command.keepCopyContent(copyId: 'copy-1'));
      await world.choose(tester, keepTheCopyLabel);

      tester.state<NavigatorState>(find.byType(Navigator)).pop();
      await tester.pumpAndSettle();
      await world.replies.release(tester);

      expect(find.byType(CopyReviewScreen), findsNothing);
      expect(find.text(copyMovedToTrash), findsOneWidget);
    });

    testWidgets("Keep the copy's Undo restores the copy", (tester) async {
      final world = _World(
        notices: const [_notice],
        notes: {'copy-1': aNote(), 'note-1': aNote()},
      );
      await world.pumpReview(tester);
      await world.choose(tester, keepTheCopyLabel);

      await tester.tap(find.text(undoLabel));
      await tester.pumpAndSettle();

      check(
        world.core.commands,
      ).last.equals(const Command.restore(noteId: 'copy-1'));
    });

    testWidgets("Keep the note's Undo restores the copy", (tester) async {
      final world = _World(
        notices: const [_notice],
        notes: {'copy-1': aNote(), 'note-1': aNote()},
      );
      await world.pumpReview(tester);
      await world.choose(tester, keepTheNoteLabel);
      expect(find.text(copyMovedToTrash), findsOneWidget);

      await tester.tap(find.text(undoLabel));
      await tester.pumpAndSettle();

      check(
        world.core.commands,
      ).last.equals(const Command.restore(noteId: 'copy-1'));
    });

    testWidgets('Keep both says both notes were kept, with nothing to undo', (
      tester,
    ) async {
      final world = _World(
        notices: const [_notice],
        notes: {'copy-1': aNote(), 'note-1': aNote()},
      );
      await world.pumpReview(tester);

      await world.choose(tester, keepBothLabel);

      expect(find.text(bothNotesKept), findsOneWidget);
      expect(find.text(undoLabel), findsNothing);
    });

    testWidgets('a refused Undo is said', (tester) async {
      final world = _World(
        notices: const [_notice],
        notes: {'copy-1': aNote(), 'note-1': aNote()},
        refusingRestore: const Failure.noSuchNote(noteId: 'copy-1'),
      );
      await world.pumpReview(tester);
      await world.choose(tester, keepTheCopyLabel);

      await tester.tap(find.text(undoLabel));
      await tester.pumpAndSettle();

      expect(find.text('That note is no longer here.'), findsOneWidget);
    });

    testWidgets('the banner stops showing the notice after Keep the copy', (
      tester,
    ) async {
      final world = _World(
        notices: const [_notice],
        notes: {'copy-1': aNote(), 'note-1': aNote()},
      );
      await world.pumpList(tester);
      await tester.tap(find.text(reviewLabel));
      await tester.pumpAndSettle();

      await world.choose(tester, keepTheCopyLabel);

      expect(find.byType(CopyReviewScreen), findsNothing);
      expect(find.text(copyNoticeSentence(NoticeCause.horizon)), findsNothing);
    });

    testWidgets('its own local changes to the two notes open neither again', (
      tester,
    ) async {
      final world = _World(
        notices: const [_notice],
        notes: {'copy-1': aNote(), 'note-1': aNote()},
      );
      await world.pumpReview(tester);
      final opensBefore = world.opens;
      final itsOwn = Origin.local(commandId: world.core.commands.length + 1);
      world.core.raisesNext.addAll([
        CoreEvent.noteChanged(noteId: 'note-1', origin: itsOwn),
        CoreEvent.noteChanged(noteId: 'copy-1', origin: itsOwn),
      ]);

      await world.choose(tester, keepTheCopyLabel);

      check(
        world.opens,
        because: 'a session opened here is one nothing closes',
      ).equals(opensBefore);
    });

    testWidgets('a note put in the trash before Keep the copy lands leaves '
        'the copy alone, with nothing said over it', (tester) async {
      final world = _World(
        notices: const [_notice],
        notes: {'copy-1': aNote(), 'note-1': aNote()},
        refusingKeepCopy: const Failure.noteInTrash(noteId: 'note-1'),
      );
      await world.pumpReview(tester);
      world.notes['note-1'] = aNote(trashedAt: 1700000000);

      await world.choose(tester, keepTheCopyLabel);

      expect(find.byType(CopyReviewScreen), findsOneWidget);
      expect(find.text(copyOfTrashedNoteExplanation), findsOneWidget);
      expect(find.text(keepTheCopyLabel), findsNothing);
      expect(find.text(acknowledgeCopyAloneLabel), findsOneWidget);
      expect(find.byType(SnackBar), findsNothing);
    });

    testWidgets('a note deleted for good before Keep the copy lands leaves '
        'the copy alone, with nothing said over it', (tester) async {
      final world = _World(
        notices: const [_notice],
        notes: {'copy-1': aNote(), 'note-1': aNote()},
        refusingKeepCopy: const Failure.noSuchNote(noteId: 'note-1'),
      );
      await world.pumpReview(tester);
      world.notes.remove('note-1');

      await world.choose(tester, keepTheCopyLabel);

      expect(find.byType(CopyReviewScreen), findsOneWidget);
      expect(find.text(copyAloneExplanation), findsOneWidget);
      expect(find.text(keepTheCopyLabel), findsNothing);
      expect(find.text(acknowledgeCopyAloneLabel), findsOneWidget);
      expect(find.byType(SnackBar), findsNothing);
    });

    testWidgets('a copy put in the trash before Keep the copy lands leaves '
        'the notice alone', (tester) async {
      final world = _World(
        notices: const [_notice],
        notes: {'copy-1': aNote(), 'note-1': aNote()},
        refusingKeepCopy: const Failure.noteInTrash(noteId: 'copy-1'),
      );
      await world.pumpReview(tester);
      world.notes['copy-1'] = aNote(trashedAt: 1700000000);

      await world.choose(tester, keepTheCopyLabel);

      expect(find.text(copyIsGoneExplanation), findsOneWidget);
      expect(find.text(dismissTheNoticeLabel), findsOneWidget);
      expect(find.byType(SnackBar), findsNothing);
    });

    testWidgets('a notice found already dealt with after the review was '
        'left is said on the page beneath', (tester) async {
      final world = _World(
        notices: const [_notice],
        notes: {'copy-1': aNote(), 'note-1': aNote()},
      );
      await world.pumpReview(tester);
      world.notices = const [];
      world.replies.holdNext(const Command.keepCopyContent(copyId: 'copy-1'));
      await world.choose(tester, keepTheCopyLabel);

      tester.state<NavigatorState>(find.byType(Navigator)).pop();
      await tester.pumpAndSettle();
      await world.replies.release(tester);

      expect(find.byType(CopyReviewScreen), findsNothing);
      expect(find.text(_dealtWithSentence), findsOneWidget);
      expect(find.text(copyMovedToTrash), findsNothing);
    });

    testWidgets('a note put in the trash before Keep the note lands leaves '
        'the copy alone, with nothing said over it', (tester) async {
      final world = _World(
        notices: const [_notice],
        notes: {'copy-1': aNote(), 'note-1': aNote()},
        refusingKeepNote: const Failure.noteInTrash(noteId: 'note-1'),
      );
      await world.pumpReview(tester);
      world.notes['note-1'] = aNote(trashedAt: 1700000000);

      await world.choose(tester, keepTheNoteLabel);

      expect(find.byType(CopyReviewScreen), findsOneWidget);
      expect(find.text(copyOfTrashedNoteExplanation), findsOneWidget);
      expect(find.text(keepTheNoteLabel), findsNothing);
      expect(find.text(acknowledgeCopyAloneLabel), findsOneWidget);
      check(_pressable(tester, acknowledgeCopyAloneLabel)).isTrue();
      expect(find.byType(SnackBar), findsNothing);
      check(world.core.commands.whereType<Command_Trash>()).isEmpty();
    });

    testWidgets('a note deleted for good before Keep the note lands leaves '
        'the copy alone, with nothing said over it', (tester) async {
      final world = _World(
        notices: const [_notice],
        notes: {'copy-1': aNote(), 'note-1': aNote()},
        refusingKeepNote: const Failure.noSuchNote(noteId: 'note-1'),
      );
      await world.pumpReview(tester);
      world.notes.remove('note-1');

      await world.choose(tester, keepTheNoteLabel);

      expect(find.byType(CopyReviewScreen), findsOneWidget);
      expect(find.text(copyAloneExplanation), findsOneWidget);
      expect(find.text(acknowledgeCopyAloneLabel), findsOneWidget);
      expect(find.byType(SnackBar), findsNothing);
    });

    testWidgets('a copy put in the trash before Keep the note lands leaves '
        'the notice alone, with no trash said and no Undo', (tester) async {
      final world = _World(
        notices: const [_notice],
        notes: {'copy-1': aNote(), 'note-1': aNote()},
        refusingKeepNote: const Failure.noteInTrash(noteId: 'copy-1'),
      );
      await world.pumpReview(tester);
      world.notes['copy-1'] = aNote(trashedAt: 1700000000);

      await world.choose(tester, keepTheNoteLabel);

      expect(find.byType(CopyReviewScreen), findsOneWidget);
      expect(find.text(copyIsGoneExplanation), findsOneWidget);
      expect(find.text(dismissTheNoticeLabel), findsOneWidget);
      expect(find.byType(SnackBar), findsNothing);
    });

    testWidgets('a copy deleted for good before Keep the note lands closes '
        'the review as one already dealt with', (tester) async {
      final world = _World(
        notices: const [_notice],
        notes: {'copy-1': aNote(), 'note-1': aNote()},
      );
      await world.pumpReview(tester);
      world
        ..notes.remove('copy-1')
        ..notices = const [];

      await world.choose(tester, keepTheNoteLabel);

      expect(find.byType(CopyReviewScreen), findsNothing);
      expect(find.text(_dealtWithSentence), findsOneWidget);
      expect(find.text(copyMovedToTrash), findsNothing);
      expect(find.text(undoLabel), findsNothing);
    });

    testWidgets('a note found in the trash after the review was left is '
        'said on the page beneath', (tester) async {
      final world = _World(
        notices: const [_notice],
        notes: {'copy-1': aNote(), 'note-1': aNote()},
        refusingKeepNote: const Failure.noteInTrash(noteId: 'note-1'),
      );
      await world.pumpReview(tester);
      world.replies.holdNext(const Command.keepNote(copyId: 'copy-1'));
      await world.choose(tester, keepTheNoteLabel);

      tester.state<NavigatorState>(find.byType(Navigator)).pop();
      await tester.pumpAndSettle();
      await world.replies.release(tester);

      expect(find.byType(CopyReviewScreen), findsNothing);
      expect(find.text('That note is in the trash.'), findsOneWidget);
      expect(find.text(copyMovedToTrash), findsNothing);
      check(
        world.opens,
        because: 'a screen that has gone reads nothing again',
      ).equals(2);
    });

    testWidgets('Keep the copy landing as the review is closed from outside '
        'leaves the page beneath', (tester) async {
      final world = _World(
        notices: const [_notice],
        notes: {'copy-1': aNote(), 'note-1': aNote()},
      );
      await world.pumpReview(tester);
      world.replies.holdNext(const Command.keepCopyContent(copyId: 'copy-1'));
      await world.choose(tester, keepTheCopyLabel);

      await _closeFromOutsideAndRelease(tester, world);

      expect(find.byType(CopyReviewScreen), findsNothing);
      expect(find.byType(Scaffold), findsOneWidget);
      expect(find.text(copyMovedToTrash), findsOneWidget);
    });

    testWidgets('a notice found dealt with as the review is closed from '
        'outside leaves the page beneath', (tester) async {
      final world = _World(
        notices: const [_notice],
        notes: {'copy-1': aNote(), 'note-1': aNote()},
      );
      await world.pumpReview(tester);
      world.notices = const [];
      world.replies.holdNext(const Command.keepCopyContent(copyId: 'copy-1'));
      await world.choose(tester, keepTheCopyLabel);

      await _closeFromOutsideAndRelease(tester, world);

      expect(find.byType(CopyReviewScreen), findsNothing);
      expect(find.byType(Scaffold), findsOneWidget);
      expect(find.text(_dealtWithSentence), findsOneWidget);
    });

    testWidgets('a refusal of Keep both after the review was left is said '
        'on the page beneath', (tester) async {
      final world = _World(
        notices: const [_notice],
        notes: {'copy-1': aNote(), 'note-1': aNote()},
        refusingAcknowledge: const Failure.signedOut(),
      );
      await world.pumpReview(tester);
      world.replies.holdNext(const Command.acknowledgeNotice(copyId: 'copy-1'));
      await world.choose(tester, keepBothLabel);

      tester.state<NavigatorState>(find.byType(Navigator)).pop();
      await tester.pumpAndSettle();
      await world.replies.release(tester);

      expect(find.byType(CopyReviewScreen), findsNothing);
      expect(find.text(_signedOutSentence), findsOneWidget);
    });
  });

  group('the system bars', () {
    final bodies = {
      'the compared': {
        'copy-1': aNote(body: 'mine'),
        'note-1': aNote(body: 'theirs'),
      },
      'the lone': {'copy-1': aNote(body: 'only mine')},
      'the copy-is-gone': {
        'copy-1': aNote(body: 'mine', trashedAt: 1700000000),
        'note-1': aNote(body: 'theirs'),
      },
    };
    for (final MapEntry(key: body, value: notes) in bodies.entries) {
      testWidgets('$body review at the largest font, scrolled to its end, '
          'ends above the navigation bar', (tester) async {
        _phone(tester);
        _largestFont(tester);
        await _World(notes: notes).pumpReview(tester);

        await _scrollToTheEnd(tester);

        _checkClearOfTheBars(tester);
      });

      testWidgets('$body review sideways keeps clear of a side bar', (
        tester,
      ) async {
        _phone(tester, sideways: true);
        await _World(notes: notes).pumpReview(tester);

        await _scrollToTheEnd(tester);

        _checkClearOfTheBars(tester);
      });
    }
  });

  group('the world answers as the core does', () {
    test('a Trash of a note it does not hold is refused NoSuchNote', () async {
      final world = _World(notes: {'note-1': aNote()});

      final answer = await world.core
          .send(const Command.trash(noteId: 'note-2'))
          .reply;

      check(answer).equals(
        const Reply.refused(failure: Failure.noSuchNote(noteId: 'note-2')),
      );
    });

    test('a CloseNote of any note is Done, open or not, held or not', () async {
      final world = _World(notes: {'note-1': aNote()});

      final answers = [
        for (final noteId in const ['note-1', 'note-2'])
          await world.core.send(Command.closeNote(noteId: noteId)).reply,
      ];

      check(answers).deepEquals([const Reply.done(), const Reply.done()]);
    });

    test('a read after its CloseNote is refused NoteNotOpen', () async {
      final world = _World(notes: {'note-1': aNote()});
      await world.core.send(const Command.openNote(noteId: 'note-1')).reply;
      await world.core.send(const Command.closeNote(noteId: 'note-1')).reply;

      final answer = await world.core
          .send(const Command.note(noteId: 'note-1'))
          .reply;

      check(answer).equals(
        const Reply.refused(failure: Failure.noteNotOpen(noteId: 'note-1')),
      );
    });
  });
}

/// A Galaxy S23 (1080 × 2340 px at 2.625) drawn edge to edge, as
/// Android 15 and later draw every app: the status bar is 24 dp and the
/// three-button navigation bar 48 dp, at the bottom upright and on the
/// right sideways. Flutter hands the bars to the page as padding.
void _phone(WidgetTester tester, {bool sideways = false}) {
  final bars = sideways
      ? const FakeViewPadding(top: 63, right: 126)
      : const FakeViewPadding(top: 63, bottom: 126);
  tester.view
    ..physicalSize = sideways ? const Size(2340, 1080) : const Size(1080, 2340)
    ..devicePixelRatio = 2.625
    ..padding = bars
    ..viewPadding = bars;
  addTearDown(tester.view.reset);
}

/// The largest font Android's settings offer, twice the default.
void _largestFont(WidgetTester tester) {
  tester.platformDispatcher.textScaleFactorTestValue = 2;
  addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
}

/// Scrolls the page to its end, where its last line comes to rest. A
/// lazy list knows its end only once it has laid it out, so the jump is
/// repeated until the end stops moving.
Future<void> _scrollToTheEnd(WidgetTester tester) async {
  final page = tester.state<ScrollableState>(find.byType(Scrollable).first);
  do {
    page.position.jumpTo(page.position.maxScrollExtent);
    await tester.pumpAndSettle();
  } while (page.position.pixels < page.position.maxScrollExtent);
}

/// Every line and button the page has laid out lies wholly beside and
/// above the system bars. Its top is not checked: a line scrolled past
/// rests under the app bar, which is the page's own.
void _checkClearOfTheBars(WidgetTester tester) {
  final ratio = tester.view.devicePixelRatio;
  final bars = tester.view.padding;
  final screen = tester.view.physicalSize / ratio;
  final page = find.byType(Scrollable).first;
  for (final type in [RichText, ButtonStyleButton]) {
    for (final drawn
        in find.descendant(of: page, matching: find.byType(type)).evaluate()) {
      final box = drawn.renderObject! as RenderBox;
      final rect = MatrixUtils.transformRect(
        box.getTransformTo(null),
        Offset.zero & box.size,
      );
      final what = drawn.widget is RichText
          ? (drawn.widget as RichText).text.toPlainText()
          : drawn.widget.toStringShort();
      check(rect.left, because: what).isGreaterOrEqual(bars.left / ratio);
      check(
        rect.right,
        because: what,
      ).isLessOrEqual(screen.width - bars.right / ratio);
      check(
        rect.bottom,
        because: what,
      ).isLessOrEqual(screen.height - bars.bottom / ratio);
    }
  }
}

const _dealtWithSentence = 'This copy has already been dealt with.';

/// Pops the review as the open phase ending pops every route over it,
/// and lets the held reply land one frame later, while the review is
/// still animating out and so still mounted.
Future<void> _closeFromOutsideAndRelease(
  WidgetTester tester,
  _World world,
) async {
  tester
      .state<NavigatorState>(find.byType(Navigator))
      .popUntil((route) => route.isFirst);
  await tester.pump();
  await world.replies.release(tester);
}

const _signedOutSentence = 'This device is no longer signed in to the account.';

/// Each way out of the review and the notes that draw it.
///
/// Every one is refused before it writes once the notice is gone, so
/// none says what it would have done and none offers an Undo.
final _waysOut = [
  (label: keepBothLabel, notes: _bothNotes),
  (label: keepTheCopyLabel, notes: _bothNotes),
  (label: keepTheNoteLabel, notes: _bothNotes),
  (label: acknowledgeCopyAloneLabel, notes: () => {'copy-1': aNote()}),
  (label: dismissTheNoticeLabel, notes: () => <String, Note>{}),
];

Map<String, Note> _bothNotes() => {'copy-1': aNote(), 'note-1': aNote()};

/// Whether the way out labelled [label] can be pressed.
bool _pressable(WidgetTester tester, String label) {
  final button = find.ancestor(
    of: find.text(label),
    matching: find.bySubtype<ButtonStyleButton>(),
  );
  return tester.widget<ButtonStyleButton>(button).onPressed != null;
}

/// Every plain sentence on screen, in the order the tree draws them, so
/// a test can say which one comes directly after which.
List<String?> _textsInOrder(WidgetTester tester) => [
  for (final text in tester.widgetList<Text>(find.byType(Text))) text.data,
];

final class _World {
  _World({
    this.notices = const [],
    Map<String, Note> notes = const {},
    this.refusingAcknowledge,
    this.goneOnAcknowledge = false,
    this.refusingKeepCopy,
    this.refusingKeepNote,
    this.refusingRestore,
    this.unreadable = const {},
  }) : notes = {...notes};

  List<Notice> notices;

  /// What the core answers for each note; a test changes an entry to
  /// stand for another device's edit.
  final Map<String, Note> notes;

  /// What `AcknowledgeNotice`, and `KeepCopyContent` that ends the
  /// notice the same way, are refused with whatever [notices] holds, as
  /// `SignedOut` is. Never `NoSuchNotice`: the core refuses that only
  /// for a copy no notice names, so a test takes the notice out of
  /// [notices] instead, and the presence's re-read sees the same core.
  final Failure? refusingAcknowledge;

  /// `AcknowledgeNotice` gets no answer at all: the core is gone, and
  /// the reply fails with `CoreUnavailable(stopped)`, as over the bridge.
  final bool goneOnAcknowledge;

  /// What `KeepCopyContent`, `KeepNote` and `Restore` are refused with,
  /// where they are, whatever the notes; a refusal writes nothing, so
  /// none changes [notes].
  final Failure? refusingKeepCopy;
  final Failure? refusingKeepNote;
  final Failure? refusingRestore;

  /// The notes the core will not answer for at all — not "no such
  /// note", which is a different fact and a different screen.
  final Set<String> unreadable;

  late final FakeCoreClient core = FakeCoreClient(
    answering: (command) => switch (command) {
      Command_Status() => Reply.status(status: aStatus(lastSyncedAt: 1)),
      Command_Notices() => Reply.notices(notices: notices),
      Command_Schedule() => const Reply.schedule(
        schedule: Schedule(passInFlight: false),
      ),
      Command_OpenNote(:final noteId) => _open_(noteId),
      Command_Note(:final noteId) => _read(noteId),
      Command_AcknowledgeNotice() when goneOnAcknowledge => throw _stopped,
      Command_AcknowledgeNotice(:final copyId) => _acknowledge(copyId),
      Command_KeepCopyContent(:final copyId) => _keepCopy(copyId),
      Command_KeepNote(:final copyId) => _keepNote(copyId),
      Command_Restore(:final noteId) => _restore(noteId),
      Command_Trash(:final noteId) => _trash(noteId),
      _ => const Reply.done(),
    },
  );

  /// What the screen talks to: [core], with one reply that can be held.
  late final _HeldReply replies = _HeldReply(core);

  late final SyncPresence presence = SyncPresence(
    core: replies,
    syncNow: core.syncNow,
  );

  Reply _open_(String noteId) {
    if (unreadable.contains(noteId)) {
      return const Reply.refused(failure: Failure.internal(message: _poison));
    }
    if (!notes.containsKey(noteId)) {
      return Reply.refused(failure: Failure.noSuchNote(noteId: noteId));
    }
    return const Reply.done();
  }

  /// The shared fake has already refused a read of a note no session
  /// holds; this refuses one whose note went since it was opened.
  Reply _read(String noteId) {
    final note = notes[noteId];
    if (note == null) {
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

  /// No command that writes a note went: only the acknowledgement did.
  void checkNothingElseWritten() {
    check(core.commands.whereType<Command_Trash>()).isEmpty();
    check(core.commands.whereType<Command_KeepCopyContent>()).isEmpty();
    check(core.commands.whereType<Command_KeepNote>()).isEmpty();
    check(core.commands.whereType<Command_Restore>()).isEmpty();
    check(core.commands.whereType<Command_DeleteForever>()).isEmpty();
  }

  /// Refused for a copy no notice names, as the core refuses it: an
  /// acknowledgement the fake took for a notice that was never raised
  /// would pass a test the core fails.
  Reply _acknowledge(String copyId) {
    final refusal = refusingAcknowledge;
    if (refusal != null) return Reply.refused(failure: refusal);
    if (!notices.any((notice) => notice.copyId == copyId)) {
      return Reply.refused(failure: Failure.noSuchNotice(copyId: copyId));
    }
    notices = [
      for (final notice in notices)
        if (notice.copyId != copyId) notice,
    ];
    return const Reply.done();
  }

  /// The copy's content is the note's now, the copy is in the trash and
  /// the notice has ended — of which only the notice is read back here.
  /// Refused, as [_acknowledge] is, for a copy no notice names.
  Reply _keepCopy(String copyId) {
    final refusal = refusingKeepCopy;
    if (refusal != null) return Reply.refused(failure: refusal);
    return _acknowledge(copyId);
  }

  /// The copy is in the trash and the notice has ended — of which only
  /// the notice is read back here. Refused, as [_acknowledge] is, for a
  /// copy no notice names.
  Reply _keepNote(String copyId) {
    final refusal = refusingKeepNote;
    if (refusal != null) return Reply.refused(failure: refusal);
    return _acknowledge(copyId);
  }

  /// The note out of the trash, as the core writes it, so a read after
  /// it answers the restored note. Refused, as the core refuses it, for
  /// a note it does not hold — one purged since it was read.
  Reply _restore(String noteId) {
    final refusal = refusingRestore;
    if (refusal != null) return Reply.refused(failure: refusal);
    final note = notes[noteId];
    if (note == null) {
      return Reply.refused(failure: Failure.noSuchNote(noteId: noteId));
    }
    notes[noteId] = _outOfTheTrash(note);
    return const Reply.done();
  }

  /// Refused for a note the core does not hold, as `notes.rs` `trash`
  /// refuses it; taken for any other, open or not.
  Reply _trash(String noteId) {
    if (!notes.containsKey(noteId)) {
      return Reply.refused(failure: Failure.noSuchNote(noteId: noteId));
    }
    return const Reply.done();
  }

  static Note _outOfTheTrash(Note note) => Note(
    view: note.view,
    title: note.title,
    lines: note.lines,
    labels: note.labels,
    attachments: note.attachments,
    showsCheckboxes: note.showsCheckboxes,
    uncheckedRows: note.uncheckedRows,
    checkedRows: note.checkedRows,
    pinned: note.pinned,
    archived: note.archived,
    colour: note.colour,
    updatedAt: note.updatedAt,
    canUndo: note.canUndo,
    canRedo: note.canRedo,
  );

  /// One of the ways out, scrolled to first: three of them and two
  /// versions do not all fit a test's screen.
  Future<void> choose(WidgetTester tester, String label) async {
    await tester.ensureVisible(find.text(label));
    await tester.tap(find.text(label));
    await tester.pumpAndSettle();
  }

  Future<void> _start(WidgetTester tester) async {
    addTearDown(core.close);
    addTearDown(presence.dispose);
    await presence.readStatus();
    await presence.readNotices();
  }

  /// The banner where the list hosts it, handed [run] as the list's.
  Future<void> pumpList(WidgetTester tester, {RunCovered run = justRun}) async {
    await _start(tester);
    await tester.pumpWidget(
      MaterialApp(
        home: SyncPresenceScope(
          notifier: presence,
          child: Scaffold(
            body: CustomScrollView(slivers: [SyncBanners(runCovered: run)]),
          ),
        ),
      ),
    );
    await tester.pump();
  }

  /// The review screen on its own, pushed over a page as the banner
  /// pushes it, so what it says once it has closed has somewhere to be.
  Future<void> pumpReview(
    WidgetTester tester, {
    Notice notice = _notice,
  }) async {
    await _pushReview(tester, notice);
    await tester.pumpAndSettle();
  }

  /// [pumpReview] with its first read held: the spinner drawn while it
  /// is out never settles, so the route is pumped in for a set time.
  Future<void> pumpReviewStillReading(WidgetTester tester) async {
    await _pushReview(tester, _notice);
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
  }

  Future<void> _pushReview(WidgetTester tester, Notice notice) async {
    await _start(tester);
    await tester.pumpWidget(const MaterialApp(home: Scaffold()));
    unawaited(
      tester
          .state<NavigatorState>(find.byType(Navigator))
          .push(
            MaterialPageRoute<void>(
              builder: (_) =>
                  CopyReviewScreen(presence: presence, notice: notice),
            ),
          ),
    );
  }

  /// What the core answers a read of the copy now, asked of it directly:
  /// `NoteNotOpen` where no session holds the copy.
  Future<Reply> readsCopy() =>
      core.send(const Command.note(noteId: 'copy-1')).reply;
}

/// [FakeCoreClient] with one reply held back until [release].
///
/// The fake answers every command at once, so a read of the review never
/// straddles anything there. Holding one is what lets the screen close,
/// or another device's change land, while a reply is out, as either can
/// over the bridge while the core is busy with a pass. The held reply
/// holds every reply sent after it, as the bridge answers in the order
/// the commands were sent (`WithholdingCore`).
final class _HeldReply implements CoreClient {
  _HeldReply(FakeCoreClient core) : _core = WithholdingCore(core);

  final WithholdingCore<FakeCoreClient> _core;

  /// The next [command] is answered as the core stands now, and the
  /// answer delivered only at [release].
  void holdNext(Command command) {
    var taken = false;
    _core.withholds = (sent) {
      if (taken || sent != command) return false;
      taken = true;
      return true;
    };
  }

  Future<void> release(WidgetTester tester) async {
    _core.release();
    await tester.pumpAndSettle();
  }

  @override
  Stream<CoreEvent> get events => _core.events;

  @override
  Sent send(Command command) => _core.send(command);

  @override
  int removedByReturn(String line) => _core.removedByReturn(line);

  @override
  TitleInsertion titleInsertion(int titleLength, String text) =>
      _core.titleInsertion(titleLength, text);
}
