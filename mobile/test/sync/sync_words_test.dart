import 'package:checks/checks.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/core/core_bindings.dart';
import 'package:keepclone/sync/sync_words.dart';

import 'status_fixture.dart';

final _now = DateTime.fromMillisecondsSinceEpoch(1758500000000);

int _agoMinutes(int minutes) =>
    _now.subtract(Duration(minutes: minutes)).millisecondsSinceEpoch;

void main() {
  group("ADR-0032's cells", () {
    test('a settled device says everything is synced', () {
      final status = aStatus(lastSyncedAt: _agoMinutes(1));

      check(sentenceFor(status, _now)).equals('Everything is synced');
    });

    test('a device that never synced says nothing is waiting', () {
      check(sentenceFor(aStatus(), _now)).equals('Nothing is waiting to sync');
    });

    test('queued changes are counted, singular and plural', () {
      check(
        sentenceFor(aStatus(queued: 1), _now),
      ).equals('1 change waiting to be sent');
      check(
        sentenceFor(aStatus(queued: 4), _now),
      ).equals('4 changes waiting to be sent');
    });

    test('downloading and uploading are named', () {
      check(
        sentenceFor(aStatus(activity: Activity.downloading), _now),
      ).equals('Downloading new data from the server');
      check(
        sentenceFor(aStatus(activity: Activity.uploading), _now),
      ).equals('Uploading your changes to the server');
    });

    test('offline is named as itself and not as a failure', () {
      final status = aStatus(health: Health.blocked, isOffline: true);

      check(
        sentenceFor(status, _now),
      ).equals('Offline. Your changes are saved on this device.');
    });

    test('a failed attempt says a retry is coming', () {
      final status = aStatus(health: Health.blocked, lastAttemptFailed: true);

      check(
        sentenceFor(status, _now),
      ).equals('The last sync failed. Trying again shortly.');
    });

    test('a stale device says how long since its last successful sync', () {
      // The pull drained a minute ago; the colour counts from the last
      // successful sync, and so does the date, so the two agree.
      final status = aStatus(
        health: Health.blocked,
        isStale: true,
        isOffline: true,
        lastSyncedAt: _agoMinutes(1),
        lastSuccessfulSyncAt: _agoMinutes(60 * 30),
      );

      check(sentenceFor(status, _now)).equals(
        'Not synced since 1 day ago. Check the connection and sync again.',
      );
    });

    test('a stale device with no successful sync says it has not synced '
        'yet', () {
      final status = aStatus(
        health: Health.blocked,
        isStale: true,
        isOffline: true,
        lastSyncedAt: _agoMinutes(1),
      );

      check(sentenceFor(status, _now)).equals(
        'This device has not synced yet. Check the connection and sync '
        'again.',
      );
    });

    test('each broken remedy has its own sentence', () {
      for (final (remedy, sentence) in [
        (
          Remedy.updateTheApp,
          'This app is too old to sync some records. '
              'Update it.',
        ),
        (Remedy.freeSpace, 'Your account is out of storage.'),
        (
          Remedy.freeDeviceStorage,
          'This phone is out of storage. Free some space on it.',
        ),
        (Remedy.report, 'Some records could not be read or were refused.'),
        (Remedy.syncNow, 'Some records are set aside and are not syncing.'),
      ]) {
        final status = aStatus(health: Health.broken, remedy: remedy);
        check(sentenceFor(status, _now), because: '$remedy').equals(sentence);
      }
    });
  });

  group('a sync that keeps failing (RFC013)', () {
    /// Past the first window, online, every sync failing since a day
    /// and a half ago, with the core naming [atRisk].
    Status failing(AtRisk? atRisk, {int? lastSuccessfulSyncAt}) => aStatus(
      health: Health.blocked,
      loudness: Loudness.warn,
      remedy: Remedy.syncNow,
      isStale: true,
      lastAttemptFailed: true,
      lastSyncedAt: _agoMinutes(1),
      lastSuccessfulSyncAt: lastSuccessfulSyncAt ?? _agoMinutes(60 * 36),
      atRisk: atRisk,
    );

    test('each headline at risk says what, since when, and to report it', () {
      for (final (atRisk, sentence) in [
        (
          AtRisk.outbound,
          'Changes made here have not reached the server since 1 day ago. '
              'If this goes on, report it to whoever runs your server.',
        ),
        (
          AtRisk.inbound,
          'Nothing has come in from the server since 1 day ago. If this '
              'goes on, report it to whoever runs your server.',
        ),
        (
          AtRisk.thisDevice,
          'Sync has not finished on this phone since 1 day ago. If this '
              'goes on, report it to whoever runs your server.',
        ),
      ]) {
        check(
          sentenceFor(failing(atRisk), _now),
          because: '$atRisk',
        ).equals(sentence);
      }
    });

    test('a phone that never synced says "yet" in place of since when', () {
      final status = aStatus(
        health: Health.blocked,
        remedy: Remedy.syncNow,
        isStale: true,
        lastAttemptFailed: true,
        atRisk: AtRisk.outbound,
      );

      check(sentenceFor(status, _now)).equals(
        'Changes made here have not reached the server yet. If this goes '
        'on, report it to whoever runs your server.',
      );
    });

    test('a broken status that only tries again says the same', () {
      final status = aStatus(
        health: Health.broken,
        remedy: Remedy.syncNow,
        isStale: true,
        lastAttemptFailed: true,
        lastSuccessfulSyncAt: _agoMinutes(60 * 36),
        atRisk: AtRisk.thisDevice,
      );

      check(
        sentenceFor(status, _now),
      ).startsWith('Sync has not finished on this phone since 1 day ago.');
    });

    test('with no headline at risk, the first window keeps its sentence', () {
      final status = aStatus(health: Health.blocked, lastAttemptFailed: true);

      check(
        sentenceFor(status, _now),
      ).equals('The last sync failed. Trying again shortly.');
    });

    test('a full phone names its own fix from the first pass, with no '
        'report', () {
      final calm = aStatus(
        health: Health.blocked,
        remedy: Remedy.freeDeviceStorage,
        lastAttemptFailed: true,
      );

      check(
        sentenceFor(calm, _now),
      ).equals('This phone is out of storage. Free some space on it.');
      check(sentenceFor(calm, _now)).not((it) => it.contains('report'));
    });

    test('offline never asks for a report, however long it lasts', () {
      final status = aStatus(
        health: Health.blocked,
        loudness: Loudness.alarm,
        isStale: true,
        isStuck: true,
        isOffline: true,
        lastAttemptFailed: true,
        lastSuccessfulSyncAt: _agoMinutes(60 * 24 * 8),
      );

      check(sentenceFor(status, _now)).equals(
        'Not synced since 8 days ago. Check the connection and sync again.',
      );
    });
  });

  group('the times under the headline', () {
    test('a healthy phone says when it last synced', () {
      check(
        lastSyncedFor(aStatus(lastSyncedAt: _agoMinutes(5)), _now),
      ).equals('Last synced 5 minutes ago');
    });

    test('a failing phone says its last successful sync, or that it has '
        'had none', () {
      check(
        lastSuccessfulSyncFor(
          aStatus(lastSuccessfulSyncAt: _agoMinutes(60 * 24 * 2)),
          _now,
        ),
      ).equals('Last successful sync 2 days ago');
      check(
        lastSuccessfulSyncFor(aStatus(lastSyncedAt: _agoMinutes(1)), _now),
      ).equals('No successful sync on this device yet');
    });

    test('the last try is read from the schedule, and absent before one', () {
      final tried = Schedule(passInFlight: false, lastTriedAt: _agoMinutes(3));

      check(lastTriedFor(tried, _now)).equals('Last tried 3 minutes ago');
      check(lastTriedFor(const Schedule(passInFlight: false), _now)).isNull();
      check(lastTriedFor(null, _now)).isNull();
    });
  });

  group('work owed that no row holds, online and idle', () {
    // The core sets the flag with no row queued for an edit no pass has
    // sealed yet, and for a picture not uploaded yet (ADR-0032's
    // 2026-09-26 revision).
    test('an edit not sealed yet says changes are waiting, with no '
        'number', () {
      final status = aStatus(
        lastSyncedAt: _agoMinutes(1),
        hasUndeliveredWork: true,
      );

      check(sentenceFor(status, _now)).equals('Changes waiting to be sent');
    });

    test('a picture owed says changes are waiting', () {
      final status = aStatus(
        lastSyncedAt: _agoMinutes(1),
        notesWithPicturesOwed: const ['note-1'],
      );

      check(sentenceFor(status, _now)).equals('Changes waiting to be sent');
    });

    test('a device that never synced says changes are waiting, not that '
        'nothing is', () {
      final status = aStatus(hasUndeliveredWork: true);

      check(sentenceFor(status, _now)).equals('Changes waiting to be sent');
    });

    test('an activity is still named over it', () {
      for (final (activity, sentence) in [
        (Activity.downloading, 'Downloading new data from the server'),
        (Activity.uploading, 'Uploading your changes to the server'),
      ]) {
        final status = aStatus(activity: activity, hasUndeliveredWork: true);
        check(sentenceFor(status, _now), because: '$activity').equals(sentence);
      }
    });
  });

  test('a broken status that is still downloading says it is broken', () {
    // The core's one-second floor may hold an activity after a pass has
    // already failed. Health is rendered first so the floor can delay
    // good news settling and never delay bad news.
    final status = aStatus(
      health: Health.broken,
      activity: Activity.downloading,
      remedy: Remedy.report,
    );

    check(
      sentenceFor(status, _now),
    ).equals('Some records could not be read or were refused.');
  });

  test('the systemic sentence reads the systemic remedy, not the other', () {
    final status = aStatus(
      health: Health.broken,
      severity: Severity.systemic,
      remedy: Remedy.freeSpace,
      systemicRemedy: Remedy.updateTheApp,
    );

    check(
      systemicHoldSentenceFor(status),
    ).contains('This app is too old to sync some records.');
    check(
      systemicHoldSentenceFor(status),
    ).not((it) => it.contains('out of storage'));
  });

  group('the impact in both directions', () {
    test('the outbound count is said, and nothing while nothing is owed', () {
      check(outboundImpact(aStatus())).isNull();
      check(
        outboundImpact(aStatus(queued: 1)),
      ).equals('1 change made here has not reached the server yet.');
      check(
        outboundImpact(aStatus(queued: 3)),
      ).equals('3 changes made here have not reached the server yet.');
    });

    test('an edit no pass has sealed yet is said to be waiting, with no '
        'number', () {
      final status = aStatus(
        health: Health.blocked,
        isOffline: true,
        hasUndeliveredWork: true,
      );

      check(
        outboundImpact(status),
      ).equals('Changes made here have not reached the server yet.');
    });

    test('a picture owed is said to be waiting', () {
      final status = aStatus(
        hasUndeliveredWork: true,
        notesWithPicturesOwed: const ['note-1'],
      );

      check(
        outboundImpact(status),
      ).equals('Changes made here have not reached the server yet.');
    });

    test('"nothing is waiting to go out" is never said, offline included', () {
      final status = aStatus(health: Health.blocked, isOffline: true);

      check(outboundImpact(status)).isNull();
    });

    test('queued rows are counted whether or not work is owed beside '
        'them', () {
      final status = aStatus(queued: 1, hasUndeliveredWork: true);

      check(
        outboundImpact(status),
      ).equals('1 change made here has not reached the server yet.');
    });

    test('queued rows are counted whether or not a picture is owed', () {
      final status = aStatus(
        queued: 2,
        notesWithPicturesOwed: const ['note-1'],
      );

      check(
        outboundImpact(status),
      ).equals('2 changes made here have not reached the server yet.');
    });

    test('a note with a picture owed says what its tile says, and why it '
        'waits on a full account', () {
      check(
        pictureOwedSentenceFor(AccountState.ok),
      ).equals('Not uploaded yet.');
      check(
        pictureOwedSentenceFor(AccountState.full),
      ).equals('Not uploaded yet, waiting for space.');
    });

    test('a healthy device is told nothing about what it may be missing', () {
      check(inboundImpact(aStatus(), _now)).isNull();
    });

    test('a full account is still pulling, so it is told nothing either', () {
      final status = aStatus(
        health: Health.broken,
        remedy: Remedy.freeSpace,
        accountState: AccountState.full,
      );

      check(inboundImpact(status, _now)).isNull();
    });

    test('a blocked device whose download failed is told since when it '
        'may be behind', () {
      final status = aStatus(
        health: Health.blocked,
        isOffline: true,
        lastPullFailed: true,
        lastSyncedAt: _agoMinutes(120),
      );

      check(inboundImpact(status, _now)).equals(
        'Nothing has come in since 2 hours ago, so this device '
        'may not be showing the latest.',
      );
    });

    test('a failing device whose download worked is told nothing about '
        'what comes in', () {
      // The pull drained a minute ago and the push after it failed.
      final status = aStatus(
        health: Health.blocked,
        lastAttemptFailed: true,
        lastSyncedAt: _agoMinutes(1),
        hasUndeliveredWork: true,
      );

      check(inboundImpact(status, _now)).isNull();
    });

    test('the headline that already says nothing comes in is not said '
        'twice', () {
      final status = aStatus(
        health: Health.blocked,
        remedy: Remedy.syncNow,
        isStale: true,
        lastAttemptFailed: true,
        lastPullFailed: true,
        lastSyncedAt: _agoMinutes(60 * 30),
        atRisk: AtRisk.inbound,
      );
      final thisDevice = aStatus(
        health: Health.blocked,
        remedy: Remedy.syncNow,
        isStale: true,
        lastAttemptFailed: true,
        lastPullFailed: true,
        lastSyncedAt: _agoMinutes(60 * 30),
        atRisk: AtRisk.thisDevice,
      );

      check(inboundImpact(status, _now)).isNull();
      check(inboundImpact(thisDevice, _now)).isNotNull();
    });
  });

  group('pictures not on this device', () {
    test('with nothing owed, a missing picture holds "synced" off', () {
      final status = aStatus(
        lastSyncedAt: _agoMinutes(1),
        attachmentsNotOnDevice: 19,
        notesWithPicturesNotOnDevice: const ['note-1'],
      );

      check(sentenceFor(status, _now)).equals(
        'Your changes are on the server. Some pictures are not on this '
        'device yet.',
      );
    });

    test('what waits to go out is said first', () {
      final queued = aStatus(queued: 2, attachmentsNotOnDevice: 3);
      final owed = aStatus(hasUndeliveredWork: true, attachmentsNotOnDevice: 3);

      check(sentenceFor(queued, _now)).equals('2 changes waiting to be sent');
      check(sentenceFor(owed, _now)).equals('Changes waiting to be sent');
    });

    test('an activity is named over missing pictures', () {
      final status = aStatus(
        activity: Activity.downloading,
        attachmentsNotOnDevice: 3,
      );

      check(
        sentenceFor(status, _now),
      ).equals('Downloading new data from the server');
    });

    test('offline over missing pictures is still offline', () {
      final status = aStatus(
        health: Health.blocked,
        isOffline: true,
        attachmentsNotOnDevice: 3,
      );

      check(
        sentenceFor(status, _now),
      ).equals('Offline. Your changes are saved on this device.');
    });

    test('with none missing, a settled device is synced again', () {
      final status = aStatus(lastSyncedAt: _agoMinutes(1));

      check(sentenceFor(status, _now)).equals('Everything is synced');
    });

    test('the count is said as it falls, singular and plural', () {
      check(
        picturesNotOnDevice(19),
      ).equals('19 pictures are not on this device yet.');
      check(
        picturesNotOnDevice(1),
      ).equals('1 picture is not on this device yet.');
      check(picturesNotOnDevice(0)).isNull();
    });

    test('after a failed download, the reason, what helps and the try '
        'are said', () {
      final status = aStatus(
        attachmentsNotOnDevice: 2,
        stalledPictures: const ['a'],
        lastStallAt: _agoMinutes(5),
      );

      check(picturesFailedFor(status, _now)).deepEquals([
        'The connection stopped while they were downloading. They will '
            'download when the connection is better.',
        'Tried 5 minutes ago.',
      ]);
    });

    test('a try that just failed says so', () {
      final status = aStatus(
        attachmentsNotOnDevice: 1,
        stalledPictures: const ['a'],
        lastStallAt: _now.millisecondsSinceEpoch,
      );

      check(picturesFailedFor(status, _now).last).equals('Tried just now.');
    });

    test('with no failure, nothing is added to the count', () {
      final status = aStatus(attachmentsNotOnDevice: 2);

      check(picturesFailedFor(status, _now)).isEmpty();
    });

    test('offline, the headline says why, so nothing is added', () {
      final status = aStatus(
        health: Health.blocked,
        isOffline: true,
        attachmentsNotOnDevice: 2,
        stalledPictures: const ['a'],
        lastStallAt: _agoMinutes(5),
      );

      check(picturesFailedFor(status, _now)).isEmpty();
    });

    test('a note whose picture the server did not hold when this device '
        'last asked says that and the way out, a trashed one the '
        "trash's way out; any other says not downloaded", () {
      const notStored = {'note-2', 'note-3'};
      String sentence(String noteId) => pictureMissingSentenceFor(
        noteId,
        notStored: notStored,
        trashed: const {'note-3'},
      );

      check(sentence('note-2')).equals(
        'Not on the server when this device last asked. If the device that '
        'added it is gone, delete the picture in the note.',
      );
      check(sentence('note-3')).equals(
        'Not on the server when this device last asked. The note is in '
        'the trash: restore it and delete the picture, or delete the '
        'note forever.',
      );
      check(sentence('note-1')).equals('Not downloaded yet.');
    });

    test('something is moving only while healthy and active', () {
      check(isMoving(aStatus(activity: Activity.downloading))).isTrue();
      check(isMoving(aStatus(activity: Activity.uploading))).isTrue();
      check(isMoving(aStatus())).isFalse();
      final failedWhileHeld = aStatus(
        activity: Activity.uploading,
        health: Health.blocked,
      );
      check(isMoving(failedWhileHeld)).isFalse();
    });
  });

  group('the set-aside rows', () {
    test('a permanent refusal names the code the server gave, if any', () {
      check(reasonForHeldRow(aHeldRow(errorType: 'payload-too-large'))).equals(
        'The server would not accept this change. Reason: '
        'payload-too-large.',
      );
      check(
        reasonForHeldRow(aHeldRow()),
      ).equals('The server would not accept this change.');
    });

    test('a row frozen behind a quarantined version says what it waits '
        'for', () {
      final row = aHeldRow(reason: HoldReason.frozenByQuarantine);

      check(reasonForHeldRow(row)).contains('could not read');
    });

    test('a version this build cannot read says what would release it', () {
      check(
        reasonForQuarantinedRow(aQuarantinedRow(errorType: unknownType)),
      ).contains('Update the app to see it.');
      check(
        reasonForQuarantinedRow(
          aQuarantinedRow(errorType: undecryptableEnvelope),
        ),
      ).contains('does not have the key');
    });

    test('a change whose history the server lost says so and asks for a '
        'report', () {
      final row = aQuarantinedRow(errorType: missingHistory);

      check(reasonForQuarantinedRow(row)).equals(
        'This change builds on an earlier one the server no longer has. It '
        'applies if that one arrives. Please report it.',
      );
    });

    test('a code this build does not know says what it saw', () {
      final row = aQuarantinedRow(errorType: 'a-later-release-wrote-this');

      check(reasonForQuarantinedRow(row)).equals(
        'This version could not be applied. Reason: '
        'a-later-release-wrote-this.',
      );
    });

    test('a record is named by its kind and the head of its id, never by '
        'a title', () {
      check(
        recordTitleFor(RecordKind.note, '0123456789abcdef'),
      ).equals('Note · 01234567');
      check(
        recordTitleFor(null, 'short'),
      ).equals('Record of an unknown type · short');
    });
  });

  group('the refusals', () {
    test('a note in the trash is said as such, not as a retry', () {
      final said = refusalSentenceFor(
        const Failure.noteInTrash(noteId: 'note-1'),
      );

      check(said).equals('That note is in the trash.');
    });
  });
}
