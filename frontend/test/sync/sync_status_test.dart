import 'package:checks/checks.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/sync/domain/account_storage.dart';
import 'package:keepclone/sync/domain/outbox_hold.dart';
import 'package:keepclone/sync/domain/quarantined_record.dart';
import 'package:keepclone/sync/domain/record_kind.dart';
import 'package:keepclone/sync/domain/sync_severity.dart';
import 'package:keepclone/sync/domain/sync_status.dart';
import 'package:keepclone/sync/domain/unreadable_record.dart';
import 'package:keepclone/sync/presentation/sync_status_text.dart';

final now = DateTime.utc(2026, 8, 13, 12);
const staleAfter = Duration(hours: 24);
const stuckAfter = Duration(days: 7);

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
  SyncActivity activity = SyncActivity.idle,
  DateTime? lastSuccessfulSync,
  DateTime? watchingSince,
  int pendingChanges = 0,
  List<OutboxHoldDetail> held = const [],
  List<QuarantineDetail> quarantined = const [],
  bool updateRequired = false,
  bool accountFull = false,
  List<String> waitingRecordIds = const [],
  bool lastAttemptFailed = false,
  bool lastAttemptUnreachable = false,
  bool undeliveredAttachmentBytes = false,
  SyncSeverity Function(RecordKind kind) severityOf = severityOfKind,
}) => SyncStatus.from(
  now: now,
  watchingSince: watchingSince ?? now,
  staleAfter: staleAfter,
  stuckAfter: stuckAfter,
  activity: activity,
  lastSuccessfulSync: lastSuccessfulSync,
  pendingChanges: pendingChanges,
  held: held,
  quarantined: quarantined,
  updateRequired: updateRequired,
  accountFull: accountFull,
  waitingRecordIds: waitingRecordIds,
  lastAttemptFailed: lastAttemptFailed,
  lastAttemptUnreachable: lastAttemptUnreachable,
  undeliveredAttachmentBytes: undeliveredAttachmentBytes,
  severityOf: severityOf,
);

/// A device that reached the server [ago] ago and cannot now.
SyncStatus offlineFor(Duration ago) => statusOf(
  lastSuccessfulSync: now.subtract(ago),
  lastAttemptUnreachable: true,
);

void main() {
  group('the health axis', () {
    test('nothing in the way is healthy', () {
      final status = statusOf(lastSuccessfulSync: now);

      check(status.health).equals(SyncHealth.healthy);
      check(status.remedy).equals(SyncRemedy.none);
    });

    test('queued work alone is still healthy', () {
      // Three changes on a working connection are not a health problem;
      // what says they are waiting is the activity and the count.
      final status = statusOf(lastSuccessfulSync: now, pendingChanges: 3);

      check(status.health).equals(SyncHealth.healthy);
      check(status.pendingChanges).equals(3);
    });

    test('a server that cannot be reached is blocked', () {
      check(offlineFor(const Duration(minutes: 5)).health) //
          .equals(SyncHealth.blocked);
    });

    test('an attempt that failed for another reason is blocked', () {
      final status = statusOf(lastSuccessfulSync: now, lastAttemptFailed: true);

      check(status.health).equals(SyncHealth.blocked);
    });

    test('a device that has not synced in a day is blocked', () {
      final status = statusOf(
        lastSuccessfulSync: now.subtract(const Duration(days: 2)),
      );

      check(status.health).equals(SyncHealth.blocked);
      check(status.isStale).isTrue();
    });

    test(
      'a device that has never synced is blocked a day after it started',
      () {
        final recent = statusOf(
          watchingSince: now.subtract(const Duration(hours: 23)),
        );
        final old = statusOf(
          watchingSince: now.subtract(const Duration(hours: 25)),
        );

        check(recent.health).equals(SyncHealth.healthy);
        check(old.health).equals(SyncHealth.blocked);
      },
    );

    test('a held row is broken, not blocked', () {
      final status = statusOf(
        lastSuccessfulSync: now,
        held: [heldRow(OutboxHold.conflict)],
      );

      check(status.health).equals(SyncHealth.broken);
      check(status.heldRows).equals(1);
    });

    test('a quarantined version is broken', () {
      final status = statusOf(
        lastSuccessfulSync: now,
        quarantined: [quarantined(undecryptableEnvelope)],
      );

      check(status.health).equals(SyncHealth.broken);
      check(status.quarantinedVersions).equals(1);
    });

    test('being below the API floor is broken', () {
      final status = statusOf(lastSuccessfulSync: now, updateRequired: true);

      check(status.health).equals(SyncHealth.broken);
    });

    test('a set-aside record outranks being offline', () {
      // Both are true; the one a retry cannot clear is what to say.
      final status = statusOf(
        lastSuccessfulSync: now,
        lastAttemptUnreachable: true,
        quarantined: [quarantined(malformedPayload, kind: RecordKind.note)],
      );

      check(status.health).equals(SyncHealth.broken);
    });
  });

  group('the loudness ladder', () {
    test('a healthy device is calm', () {
      check(statusOf(lastSuccessfulSync: now).loudness) //
          .equals(SyncLoudness.calm);
      check(
        statusOf(lastSuccessfulSync: now, pendingChanges: 4).loudness,
      ).equals(SyncLoudness.calm);
    });

    test('being offline is calm while it is recent', () {
      check(offlineFor(const Duration(hours: 23)).loudness) //
          .equals(SyncLoudness.calm);
    });

    test('and warns once the first window has passed', () {
      check(offlineFor(const Duration(hours: 25)).loudness) //
          .equals(SyncLoudness.warn);
    });

    test('the first window is a day, at its boundary', () {
      check(offlineFor(const Duration(hours: 24)).loudness) //
          .equals(SyncLoudness.calm);
      check(
        offlineFor(const Duration(hours: 24, seconds: 1)).loudness,
      ).equals(SyncLoudness.warn);
    });

    test('and it alarms once the second window has passed', () {
      // A week unreachable is not a connection that comes back on its own,
      // so it reads as loudly as a state a retry cannot fix.
      check(offlineFor(const Duration(days: 8)).loudness) //
          .equals(SyncLoudness.alarm);
    });

    test('the second window is seven days, at its boundary', () {
      check(offlineFor(const Duration(days: 7)).loudness) //
          .equals(SyncLoudness.warn);
      check(
        offlineFor(const Duration(days: 7, seconds: 1)).loudness,
      ).equals(SyncLoudness.alarm);
    });

    test('a failed attempt escalates on the same clock as being offline', () {
      final recent = statusOf(lastSuccessfulSync: now, lastAttemptFailed: true);
      final old = statusOf(
        lastSuccessfulSync: now.subtract(const Duration(days: 2)),
        lastAttemptFailed: true,
      );

      check(recent.loudness).equals(SyncLoudness.calm);
      check(old.loudness).equals(SyncLoudness.warn);
    });

    test('a broken record of one note warns', () {
      final status = statusOf(
        lastSuccessfulSync: now,
        held: [heldRow(OutboxHold.conflict)],
      );

      check(status.loudness).equals(SyncLoudness.warn);
    });

    test('a broken record of the account\'s own state alarms', () {
      final status = statusOf(
        lastSuccessfulSync: now,
        held: [heldRow(OutboxHold.conflict, kind: RecordKind.settings)],
      );

      check(status.loudness).equals(SyncLoudness.alarm);
    });

    test('a version nobody could name a kind for alarms', () {
      final status = statusOf(
        lastSuccessfulSync: now,
        quarantined: [quarantined(malformedEnvelope)],
      );

      check(status.loudness).equals(SyncLoudness.alarm);
    });

    test('a broken state is loud straight away, window or not', () {
      // The escalation windows belong to the blocked half. A record set
      // aside a second ago is already as bad as it is going to get.
      final status = statusOf(
        lastSuccessfulSync: now,
        held: [heldRow(OutboxHold.rejectedPermanently)],
      );

      check(status.isStale).isFalse();
      check(status.loudness).equals(SyncLoudness.warn);
    });
  });

  group('the activity axis', () {
    test('it is carried through, and is nobody else\'s business', () {
      for (final activity in SyncActivity.values) {
        final status = statusOf(lastSuccessfulSync: now, activity: activity);

        check(status.activity, because: activity.name).equals(activity);
        check(status.health, because: activity.name) //
            .equals(SyncHealth.healthy);
        check(status.loudness, because: activity.name) //
            .equals(SyncLoudness.calm);
      }
    });

    test('a device is settled only with nothing running and nothing owed', () {
      check(statusOf(lastSuccessfulSync: now).isSettled).isTrue();
      check(
        statusOf(
          lastSuccessfulSync: now,
          activity: SyncActivity.uploading,
        ).isSettled,
      ).isFalse();
      check(
        statusOf(lastSuccessfulSync: now, pendingChanges: 1).isSettled,
      ).isFalse();
      check(offlineFor(const Duration(minutes: 1)).isSettled).isFalse();
    });
  });

  group('work this device has not delivered', () {
    // The status half of what a closing browser tab asks
    // (`doc/adr/0037-web-is-a-supported-target.md` r5). The other half is
    // an edit that is not a row yet, which is `SnapshotQueue`'s to answer
    // and `SyncModule`'s to add.

    test('a queued edit holds it, reachable server or not', () {
      check(
        statusOf(lastSuccessfulSync: now, pendingChanges: 1).hasUndeliveredWork,
      ).isTrue();
      check(
        statusOf(
          lastSuccessfulSync: now.subtract(const Duration(minutes: 5)),
          pendingChanges: 1,
          lastAttemptUnreachable: true,
        ).hasUndeliveredWork,
      ).isTrue();
    });

    test('a row its owning domain froze has still gone nowhere', () {
      // Closing the tab closes the editor that froze it, so staying is what
      // would deliver it -- which is the whole test of this predicate.
      final status = statusOf(
        lastSuccessfulSync: now,
        pendingChanges: 1,
        held: [heldRow(OutboxHold.frozenByOwningDomain)],
      );

      check(status.heldRows).equals(0);
      check(status.hasUndeliveredWork).isTrue();
    });

    test('a row held for a fault is not work staying would deliver', () {
      // Asking about one of these would put the question up on every close
      // for as long as the row is held, and answer it with nothing.
      for (final hold in OutboxHold.values) {
        if (hold == OutboxHold.frozenByOwningDomain) continue;
        final status = statusOf(
          lastSuccessfulSync: now,
          pendingChanges: 1,
          held: [heldRow(hold)],
        );

        check(status.hasUndeliveredWork, because: hold.name).isFalse();
      }
    });

    test('a deliverable row beside a held one still holds it', () {
      final status = statusOf(
        lastSuccessfulSync: now,
        pendingChanges: 2,
        held: [heldRow(OutboxHold.rejectedPermanently)],
      );

      check(status.hasUndeliveredWork).isTrue();
    });

    test('an upload with an empty outbox holds it', () {
      // The attachment transfer pass reports through its own source, so
      // this is the one state with bytes in flight and no row for them.
      check(
        statusOf(
          lastSuccessfulSync: now,
          activity: SyncActivity.uploading,
        ).hasUndeliveredWork,
      ).isTrue();
    });

    test('a download with an empty outbox does not', () {
      // Closing during a pull loses nothing: the cursor advances only over
      // what was applied, and the next visit pulls the rest.
      check(
        statusOf(
          lastSuccessfulSync: now,
          activity: SyncActivity.downloading,
        ).hasUndeliveredWork,
      ).isFalse();
    });

    test('a picture whose bytes never went holds it, with nothing else '
        'outstanding', () {
      // The note went, the pass is idle and this device still has the only
      // copy -- the state an activity cannot report, and the one a cut
      // upload leaves behind for good.
      final status = statusOf(
        lastSuccessfulSync: now,
        undeliveredAttachmentBytes: true,
      );

      check(status.hasUndeliveredWork).isTrue();
      check(status.pendingChanges).equals(0);
      check(status.activity).equals(SyncActivity.idle);
    });

    test('and says nothing else: not health, not loudness, not the badge', () {
      final status = statusOf(
        lastSuccessfulSync: now,
        undeliveredAttachmentBytes: true,
      );

      check(status.health).equals(SyncHealth.healthy);
      check(status.loudness).equals(SyncLoudness.calm);
      check(status.remedy).equals(SyncRemedy.none);
      check(status.severity).equals(SyncSeverity.local);
      check(status.pendingChanges).equals(0);
      check(status.isSettled).isTrue();
    });

    test('a settled device does not, and neither does an unread one', () {
      check(statusOf(lastSuccessfulSync: now).hasUndeliveredWork).isFalse();
      check(SyncStatus.unknown.hasUndeliveredWork).isFalse();
    });

    test('being unwell is not the same as owing something', () {
      check(offlineFor(const Duration(minutes: 1)).hasUndeliveredWork) //
          .isFalse();
      final stale = offlineFor(const Duration(days: 2));
      check(stale.isStale).isTrue();
      check(stale.hasUndeliveredWork).isFalse();
      check(
        statusOf(lastSuccessfulSync: now, accountFull: true).hasUndeliveredWork,
      ).isFalse();
    });
  });

  group('a hold that is not a fault', () {
    // A version waiting on a live editor freezes the record's outbox like
    // any other inbound hold, and is the one hold nothing has gone wrong
    // about (`doc/adr/0030-versions-arriving-under-a-live-editor.md`).

    test('a row held only by its owning domain leaves sync healthy', () {
      final status = statusOf(
        lastSuccessfulSync: now,
        pendingChanges: 1,
        held: [heldRow(OutboxHold.frozenByOwningDomain)],
      );

      check(status.health).equals(SyncHealth.healthy);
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

      check(status.health).equals(SyncHealth.healthy);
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

      check(status.health).equals(SyncHealth.broken);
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

    test('an activity that changed makes a different value', () {
      check(statusOf(lastSuccessfulSync: now)).not(
        (it) => it.equals(
          statusOf(lastSuccessfulSync: now, activity: SyncActivity.downloading),
        ),
      );
    });

    test('the seed is not equal to a device that has read its facts', () {
      check(SyncStatus.unknown.observed).isFalse();
      check(SyncStatus.unknown).not((it) => it.equals(statusOf()));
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

  group('the systemic remedy', () {
    // What the records the account itself depends on need, beside whatever
    // else is outstanding. `remedy` speaks for all of it; this must not.

    test('a settings record to report, beside a full account, is still one '
        'to report', () {
      final status = statusOf(
        lastSuccessfulSync: now,
        accountFull: true,
        held: [
          heldRow(OutboxHold.rejectedPermanently, kind: RecordKind.settings),
        ],
      );

      check(status.systemicRemedy).equals(SyncRemedy.report);
      check(status.remedy).equals(SyncRemedy.freeSpace);
    });

    test('a settings record waiting on a key is not a refused note', () {
      final status = statusOf(
        lastSuccessfulSync: now,
        held: [heldRow(OutboxHold.rejectedPermanently)],
        quarantined: [
          quarantined(undecryptableEnvelope, kind: RecordKind.settings),
        ],
      );

      check(status.systemicRemedy).equals(SyncRemedy.syncNow);
      check(status.remedy).equals(SyncRemedy.report);
    });

    test('a settings record waiting on a key is not a note from a newer '
        'build', () {
      final status = statusOf(
        lastSuccessfulSync: now,
        quarantined: [
          quarantined(newerPayloadGeneration, kind: RecordKind.note),
          quarantined(undecryptableEnvelope, kind: RecordKind.settings),
        ],
      );

      check(status.systemicRemedy).equals(SyncRemedy.syncNow);
      check(status.remedy).equals(SyncRemedy.updateTheApp);
    });

    test('a devices record to report is not a note that needs a newer '
        'writer', () {
      final status = statusOf(
        lastSuccessfulSync: now,
        held: [heldRow(OutboxHold.needsANewerWriter)],
        quarantined: [quarantined(malformedPayload, kind: RecordKind.devices)],
      );

      check(status.systemicRemedy).equals(SyncRemedy.report);
      check(status.remedy).equals(SyncRemedy.updateTheApp);
    });

    test('a systemic hold alone names the same remedy as the status', () {
      final cases = {
        'refused': heldRow(
          OutboxHold.rejectedPermanently,
          kind: RecordKind.settings,
        ),
        'needs a newer writer': heldRow(
          OutboxHold.needsANewerWriter,
          kind: RecordKind.devices,
        ),
        'conflict': heldRow(OutboxHold.conflict, kind: RecordKind.settings),
      };
      for (final MapEntry(key: name, value: row) in cases.entries) {
        final status = statusOf(lastSuccessfulSync: now, held: [row]);

        check(status.systemicRemedy, because: name).equals(status.remedy);
      }
    });

    test('only local holds, or a full account alone, name none', () {
      final localOnly = statusOf(
        lastSuccessfulSync: now,
        held: [heldRow(OutboxHold.rejectedPermanently)],
        quarantined: [
          quarantined(undecryptableEnvelope, kind: RecordKind.note),
        ],
      );
      final fullOnly = statusOf(lastSuccessfulSync: now, accountFull: true);

      check(localOnly.remedy).equals(SyncRemedy.report);
      check(localOnly.systemicRemedy).equals(SyncRemedy.none);
      check(fullOnly.remedy).equals(SyncRemedy.freeSpace);
      check(fullOnly.systemicRemedy).equals(SyncRemedy.none);
    });

    test('two systemic records take the worse remedy, on the same ladder', () {
      final status = statusOf(
        lastSuccessfulSync: now,
        held: [
          heldRow(OutboxHold.needsANewerWriter, kind: RecordKind.settings),
        ],
        quarantined: [quarantined(malformedPayload, kind: RecordKind.devices)],
      );

      check(status.systemicRemedy).equals(SyncRemedy.updateTheApp);
    });

    test('a version with no kind at all is systemic, and its error decides '
        'the remedy', () {
      final cases = {
        unknownKind: SyncRemedy.updateTheApp,
        malformedEnvelope: SyncRemedy.report,
        undecryptableEnvelope: SyncRemedy.syncNow,
      };
      for (final MapEntry(key: errorType, value: remedy) in cases.entries) {
        final status = statusOf(
          lastSuccessfulSync: now,
          quarantined: [quarantined(errorType)],
        );

        check(status.systemicRemedy, because: errorType).equals(remedy);
      }
    });

    test('a row its owning domain is holding names no remedy, even on a '
        'systemic kind', () {
      final status = statusOf(
        lastSuccessfulSync: now,
        held: [
          heldRow(OutboxHold.frozenByOwningDomain, kind: RecordKind.settings),
          heldRow(OutboxHold.rejectedPermanently),
        ],
      );

      check(status.health).equals(SyncHealth.broken);
      check(status.systemicRemedy).equals(SyncRemedy.none);
    });

    test('it is none exactly when the severity is local', () {
      final statuses = [
        statusOf(lastSuccessfulSync: now),
        statusOf(lastSuccessfulSync: now, accountFull: true),
        statusOf(lastSuccessfulSync: now, updateRequired: true),
        statusOf(lastSuccessfulSync: now, lastAttemptFailed: true),
        offlineFor(const Duration(days: 8)),
        statusOf(lastSuccessfulSync: now, held: [heldRow(OutboxHold.conflict)]),
        statusOf(
          lastSuccessfulSync: now,
          held: [heldRow(OutboxHold.conflict, kind: RecordKind.labels)],
        ),
        statusOf(
          lastSuccessfulSync: now,
          held: [heldRow(OutboxHold.conflict, kind: RecordKind.settings)],
        ),
        statusOf(
          lastSuccessfulSync: now,
          held: [
            heldRow(OutboxHold.frozenByOwningDomain, kind: RecordKind.devices),
          ],
        ),
        statusOf(
          lastSuccessfulSync: now,
          quarantined: [quarantined(behindHeldVersion)],
        ),
        statusOf(
          lastSuccessfulSync: now,
          accountFull: true,
          quarantined: [
            quarantined(unreadablePayload, kind: RecordKind.note),
            quarantined(undecryptableEnvelope, kind: RecordKind.devices),
          ],
        ),
      ];
      for (final status in statuses) {
        check(
          status.systemicRemedy == SyncRemedy.none,
          because: '$status',
        ).equals(status.severity == SyncSeverity.local);
      }
    });

    test('is part of the value', () {
      // The same rows under a registry that also calls notes systemic: the
      // severity, the remedy and the loudness agree, and only what the
      // systemic rows need differs.
      SyncSeverity everyKindSystemic(RecordKind kind) => SyncSeverity.systemic;
      SyncStatus reading(SyncSeverity Function(RecordKind) severityOf) =>
          statusOf(
            lastSuccessfulSync: now,
            held: [
              heldRow(OutboxHold.conflict, kind: RecordKind.settings),
              heldRow(OutboxHold.rejectedPermanently),
            ],
            severityOf: severityOf,
          );
      final some = reading(severityOfKind);
      final every = reading(everyKindSystemic);

      check(some.severity).equals(every.severity);
      check(some.remedy).equals(every.remedy);
      check(some.loudness).equals(every.loudness);
      check(some.systemicRemedy).not((it) => it.equals(every.systemicRemedy));
      check(some).not((it) => it.equals(every));
    });
  });

  group('the sentence', () {
    String sentence(SyncStatus status) => sentenceFor(status, now);

    test('a settled device says so, and says which kind of settled', () {
      check(sentence(statusOf(lastSuccessfulSync: now))) //
          .equals('Everything is synced');
      check(sentence(statusOf())).equals('Nothing is waiting to sync');
    });

    test('each activity says what it is doing', () {
      check(
        sentence(
          statusOf(lastSuccessfulSync: now, activity: SyncActivity.downloading),
        ),
      ).equals('Downloading new data from the server');
      check(
        sentence(
          statusOf(lastSuccessfulSync: now, activity: SyncActivity.uploading),
        ),
      ).equals('Uploading your changes to the server');
    });

    test('an activity outranks the queue it is draining', () {
      // Rows are forgotten only once the server has acknowledged them, so
      // the count is still standing while the push is in flight.
      final status = statusOf(
        lastSuccessfulSync: now,
        pendingChanges: 2,
        activity: SyncActivity.uploading,
      );

      check(sentence(status)).equals('Uploading your changes to the server');
    });

    test('a running activity never speaks over bad news', () {
      // The floor holds an activity for a beat, which must not delay the
      // fact that the attempt it belonged to has failed.
      final status = statusOf(
        lastSuccessfulSync: now,
        activity: SyncActivity.downloading,
        lastAttemptUnreachable: true,
      );

      check(sentence(status)) //
          .equals('Offline. Your changes are saved on this device.');
    });

    test('queued work is counted while nothing is running', () {
      final status = statusOf(lastSuccessfulSync: now, pendingChanges: 2);

      check(sentence(status)).equals('2 change(s) waiting to be sent');
    });

    test('being offline says where the work is', () {
      check(sentence(offlineFor(const Duration(minutes: 2)))) //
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

      check(sentence(status)).equals(
        'The last sync failed. Trying again '
        'shortly.',
      );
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
      check(
        sentence(
          statusOf(
            lastSuccessfulSync: now,
            held: [heldRow(OutboxHold.conflict)],
          ),
        ),
      ).equals('Some records are set aside and are not syncing.');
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

  group('the systemic hold sentence', () {
    const opening =
        'Something this account itself depends on is held, not just a note. ';
    final settingsWaitingOnAKey = quarantined(
      undecryptableEnvelope,
      kind: RecordKind.settings,
    );

    test('a settings record waiting on a key, on a stale device, is set aside '
        'rather than out of date', () {
      final stale = statusOf(
        lastSuccessfulSync: now.subtract(const Duration(days: 2)),
        quarantined: [settingsWaitingOnAKey],
      );
      final neverSynced = statusOf(
        watchingSince: now.subtract(const Duration(days: 2)),
        quarantined: [settingsWaitingOnAKey],
      );

      for (final status in [stale, neverSynced]) {
        check(status.isStale).isTrue();
        check(
          systemicHoldSentenceFor(status),
        ).equals('${opening}Some records are set aside and are not syncing.');
      }
      check(sentenceFor(stale, now)).equals(
        'Not synced since 2 days ago. Check the connection and sync again.',
      );
      check(sentenceFor(neverSynced, now)).equals(
        'This device has not synced yet. Check the connection and sync again.',
      );
    });

    test('beside a full account it says nothing about storage, and the '
        'status sentence still does', () {
      final status = statusOf(
        lastSuccessfulSync: now,
        accountFull: true,
        held: [
          heldRow(OutboxHold.rejectedPermanently, kind: RecordKind.settings),
        ],
      );

      check(systemicHoldSentenceFor(status))
        ..not((it) => it.contains('storage'))
        ..equals('${opening}Some records could not be read or were refused.');
      check(sentenceFor(status, now)).equals('Your account is out of storage.');
    });

    test('beside a note from a newer build it names the settings record\'s '
        'remedy', () {
      final status = statusOf(
        lastSuccessfulSync: now,
        quarantined: [
          quarantined(newerPayloadGeneration, kind: RecordKind.note),
          settingsWaitingOnAKey,
        ],
      );

      check(
        systemicHoldSentenceFor(status),
      ).equals('${opening}Some records are set aside and are not syncing.');
      check(
        sentenceFor(status, now),
      ).equals('This app is too old to sync some records. Update it.');
    });

    test('a systemic hold alone on a fresh device reads as it always has', () {
      final cases = {
        heldRow(OutboxHold.rejectedPermanently, kind: RecordKind.settings):
            'Some records could not be read or were refused.',
        heldRow(OutboxHold.needsANewerWriter, kind: RecordKind.devices):
            'This app is too old to sync some records. Update it.',
        heldRow(OutboxHold.conflict, kind: RecordKind.settings):
            'Some records are set aside and are not syncing.',
      };
      for (final MapEntry(key: row, value: sentence) in cases.entries) {
        final status = statusOf(lastSuccessfulSync: now, held: [row]);

        check(
          systemicHoldSentenceFor(status),
          because: '$row',
        ).equals('$opening$sentence');
        check(sentenceFor(status, now), because: '$row').equals(sentence);
      }
    });
  });

  group('the impact, in both directions', () {
    test('each side is correct with the other one empty', () {
      final onlyOutbound = statusOf(
        lastSuccessfulSync: now.subtract(const Duration(hours: 2)),
        pendingChanges: 3,
        lastAttemptUnreachable: true,
      );
      final onlyInbound = offlineFor(const Duration(hours: 2));

      check(outboundImpact(onlyOutbound)) //
          .equals('3 changes made here have not reached the server yet.');
      check(inboundImpact(onlyOutbound, now)).equals(
        'Nothing has come in since 2 hours ago, so this device may not be '
        'showing the latest.',
      );

      check(outboundImpact(onlyInbound)) //
          .equals('Nothing is waiting to go out.');
      check(inboundImpact(onlyInbound, now)).equals(
        'Nothing has come in since 2 hours ago, so this device may not be '
        'showing the latest.',
      );
    });

    test('one change is one change', () {
      check(outboundImpact(statusOf(pendingChanges: 1))) //
          .equals('1 change made here has not reached the server yet.');
    });

    test('a device that can sync is not told it may be missing something', () {
      check(inboundImpact(statusOf(lastSuccessfulSync: now), now)).isNull();
      check(
        inboundImpact(
          statusOf(lastSuccessfulSync: now, pendingChanges: 5),
          now,
        ),
      ).isNull();
    });

    test('a device that has never heard anything says that instead', () {
      final status = statusOf(
        watchingSince: now.subtract(const Duration(days: 2)),
      );

      check(inboundImpact(status, now)).equals(
        'Nothing has come in from the server yet, so notes from your other '
        'devices may be missing.',
      );
    });
  });

  group('a full account', () {
    SyncStatus full({
      List<OutboxHoldDetail> held = const [],
      List<String> waiting = const [],
      bool updateRequired = false,
    }) => statusOf(
      lastSuccessfulSync: now,
      pendingChanges: 1,
      accountFull: true,
      waitingRecordIds: waiting,
      held: held,
      updateRequired: updateRequired,
    );

    test('is broken, loud, and names free space', () {
      final status = full();

      check(status.health).equals(SyncHealth.broken);
      check(status.loudness).equals(SyncLoudness.alarm);
      check(status.remedy).equals(SyncRemedy.freeSpace);
    });

    test('moves no severity, so nothing systemic is claimed', () {
      check(full().severity).equals(SyncSeverity.local);
    });

    test('outranks a record to report, and yields to a newer app', () {
      check(
        full(held: [heldRow(OutboxHold.rejectedPermanently)]).remedy,
      ).equals(SyncRemedy.freeSpace);
      check(
        full(held: [heldRow(OutboxHold.needsANewerWriter)]).remedy,
      ).equals(SyncRemedy.updateTheApp);
      check(full(updateRequired: true).remedy).equals(SyncRemedy.updateTheApp);
    });

    test('says the account is out of storage', () {
      check(sentenceFor(full(), now)).equals('Your account is out of storage.');
    });

    test('says nothing about what came in when it is the only thing wrong, '
        'because pulls go on', () {
      check(inboundImpact(full(), now)).isNull();
      check(
        inboundImpact(
          statusOf(
            lastSuccessfulSync: now.subtract(const Duration(hours: 2)),
            accountFull: true,
            lastAttemptUnreachable: true,
          ),
          now,
        ),
      ).isNotNull();
    });

    test('carries the records waiting for room, and none once there is '
        'room', () {
      check(full(waiting: ['note-1']).waitingRecordIds).deepEquals(['note-1']);
      check(
        statusOf(
          lastSuccessfulSync: now,
          waitingRecordIds: ['note-1'],
        ).waitingRecordIds,
      ).isEmpty();
    });

    test('is part of the value', () {
      check(full(waiting: ['note-1'])).equals(full(waiting: ['note-1']));
      check(
        full(waiting: ['note-1']),
      ).not((it) => it.equals(full(waiting: ['note-2'])));
      check(full()).not((it) => it.equals(statusOf(lastSuccessfulSync: now)));
    });
  });

  group('the storage figure', () {
    test('says used of its limit, or used alone', () {
      check(
        storageUsedFor(
          const AccountStorageFigure(
            totalBytes: 412 * 1024 * 1024,
            limitBytes: 1024 * 1024 * 1024,
          ),
        ),
      ).equals('412 MB of 1 GB used');
      check(
        storageUsedFor(
          const AccountStorageFigure(totalBytes: 412 * 1024 * 1024),
        ),
      ).equals('412 MB used');
    });

    test('in the largest unit it reaches, 1024 to the next', () {
      check(bytesFor(0)).equals('0 B');
      check(bytesFor(1023)).equals('1023 B');
      check(bytesFor(1024)).equals('1 KB');
      check(bytesFor(4608)).equals('4.5 KB');
      check(bytesFor(1536 * 1024 * 1024)).equals('1.5 GB');
    });

    test('draws a bar only against a limit', () {
      check(
        storageFractionFor(
          const AccountStorageFigure(totalBytes: 256, limitBytes: 1024),
        ),
      ).equals(0.25);
      check(
        storageFractionFor(
          const AccountStorageFigure(totalBytes: 2048, limitBytes: 1024),
        ),
      ).equals(1);
      check(
        storageFractionFor(const AccountStorageFigure(totalBytes: 2048)),
      ).isNull();
    });
  });
}
