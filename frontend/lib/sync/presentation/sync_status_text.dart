import '../../core/util/relative_time.dart';
import '../domain/sync_status.dart';

/// What the sync status says, in one sentence.
///
/// The single source both surfaces read — the app bar icon's tooltip and the
/// account screen's Sync tile — so that the glanceable version and the
/// explained version cannot drift apart. That drift is the defect this task
/// closes, one layer down.
///
/// The sentence names the remedy the status carries, because an attention
/// state the user cannot act on is only an alarm.
String sentenceFor(SyncStatus status, DateTime now) => switch (status.state) {
  SyncState.synced =>
    status.lastSuccessfulSync == null
        ? 'Nothing is waiting to sync'
        : 'Everything is synced',
  SyncState.waiting => _waitingSentence(status),
  SyncState.attention => _attentionSentence(status, now),
};

/// When this device last finished a sync, for a surface with room to say it.
String lastSyncedFor(SyncStatus status, DateTime now) {
  final last = status.lastSuccessfulSync;
  if (last == null) return 'Never synced on this device';
  return 'Last synced ${relativeTime(last, now)}';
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

/// The pending count first: a number the user can compare against what they
/// remember typing beats a state word. Being offline is what is left when
/// nothing is queued.
///
/// Neither holds only for [SyncStatus.unknown], the seed published before the
/// first read comes back — which is why "checking" is a sentence here and not
/// a fourth state.
String _waitingSentence(SyncStatus status) {
  if (status.pendingChanges > 0) {
    return '${status.pendingChanges} change(s) waiting to be sent';
  }
  if (status.isOffline) {
    return 'Offline. Your changes are saved on this device.';
  }
  return 'Checking…';
}

String _attentionSentence(SyncStatus status, DateTime now) =>
    switch (status.remedy) {
      SyncRemedy.updateTheApp =>
        'This app is too old to sync some records. Update it.',
      SyncRemedy.report => 'Some records could not be read or were refused.',
      // `none` is unreachable from a derived status — it is what a settled
      // one carries — and it belongs here rather than in its own branch,
      // because "try again" is the honest thing to say about an attention
      // state with nothing more specific to name.
      SyncRemedy.syncNow || SyncRemedy.none => _tryAgainSentence(status, now),
    };

String _tryAgainSentence(SyncStatus status, DateTime now) {
  if (status.isStale) {
    final last = status.lastSuccessfulSync;
    if (last == null) {
      return 'This device has not synced yet. Check the connection and '
          'sync again.';
    }
    return 'Not synced since ${relativeTime(last, now)}. Check the '
        'connection and sync again.';
  }
  if (status.lastAttemptFailed) return 'The last sync failed. Try again.';
  return 'Some changes have not reached the server yet.';
}
