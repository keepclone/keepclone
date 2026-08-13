import 'package:checks/checks.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/sync/domain/outbox_hold.dart';
import 'package:keepclone/sync/domain/quarantined_record.dart';
import 'package:keepclone/sync/domain/record_kind.dart';
import 'package:keepclone/sync/domain/sync_severity.dart';
import 'package:keepclone/sync/domain/sync_status.dart';
import 'package:keepclone/sync/domain/unreadable_record.dart';
import 'package:keepclone/sync/presentation/sync_status_text.dart';

final now = DateTime.utc(2026, 8, 13, 12);
const staleAfter = Duration(hours: 24);

/// The severity the four shipped handlers declare, without building them:
/// that they declare these is `record_gateway_test.dart`'s to assert, and
/// this file is about what the derivation does with the answer.
SyncSeverity severityOfKind(RecordKind kind) => switch (kind) {
  RecordKind.note || RecordKind.labels => SyncSeverity.local,
  RecordKind.settings || RecordKind.devices => SyncSeverity.systemic,
};

OutboxHoldDetail heldRow(
  OutboxHold hold, {
  RecordKind kind = RecordKind.note,
}) => OutboxHoldDetail(recordId: 'record-1', kind: kind, hold: hold);

QuarantineDetail quarantined(String errorType, {RecordKind? kind}) =>
    QuarantineDetail(
      seq: 7,
      recordId: 'record-1',
      kind: kind,
      errorType: errorType,
      failedInAppVersion: '1.0.0',
    );

SyncStatus statusOf({
  DateTime? lastSuccessfulSync,
  DateTime? watchingSince,
  int pendingChanges = 0,
  List<OutboxHoldDetail> held = const [],
  List<QuarantineDetail> quarantined = const [],
  bool updateRequired = false,
  bool lastAttemptFailed = false,
  bool lastAttemptUnreachable = false,
}) => SyncStatus.from(
  now: now,
  watchingSince: watchingSince ?? now,
  staleAfter: staleAfter,
  lastSuccessfulSync: lastSuccessfulSync,
  pendingChanges: pendingChanges,
  held: held,
  quarantined: quarantined,
  updateRequired: updateRequired,
  lastAttemptFailed: lastAttemptFailed,
  lastAttemptUnreachable: lastAttemptUnreachable,
  severityOf: severityOfKind,
);

void main() {
  group('the state', () {
    test('nothing outstanding reads as synced', () {
      final status = statusOf(lastSuccessfulSync: now);

      check(status.state).equals(SyncState.synced);
      check(status.remedy).equals(SyncRemedy.none);
    });

    test('a queued change reads as waiting', () {
      final status = statusOf(lastSuccessfulSync: now, pendingChanges: 3);

      check(status.state).equals(SyncState.waiting);
      check(status.pendingChanges).equals(3);
    });

    test('being offline reads as waiting while the last success is recent', () {
      final status = statusOf(
        lastSuccessfulSync: now.subtract(const Duration(hours: 23)),
        lastAttemptUnreachable: true,
      );

      check(status.state).equals(SyncState.waiting);
    });

    test('being offline reads as attention once a day has passed', () {
      final status = statusOf(
        lastSuccessfulSync: now.subtract(const Duration(hours: 25)),
        lastAttemptUnreachable: true,
      );

      check(status.state).equals(SyncState.attention);
    });

    test('a day without a sync reads as attention with nothing queued', () {
      final status = statusOf(
        lastSuccessfulSync: now.subtract(const Duration(days: 7)),
      );

      check(status.state).equals(SyncState.attention);
      check(status.pendingChanges).equals(0);
      check(status.isStale).isTrue();
    });

    test('a device that has never synced is stale a day after it started', () {
      final recent = statusOf(
        watchingSince: now.subtract(const Duration(hours: 23)),
      );
      final old = statusOf(
        watchingSince: now.subtract(const Duration(hours: 25)),
      );

      check(recent.state).equals(SyncState.synced);
      check(old.state).equals(SyncState.attention);
    });

    test('a failure that is not connectivity reads as attention', () {
      final status = statusOf(lastSuccessfulSync: now, lastAttemptFailed: true);

      check(status.state).equals(SyncState.attention);
    });

    test('held rows read as attention', () {
      final status = statusOf(
        lastSuccessfulSync: now,
        held: [heldRow(OutboxHold.conflict)],
      );

      check(status.state).equals(SyncState.attention);
      check(status.heldRows).equals(1);
    });

    test('quarantined versions read as attention', () {
      final status = statusOf(
        lastSuccessfulSync: now,
        quarantined: [quarantined(undecryptableEnvelope)],
      );

      check(status.state).equals(SyncState.attention);
      check(status.quarantinedVersions).equals(1);
    });

    test('being below the API floor reads as attention', () {
      final status = statusOf(lastSuccessfulSync: now, updateRequired: true);

      check(status.state).equals(SyncState.attention);
    });
  });

  group('a hold that is not a fault', () {
    // A version waiting on a live editor freezes the record's outbox like
    // any other inbound hold, and is the one hold nothing has gone wrong
    // about (`doc/adr/0030-versions-arriving-under-a-live-editor.md`).

    test('a row held only by its owning domain reads as waiting', () {
      final status = statusOf(
        lastSuccessfulSync: now,
        pendingChanges: 1,
        held: [heldRow(OutboxHold.frozenByOwningDomain)],
      );

      check(status.state).equals(SyncState.waiting);
      check(status.heldRows).equals(0);
      check(status.pendingChanges).equals(1);
    });

    test('and the shell says the edit is waiting, not that it is held', () {
      final status = statusOf(
        lastSuccessfulSync: now,
        pendingChanges: 1,
        held: [heldRow(OutboxHold.frozenByOwningDomain)],
      );

      check(sentenceFor(status, now)).equals('1 change(s) waiting to be sent');
      check(heldAndQuarantinedFor(status)).isNull();
    });

    test('it contributes no severity', () {
      // Nothing holds a settings record today; what is under test is that
      // the filter runs before the severity does, not that some kind holds.
      final status = statusOf(
        lastSuccessfulSync: now,
        pendingChanges: 1,
        held: [
          heldRow(OutboxHold.frozenByOwningDomain, kind: RecordKind.settings),
        ],
      );

      check(status.state).equals(SyncState.waiting);
      check(status.severity).equals(SyncSeverity.local);
    });

    test('a fault beside it is still reported', () {
      final status = statusOf(
        lastSuccessfulSync: now,
        pendingChanges: 2,
        held: [
          heldRow(OutboxHold.frozenByOwningDomain),
          heldRow(OutboxHold.rejectedPermanently),
        ],
      );

      check(status.state).equals(SyncState.attention);
      check(status.remedy).equals(SyncRemedy.report);
      check(status.heldRows).equals(1);
    });

    test('the rows themselves ride on the status, unfiltered', () {
      // The editor is the one surface that reports its own hold, so the
      // full list has to be there for it to find.
      final row = heldRow(OutboxHold.frozenByOwningDomain);
      final status = statusOf(lastSuccessfulSync: now, held: [row]);

      check(status.held).deepEquals([row]);
      check(status.needingAttention).isEmpty();
    });
  });

  group('the value', () {
    test('two readings of the same facts are equal', () {
      // The tracker republishes every five seconds whether anything moved
      // or not; equality is what stops that rebuilding the tree.
      SyncStatus reading() => statusOf(
        lastSuccessfulSync: now,
        held: [heldRow(OutboxHold.conflict)],
        quarantined: [quarantined(undecryptableEnvelope)],
      );

      check(reading()).equals(reading());
      check(reading().hashCode).equals(reading().hashCode);
    });

    test('a row that changed makes a different value', () {
      final before = statusOf(
        lastSuccessfulSync: now,
        held: [heldRow(OutboxHold.conflict)],
      );
      final after = statusOf(
        lastSuccessfulSync: now,
        held: [heldRow(OutboxHold.conflict, kind: RecordKind.labels)],
      );

      check(before).not((it) => it.equals(after));
    });
  });

  group('the severity', () {
    test('a held note costs the account one note', () {
      final status = statusOf(
        lastSuccessfulSync: now,
        held: [heldRow(OutboxHold.conflict)],
      );

      check(status.severity).equals(SyncSeverity.local);
    });

    test('a held settings record is systemic', () {
      final status = statusOf(
        lastSuccessfulSync: now,
        held: [heldRow(OutboxHold.conflict, kind: RecordKind.settings)],
      );

      check(status.severity).equals(SyncSeverity.systemic);
    });

    test('the worst outstanding severity is the one reported', () {
      final status = statusOf(
        lastSuccessfulSync: now,
        held: [
          heldRow(OutboxHold.conflict),
          heldRow(OutboxHold.conflict, kind: RecordKind.devices),
        ],
      );

      check(status.severity).equals(SyncSeverity.systemic);
    });

    test('a quarantined version with no kind at all is systemic', () {
      final status = statusOf(
        lastSuccessfulSync: now,
        quarantined: [quarantined(malformedEnvelope)],
      );

      check(status.severity).equals(SyncSeverity.systemic);
    });

    test('being below the API floor is systemic', () {
      final status = statusOf(lastSuccessfulSync: now, updateRequired: true);

      check(status.severity).equals(SyncSeverity.systemic);
    });

    test('nothing outstanding leaves the severity local', () {
      final status = statusOf(lastSuccessfulSync: now, pendingChanges: 2);

      check(status.severity).equals(SyncSeverity.local);
    });
  });

  group('the remedy', () {
    test('being below the API floor says update the app', () {
      final status = statusOf(lastSuccessfulSync: now, updateRequired: true);

      check(status.remedy).equals(SyncRemedy.updateTheApp);
    });

    test('a row this build may not write says update the app', () {
      final status = statusOf(
        lastSuccessfulSync: now,
        held: [heldRow(OutboxHold.needsANewerWriter)],
      );

      check(status.remedy).equals(SyncRemedy.updateTheApp);
    });

    test('a version from a newer generation says update the app', () {
      for (final errorType in [newerPayloadGeneration, unknownKind]) {
        final status = statusOf(
          lastSuccessfulSync: now,
          quarantined: [quarantined(errorType, kind: RecordKind.note)],
        );

        check(status.remedy, because: errorType) //
            .equals(SyncRemedy.updateTheApp);
      }
    });

    test('a permanent refusal says report it', () {
      final status = statusOf(
        lastSuccessfulSync: now,
        held: [heldRow(OutboxHold.rejectedPermanently)],
      );

      check(status.remedy).equals(SyncRemedy.report);
    });

    test('a record that cannot be read says report it', () {
      for (final errorType in [
        malformedEnvelope,
        malformedPayload,
        unreadablePayload,
      ]) {
        final status = statusOf(
          lastSuccessfulSync: now,
          quarantined: [quarantined(errorType, kind: RecordKind.note)],
        );

        check(status.remedy, because: errorType).equals(SyncRemedy.report);
      }
    });

    test('everything else says sync now', () {
      final holds = [OutboxHold.conflict, OutboxHold.frozenByQuarantine];
      for (final hold in holds) {
        check(
          statusOf(lastSuccessfulSync: now, held: [heldRow(hold)]).remedy,
          because: hold.name,
        ).equals(SyncRemedy.syncNow);
      }
      for (final errorType in [undecryptableEnvelope, behindHeldVersion]) {
        check(
          statusOf(
            lastSuccessfulSync: now,
            quarantined: [quarantined(errorType, kind: RecordKind.note)],
          ).remedy,
          because: errorType,
        ).equals(SyncRemedy.syncNow);
      }
      check(
        statusOf(lastSuccessfulSync: now, pendingChanges: 1).remedy,
      ).equals(SyncRemedy.syncNow);
      check(
        statusOf(lastSuccessfulSync: now, lastAttemptFailed: true).remedy,
      ).equals(SyncRemedy.syncNow);
    });

    test('needing a newer app outranks needing a bug report', () {
      final status = statusOf(
        lastSuccessfulSync: now,
        held: [
          heldRow(OutboxHold.rejectedPermanently),
          heldRow(OutboxHold.needsANewerWriter),
        ],
      );

      check(status.remedy).equals(SyncRemedy.updateTheApp);
    });
  });

  group('the sentence', () {
    String sentence(SyncStatus status) => sentenceFor(status, now);

    test('a settled device says so, and says which kind of settled', () {
      check(sentence(statusOf(lastSuccessfulSync: now))) //
          .equals('Everything is synced');
      check(sentence(statusOf())).equals('Nothing is waiting to sync');
    });

    test('queued work is counted, and outranks being offline', () {
      final status = statusOf(
        lastSuccessfulSync: now,
        pendingChanges: 2,
        lastAttemptUnreachable: true,
      );

      check(sentence(status)).equals('2 change(s) waiting to be sent');
    });

    test('being offline with nothing queued says where the work is', () {
      final status = statusOf(
        lastSuccessfulSync: now,
        lastAttemptUnreachable: true,
      );

      check(sentence(status)) //
          .equals('Offline. Your changes are saved on this device.');
    });

    test('the seed published before the first read says checking', () {
      check(sentence(SyncStatus.unknown)).equals('Checking…');
    });

    test('a stale device says how long it has been', () {
      final status = statusOf(
        lastSuccessfulSync: now.subtract(const Duration(days: 7)),
      );

      check(sentence(status)).equals(
        'Not synced since 7 days ago. Check the connection and sync again.',
      );
    });

    test('a device that never synced at all does not name a time', () {
      final status = statusOf(
        watchingSince: now.subtract(const Duration(days: 2)),
      );

      check(sentence(status)).equals(
        'This device has not synced yet. Check the connection and sync again.',
      );
    });

    test('a failed attempt is named as one', () {
      final status = statusOf(lastSuccessfulSync: now, lastAttemptFailed: true);

      check(sentence(status)).equals('The last sync failed. Try again.');
    });

    test('each remedy has its own sentence', () {
      check(
        sentence(statusOf(lastSuccessfulSync: now, updateRequired: true)),
      ).equals('This app is too old to sync some records. Update it.');
      check(
        sentence(
          statusOf(
            lastSuccessfulSync: now,
            held: [heldRow(OutboxHold.rejectedPermanently)],
          ),
        ),
      ).equals('Some records could not be read or were refused.');
    });

    test('the last successful sync is reported separately', () {
      check(
        lastSyncedFor(
          statusOf(lastSuccessfulSync: now.subtract(const Duration(hours: 3))),
          now,
        ),
      ).equals('Last synced 3 hours ago');
      check(lastSyncedFor(statusOf(), now)) //
          .equals('Never synced on this device');
    });

    test('what is set aside is counted in both directions, or not at all', () {
      check(heldAndQuarantinedFor(statusOf(lastSuccessfulSync: now))).isNull();
      check(
        heldAndQuarantinedFor(
          statusOf(
            lastSuccessfulSync: now,
            held: [heldRow(OutboxHold.conflict)],
            quarantined: [
              quarantined(undecryptableEnvelope, kind: RecordKind.note),
              quarantined(behindHeldVersion, kind: RecordKind.note),
            ],
          ),
        ),
      ).equals('1 change(s) held back, 2 version(s) could not be applied');
    });
  });
}
