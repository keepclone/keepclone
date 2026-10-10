import 'dart:async';

import 'package:checks/checks.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/core/core_bindings.dart';
import 'package:keepclone/core/core_sync.dart';
import 'package:keepclone/notes/editor/note_editor_screen.dart';
import 'package:keepclone/sync/copy_review_screen.dart';
import 'package:keepclone/sync/copy_words.dart';
import 'package:keepclone/sync/sync_presence.dart';
import 'package:keepclone/sync/sync_screen.dart';
import 'package:keepclone/sync/widgets/row_card.dart';
import 'package:keepclone/sync/widgets/run_covered.dart';

import '../support/fake_core_client.dart';
import 'covering_run.dart';
import 'status_fixture.dart';

/// What a refusal carries, so a screen that rendered one would show it.
const _poison = 'correct-horse-battery-staple';

void main() {
  testWidgets('it says the state, and the impact in both directions', (
    tester,
  ) async {
    final world = _World(
      status: aStatus(
        health: Health.blocked,
        isOffline: true,
        lastPullFailed: true,
        queued: 2,
        lastSyncedAt: DateTime.now()
            .subtract(const Duration(hours: 2))
            .millisecondsSinceEpoch,
      ),
    );

    await world.pump(tester);

    expect(
      find.text('Offline. Your changes are saved on this device.'),
      findsOneWidget,
    );
    expect(
      find.text('2 changes made here have not reached the server yet.'),
      findsOneWidget,
    );
    expect(find.textContaining('Nothing has come in since'), findsOneWidget);
  });

  group('the times under the headline (RFC013)', () {
    int ago(Duration duration) =>
        DateTime.now().subtract(duration).millisecondsSinceEpoch;

    testWidgets('a healthy phone says when it last synced, and nothing '
        'about what is not waiting', (tester) async {
      final world = _World(
        status: aStatus(
          lastSyncedAt: ago(const Duration(minutes: 5)),
          lastSuccessfulSyncAt: ago(const Duration(minutes: 5)),
        ),
        lastTriedAt: DateTime.now(),
      );

      await world.pump(tester);

      expect(find.text('Last synced 5 minutes ago'), findsOneWidget);
      expect(find.textContaining('Last successful sync'), findsNothing);
      expect(find.textContaining('Last tried'), findsNothing);
      expect(find.text('Nothing is waiting to go out.'), findsNothing);
    });

    testWidgets('a failing phone says its last successful sync and its '
        'last try, and not the last pull', (tester) async {
      final world = _World(
        status: aStatus(
          health: Health.blocked,
          loudness: Loudness.warn,
          remedy: Remedy.syncNow,
          isStale: true,
          lastAttemptFailed: true,
          hasUndeliveredWork: true,
          atRisk: AtRisk.outbound,
          lastSyncedAt: ago(const Duration(minutes: 1)),
          lastSuccessfulSyncAt: ago(const Duration(days: 2)),
        ),
        lastTriedAt: DateTime.now().subtract(const Duration(minutes: 3)),
      );

      await world.pump(tester);

      expect(
        find.text(
          'Changes made here have not reached the server since 2 days '
          'ago. If this goes on, report it to whoever runs your server.',
        ),
        findsOneWidget,
      );
      expect(find.text('Last successful sync 2 days ago'), findsOneWidget);
      expect(find.text('Last tried 3 minutes ago'), findsOneWidget);
      expect(find.textContaining('Last synced'), findsNothing);
      expect(find.textContaining('Nothing has come in'), findsNothing);
    });

    testWidgets('a failing phone with no try in this process leaves the '
        'last try out', (tester) async {
      final world = _World(
        status: aStatus(health: Health.blocked, lastAttemptFailed: true),
      );

      await world.pump(tester);

      expect(
        find.text('No successful sync on this device yet'),
        findsOneWidget,
      );
      expect(find.textContaining('Last tried'), findsNothing);
    });

    testWidgets('the inbound headline is not said again under it', (
      tester,
    ) async {
      final world = _World(
        status: aStatus(
          health: Health.blocked,
          loudness: Loudness.warn,
          remedy: Remedy.syncNow,
          isStale: true,
          lastAttemptFailed: true,
          lastPullFailed: true,
          atRisk: AtRisk.inbound,
          lastSyncedAt: ago(const Duration(days: 2)),
          lastSuccessfulSyncAt: ago(const Duration(days: 2)),
        ),
      );

      await world.pump(tester);

      expect(
        find.textContaining('Nothing has come in from the server since'),
        findsOneWidget,
      );
      expect(find.textContaining('Nothing has come in since'), findsNothing);
    });
  });

  group('an edit typed offline, which no pass has sealed yet', () {
    // What the core answers after a pass that could not reach the
    // server: the edit is in no row, and the account is still owed it
    // (pinned in the core's application_sync.rs).
    Status typedOffline({List<String> owed = const []}) => aStatus(
      health: Health.blocked,
      isOffline: true,
      lastSyncedAt: 1,
      hasUndeliveredWork: true,
      notesWithPicturesOwed: owed,
    );

    testWidgets('is said to be waiting, and nothing is not', (tester) async {
      final world = _World(status: typedOffline());

      await world.pump(tester);

      expect(find.text(_changesWaiting), findsOneWidget);
      expect(find.text('Nothing is waiting to go out.'), findsNothing);
    });

    testWidgets('is said to be waiting above the pictures owed beside it', (
      tester,
    ) async {
      final world = _World(status: typedOffline(owed: const ['note-1']));

      await world.pump(tester);

      final line = tester.getTopLeft(find.text(_changesWaiting)).dy;
      final heading = tester.getTopLeft(find.text(_picturesWaiting)).dy;
      check(line).isLessThan(heading);
      expect(find.text('Nothing is waiting to go out.'), findsNothing);
    });

    testWidgets('leaves the headline where it was', (tester) async {
      final world = _World(status: typedOffline());

      await world.pump(tester);

      expect(
        find.text('Offline. Your changes are saved on this device.'),
        findsOneWidget,
      );
    });
  });

  testWidgets('online, an edit not sealed yet is waiting in the headline '
      'and in the line under it alike', (tester) async {
    // Up to a cadence after typing, the core answers healthy and idle
    // with no row queued and the account still owed the edit.
    final world = _World(
      status: aStatus(lastSyncedAt: 1, hasUndeliveredWork: true),
    );

    await world.pump(tester);

    final headline = tester.getTopLeft(find.text(_headlineWaiting)).dy;
    final line = tester.getTopLeft(find.text(_changesWaiting)).dy;
    check(headline).isLessThan(line);
    expect(find.text('Everything is synced'), findsNothing);
  });

  testWidgets('a full account is told what it costs and what is waiting', (
    tester,
  ) async {
    final world = _World(
      status: aStatus(
        health: Health.broken,
        remedy: Remedy.freeSpace,
        accountState: AccountState.full,
        notesWaitingForRoom: const ['note-1', 'note-2'],
      ),
    );

    await world.pump(tester);

    expect(find.text('Your account is out of storage.'), findsOneWidget);
    expect(find.textContaining('Free space: delete notes'), findsOneWidget);
    expect(find.text('2 notes are waiting for room.'), findsOneWidget);
  });

  testWidgets('no storage figure is drawn, because no reply carries one', (
    tester,
  ) async {
    final world = _World(
      status: aStatus(
        health: Health.broken,
        remedy: Remedy.freeSpace,
        accountState: AccountState.full,
      ),
    );

    await world.pump(tester);

    expect(find.byType(LinearProgressIndicator), findsNothing);
  });

  testWidgets('the countdown to the next pass is on this screen, and '
      'ticks here', (tester) async {
    final world = _World(
      nextPassAt: DateTime.now().add(const Duration(seconds: 30)),
    );

    await world.pump(tester);

    expect(find.textContaining('Next sync in'), findsOneWidget);
  });

  testWidgets('nothing counts down when nothing is due', (tester) async {
    final world = _World();

    await world.pump(tester);

    expect(find.textContaining('Next sync in'), findsNothing);
  });

  testWidgets('Sync now asks for the pass a person asks for, not the '
      "schedule's", (tester) async {
    // On a full account only `SyncNow` reads the storage on the pass;
    // a tap that sent `SyncPass` would wait out the minute's floor.
    final world = _World();
    await world.pump(tester);

    await tester.tap(find.text('Sync now'));
    await tester.pump();
    await tester.pump();

    check(world.core.commands)
      ..contains(const Command.syncNow())
      ..not((it) => it.contains(const Command.syncPass()));
  });

  testWidgets('Sync now asks the pass it was handed, and sends none of '
      'its own', (tester) async {
    // The clock keeps one command of its own out at a time and knows
    // when the pass is over, and the presence is how a surface reaches
    // it. A button sending `SyncNow` itself would know neither.
    var asked = 0;
    final world = _World(syncNow: () async => asked++);
    await world.pump(tester);

    await tester.tap(find.text('Sync now'));
    await tester.pump();
    await tester.pump();

    check(asked).equals(1);
    check(
      world.core.commands,
      because: 'the guarded pass is the only pass',
    ).not((it) => it.contains(const Command.syncNow()));
  });

  testWidgets('Sync now spins until the pass it asked for is over', (
    tester,
  ) async {
    final over = Completer<void>();
    final world = _World(syncNow: () => over.future);
    await world.pump(tester);

    await tester.tap(find.text('Sync now'));
    await tester.pump();
    final whileOut = find.byType(CircularProgressIndicator);
    expect(whileOut, findsOneWidget);
    over.complete();
    await tester.pump();
    await tester.pump();

    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(find.text('Sync now'), findsOneWidget);
  });

  testWidgets('a refused pass is said in this slice, never rendered from '
      'the core', (tester) async {
    final world = _World(refusal: const Failure.signedOut());
    await world.pump(tester);

    await tester.tap(find.text('Sync now'));
    await tester.pump();
    await tester.pump();

    expect(
      find.text('This device is no longer signed in to the account.'),
      findsOneWidget,
    );
  });

  testWidgets('what the core wrote in a refusal reaches no screen', (
    tester,
  ) async {
    // A `Failure` carries a message meant for a bug report, not for a
    // person reading their notes. Every sentence this slice says is
    // written in `sync_words.dart`.
    final world = _World(refusal: const Failure.internal(message: _poison));
    await world.pump(tester);

    await tester.tap(find.text('Sync now'));
    await tester.pump();
    await tester.pump();

    for (final text in tester.widgetList<Text>(find.byType(Text))) {
      check(text.data ?? '').not((it) => it.contains(_poison));
    }
    expect(find.text('That could not be done. Try again.'), findsOneWidget);
  });

  group('the set-aside section', () {
    testWidgets('says so in full when nothing is set aside', (tester) async {
      final world = _World();

      await world.pump(tester);

      expect(
        find.text(
          'No record is held, and none arrived that could not be read.',
        ),
        findsOneWidget,
      );
    });

    testWidgets('a list the core will not give is said, not left blank', (
      tester,
    ) async {
      // Drawing nothing here reads as "nothing is set aside", which is
      // the one answer this section must not give when it has not got
      // one.
      final world = _World(refusingHeldRows: const Failure.signedOut());

      await world.pump(tester);

      expect(
        find.text('This device is no longer signed in to the account.'),
        findsOneWidget,
      );
      expect(
        find.text(
          'No record is held, and none arrived that could not be '
          'read.',
        ),
        findsNothing,
      );
    });

    testWidgets('names each row and why it is not moving', (tester) async {
      final world = _World(
        held: [aHeldRow(recordId: 'abcdef0123', errorType: 'too-big')],
        quarantined: [
          aQuarantinedRow(recordId: 'fedcba9876', errorType: 'unknown-type'),
        ],
      );

      await world.pump(tester);

      expect(find.text('Note · abcdef01'), findsOneWidget);
      expect(find.text('Note · fedcba98'), findsOneWidget);
      expect(
        find.textContaining('The server would not accept this change'),
        findsOneWidget,
      );
      expect(
        find.textContaining('kind of record this app version does not know'),
        findsOneWidget,
      );
    });

    testWidgets('a retry is offered only where it would do something', (
      tester,
    ) async {
      final world = _World(
        held: [
          aHeldRow(recordId: 'can-retry'),
          aHeldRow(
            recordId: 'cannot',
            reason: HoldReason.needsANewerWriter,
            canRetry: false,
          ),
        ],
      );

      await world.pump(tester);

      expect(find.text('Retry'), findsOneWidget);
    });

    testWidgets('a row that succeeds leaves the list', (tester) async {
      final world = _World(held: [aHeldRow(recordId: 'abcdef0123')]);
      await world.pump(tester);
      expect(find.text('Note · abcdef01'), findsOneWidget);

      world.held = const [];
      await tester.tap(find.text('Retry'));
      await tester.pump();
      await tester.pump();

      check(
        world.core.commands,
      ).contains(const Command.retryHeld(recordId: 'abcdef0123'));
      expect(find.text('Note · abcdef01'), findsNothing);
    });
  });

  group('the notes holding a picture too large for the server', () {
    testWidgets('each is named by its id head and says how many', (
      tester,
    ) async {
      final world = _World(
        status: aStatus(
          notesWithPicturesTooLarge: const [
            NoteWithPicturesTooLarge(noteId: '1a2b3c4d5e', pictureCount: 1),
            NoteWithPicturesTooLarge(noteId: '9f8e7d6c5b', pictureCount: 2),
          ],
        ),
      );

      await world.pump(tester);

      expect(find.text('Note · 1a2b3c4d'), findsOneWidget);
      expect(find.text('Note · 9f8e7d6c'), findsOneWidget);
      expect(
        find.text(
          '1 picture is too large for this server. Delete it from its '
          'note.',
        ),
        findsOneWidget,
      );
      expect(
        find.text(
          '2 pictures are too large for this server. Delete them from '
          'their note.',
        ),
        findsOneWidget,
      );
      expect(find.text('Open note'), findsNWidgets(2));
      expect(find.text('Retry'), findsNothing);
    });

    testWidgets('one of them alone means something is set aside', (
      tester,
    ) async {
      final world = _World(
        status: aStatus(
          notesWithPicturesTooLarge: const [
            NoteWithPicturesTooLarge(noteId: 'note-1', pictureCount: 1),
          ],
        ),
      );

      await world.pump(tester);

      expect(find.text('Note · note-1'), findsOneWidget);
      expect(find.text(_nothingIsSetAside), findsNothing);
    });

    testWidgets('they follow the held and quarantined rows', (tester) async {
      final world = _World(
        status: aStatus(
          notesWithPicturesTooLarge: const [
            NoteWithPicturesTooLarge(noteId: 'too-large', pictureCount: 1),
          ],
        ),
        held: [aHeldRow(recordId: 'held-row')],
        quarantined: [aQuarantinedRow(recordId: 'quarantd')],
      );

      await world.pump(tester);

      final held = tester.getTopLeft(find.text('Note · held-row')).dy;
      final quarantined = tester.getTopLeft(find.text('Note · quarantd')).dy;
      final tooLarge = tester.getTopLeft(find.text('Note · too-larg')).dy;
      check(held).isLessThan(quarantined);
      check(quarantined).isLessThan(tooLarge);
    });

    testWidgets('Open note opens the editor on that card\'s note, under '
        'this screen\'s presence', (tester) async {
      final world = _World(
        status: aStatus(
          notesWithPicturesTooLarge: const [
            NoteWithPicturesTooLarge(noteId: 'first-note', pictureCount: 1),
            NoteWithPicturesTooLarge(noteId: 'second-note', pictureCount: 3),
          ],
        ),
      );
      await world.pump(tester);

      await tester.tap(find.text('Open note').last);
      await tester.pumpAndSettle();

      final editor = tester.widget<NoteEditorScreen>(
        find.byType(NoteEditorScreen),
      );
      check(editor.noteId).equals('second-note');
      check(editor.presence).identicalTo(world.presence);
      check(
        world.core.commands,
      ).contains(const Command.openNote(noteId: 'second-note'));
    });

    testWidgets('a status that no longer names them takes their cards '
        'away', (tester) async {
      final world = _World(
        status: aStatus(
          notesWithPicturesTooLarge: const [
            NoteWithPicturesTooLarge(noteId: 'note-1', pictureCount: 1),
          ],
        ),
      );
      await world.pump(tester);
      expect(find.text('Note · note-1'), findsOneWidget);

      world.status = aStatus(lastSyncedAt: 1);
      await world.presence.readStatus();
      await tester.pump();

      expect(find.text('Note · note-1'), findsNothing);
      expect(find.text(_nothingIsSetAside), findsOneWidget);
    });

    testWidgets('a list of rows the core will not give leaves them '
        'drawn', (tester) async {
      final world = _World(
        status: aStatus(
          notesWithPicturesTooLarge: const [
            NoteWithPicturesTooLarge(noteId: 'note-1', pictureCount: 1),
          ],
        ),
        refusingHeldRows: const Failure.signedOut(),
      );

      await world.pump(tester);

      expect(
        find.text('This device is no longer signed in to the account.'),
        findsOneWidget,
      );
      expect(find.text('Note · note-1'), findsOneWidget);
    });
  });

  group('the notes holding a picture still waiting to go out', () {
    Status offline({
      List<String> owed = const [],
      AccountState accountState = AccountState.ok,
    }) => aStatus(
      health: Health.blocked,
      isOffline: true,
      lastSyncedAt: 1,
      accountState: accountState,
      notesWithPicturesOwed: owed,
      hasUndeliveredWork: owed.isNotEmpty,
    );

    testWidgets('each is named by its id head, says it is not uploaded '
        'yet, and the summary says changes are waiting', (tester) async {
      final world = _World(status: offline(owed: const ['1a2b3c4d5e']));

      await world.pump(tester);

      expect(find.text(_picturesWaiting), findsOneWidget);
      expect(find.text('Note · 1a2b3c4d'), findsOneWidget);
      expect(find.text('Not uploaded yet.'), findsOneWidget);
      expect(find.text('Open note'), findsOneWidget);
      expect(find.text(_changesWaiting), findsOneWidget);
      expect(find.text('Nothing is waiting to go out.'), findsNothing);
    });

    testWidgets('on a full account the card says it waits for space, as '
        'the tile does', (tester) async {
      final world = _World(
        status: offline(
          owed: const ['1a2b3c4d5e'],
          accountState: AccountState.full,
        ),
      );

      await world.pump(tester);

      expect(find.text('Not uploaded yet, waiting for space.'), findsOneWidget);
    });

    testWidgets('with none, there is no such section', (tester) async {
      final world = _World(status: offline());

      await world.pump(tester);

      expect(find.text(_picturesWaiting), findsNothing);
      expect(find.text('Nothing is waiting to go out.'), findsNothing);
    });

    testWidgets('the section sits between the summary and what is set '
        'aside', (tester) async {
      final world = _World(status: offline(owed: const ['note-1']));

      await world.pump(tester);

      final heading = tester.getTopLeft(find.text(_picturesWaiting)).dy;
      final card = tester.getTopLeft(find.text('Note · note-1')).dy;
      final setAside = tester.getTopLeft(find.text('What is set aside')).dy;
      check(heading).isLessThan(card);
      check(card).isLessThan(setAside);
    });

    testWidgets('Open note opens the editor on that card\'s note, under '
        'this screen\'s presence', (tester) async {
      final world = _World(
        status: offline(owed: const ['first-note', 'second-note']),
      );
      await world.pump(tester);

      await tester.tap(find.text('Open note').last);
      await tester.pumpAndSettle();

      final editor = tester.widget<NoteEditorScreen>(
        find.byType(NoteEditorScreen),
      );
      check(editor.noteId).equals('second-note');
      check(editor.presence).identicalTo(world.presence);
    });

    testWidgets('a status that no longer names a note takes its card '
        'away', (tester) async {
      final world = _World(status: offline(owed: const ['note-1', 'note-2']));
      await world.pump(tester);

      world.status = offline(owed: const ['note-2']);
      await world.presence.readStatus();
      await tester.pump();

      expect(find.text('Note · note-1'), findsNothing);
      expect(find.text('Note · note-2'), findsOneWidget);
    });

    testWidgets('the headline is the same with and without them', (
      tester,
    ) async {
      const headline = 'Offline. Your changes are saved on this device.';
      final world = _World(status: offline(owed: const ['note-1']));
      await world.pump(tester);
      expect(find.text(_picturesWaiting), findsOneWidget);
      expect(find.text(headline), findsOneWidget);

      world.status = offline();
      await world.presence.readStatus();
      await tester.pump();

      expect(find.text(headline), findsOneWidget);
    });

    testWidgets('no number of pictures is said', (tester) async {
      final world = _World(
        status: offline(owed: const ['note-1', 'note-2', 'note-3']),
      );

      await world.pump(tester);

      expect(find.text('Note · note-3'), findsOneWidget);
      final counted = RegExp(r'\d+\s+pictures?');
      expect(
        find.byWidgetPredicate(
          (widget) => widget is Text && counted.hasMatch(widget.data ?? ''),
        ),
        findsNothing,
      );
    });
  });

  group('the pictures not on this device yet', () {
    final now = DateTime.now().millisecondsSinceEpoch;
    Status missing({
      List<String> notes = const ['note-1'],
      int count = 19,
      List<String> stalled = const [],
      int? lastStallAt,
      bool offline = false,
    }) => aStatus(
      health: offline ? Health.blocked : Health.healthy,
      isOffline: offline,
      lastSyncedAt: 1,
      attachmentsNotOnDevice: count,
      notesWithPicturesNotOnDevice: notes,
      stalledPictures: stalled,
      lastStallAt: lastStallAt,
    );

    testWidgets('the headline says the two answers, and the line the '
        'count', (tester) async {
      final world = _World(status: missing());

      await world.pump(tester);

      expect(find.text(_picturesNotHere), findsOneWidget);
      expect(
        find.text('19 pictures are not on this device yet.'),
        findsOneWidget,
      );
      expect(find.text('Everything is synced'), findsNothing);
      expect(find.text(_failedReason), findsNothing);
    });

    testWidgets('the count falls as pictures land, and "synced" comes '
        'back with the last', (tester) async {
      final world = _World(status: missing());
      await world.pump(tester);

      world.status = missing(count: 7);
      await world.presence.readStatus();
      await tester.pump();
      final falling = find.text('7 pictures are not on this device yet.');
      expect(falling, findsOneWidget);
      world.status = aStatus(lastSyncedAt: 1);
      await world.presence.readStatus();
      await tester.pump();

      expect(find.text('Everything is synced'), findsOneWidget);
      expect(find.textContaining('not on this device yet'), findsNothing);
      expect(find.text(_picturesMissing), findsNothing);
    });

    testWidgets('after a failed download the line says why, what helps, '
        'and when it was tried', (tester) async {
      final world = _World(
        status: missing(
          stalled: const ['hash-1'],
          lastStallAt: now - 5 * 60 * 1000,
        ),
      );

      await world.pump(tester);

      expect(find.text(_failedReason), findsOneWidget);
      expect(find.text('Tried 5 minutes ago.'), findsOneWidget);
    });

    testWidgets('offline, the failure is not said again under the '
        'headline', (tester) async {
      final world = _World(
        status: missing(
          offline: true,
          stalled: const ['hash-1'],
          lastStallAt: now,
        ),
      );

      await world.pump(tester);

      expect(
        find.text('Offline. Your changes are saved on this device.'),
        findsOneWidget,
      );
      expect(
        find.text('19 pictures are not on this device yet.'),
        findsOneWidget,
      );
      expect(find.text(_failedReason), findsNothing);
      expect(find.textContaining('Tried'), findsNothing);
    });

    testWidgets('each note holding one is a card that says it is not '
        'downloaded yet', (tester) async {
      final world = _World(
        status: missing(notes: const ['1a2b3c4d5e', 'f6e5d4c3b2']),
      );

      await world.pump(tester);

      expect(find.text(_picturesMissing), findsOneWidget);
      expect(find.text('Note · 1a2b3c4d'), findsOneWidget);
      expect(find.text('Note · f6e5d4c3'), findsOneWidget);
      expect(find.text('Not downloaded yet.'), findsNWidgets(2));
    });

    testWidgets('a note whose picture the server did not hold when this '
        'device last asked says that and the way out; the others say not '
        'downloaded yet', (tester) async {
      final world = _World(
        status: aStatus(
          lastSyncedAt: 1,
          attachmentsNotOnDevice: 2,
          notesWithPicturesNotOnDevice: const ['1a2b3c4d5e', 'f6e5d4c3b2'],
          notesWithPicturesNotStored: const ['f6e5d4c3b2'],
        ),
      );

      await world.pump(tester);

      final notStored = find.descendant(
        of: find.ancestor(
          of: find.text('Note · f6e5d4c3'),
          matching: find.byType(RowCard),
        ),
        matching: find.text(_notStored),
      );
      expect(notStored, findsOneWidget);
      expect(find.text(_notStored), findsOneWidget);
      expect(find.text('Not downloaded yet.'), findsOneWidget);
      expect(find.text(_picturesNotHere), findsOneWidget);
      expect(find.text('Everything is synced'), findsNothing);
    });

    testWidgets('a trashed note whose picture the server does not hold '
        "names the trash's way out; an untrashed one keeps its own", (
      tester,
    ) async {
      final world = _World(
        status: aStatus(
          lastSyncedAt: 1,
          attachmentsNotOnDevice: 2,
          notesWithPicturesNotOnDevice: const ['1a2b3c4d5e', 'f6e5d4c3b2'],
          notesWithPicturesNotStored: const ['1a2b3c4d5e', 'f6e5d4c3b2'],
          trashedNotesWithPicturesNotStored: const ['f6e5d4c3b2'],
        ),
      );

      await world.pump(tester);

      final trashedCard = find.ancestor(
        of: find.text('Note · f6e5d4c3'),
        matching: find.byType(RowCard),
      );
      expect(
        find.descendant(of: trashedCard, matching: find.text(_notStoredTrash)),
        findsOneWidget,
      );
      expect(find.text(_notStoredTrash), findsOneWidget);
      expect(find.text(_notStored), findsOneWidget);
    });

    testWidgets('once the picture lands, its note leaves the section with '
        'its sentence', (tester) async {
      final world = _World(
        status: aStatus(
          lastSyncedAt: 1,
          attachmentsNotOnDevice: 1,
          notesWithPicturesNotOnDevice: const ['f6e5d4c3b2'],
          notesWithPicturesNotStored: const ['f6e5d4c3b2'],
        ),
      );
      await world.pump(tester);
      expect(find.text(_notStored), findsOneWidget);

      world.status = aStatus(lastSyncedAt: 1);
      await world.presence.readStatus();
      await tester.pump();

      expect(find.text(_notStored), findsNothing);
      expect(find.text('Everything is synced'), findsOneWidget);
    });

    testWidgets('with none, there is no such section', (tester) async {
      final world = _World(status: missing(notes: const [], count: 0));

      await world.pump(tester);

      expect(find.text(_picturesMissing), findsNothing);
    });

    testWidgets('the section sits after what waits to go out and before '
        'what is set aside', (tester) async {
      final world = _World(
        status: aStatus(
          lastSyncedAt: 1,
          notesWithPicturesOwed: const ['owed-note'],
          attachmentsNotOnDevice: 1,
          notesWithPicturesNotOnDevice: const ['missing-note'],
        ),
      );

      await world.pump(tester);

      final owed = tester.getTopLeft(find.text(_picturesWaiting)).dy;
      final heading = tester.getTopLeft(find.text(_picturesMissing)).dy;
      final card = tester.getTopLeft(find.text('Note · missing-')).dy;
      final setAside = tester.getTopLeft(find.text('What is set aside')).dy;
      check(owed).isLessThan(heading);
      check(heading).isLessThan(card);
      check(card).isLessThan(setAside);
    });

    testWidgets('Open note opens the editor on that card\'s note, under '
        'this screen\'s presence', (tester) async {
      final world = _World(
        status: missing(notes: const ['first-note', 'second-note']),
      );
      await world.pump(tester);

      await tester.tap(find.text('Open note').last);
      await tester.pumpAndSettle();

      final editor = tester.widget<NoteEditorScreen>(
        find.byType(NoteEditorScreen),
      );
      check(editor.noteId).equals('second-note');
      check(editor.presence).identicalTo(world.presence);
    });
  });

  group('Sync now shows busy while something moves', () {
    testWidgets('a status reporting activity spins it, and idle gives it '
        'back', (tester) async {
      final world = _World(
        status: aStatus(lastSyncedAt: 1, activity: Activity.downloading),
      );
      await world.pump(tester);
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      expect(find.text('Sync now'), findsNothing);

      world.status = aStatus(lastSyncedAt: 1);
      await world.presence.readStatus();
      await tester.pump();

      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(find.text('Sync now'), findsOneWidget);
    });

    testWidgets('an activity on a status that is not healthy does not '
        'spin it', (tester) async {
      final world = _World(
        status: aStatus(
          health: Health.blocked,
          isOffline: true,
          activity: Activity.uploading,
        ),
      );

      await world.pump(tester);

      expect(find.text('Sync now'), findsOneWidget);
    });

    testWidgets('a scheduled pass in flight with nothing moving leaves the '
        'button', (tester) async {
      final world = _World(passInFlight: true);

      await world.pump(tester);

      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(find.text('Sync now'), findsOneWidget);
    });
  });

  group('the copy banner the list draws', () {
    final copyKept = find.text(
      copyNoticeSentence(NoticeCause.deletedElsewhere),
    );

    testWidgets('a copy kept and not acknowledged is said at the top, above '
        'the summary', (tester) async {
      final world = _World(notices: const [_copyNotice]);

      await world.pump(tester);

      expect(copyKept, findsOneWidget);
      final banner = tester.getTopLeft(copyKept).dy;
      final summary = tester.getTopLeft(find.text('Sync now')).dy;
      check(banner).isLessThan(summary);
    });

    testWidgets('with no copy kept there is no banner', (tester) async {
      final world = _World();

      await world.pump(tester);

      expect(find.text(reviewLabel), findsNothing);
      expect(find.text(notNowLabel), findsNothing);
    });

    testWidgets('a notice raised while the screen is up raises it', (
      tester,
    ) async {
      final world = _World();
      await world.pump(tester);
      expect(copyKept, findsNothing);

      world.notices = const [_copyNotice];
      await world.presence.readNotices();
      await tester.pump();

      expect(copyKept, findsOneWidget);
    });

    testWidgets('Not now hides it for this run and tells the core '
        'nothing', (tester) async {
      final world = _World(notices: const [_copyNotice]);
      await world.pump(tester);

      await tester.tap(find.text(notNowLabel));
      await tester.pump();

      expect(copyKept, findsNothing);
      check(
        world.core.commands.whereType<Command_AcknowledgeNotice>(),
        because: 'acknowledging destroys the only record of the copy',
      ).isEmpty();
    });

    testWidgets('Review opens the copy review through the run this screen '
        'was handed, for as long as the review is up', (tester) async {
      final run = CoveringRun();
      final world = _World(notices: const [_copyNotice]);
      await world.pump(tester, run: run.call);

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

  group('the system bars', () {
    /// More rows than the screen holds, so the page scrolls.
    final rows = [
      for (var row = 0; row < 12; row++) aHeldRow(recordId: 'record-$row'),
    ];

    testWidgets('scrolled to its end, the last row ends above the '
        'navigation bar', (tester) async {
      _phone(tester);
      await _World(held: rows).pump(tester);

      await _scrollToTheEnd(tester);

      _checkClearOfTheBars(tester);
    });

    testWidgets('sideways, the page keeps clear of a side bar', (tester) async {
      _phone(tester, sideways: true);
      await _World(held: rows).pump(tester);

      await _scrollToTheEnd(tester);

      _checkClearOfTheBars(tester);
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

/// Scrolls the page to its end, where its last row comes to rest. A
/// lazy list knows its end only once it has laid it out, so the jump is
/// repeated until the end stops moving. Fixed pumps, as [_World.pump]
/// says why.
Future<void> _scrollToTheEnd(WidgetTester tester) async {
  final page = tester.state<ScrollableState>(find.byType(Scrollable).first);
  do {
    page.position.jumpTo(page.position.maxScrollExtent);
    await tester.pump();
  } while (page.position.pixels < page.position.maxScrollExtent);
}

/// Every line, button and row the page has laid out lies wholly beside
/// and above the system bars. Its top is not checked: a line scrolled
/// past rests under the app bar, which is the page's own.
void _checkClearOfTheBars(WidgetTester tester) {
  final ratio = tester.view.devicePixelRatio;
  final bars = tester.view.padding;
  final screen = tester.view.physicalSize / ratio;
  final page = find.byType(Scrollable).first;
  for (final type in [RichText, ButtonStyleButton, RowCard]) {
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

/// A copy kept of an edit owed on a note deleted for good elsewhere.
const _copyNotice = Notice(
  noteId: 'note-1',
  copyId: 'copy-1',
  cause: NoticeCause.deletedElsewhere,
);

const _picturesWaiting = 'Pictures waiting to go out';

const _picturesMissing = 'Pictures not on this device yet';

const _picturesNotHere =
    'Your changes are on the server. Some pictures are not on this device '
    'yet.';

const _failedReason =
    'The connection stopped while they were downloading. They will '
    'download when the connection is better.';

const _notStored =
    'Not on the server when this device last asked. If the device that '
    'added it is gone, delete the picture in the note.';

const _notStoredTrash =
    'Not on the server when this device last asked. The note is in the '
    'trash: restore it and delete the picture, or delete the note forever.';

const _changesWaiting = 'Changes made here have not reached the server yet.';

const _headlineWaiting = 'Changes waiting to be sent';

const _nothingIsSetAside =
    'No record is held, and none arrived that could not be read.';

final class _World {
  _World({
    Status? status,
    this.held = const [],
    this.quarantined = const [],
    this.nextPassAt,
    this.lastTriedAt,
    this.refusal,
    this.refusingHeldRows,
    this.syncNow,
    this.notices = const [],
    this.passInFlight = false,
  }) : status = status ?? aStatus(lastSyncedAt: 1);

  /// What the schedule says of a record pass: one the schedule sent may
  /// be in flight while nothing moves.
  final bool passInFlight;

  Status status;

  /// The copies kept and not yet acknowledged, as the core answers them.
  List<Notice> notices;
  List<HeldRow> held;
  List<QuarantinedRow> quarantined;
  final DateTime? nextPassAt;

  /// When the schedule says the last pass started.
  final DateTime? lastTriedAt;
  final Failure? refusal;
  final Failure? refusingHeldRows;

  /// The pass the presence hands the screen. The default is the core's
  /// own, which no assertion can tell from a pass sent past the guard;
  /// a test about the guard gives one that can be.
  final Future<void> Function()? syncNow;

  late final FakeCoreClient core = FakeCoreClient(
    answering: (command) => switch (command) {
      Command_Status() => Reply.status(status: status),
      Command_Notices() => Reply.notices(notices: notices),
      Command_Schedule() => Reply.schedule(
        schedule: Schedule(
          nextPassAt: nextPassAt?.millisecondsSinceEpoch,
          passInFlight: passInFlight,
          lastTriedAt: lastTriedAt?.millisecondsSinceEpoch,
        ),
      ),
      Command_HeldRows() when refusingHeldRows != null => Reply.refused(
        failure: refusingHeldRows!,
      ),
      Command_OpenNote() => const Reply.done(),
      Command_Note() => Reply.noteRead(note: aNote()),
      Command_HeldRows() => Reply.heldRows(
        held: held,
        quarantined: quarantined,
      ),
      Command_SyncPass() || Command_SyncNow() when refusal != null =>
        Reply.refused(failure: refusal!),
      Command_SyncPass() || Command_SyncNow() => const Reply.accepted(),
      _ => const Reply.done(),
    },
  );

  late final SyncPresence presence = SyncPresence(
    core: core,
    syncNow: syncNow ?? core.syncNow,
  );

  /// The screen, handed [run] as the host's that pushed it.
  Future<void> pump(WidgetTester tester, {RunCovered run = justRun}) async {
    addTearDown(core.close);
    addTearDown(presence.dispose);
    await presence.readStatus();
    await presence.readNotices();
    await tester.pumpWidget(
      MaterialApp(
        home: SyncScreen(presence: presence, runCovered: run),
      ),
    );
    // A fixed pump and not `pumpAndSettle`: the countdown schedules a
    // frame every second, which `pumpAndSettle` would wait out until it
    // timed out.
    await tester.pump();
    await tester.pump();
  }
}
