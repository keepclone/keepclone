import 'package:checks/checks.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/sync/domain/outbox_hold.dart';
import 'package:keepclone/sync/domain/quarantined_record.dart';
import 'package:keepclone/sync/domain/record_attention.dart';
import 'package:keepclone/sync/domain/record_kind.dart';
import 'package:keepclone/sync/domain/sync_severity.dart';
import 'package:keepclone/sync/domain/sync_status.dart';
import 'package:keepclone/sync/domain/unreadable_record.dart';
import 'package:keepclone/sync/presentation/record_attention_text.dart';

final now = DateTime.utc(2026, 8, 13, 12);

SyncSeverity severityOfKind(RecordKind kind) => switch (kind) {
  RecordKind.note || RecordKind.labels => SyncSeverity.local,
  RecordKind.settings || RecordKind.devices => SyncSeverity.systemic,
};

OutboxHoldDetail heldRow(
  OutboxHold hold, {
  String recordId = 'note-1',
  RecordKind kind = RecordKind.note,
  String? errorType,
}) => OutboxHoldDetail(
  recordId: recordId,
  kind: kind,
  hold: hold,
  errorType: errorType,
);

QuarantineDetail quarantinedVersion(
  String errorType, {
  String recordId = 'note-1',
  int seq = 7,
  RecordKind? kind = RecordKind.note,
}) => QuarantineDetail(
  seq: seq,
  recordId: recordId,
  kind: kind,
  errorType: errorType,
  failedInAppVersion: '1.0.0',
);

SyncStatus statusOf({
  List<OutboxHoldDetail> held = const [],
  List<QuarantineDetail> quarantined = const [],
  List<String>? waitingForRoom,
}) => SyncStatus.from(
  now: now,
  watchingSince: now,
  staleAfter: const Duration(hours: 24),
  stuckAfter: const Duration(days: 7),
  activity: SyncActivity.idle,
  lastSuccessfulSync: now,
  pendingChanges: held.length,
  held: held,
  quarantined: quarantined,
  updateRequired: false,
  accountFull: waitingForRoom != null,
  waitingRecordIds: waitingForRoom ?? const [],
  lastAttemptFailed: false,
  lastAttemptUnreachable: false,
  undeliveredAttachmentBytes: false,
  severityOf: severityOfKind,
);

void main() {
  group('grouping', () {
    test('a record held on both sides is one entry, not two', () {
      final status = statusOf(
        held: [heldRow(OutboxHold.frozenByQuarantine)],
        quarantined: [quarantinedVersion(undecryptableEnvelope)],
      );

      final records = recordsNeedingAttention(status);

      check(records).length.equals(1);
      check(records.single.recordId).equals('note-1');
      check(records.single.held).length.equals(1);
      check(records.single.quarantined).length.equals(1);
    });

    test('held records come first, then the ones only quarantined', () {
      final status = statusOf(
        held: [heldRow(OutboxHold.conflict, recordId: 'note-held')],
        quarantined: [
          quarantinedVersion(malformedPayload, recordId: 'note-broken'),
        ],
      );

      final records = recordsNeedingAttention(status);

      check(records.map((record) => record.recordId)) //
          .deepEquals(['note-held', 'note-broken']);
    });

    test('a record its own domain is holding is not listed', () {
      // Nothing has gone wrong with it: the user is typing in it
      // (`doc/adr/0030-versions-arriving-under-a-live-editor.md`).
      final status = statusOf(held: [heldRow(OutboxHold.frozenByOwningDomain)]);

      check(recordsNeedingAttention(status)).isEmpty();
    });

    test('but the record itself can still be asked about', () {
      // The editor is the one surface that reports that hold.
      final status = statusOf(held: [heldRow(OutboxHold.frozenByOwningDomain)]);

      final record = attentionFor(status, 'note-1');

      check(
        record,
      ).isNotNull().has((it) => it.isHeldByItsDomain, 'own domain').isTrue();
    });

    test('a record with nothing outstanding is null', () {
      check(attentionFor(statusOf(), 'note-1')).isNull();
    });

    test('the kind comes from whichever side knows it', () {
      final fromTheRow = statusOf(
        held: [heldRow(OutboxHold.conflict, kind: RecordKind.labels)],
      );
      final fromTheVersion = statusOf(
        quarantined: [
          quarantinedVersion(unknownKind, kind: RecordKind.settings),
        ],
      );

      check(recordsNeedingAttention(fromTheRow).single.kind) //
          .equals(RecordKind.labels);
      check(recordsNeedingAttention(fromTheVersion).single.kind) //
          .equals(RecordKind.settings);
    });

    test('a version that failed before it could say has no kind', () {
      final status = statusOf(
        quarantined: [quarantinedVersion(malformedEnvelope, kind: null)],
      );

      check(recordsNeedingAttention(status).single.kind).isNull();
    });
  });

  group('what the record allows', () {
    RecordAttention only(SyncStatus status) =>
        recordsNeedingAttention(status).single;

    test('a quarantined version freezes the record', () {
      final status = statusOf(
        quarantined: [quarantinedVersion(undecryptableEnvelope)],
      );

      check(only(status).isFrozen).isTrue();
    });

    test('a record this build may not write is frozen too', () {
      final status = statusOf(held: [heldRow(OutboxHold.needsANewerWriter)]);

      check(only(status).isFrozen).isTrue();
    });

    test('a fork does not freeze it: the text is still this device\'s', () {
      final status = statusOf(held: [heldRow(OutboxHold.conflict)]);

      check(only(status).isFrozen).isFalse();
      check(only(status).hasWaitingEdit).isTrue();
    });

    test('a record its domain is holding is writable — that is the point', () {
      final status = statusOf(held: [heldRow(OutboxHold.frozenByOwningDomain)]);

      final record = attentionFor(status, 'note-1');

      check(record).isNotNull()
        ..has((it) => it.isFrozen, 'frozen').isFalse()
        ..has((it) => it.hasWaitingEdit, 'waiting edit').isTrue();
    });

    test('retry is offered for a fork and for a refusal', () {
      for (final hold in [
        OutboxHold.conflict,
        OutboxHold.rejectedPermanently,
      ]) {
        check(
          only(statusOf(held: [heldRow(hold)])).canRetry,
          because: hold.name,
        ).isTrue();
      }
    });

    test('and for nothing else, because nothing else it would fix', () {
      final elsewhere = [
        OutboxHold.frozenByQuarantine,
        OutboxHold.frozenByOwningDomain,
        OutboxHold.needsANewerWriter,
      ];
      for (final hold in elsewhere) {
        final status = statusOf(held: [heldRow(hold)]);
        final record = attentionFor(status, 'note-1');

        check(record, because: hold.name) //
            .isNotNull()
            .has((it) => it.canRetry, 'canRetry')
            .isFalse();
      }
    });

    test('a record held inbound cannot be retried out of it', () {
      // The row would be re-queued and held again on the next pass, so the
      // button would report success and change nothing.
      final status = statusOf(
        held: [heldRow(OutboxHold.rejectedPermanently)],
        quarantined: [quarantinedVersion(undecryptableEnvelope)],
      );

      check(only(status).canRetry).isFalse();
    });

    test('a newer row waiting behind a held one is said, not discarded', () {
      final status = statusOf(
        held: [
          heldRow(OutboxHold.rejectedPermanently),
          heldRow(OutboxHold.conflict),
        ],
      );

      check(only(status).isSuperseded).isTrue();
      check(
        only(statusOf(held: [heldRow(OutboxHold.conflict)])).isSuperseded,
      ).isFalse();
    });
  });

  group('a record waiting for room on a full account', () {
    test('is marked quietly, with a sentence of its own', () {
      final status = statusOf(waitingForRoom: ['note-1', 'note-2']);

      check(waitingMessagesFor(status)).deepEquals({
        'note-1': 'Not synced: your account is out of storage.',
        'note-2': 'Not synced: your account is out of storage.',
      });
    });

    test('keeps the held marker where a record has one', () {
      final status = statusOf(
        held: [heldRow(OutboxHold.conflict, recordId: 'note-1')],
        waitingForRoom: ['note-1', 'note-2'],
      );

      check(waitingMessagesFor(status).keys).deepEquals(['note-2']);
      check(attentionMessagesFor(status).keys).deepEquals(['note-1']);
    });

    test('is not marked at all on an account with room', () {
      check(waitingMessagesFor(statusOf())).isEmpty();
    });
  });
}
