import 'package:checks/checks.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/notes/domain/note_attachment.dart';
import 'package:keepclone/sync/domain/account_storage.dart';
import 'package:keepclone/sync/domain/outbox_hold.dart';
import 'package:keepclone/sync/domain/record_kind.dart';
import 'package:keepclone/sync/domain/unreadable_record.dart';
import 'package:keepclone/sync/presentation/sync_screen.dart';

import '../support/test_harness.dart';

/// Puts a real outbox row on the note and holds it, which is the only way
/// one exists: an edit was made, the queue took its snapshot, and the gate
/// set the row aside.
Future<void> holdTheNotesRow(
  TestHarness harness,
  String noteId,
  OutboxHold hold, {
  String? errorType,
}) async {
  await harness.snapshotQueue.flushAll();
  final rows = await harness.syncRepository.outboxRows();
  final mine = rows.where((row) => row.recordId == noteId);
  final localIds = mine.map((row) => row.localId);
  await harness.syncRepository.holdRows(localIds, hold, errorType: errorType);
}

Future<void> quarantineAVersion(
  TestHarness harness,
  String recordId, {
  String errorType = undecryptableEnvelope,
  RecordKind? kind = RecordKind.note,
  int seq = 4,
}) => harness.quarantine.hold(
  seq: seq,
  recordId: recordId,
  kind: kind,
  clientChangeId: 'change-$seq',
  envelope: '{}',
  errorType: errorType,
  failedInAppVersion: '1.0.0',
);

/// Reads whatever the app last put on the clipboard, without a platform.
String? Function() interceptClipboard(WidgetTester tester) {
  String? copied;
  tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
    SystemChannels.platform,
    (call) async {
      if (call.method == 'Clipboard.setData') {
        final arguments = call.arguments as Map<Object?, Object?>;
        copied = arguments['text'] as String?;
      }
      return null;
    },
  );
  addTearDown(
    () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      null,
    ),
  );
  return () => copied;
}

void main() {
  Future<void> show(WidgetTester tester, TestHarness harness) async {
    await harness.syncModule.refreshStatus();
    await tester.pumpWidget(harness.wrap(const SyncScreen()));
    await tester.pumpAndSettle();
  }

  testWithHarness('a settled device is told so in both directions', (
    tester,
    harness,
  ) async {
    await show(tester, harness);

    expect(find.text('Nothing is waiting to go out.'), findsOne);
    expect(find.textContaining('No record is held'), findsOne);
    // Inbound has nothing to warn about while sync is healthy.
    expect(find.textContaining('may not be showing the latest'), findsNothing);
  });

  testWithHarness('the outbound impact counts what has not gone out', (
    tester,
    harness,
  ) async {
    await harness.noteService.createNote();
    await harness.snapshotQueue.flushAll();

    await show(tester, harness);

    expect(
      find.text('1 change made here has not reached the server yet.'),
      findsOne,
    );
  });

  testWithHarness('a device that cannot pull is told what that costs it', (
    tester,
    harness,
  ) async {
    // The outbox is empty and the screen still has news: "nothing is
    // waiting to go out" beside "this device may not be showing the latest"
    // is the pair that had no sentence before.
    await quarantineAVersion(harness, 'record-1');

    await show(tester, harness);

    expect(find.text('Nothing is waiting to go out.'), findsOne);
    expect(
      find.textContaining('notes from your other devices may be missing'),
      findsOne,
    );
  });

  testWithHarness('the next attempt is not counted down with no loop running', (
    tester,
    harness,
  ) async {
    // The harness has no session, so the scheduler is suspended and there
    // is no instant to name. Nothing ticks.
    await show(tester, harness);

    expect(find.textContaining('Next attempt'), findsNothing);
    expect(find.text('Sync now'), findsOne);
  });

  testWithHarness('says how many pictures are not on this device yet, and '
      'counts them down as they arrive without leaving the screen', (
    tester,
    harness,
  ) async {
    harness.syncModule.reportAttachmentsNotOnDevice(3);
    await show(tester, harness);

    expect(find.text('3 pictures are not on this device yet.'), findsOne);

    harness.syncModule.reportAttachmentsNotOnDevice(1);
    await tester.pump();

    expect(find.text('1 picture is not on this device yet.'), findsOne);

    harness.syncModule.reportAttachmentsNotOnDevice(0);
    await tester.pump();

    expect(find.textContaining('not on this device yet'), findsNothing);
  });

  testWithHarness('says nothing about pictures where nothing counts them', (
    tester,
    harness,
  ) async {
    // No session, or a build that fetches only what it draws: the count is
    // null, which is not the same as none being missing.
    await show(tester, harness);

    expect(find.textContaining('not on this device yet'), findsNothing);
  });

  testWithHarness('a held row names the record, its kind and why', (
    tester,
    harness,
  ) async {
    final note = await harness.noteService.createNote();
    await holdTheNotesRow(harness, note.id, OutboxHold.conflict);

    await show(tester, harness);

    expect(find.textContaining('Note · ${note.id.substring(0, 8)}'), findsOne);
    expect(find.textContaining('waiting behind a newer version'), findsOne);
  });

  testWithHarness('a refused row carries the code the server gave', (
    tester,
    harness,
  ) async {
    final note = await harness.noteService.createNote();
    await holdTheNotesRow(
      harness,
      note.id,
      OutboxHold.rejectedPermanently,
      errorType: 'content_too_large',
    );

    await show(tester, harness);

    expect(find.textContaining('content_too_large'), findsOne);
  });

  testWithHarness('a quarantined version is listed with its own reason', (
    tester,
    harness,
  ) async {
    await quarantineAVersion(
      harness,
      'record-1',
      errorType: newerPayloadGeneration,
    );

    await show(tester, harness);

    expect(find.textContaining('data from a newer app version'), findsOne);
    expect(find.textContaining('needs an update to be shown'), findsOne);
  });

  testWithHarness('a record held on both sides is one card, not two', (
    tester,
    harness,
  ) async {
    final note = await harness.noteService.createNote();
    await holdTheNotesRow(harness, note.id, OutboxHold.frozenByQuarantine);
    await quarantineAVersion(harness, note.id);

    await show(tester, harness);

    expect(find.byType(Card), findsOne);
    expect(find.textContaining('could not read'), findsOne);
    expect(find.textContaining('does not have the key'), findsOne);
  });

  testWithHarness('a row held by its owning domain is not here at all', (
    tester,
    harness,
  ) async {
    // Nothing has gone wrong with it — the user is typing in it — so the
    // screen of things needing attention is the wrong place to report it
    // (`doc/adr/0030-versions-arriving-under-a-live-editor.md`).
    final note = await harness.noteService.createNote();
    await holdTheNotesRow(harness, note.id, OutboxHold.frozenByOwningDomain);

    await show(tester, harness);

    expect(find.textContaining('No record is held'), findsOne);
    expect(find.byType(Card), findsNothing);
  });

  testWithHarness('retry is offered for a fork and drops what was held', (
    tester,
    harness,
  ) async {
    final note = await harness.noteService.createNote();
    await holdTheNotesRow(harness, note.id, OutboxHold.conflict);

    await show(tester, harness);
    await tester.tap(find.text('Retry'));
    await tester.pumpAndSettle();

    // The row is gone and the record is dirty again, so the next flush
    // assembles it from the domain tables as it stands now
    // (`doc/adr/0028-outbox-gate.md` §5).
    check(await harness.syncRepository.heldRowCount()).equals(0);
    expect(find.textContaining('goes out again with the next sync'), findsOne);
    expect(find.textContaining('No record is held'), findsOne);

    await harness.snapshotQueue.flushAll();
  });

  testWithHarness('retry is not offered where it would change nothing', (
    tester,
    harness,
  ) async {
    // The record's inbound side is held, so a re-queued row is held again
    // on the next pass.
    final note = await harness.noteService.createNote();
    await holdTheNotesRow(harness, note.id, OutboxHold.frozenByQuarantine);
    await quarantineAVersion(harness, note.id);

    await show(tester, harness);

    expect(find.text('Retry'), findsNothing);
    expect(find.text('Copy detail'), findsOne);
  });

  testWithHarness('the detail is copyable, and carries no note text', (
    tester,
    harness,
  ) async {
    final note = await harness.noteService.createNote();
    await harness.noteService.updateTitle(note.id, 'the diary entry');
    await holdTheNotesRow(
      harness,
      note.id,
      OutboxHold.rejectedPermanently,
      errorType: 'content_too_large',
    );
    final copiedText = interceptClipboard(tester);

    await show(tester, harness);
    await tester.tap(find.text('Copy detail'));
    await tester.pumpAndSettle();

    final copied = copiedText();
    check(copied).isNotNull()
      ..contains(note.id)
      ..contains('content_too_large')
      ..not((it) => it.contains('diary'));
    expect(find.textContaining('Detail copied'), findsOne);
  });

  testWithHarness('offers no control to reclaim storage', (
    tester,
    harness,
  ) async {
    // Nothing infers what to delete any more: a picture removed is deleted
    // then, so there is nothing for a person to ask for here.
    await show(tester, harness);

    expect(find.textContaining('eclaim'), findsNothing);
  });

  testWithHarness('a newer row waiting behind a held one is said in words', (
    tester,
    harness,
  ) async {
    // Not a discard button: the engine drops the older row the moment the
    // newer one is delivered, and a discard the user could press would only
    // cancel an undelivered edit (`doc/adr/0028-outbox-gate.md` §5).
    final note = await harness.noteService.createNote();
    await harness.snapshotQueue.flushAll();
    await harness.noteService.updateTitle(note.id, 'edited again');
    await holdTheNotesRow(harness, note.id, OutboxHold.conflict);

    await show(tester, harness);

    expect(find.textContaining('A newer version of this record'), findsOne);
    expect(find.text('Discard'), findsNothing);
  });

  group('what the account stores', () {
    testWithHarness('says nothing before a read has come back', (
      tester,
      harness,
    ) async {
      await show(tester, harness);

      expect(find.textContaining(' used'), findsNothing);
      expect(find.byType(LinearProgressIndicator), findsNothing);
    });

    testWithHarness('is used of its limit over a bar', (tester, harness) async {
      harness.syncModule.reportAccountStorage(
        full: false,
        figure: const AccountStorageFigure(
          totalBytes: 412 * 1024 * 1024,
          limitBytes: 1024 * 1024 * 1024,
        ),
      );

      await show(tester, harness);

      expect(find.text('412 MB of 1 GB used'), findsOne);
      final bar = tester.widget<LinearProgressIndicator>(
        find.byType(LinearProgressIndicator),
      );
      check(bar.value).isNotNull().isGreaterThan(0.4);
      check(bar.color).equals(
        Theme.of(tester.element(find.byType(SyncScreen))).colorScheme.primary,
      );
    });

    testWithHarness('is used alone, with no bar, when nothing bounds the '
        'account', (tester, harness) async {
      harness.syncModule.reportAccountStorage(
        full: false,
        figure: const AccountStorageFigure(totalBytes: 412 * 1024 * 1024),
      );

      await show(tester, harness);

      expect(find.text('412 MB used'), findsOne);
      expect(find.byType(LinearProgressIndicator), findsNothing);
    });
  });

  testWithHarness('a full account says so, how to free space, and draws its '
      'bar in the error colour', (tester, harness) async {
    harness.syncModule.reportAccountStorage(
      full: true,
      figure: const AccountStorageFigure(
        totalBytes: 1024 * 1024 * 1024,
        limitBytes: 1024 * 1024 * 1024,
      ),
    );

    await show(tester, harness);

    expect(find.text('Your account is out of storage.'), findsOne);
    expect(
      find.text(
        'Changes wait on this device until there is room. Free space: delete '
        'notes or pictures you no longer need, and empty the trash.',
      ),
      findsOne,
    );
    expect(find.text('1 GB of 1 GB used'), findsOne);
    final bar = tester.widget<LinearProgressIndicator>(
      find.byType(LinearProgressIndicator),
    );
    check(bar.color).equals(
      Theme.of(tester.element(find.byType(SyncScreen))).colorScheme.error,
    );
    // It still pulls, so nothing is claimed about what came in.
    expect(find.textContaining('may not be showing the latest'), findsNothing);
    expect(find.textContaining('may be missing'), findsNothing);
  });

  testWithHarness('a note holding a picture too large for the server gets a '
      'card of its own, which opens the note', (tester, harness) async {
    final note = await harness.noteService.createNote();
    final address = 'd' * 64;
    await harness.noteService.attach(
      note.id,
      NoteAttachment(
        ciphertextHash: address,
        mime: 'image/png',
        width: 40,
        height: 30,
      ),
    );
    await harness.services.blobStore.storeAttached(
      ciphertextHash: address,
      bytes: const [1, 2, 3],
    );
    await harness.services.blobStore.markTooLarge(address);

    await show(tester, harness);

    expect(find.text('Note · ${note.id.substring(0, 8)}'), findsOne);
    expect(
      find.text(
        '1 picture is too large for this server. Delete it from its note.',
      ),
      findsOne,
    );
    expect(find.textContaining('No record is held'), findsNothing);

    await tester.tap(find.text('Open note'));
    await tester.pumpAndSettle();

    check(
      harness.openedRecords,
    ).deepEquals([(kind: RecordKind.note, recordId: note.id)]);
  });
}
