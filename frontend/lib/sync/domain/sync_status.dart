import 'outbox_hold.dart';
import 'quarantined_record.dart';
import 'record_kind.dart';
import 'sync_severity.dart';
import 'unreadable_record.dart';

/// What the whole app can say about sync at a glance.
///
/// Three, not six. The icon that renders this aggregates over every record
/// and every direction, so the only question it can answer is "is anything
/// outstanding, and does it need me". "Syncing now" is deliberately absent:
/// it folds into [waiting], because the one place a user asks for a sync and
/// waits on the answer is the account screen's button, which spins on its
/// own.
enum SyncState {
  /// Nothing is outstanding in either direction.
  synced,

  /// Something is outstanding and time alone will clear it — queued changes,
  /// or a server that is not reachable right now.
  waiting,

  /// Something is outstanding that will not clear on its own, or has been
  /// outstanding long enough that saying nothing would be dishonest.
  attention,
}

/// The one thing to do about a status, when there is one.
///
/// Exactly one, because the surface that names it has a sentence and not a
/// screen. Which record needs what is `F046`'s.
enum SyncRemedy {
  /// Nothing to do.
  none,

  /// Try again — the server was not reached, or an attempt failed for a
  /// reason a later one may not.
  syncNow,

  /// Install a newer build: this one is below the server's API floor, or
  /// below what a record was written for
  /// (`doc/adr/0029-api-version-negotiation.md`,
  /// `doc/adr/0026-payload-format-versioning.md`).
  updateTheApp,

  /// Report it. Nothing this build or a newer one can do makes the record
  /// readable or acceptable, so the sanitized detail is the remedy
  /// (`doc/adr/0024-unapplicable-records-are-quarantined.md` §9).
  report,
}

/// The state of sync, as one value.
///
/// One value rather than a field per fact, because the defect this closes is
/// two counts of the same thing refreshed independently: anything that
/// derives from sync reads this, and there is nothing else to read.
///
/// Built by [SyncStatus.from], which is a pure function of the facts that
/// were observed together. Keeping the derivation out of the tracker is what
/// lets the whole table below be tested without a database, a clock or a
/// stream.
class SyncStatus {
  const SyncStatus({
    required this.state,
    required this.severity,
    required this.remedy,
    required this.lastSuccessfulSync,
    required this.pendingChanges,
    required this.heldRows,
    required this.quarantinedVersions,
    required this.updateRequired,
    required this.isStale,
    required this.lastAttemptFailed,
    required this.isOffline,
  });

  /// Derives a status from the facts, all of which were read together.
  ///
  /// [watchingSince] is what staleness is measured from when this device has
  /// never synced at all: a day of never reaching the server is the same
  /// fact whether or not there was an earlier success to compare against.
  ///
  /// [severityOf] resolves a record's kind to what a hold on it costs. It is
  /// a function rather than a map because the answer belongs to the domain
  /// that owns the kind, and this asks the registry
  /// (`doc/adr/0024-unapplicable-records-are-quarantined.md` §6).
  factory SyncStatus.from({
    required DateTime now,
    required DateTime watchingSince,
    required Duration staleAfter,
    required DateTime? lastSuccessfulSync,
    required int pendingChanges,
    required List<OutboxHoldDetail> held,
    required List<QuarantineDetail> quarantined,
    required bool updateRequired,
    required bool lastAttemptFailed,
    required bool lastAttemptUnreachable,
    required SyncSeverity Function(RecordKind kind) severityOf,
  }) {
    final since = lastSuccessfulSync ?? watchingSince;
    final stale = now.difference(since) > staleAfter;
    final state = _stateOf(
      updateRequired: updateRequired,
      held: held,
      quarantined: quarantined,
      lastAttemptFailed: lastAttemptFailed,
      lastAttemptUnreachable: lastAttemptUnreachable,
      pendingChanges: pendingChanges,
      stale: stale,
    );
    return SyncStatus(
      state: state,
      severity: _severityOf(
        updateRequired: updateRequired,
        held: held,
        quarantined: quarantined,
        severityOf: severityOf,
      ),
      remedy: state == SyncState.synced
          ? SyncRemedy.none
          : _remedyOf(
              updateRequired: updateRequired,
              held: held,
              quarantined: quarantined,
            ),
      lastSuccessfulSync: lastSuccessfulSync,
      pendingChanges: pendingChanges,
      heldRows: held.length,
      quarantinedVersions: quarantined.length,
      updateRequired: updateRequired,
      isStale: stale,
      lastAttemptFailed: lastAttemptFailed,
      isOffline: lastAttemptUnreachable,
    );
  }

  /// What the surface shows before the first read comes back.
  ///
  /// Not a fourth state: "checking" is not something a user needs a word
  /// for, and the read that replaces this is a database count started when
  /// the modules are built — long before the tree renders.
  static const SyncStatus unknown = SyncStatus(
    state: SyncState.waiting,
    severity: SyncSeverity.local,
    remedy: SyncRemedy.none,
    lastSuccessfulSync: null,
    pendingChanges: 0,
    heldRows: 0,
    quarantinedVersions: 0,
    updateRequired: false,
    isStale: false,
    lastAttemptFailed: false,
    isOffline: false,
  );

  final SyncState state;

  /// What the worst outstanding hold costs the account. Meaningful when
  /// [state] is [SyncState.attention], where it is the colour; otherwise it
  /// is [SyncSeverity.local] and nothing reads it.
  final SyncSeverity severity;

  final SyncRemedy remedy;

  /// When a flush last finished, or null if this device has never had one.
  final DateTime? lastSuccessfulSync;

  /// Changes this device still owes the server, held rows included: a held
  /// row is undelivered precisely because it was not delivered.
  final int pendingChanges;

  final int heldRows;
  final int quarantinedVersions;
  final bool updateRequired;

  /// Nothing has synced for longer than the staleness window — measured from
  /// the last success, or from when this device started watching if it has
  /// never had one.
  ///
  /// Carried rather than recomputed by whoever renders it: the window is the
  /// tracker's to set, and a second copy of the threshold in a widget is how
  /// an icon and its sentence come to disagree.
  final bool isStale;

  /// The last attempt failed for a reason that is not connectivity, and
  /// nothing has succeeded since.
  final bool lastAttemptFailed;

  /// The last attempt could not reach the server.
  final bool isOffline;

  /// Whether anything is outstanding in either direction.
  bool get isSettled => state == SyncState.synced;

  static SyncState _stateOf({
    required bool updateRequired,
    required List<OutboxHoldDetail> held,
    required List<QuarantineDetail> quarantined,
    required bool lastAttemptFailed,
    required bool lastAttemptUnreachable,
    required int pendingChanges,
    required bool stale,
  }) {
    if (updateRequired ||
        held.isNotEmpty ||
        quarantined.isNotEmpty ||
        lastAttemptFailed ||
        stale) {
      return SyncState.attention;
    }
    if (pendingChanges > 0 || lastAttemptUnreachable) return SyncState.waiting;
    return SyncState.synced;
  }

  /// The worst severity outstanding.
  ///
  /// A quarantined version with **no kind at all** counts as systemic: it
  /// failed before anything could say what it was, so it cannot be ruled out
  /// as the account's own state.
  static SyncSeverity _severityOf({
    required bool updateRequired,
    required List<OutboxHoldDetail> held,
    required List<QuarantineDetail> quarantined,
    required SyncSeverity Function(RecordKind kind) severityOf,
  }) {
    if (updateRequired) return SyncSeverity.systemic;
    for (final row in held) {
      if (severityOf(row.kind) == SyncSeverity.systemic) {
        return SyncSeverity.systemic;
      }
    }
    for (final version in quarantined) {
      final kind = version.kind;
      if (kind == null || severityOf(kind) == SyncSeverity.systemic) {
        return SyncSeverity.systemic;
      }
    }
    return SyncSeverity.local;
  }

  /// First match wins, worst first: a build that cannot write some records
  /// is worth saying before a record nobody can read, and both before "try
  /// again", which is what everything else comes down to.
  static SyncRemedy _remedyOf({
    required bool updateRequired,
    required List<OutboxHoldDetail> held,
    required List<QuarantineDetail> quarantined,
  }) {
    if (updateRequired) return SyncRemedy.updateTheApp;
    final holds = held.map((row) => row.hold).toSet();
    final errors = quarantined.map((version) => version.errorType).toSet();
    if (holds.contains(OutboxHold.needsANewerWriter) ||
        errors.contains(newerPayloadGeneration) ||
        errors.contains(unknownKind)) {
      return SyncRemedy.updateTheApp;
    }
    if (holds.contains(OutboxHold.rejectedPermanently) ||
        errors.contains(malformedEnvelope) ||
        errors.contains(malformedPayload) ||
        errors.contains(unreadablePayload)) {
      return SyncRemedy.report;
    }
    // Everything else: queued rows, being offline, a failed attempt, a
    // conflict, an inbound hold, and an envelope this device has no key for
    // yet -- that key does arrive, and the retry is what applies the record
    // then.
    return SyncRemedy.syncNow;
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is SyncStatus &&
          other.state == state &&
          other.severity == severity &&
          other.remedy == remedy &&
          other.lastSuccessfulSync == lastSuccessfulSync &&
          other.pendingChanges == pendingChanges &&
          other.heldRows == heldRows &&
          other.quarantinedVersions == quarantinedVersions &&
          other.updateRequired == updateRequired &&
          other.isStale == isStale &&
          other.lastAttemptFailed == lastAttemptFailed &&
          other.isOffline == isOffline;

  @override
  int get hashCode => Object.hash(
    state,
    severity,
    remedy,
    lastSuccessfulSync,
    pendingChanges,
    heldRows,
    quarantinedVersions,
    updateRequired,
    isStale,
    lastAttemptFailed,
    isOffline,
  );

  @override
  String toString() =>
      'SyncStatus(${state.name}, ${severity.name}, ${remedy.name}, '
      'last $lastSuccessfulSync, $pendingChanges pending, $heldRows held, '
      '$quarantinedVersions quarantined'
      '${updateRequired ? ', update required' : ''})';
}
