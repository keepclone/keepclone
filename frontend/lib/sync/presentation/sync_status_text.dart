import '../../core/util/relative_time.dart';
import '../domain/account_storage.dart';
import '../domain/sync_status.dart';

/// What the sync status says, in one sentence.
///
/// The single source every surface reads — the app bar icon's tooltip and
/// semantics label, and the sync screen's headline — so that the glanceable
/// version and the explained version cannot drift apart.
///
/// **Health first, activity second**
/// (`doc/adr/0032-what-the-app-says-about-sync.md` §5). The activity floor
/// may hold "uploading" on screen for a beat after a flush has failed, so
/// only a healthy status is described by what it is doing. That is what
/// keeps the latch from ever delaying bad news.
///
/// A broken status names the remedy it carries, because a state the user
/// cannot act on is only an alarm.
String sentenceFor(SyncStatus status, DateTime now) {
  // The seed, before the first read comes back. Not a health value: it says
  // the facts have not been looked at, which is not a claim about any of
  // them.
  if (!status.observed) return 'Checking…';
  return switch (status.health) {
    SyncHealth.broken => _brokenSentence(status, now),
    SyncHealth.blocked => _blockedSentence(status, now),
    SyncHealth.healthy => _healthySentence(status),
  };
}

/// What the systemic hold banner says: that the account's own state is
/// held, and what those records need.
///
/// Reads [SyncStatus.systemicRemedy] and nothing else of [status]. The
/// sentence [sentenceFor] gives is about the whole status — a full account
/// ranks above a report, a held note's remedy can outrank the settings
/// record's, and "try again" turns into "not synced since" once the status
/// is stale — so beside any of those it would name a remedy that does not
/// help the held record, and read as its cause.
String systemicHoldSentenceFor(SyncStatus status) =>
    'Something this account itself depends on is held, not just a note. '
    '${_remedySentence(status.systemicRemedy)}';

/// When this device last finished a sync, for a surface with room to say it.
String lastSyncedFor(SyncStatus status, DateTime now) {
  final last = status.lastSuccessfulSync;
  if (last == null) return 'Never synced on this device';
  return 'Last synced ${relativeTime(last, now)}';
}

/// What this device still owes the server, always sayable.
///
/// Half of the impact the sync screen owes the user, and correct on its own:
/// "nothing is waiting to go out" beside "this device may not be showing the
/// latest" is a real pair of sentences, and rolling the two directions into
/// one number would hide which of them is happening
/// (`doc/adr/0024-unapplicable-records-are-quarantined.md` §8,
/// `doc/adr/0028-outbox-gate.md` §7).
String outboundImpact(SyncStatus status) {
  final count = status.pendingChanges;
  if (count == 0) return 'Nothing is waiting to go out.';
  if (count == 1) return '1 change made here has not reached the server yet.';
  return '$count changes made here have not reached the server yet.';
}

/// How many pictures this device does not hold yet, or null when there is
/// nothing to say.
///
/// The answer to "can I go offline now", beside the inbound impact rather
/// than inside it: a device that is up to date on every note can still be
/// fetching the pictures they name. Null for none, and for a count nobody
/// keeps (`SyncModule.attachmentsNotOnDevice`).
String? picturesNotOnDevice(int? count) => switch (count) {
  null || <= 0 => null,
  1 => '1 picture is not on this device yet.',
  _ => '$count pictures are not on this device yet.',
};

/// What this device may not be seeing, or null when it is up to date.
///
/// The other half, and the one that had no sentence before: a device with an
/// empty outbox and no way to pull looks settled and is not.
/// `lastSuccessfulSync` already answers "when did this device last hear from
/// the server", because a flush is pull-then-push — so the fact is old and
/// only the sentence is new.
///
/// Null too when a full account is the only thing wrong: it still pulls, so
/// saying nothing has come in would be false.
String? inboundImpact(SyncStatus status, DateTime now) {
  if (status.health == SyncHealth.healthy) return null;
  if (status.isOnlyTheAccountFull) return null;
  final last = status.lastSuccessfulSync;
  if (last == null) {
    return 'Nothing has come in from the server yet, so notes from your '
        'other devices may be missing.';
  }
  return 'Nothing has come in since ${relativeTime(last, now)}, so this '
      'device may not be showing the latest.';
}

/// What a full account costs and how to free space.
///
/// The sync screen's sentence under the headline while the account is full,
/// where the icon's tooltip has room only for the headline. Every act it
/// names frees space the server never refuses to give back
/// (`doc/adr/0035-an-accounts-storage-is-bounded.md` §4).
const String accountFullExplanation =
    'Changes wait on this device until there is room. Free space: delete '
    'notes or pictures you no longer need, and empty the trash.';

/// What the account stores, and against what, for the sync screen.
///
/// "412 MB of 1 GB used" when a limit applies, "412 MB used" when nothing
/// bounds the account.
String storageUsedFor(AccountStorageFigure figure) {
  final used = bytesFor(figure.totalBytes);
  final limit = figure.limitBytes;
  if (limit == null) return '$used used';
  return '$used of ${bytesFor(limit)} used';
}

/// How far along its limit the account is, from 0 to 1, or null when
/// nothing bounds it and there is nothing to draw a bar against.
///
/// A limit of zero bounds the account at nothing, which is as full as it
/// gets.
double? storageFractionFor(AccountStorageFigure figure) {
  final limit = figure.limitBytes;
  if (limit == null) return null;
  if (limit <= 0) return 1;
  return (figure.totalBytes / limit).clamp(0, 1).toDouble();
}

/// [bytes] in the largest unit it reaches, 1024 to the next: "512 B",
/// "4.5 KB", "412 MB", "1 GB".
///
/// Whole numbers from 100 up and one decimal below that, without a trailing
/// ".0": precise enough to watch a figure move as space is freed, short
/// enough for a line under a headline.
String bytesFor(int bytes) {
  const units = ['B', 'KB', 'MB', 'GB', 'TB'];
  var value = bytes.toDouble();
  var unit = 0;
  while (value >= 1024 && unit < units.length - 1) {
    value /= 1024;
    unit++;
  }
  if (unit == 0) return '$bytes B';
  final digits = value >= 100 ? 0 : 1;
  final shown = value.toStringAsFixed(digits);
  final trimmed = shown.endsWith('.0')
      ? shown.substring(0, shown.length - 2)
      : shown;
  return '$trimmed ${units[unit]}';
}

/// What is set aside in either direction, or null when nothing is.
///
/// Two numbers rather than one: an edit of the user's that has not gone out
/// and a version of the account's that would not come in are different
/// losses, and rolling them together would hide which one is happening
/// (`doc/adr/0024-unapplicable-records-are-quarantined.md` §8,
/// `doc/adr/0028-outbox-gate.md` §7).
String? heldAndQuarantinedFor(SyncStatus status) {
  final parts = [
    if (status.heldRows > 0) '${status.heldRows} change(s) held back',
    if (status.quarantinedVersions > 0)
      '${status.quarantinedVersions} version(s) could not be applied',
  ];
  return parts.isEmpty ? null : parts.join(', ');
}

/// The activity first, because it is the thing that is happening; then the
/// queue, because a number the user can compare against what they remember
/// typing beats a state word.
///
/// The settled sentence is the only one that claims a delivery, and it is
/// reachable only with nothing running and nothing outstanding — which is
/// the whole point of the activity axis.
String _healthySentence(SyncStatus status) => switch (status.activity) {
  SyncActivity.downloading => 'Downloading new data from the server',
  SyncActivity.uploading => 'Uploading your changes to the server',
  SyncActivity.idle when status.pendingChanges > 0 =>
    '${status.pendingChanges} change(s) waiting to be sent',
  SyncActivity.idle =>
    status.lastSuccessfulSync == null
        ? 'Nothing is waiting to sync'
        : 'Everything is synced',
};

/// Sync is not happening, and a later attempt may well fix it. Being offline
/// is named as itself rather than as a failure, because that is what it is.
String _blockedSentence(SyncStatus status, DateTime now) {
  if (status.isStale) return _staleSentence(status, now);
  if (status.isOffline) {
    return 'Offline. Your changes are saved on this device.';
  }
  return 'The last sync failed. Trying again shortly.';
}

String _staleSentence(SyncStatus status, DateTime now) {
  final last = status.lastSuccessfulSync;
  if (last == null) {
    return 'This device has not synced yet. Check the connection and sync '
        'again.';
  }
  return 'Not synced since ${relativeTime(last, now)}. Check the connection '
      'and sync again.';
}

/// Sync cannot continue on its own: a record is set aside, this build is
/// below the server's floor, or the account is full. One remedy, worst
/// first — and when that remedy is only "try again", how long it has been
/// says more than the remedy does.
String _brokenSentence(SyncStatus status, DateTime now) {
  final remedy = status.remedy;
  final triesAgain = remedy == SyncRemedy.syncNow || remedy == SyncRemedy.none;
  if (triesAgain && status.isStale) return _staleSentence(status, now);
  return _remedySentence(remedy);
}

/// One sentence per remedy, and nothing else of the status read.
String _remedySentence(SyncRemedy remedy) => switch (remedy) {
  SyncRemedy.updateTheApp =>
    'This app is too old to sync some records. Update it.',
  SyncRemedy.freeSpace => 'Your account is out of storage.',
  SyncRemedy.report => 'Some records could not be read or were refused.',
  // `none` is unreachable from a derived broken status — it is what a
  // healthy one carries — and it belongs here rather than in its own
  // branch, because "try again" is the honest thing to say about a
  // broken state with nothing more specific to name.
  SyncRemedy.syncNow ||
  SyncRemedy.none => 'Some records are set aside and are not syncing.',
};
