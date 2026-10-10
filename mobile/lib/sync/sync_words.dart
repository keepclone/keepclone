/// What the app says about sync, in one place.
///
/// The indicator's tooltip, its semantics value and the sync screen's
/// headline are the same sentence, so the glanceable version and the
/// explained version cannot drift apart (ADR-0032 §2).
///
/// **Health first, activity second.** The core holds an activity for a
/// second so it can be seen at all, and that floor may keep "uploading"
/// on screen for a beat after a pass has already failed — so only a
/// healthy status is described by what it is doing. Nothing here derives
/// a health, a loudness, a severity or a remedy: every one of them is
/// already on [Status].
library;

import '../core/core_bindings.dart';
import '../core/core_times.dart';
import '../shared/relative_time.dart';
import '../shared/shared_words.dart';

/// The one sentence the whole status has.
String sentenceFor(Status status, DateTime now) => switch (status.health) {
  Health.broken => _brokenSentence(status, now),
  Health.blocked => _blockedSentence(status, now),
  Health.healthy => _healthySentence(status),
};

/// What a record the whole account depends on needs, and nothing else of
/// the status.
///
/// It reads [Status.systemicRemedy] alone. The whole-status remedy
/// answers a different question — a full account outranks a report, and
/// a stale device turns "try again" into "not synced since" — so beside
/// the banner any of those would read as the cause of the hold, and none
/// of them releases it.
String systemicHoldSentenceFor(Status status) =>
    'Something this account itself depends on is held, not just a note. '
    '${remedySentenceFor(status.systemicRemedy)}';

/// Whether sync is moving something now: healthy, with an activity the
/// core holds. One rule for what pulses the app bar's glyph and what
/// keeps *Sync now* busy, so the two cannot disagree (ADR-0032's
/// 2026-10-06 revision); never a scheduled pass in flight, which would
/// flicker once every five seconds. Health first, as every surface reads
/// it: the core's floor may hold an activity a beat after a pass failed.
bool isMoving(Status status) =>
    status.health == Health.healthy && status.activity != Activity.idle;

/// One sentence per remedy, and nothing else of the status read.
String remedySentenceFor(Remedy remedy) => switch (remedy) {
  Remedy.updateTheApp => 'This app is too old to sync some records. Update it.',
  Remedy.freeSpace => 'Your account is out of storage.',
  Remedy.freeDeviceStorage => deviceFullSentence,
  Remedy.report => 'Some records could not be read or were refused.',
  // `none` is what a healthy status carries and is unreachable from a
  // broken one; it shares this branch because "try again" is the honest
  // thing to say about a broken state with nothing more specific.
  Remedy.syncNow || Remedy.none => _setAsideSentence,
};

/// What is said about a broken state with nothing more specific to name.
const String _setAsideSentence =
    'Some records are set aside and are not syncing.';

/// The headline while this phone's own storage is full: the core read
/// SQLite's full-disk error in a sync pass, and the person can fix it.
/// No "report it", for that reason.
const String deviceFullSentence =
    'This phone is out of storage. Free some space on it.';

/// What a report is asked of, in every at-risk headline: only where the
/// person cannot fix the cause themselves (RFC013).
const String reportItSentence =
    'If this goes on, report it to whoever runs your server.';

/// The headline of a sync that keeps failing, past the first window:
/// what is at risk, since the last successful sync, and the report.
///
/// **The core picks the sentence** ([Status.atRisk]); this only words
/// it. "Yet" where the device has never had a successful sync, as the
/// stale sentence says "has not synced yet".
String atRiskSentenceFor(AtRisk atRisk, Status status, DateTime now) {
  final since = status.lastSuccessfulSyncTime;
  final when = since == null ? 'yet' : 'since ${relativeTime(since, now)}';
  final what = switch (atRisk) {
    AtRisk.outbound => 'Changes made here have not reached the server',
    AtRisk.inbound => 'Nothing has come in from the server',
    AtRisk.thisDevice => 'Sync has not finished on this phone',
  };
  return '$what $when. $reportItSentence';
}

/// When a pull last drained the log: the line under a healthy headline.
String lastSyncedFor(Status status, DateTime now) {
  final last = status.lastSyncedTime;
  if (last == null) return 'Never synced on this device';
  return 'Last synced ${relativeTime(last, now)}';
}

/// When a sync last ended with nothing left to send: the first line
/// under a headline that is not healthy, where the last drained pull
/// would read as fine while the push keeps failing.
String lastSuccessfulSyncFor(Status status, DateTime now) {
  final last = status.lastSuccessfulSyncTime;
  if (last == null) return 'No successful sync on this device yet';
  return 'Last successful sync ${relativeTime(last, now)}';
}

/// When the latest pass started, from the schedule, or null before any
/// has: the second line under a headline that is not healthy. It tells
/// a sync that keeps failing from one that stopped trying.
String? lastTriedFor(Schedule? schedule, DateTime now) {
  final at = schedule?.lastTriedTime;
  if (at == null) return null;
  return 'Last tried ${relativeTime(at, now)}';
}

/// What this device still owes the account: its rows counted, else
/// whether anything at all is owed; null when nothing is.
///
/// Half of the impact, said apart from the inbound half because one
/// number for both directions would hide which is happening. Nothing
/// owed says nothing: the headline already says whether this device's
/// changes are on the server (RFC013).
///
/// **Rows are not all that is owed.** An edit becomes a row only when a
/// pass seals it, and a pass seals after its pull, so one that cannot
/// reach the server seals nothing: offline, the text typed into a note
/// is in no row. [Status.hasUndeliveredWork] is the core's answer to
/// "has something made here not reached the account", edits and
/// pictures alike, and it is a fact rather than a count (ADR-0032's
/// 2026-09-16 revision), so no number is said for them.
///
/// **A picture owed makes it speak too.** It is a change made here that
/// has not gone out, and the flag carries it: every note listed under
/// [picturesWaitingHeading] below is a picture the flag already owes.
String? outboundImpact(Status status) => switch (status.queued) {
  0 when status.hasUndeliveredWork =>
    'Changes made here have not reached the server yet.',
  0 => null,
  1 => '1 change made here has not reached the server yet.',
  final count => '$count changes made here have not reached the server yet.',
};

/// The heading over the notes holding a picture this device has not
/// uploaded yet. The summary's own phrase, continued: these move on
/// their own, so they are not among what is set aside.
const String picturesWaitingHeading = 'Pictures waiting to go out';

/// What a note with a picture not uploaded yet says: the words its tile
/// wears (`delivery_mark.dart`), on a full account too, so the person
/// finds the picture they were told of. No number: the core names the
/// notes and never counts the pictures.
String pictureOwedSentenceFor(AccountState state) => switch (state) {
  AccountState.full => 'Not uploaded yet, waiting for space.',
  _ => 'Not uploaded yet.',
};

/// What this device may not be seeing, or null.
///
/// **Only when the download failed** ([Status.lastPullFailed]): a pass
/// whose pull drained brought everything in, whatever failed after it,
/// and a full account still pulls. Null too while the headline is the
/// inbound at-risk sentence, which already says it, and on a healthy
/// status: an exit flush that skipped its pull leaves the flag as the
/// pass before it left it.
String? inboundImpact(Status status, DateTime now) {
  if (status.health == Health.healthy || !status.lastPullFailed) return null;
  if (status.atRisk == AtRisk.inbound) return null;
  final last = status.lastSyncedTime;
  if (last == null) {
    return 'Nothing has come in from the server yet, so notes from your '
        'other devices may be missing.';
  }
  return 'Nothing has come in since ${relativeTime(last, now)}, so this '
      'device may not be showing the latest.';
}

/// How many pictures this device does not hold yet, or null for none.
///
/// The answer to "can I go offline now", beside the inbound impact and
/// not inside it: a device up to date on every note can still be
/// fetching the pictures they name.
String? picturesNotOnDevice(int count) => switch (count) {
  <= 0 => null,
  1 => '1 picture is not on this device yet.',
  _ => '$count pictures are not on this device yet.',
};

/// What the picture line adds after a download failed: why, what helps,
/// and when the last try was — or nothing.
///
/// **Only after a failure, and not offline.** With no failure the
/// falling count is the proof a tap was honoured; offline, the headline
/// already says why nothing arrives. "Tried just now" right after a tap
/// that failed again is the proof the tap was honoured (ADR-0032's
/// 2026-10-06 revision). The instant is the core's; the age is worked
/// out here, on every build, so the status never moves with the clock.
List<String> picturesFailedFor(Status status, DateTime now) {
  final at = status.lastStallTime;
  if (status.stalledPictures.isEmpty || status.isOffline || at == null) {
    return const [];
  }
  return [picturesFailedReason, 'Tried ${relativeTime(at, now)}.'];
}

/// Why a picture did not come, and what helps, in one line: the person
/// learns the app keeps trying and need not keep tapping.
const String picturesFailedReason =
    'The connection stopped while they were downloading. They will '
    'download when the connection is better.';

/// The heading over the notes holding a picture not on this device yet:
/// where to look for the grey box the summary speaks of.
const String picturesMissingHeading = 'Pictures not on this device yet';

/// What a note holding a picture not on this device says: the inbound
/// twin of the words an owed picture's card wears. No number and no
/// reason: the summary says both once.
const String pictureMissingSentence = 'Not downloaded yet.';

/// What a note says instead when the server answered, the last time this
/// device asked, that it does not hold one of its pictures (RFC008): that
/// answer, and the way out for a picture whose device is gone, since
/// then it never comes.
///
/// **The answer, never the other device's upload.** The list this reads
/// is the last answer, which can be minutes old: the picture may have
/// reached the server since, and a device cannot tell one never sent
/// from one still on its way (ADR-0014 §6). So the words claim only what
/// this device was told. The way out is safe for the same reason: opening
/// the note draws its tile, and that asks the server again before the
/// viewer's Delete is offered, so a picture now stored is drawn instead.
///
/// A note with a stalled picture keeps [pictureMissingSentence]: the
/// core leaves it out of the list this reads.
const String pictureNotStoredSentence =
    'Not on the server when this device last asked. If the device that '
    'added it is gone, delete the picture in the note.';

/// What a note in the trash says instead of [pictureNotStoredSentence]:
/// a trashed note takes no edits, so its picture cannot be deleted
/// there, and the way out is the trash's own.
const String pictureNotStoredInTrashSentence =
    'Not on the server when this device last asked. The note is in the '
    'trash: restore it and delete the picture, or delete the note forever.';

/// What the card of [noteId] says, against the notes the core names as
/// holding a picture the server does not have, and those of them in the
/// trash.
String pictureMissingSentenceFor(
  String noteId, {
  required Set<String> notStored,
  required Set<String> trashed,
}) {
  if (!notStored.contains(noteId)) return pictureMissingSentence;
  return trashed.contains(noteId)
      ? pictureNotStoredInTrashSentence
      : pictureNotStoredSentence;
}

/// What a full account costs, and how to free space. Every act it names
/// frees space the server never refuses to give back (ADR-0035 §4).
const String accountFullExplanation =
    'Changes wait on this device until there is room. Free space: delete '
    'notes or pictures you no longer need, and empty the trash.';

/// How many notes a full account is holding back, or null for none.
String? notesWaitingForRoom(Status status) =>
    switch (status.notesWaitingForRoom.length) {
      0 => null,
      1 => '1 note is waiting for room.',
      final count => '$count notes are waiting for room.',
    };

/// What a record is, for a surface that has to name one. The wire's
/// vocabulary is not the user's.
String kindLabelFor(RecordKind? kind) => switch (kind) {
  RecordKind.note => 'Note',
  RecordKind.labels => 'Labels',
  RecordKind.settings => 'Settings',
  RecordKind.devices => 'Devices',
  null => 'Record of an unknown type',
};

/// The kind and the head of a record's id — enough to tell two set-aside
/// records apart, and never a title. Which note it is, is answered on
/// the note's own card; a record id is not content.
String recordTitleFor(RecordKind? kind, String recordId) {
  final head = recordId.length <= 8 ? recordId : recordId.substring(0, 8);
  return '${kindLabelFor(kind)} · $head';
}

/// Why an edit of this device's has not gone out.
String reasonForHeldRow(HeldRow row) => switch (row.reason) {
  HoldReason.frozenByQuarantine =>
    'This change is waiting for a version of this record that this app '
        'could not read.',
  HoldReason.rejectedPermanently => _refusalFor(row.errorType),
  HoldReason.needsANewerWriter =>
    'This record was written by a newer version of the app. Update this '
        'app to edit it.',
};

/// The server's own code, shown and never branched on: it is an open set
/// the server also writes, and the core is what derived the remedy.
String _refusalFor(String? errorType) {
  if (errorType == null) return 'The server would not accept this change.';
  return 'The server would not accept this change. Reason: $errorType.';
}

/// Why a version from the account has not been applied on this device.
///
/// The codes are `keepclone-sync`'s `error_types`, which is a closed set
/// today and a growing one: a build meeting a code a later release
/// writes says what it saw rather than inventing a remedy for it.
String reasonForQuarantinedRow(QuarantinedRow row) => switch (row.errorType) {
  undecryptableEnvelope =>
    'This device does not have the key for this version yet. It applies '
        'once the key arrives.',
  unsupportedSuite =>
    'This version uses encryption this app does not know. Update the app '
        'to read it.',
  malformedEnvelope =>
    'This version does not say what format it is in. It looks corrupt — '
        'please report it.',
  unknownType =>
    'This is a kind of record this app version does not know. Update the '
        'app to see it.',
  typeMismatch =>
    'This version is not the kind of record it was expected to be. Please '
        'report it.',
  newerPayloadGeneration =>
    'This record has data from a newer app version. It is preserved and '
        'needs an update to be shown.',
  malformedPayload =>
    'This version could not be read at all. It looks corrupt — please '
        'report it.',
  behindCheckpoint =>
    'This version is older than what this device already holds of the '
        'record.',
  behindAHeldVersion => 'Waiting for an earlier version of the same record.',
  missingHistory =>
    'This change builds on an earlier one the server no longer has. It '
        'applies if that one arrives. Please report it.',
  final other => 'This version could not be applied. Reason: $other.',
};

const String undecryptableEnvelope = 'undecryptable-envelope';
const String unsupportedSuite = 'unsupported-suite';
const String malformedEnvelope = 'malformed-envelope';
const String unknownType = 'unknown-type';
const String typeMismatch = 'type-mismatch';
const String newerPayloadGeneration = 'newer-payload-generation';
const String malformedPayload = 'malformed-payload';
const String behindCheckpoint = 'behind-checkpoint';
const String behindAHeldVersion = 'behind-a-held-version';
const String missingHistory = 'missing-history';

/// The settled state of the set-aside section, said in full rather than
/// as an empty list. It answers for the records only — what the outbox
/// owes and what this device may not have seen are their own sentences.
const String nothingIsSetAside =
    'No record is held, and none arrived that could not be read.';

/// What a note holding [count] pictures the server refused as too large
/// says. The remedy is in the note, where the picture's viewer deletes
/// it: the server's limit is its administrator's, and nothing on this
/// device moves it, so there is no retry to offer.
String picturesTooLargeFor(int count) => count == 1
    ? '1 picture is too large for this server. Delete it from its note.'
    : '$count pictures are too large for this server. Delete them from '
          'their note.';

/// What is said when the core refuses something this slice asked for.
/// Nothing the core answered is rendered.
String refusalSentenceFor(Failure failure) => switch (failure) {
  Failure_SignedOut() => signedOut,
  Failure_AccountFull() =>
    'This account is full. Empty the trash, or remove some pictures.',
  Failure_NoHeldRow() => 'There is nothing left to retry on this record.',
  Failure_NoSuchNotice() => 'This copy has already been dealt with.',
  Failure_NoSuchNote() => 'That note is no longer here.',
  Failure_NoteInTrash() => 'That note is in the trash.',
  _ => 'That could not be done. Try again.',
};

/// Rows first, then the flag: an edit no pass has sealed yet, and a
/// picture not uploaded yet, are in no row, and rows alone would call
/// the account synced over them (ADR-0032's 2026-09-26 revision). The
/// flag has no count, so neither does its sentence.
///
/// **The two questions, in their order** (ADR-0032's 2026-10-06
/// revision): what waits to go out is said first, and only with nothing
/// owed does a picture missing here hold "synced" off. A picture that can
/// never arrive is not counted by the core, so it holds nothing off.
String _healthySentence(Status status) => switch (status.activity) {
  Activity.downloading => 'Downloading new data from the server',
  Activity.uploading => 'Uploading your changes to the server',
  Activity.idle when status.queued == 1 => '1 change waiting to be sent',
  Activity.idle when status.queued > 1 =>
    '${status.queued} changes waiting to be sent',
  Activity.idle when status.hasUndeliveredWork => 'Changes waiting to be sent',
  Activity.idle when status.attachmentsNotOnDevice > 0 =>
    picturesNotHereSentence,
  Activity.idle =>
    status.lastSyncedAt == null
        ? 'Nothing is waiting to sync'
        : 'Everything is synced',
};

/// The headline while everything made here is on the server and some
/// pictures are not on this device yet: the answer to both questions, in
/// their order, without the word "synced", which is kept for both-yes. No
/// number: the screen's picture line says how many.
const String picturesNotHereSentence =
    'Your changes are on the server. Some pictures are not on this device '
    'yet.';

/// Sync is not happening and a later attempt may well fix it. Being
/// offline is named as itself rather than as a failure, because that is
/// what it is.
///
/// A full phone names its own fix from the first pass that meets it.
/// Past the first window, a sync that keeps failing online says what is
/// at risk, as the core picked it; offline, or with nothing failing, it
/// says how long since the last successful sync.
String _blockedSentence(Status status, DateTime now) {
  if (status.remedy == Remedy.freeDeviceStorage) return deviceFullSentence;
  final atRisk = status.atRisk;
  if (atRisk != null) return atRiskSentenceFor(atRisk, status, now);
  if (status.isStale) return _staleSentence(status, now);
  if (status.isOffline) {
    return 'Offline. Your changes are saved on this device.';
  }
  return 'The last sync failed. Trying again shortly.';
}

/// Sync cannot continue on its own. One remedy, worst first — and where
/// that remedy is only "try again", what is at risk, or how long it has
/// been, says more than the remedy does.
String _brokenSentence(Status status, DateTime now) {
  final remedy = status.remedy;
  final triesAgain = remedy == Remedy.syncNow || remedy == Remedy.none;
  final atRisk = status.atRisk;
  if (triesAgain && atRisk != null) {
    return atRiskSentenceFor(atRisk, status, now);
  }
  if (triesAgain && status.isStale) return _staleSentence(status, now);
  return remedySentenceFor(remedy);
}

/// Counted from the last successful sync, the instant the colour counts
/// from, so the date and the colour agree.
String _staleSentence(Status status, DateTime now) {
  final last = status.lastSuccessfulSyncTime;
  if (last == null) {
    return 'This device has not synced yet. Check the connection and sync '
        'again.';
  }
  return 'Not synced since ${relativeTime(last, now)}. Check the connection '
      'and sync again.';
}
