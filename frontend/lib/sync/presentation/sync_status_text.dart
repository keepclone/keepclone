import '../../core/util/relative_time.dart';
import '../domain/blob_reclaim.dart';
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

/// When this device last finished a sync, for a surface with room to say it.
String lastSyncedFor(SyncStatus status, DateTime now) {
  final last = status.lastSuccessfulSync;
  if (last == null) return 'Never synced on this device';
  return 'Last synced ${relativeTime(last, now)}';
}

/// What this device's last collection sweep achieved, for the same surface.
///
/// Three states and not two. "Never" is its own sentence, because a device
/// that has never swept and one that swept and found nothing are different
/// facts and only the second has a date.
///
/// A sweep that freed nothing says exactly that, and deliberately does not
/// claim there was nothing to free: the same zero covers a sweep the rails
/// stopped from proposing, and which of the five preconditions failed is a log
/// line rather than a sentence here
/// (`doc/adr/0014-attachments-as-content-addressed-blobs.md`).
String reclaimedFor(BlobReclaim? reclaim, DateTime now) {
  if (reclaim == null) {
    return 'This device has not reclaimed unused storage yet.';
  }
  final when = relativeTime(reclaim.at, now);
  if (reclaim.freedBytes == 0) {
    return 'Checked for unused storage $when; nothing was freed.';
  }
  return 'Freed ${_sizeOf(reclaim.freedBytes)} of unused storage $when.';
}

/// A byte count in the largest unit that leaves it above one.
///
/// Powers of 1024 and named as such, matching every other size in this app
/// (`BlobService.maxBlobBytes` is 10 MiB). One decimal place above a kibibyte,
/// because the figure is read once and compared against nothing.
String _sizeOf(int bytes) {
  const units = ['KiB', 'MiB', 'GiB'];
  if (bytes < 1024) return '$bytes bytes';
  var size = bytes / 1024;
  var unit = 0;
  while (size >= 1024 && unit < units.length - 1) {
    size /= 1024;
    unit++;
  }
  return '${size.toStringAsFixed(1)} ${units[unit]}';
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

/// What this device may not be seeing, or null when it is up to date.
///
/// The other half, and the one that had no sentence before: a device with an
/// empty outbox and no way to pull looks settled and is not.
/// `lastSuccessfulSync` already answers "when did this device last hear from
/// the server", because a flush is pull-then-push — so the fact is old and
/// only the sentence is new.
String? inboundImpact(SyncStatus status, DateTime now) {
  if (status.health == SyncHealth.healthy) return null;
  final last = status.lastSuccessfulSync;
  if (last == null) {
    return 'Nothing has come in from the server yet, so notes from your '
        'other devices may be missing.';
  }
  return 'Nothing has come in since ${relativeTime(last, now)}, so this '
      'device may not be showing the latest.';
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

/// Sync cannot continue on its own: a record is set aside, or this build is
/// below the server's floor. One remedy, worst first.
String _brokenSentence(SyncStatus status, DateTime now) =>
    switch (status.remedy) {
      SyncRemedy.updateTheApp =>
        'This app is too old to sync some records. Update it.',
      SyncRemedy.report => 'Some records could not be read or were refused.',
      // `none` is unreachable from a derived broken status — it is what a
      // healthy one carries — and it belongs here rather than in its own
      // branch, because "try again" is the honest thing to say about a
      // broken state with nothing more specific to name.
      SyncRemedy.syncNow || SyncRemedy.none => _setAsideSentence(status, now),
    };

String _setAsideSentence(SyncStatus status, DateTime now) {
  if (status.isStale) return _staleSentence(status, now);
  return 'Some records are set aside and are not syncing.';
}
