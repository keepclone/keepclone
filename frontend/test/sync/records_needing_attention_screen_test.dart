import 'package:checks/checks.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/sync/domain/outbox_hold.dart';
import 'package:keepclone/sync/domain/record_kind.dart';
import 'package:keepclone/sync/domain/unreadable_record.dart';
import 'package:keepclone/sync/presentation/records_needing_attention_screen.dart';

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
    await tester.pumpWidget(
      harness.wrap(const RecordsNeedingAttentionScreen()),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('nothing held says so, and says what that means', (tester) async {
    final harness = TestHarness();

    await show(tester, harness);

    expect(find.textContaining('Nothing is held'), findsOne);
    expect(find.textContaining('has reached the server'), findsOne);

    await tearDownHarness(tester, harness);
  });

  testWidgets('a held row names the record, its kind and why', (tester) async {
    final harness = TestHarness();
    final note = await harness.noteService.createNote();
    await holdTheNotesRow(harness, note.id, OutboxHold.conflict);

    await show(tester, harness);

    expect(find.textContaining('Note · ${note.id.substring(0, 8)}'), findsOne);
    expect(find.textContaining('waiting behind a newer version'), findsOne);

    await tearDownHarness(tester, harness);
  });

  testWidgets('a refused row carries the code the server gave', (tester) async {
    final harness = TestHarness();
    final note = await harness.noteService.createNote();
    await holdTheNotesRow(
      harness,
      note.id,
      OutboxHold.rejectedPermanently,
      errorType: 'content_too_large',
    );

    await show(tester, harness);

    expect(find.textContaining('content_too_large'), findsOne);

    await tearDownHarness(tester, harness);
  });

  testWidgets('a quarantined version is listed with its own reason', (
    tester,
  ) async {
    final harness = TestHarness();
    await quarantineAVersion(
      harness,
      'record-1',
      errorType: newerPayloadGeneration,
    );

    await show(tester, harness);

    expect(find.textContaining('data from a newer app version'), findsOne);
    expect(find.textContaining('needs an update to be shown'), findsOne);

    await tearDownHarness(tester, harness);
  });

  testWidgets('a record held on both sides is one card, not two', (
    tester,
  ) async {
    final harness = TestHarness();
    final note = await harness.noteService.createNote();
    await holdTheNotesRow(harness, note.id, OutboxHold.frozenByQuarantine);
    await quarantineAVersion(harness, note.id);

    await show(tester, harness);

    expect(find.byType(Card), findsOne);
    expect(find.textContaining('could not read'), findsOne);
    expect(find.textContaining('does not have the key'), findsOne);

    await tearDownHarness(tester, harness);
  });

  testWidgets('a row held by its owning domain is not here at all', (
    tester,
  ) async {
    // Nothing has gone wrong with it — the user is typing in it — so the
    // screen of things needing attention is the wrong place to report it
    // (`doc/adr/0030-versions-arriving-under-a-live-editor.md`).
    final harness = TestHarness();
    final note = await harness.noteService.createNote();
    await holdTheNotesRow(harness, note.id, OutboxHold.frozenByOwningDomain);

    await show(tester, harness);

    expect(find.textContaining('Nothing is held'), findsOne);
    expect(find.byType(Card), findsNothing);

    await tearDownHarness(tester, harness);
  });

  testWidgets('retry is offered for a fork and drops what was held', (
    tester,
  ) async {
    final harness = TestHarness();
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
    expect(find.textContaining('Nothing is held'), findsOne);

    await harness.snapshotQueue.flushAll();
    await tearDownHarness(tester, harness);
  });

  testWidgets('retry is not offered where it would change nothing', (
    tester,
  ) async {
    // The record's inbound side is held, so a re-queued row is held again
    // on the next pass.
    final harness = TestHarness();
    final note = await harness.noteService.createNote();
    await holdTheNotesRow(harness, note.id, OutboxHold.frozenByQuarantine);
    await quarantineAVersion(harness, note.id);

    await show(tester, harness);

    expect(find.text('Retry'), findsNothing);
    expect(find.text('Copy detail'), findsOne);

    await tearDownHarness(tester, harness);
  });

  testWidgets('the detail is copyable, and carries no note text', (
    tester,
  ) async {
    final harness = TestHarness();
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

    await tearDownHarness(tester, harness);
  });

  testWidgets('a newer row waiting behind a held one is said in words', (
    tester,
  ) async {
    // Not a discard button: the engine drops the older row the moment the
    // newer one is delivered, and a discard the user could press would only
    // cancel an undelivered edit (`doc/adr/0028-outbox-gate.md` §5).
    final harness = TestHarness();
    final note = await harness.noteService.createNote();
    await harness.snapshotQueue.flushAll();
    await harness.noteService.updateTitle(note.id, 'edited again');
    await holdTheNotesRow(harness, note.id, OutboxHold.conflict);

    await show(tester, harness);

    expect(find.textContaining('A newer version of this record'), findsOne);
    expect(find.text('Discard'), findsNothing);

    await tearDownHarness(tester, harness);
  });
}
