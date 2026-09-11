import 'package:flutter/foundation.dart';

import 'outbox_hold.dart';
import 'quarantined_record.dart';
import 'record_kind.dart';
import 'sync_activity.dart';
import 'sync_severity.dart';
import 'unreadable_record.dart';

export 'sync_activity.dart';

/// Whether sync can happen at all
/// (`doc/adr/0032-what-the-app-says-about-sync.md` §1).
///
/// The second of the two axes, and deliberately not about how much work is
/// outstanding: three changes queued on a working connection are
/// [healthy], and what says they are waiting is [SyncActivity] and the
/// count beside the icon. Health answers "can it", activity answers "what
/// is it doing", and every sentence the app has is a cell in that grid.
enum SyncHealth {
  /// Nothing is in the way.
  healthy,

  /// Sync is not happening, and a later attempt may well fix it — the
  /// server was not reached, an attempt failed, or nothing has synced for
  /// longer than the staleness window.
  blocked,

  /// Sync is not happening and retrying is not the answer: a record is set
  /// aside in one direction or the other, or this build is below the
  /// server's API floor.
  broken,
}

/// How loudly to say it.
///
/// Derived in the domain rather than in the icon, because the glyph, the
/// colour, the tooltip and the sync screen all have to agree — two surfaces
/// deriving loudness from the same status independently is `F001`'s own
/// defect one layer up. The ladder is in [SyncStatus._loudnessOf].
enum SyncLoudness {
  /// Ordinary. Being offline for a while is here, and so is a queued edit.
  calm,

  /// Worth noticing: something is set aside, or nothing has synced in a day.
  warn,

  /// Worth interrupting for: the account's own state is affected, or
  /// nothing has synced in a week.
  alarm,
}

/// The one thing to do about a status, when there is one.
///
/// Exactly one, because the surface that names it has a sentence and not a
/// screen. Which record needs what is `RecordAttention`'s, and the screen
/// that renders it.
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
/// **Two axes and not one enum** ([activity] and [health],
/// `doc/adr/0032-what-the-app-says-about-sync.md`). They are independent
/// questions, so a single state would need their product; what a reader
/// wants is usually one cell of the grid, and [loudness] is the third value
/// derived from both of them plus [severity] and time.
///
/// Built by [SyncStatus.from], which is a pure function of the facts that
/// were observed together. Keeping the derivation out of the tracker is what
/// lets the whole table below be tested without a database, a clock or a
/// stream.
///
/// **What is not on it: when the next attempt is.** That instant moves with
/// the clock, and this value is compared by value precisely so that
/// republishing it every five seconds does not rebuild the tree. The
/// scheduler exposes it and the one screen that counts down reads it there
/// (`SyncModule.nextAttemptAt`).
class SyncStatus {
  const SyncStatus({
    required this.activity,
    required this.health,
    required this.loudness,
    required this.severity,
    required this.remedy,
    required this.lastSuccessfulSync,
    required this.pendingChanges,
    required this.held,
    required this.quarantined,
    required this.updateRequired,
    required this.isStale,
    required this.isStuck,
    required this.lastAttemptFailed,
    required this.isOffline,
    this.observed = true,
  });

  /// Derives a status from the facts, all of which were read together.
  ///
  /// [watchingSince] is what staleness is measured from when this device has
  /// never synced at all: a day of never reaching the server is the same
  /// fact whether or not there was an earlier success to compare against.
  ///
  /// [staleAfter] and [stuckAfter] are the two escalation windows — a
  /// blocked state is calm until the first and as loud as a broken one past
  /// the second, because a week unreachable is not a connection that comes
  /// back on its own.
  ///
  /// [severityOf] resolves a record's kind to what a hold on it costs. It is
  /// a function rather than a map because the answer belongs to the domain
  /// that owns the kind, and this asks the registry
  /// (`doc/adr/0024-unapplicable-records-are-quarantined.md` §6).
  factory SyncStatus.from({
    required DateTime now,
    required DateTime watchingSince,
    required Duration staleAfter,
    required Duration stuckAfter,
    required SyncActivity activity,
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
    final elapsed = now.difference(since);
    final stale = elapsed > staleAfter;
    final stuck = elapsed > stuckAfter;
    // Every aggregate reads the filtered list, never `held`: a row its own
    // domain is holding is not a fault and must not colour, escalate or
    // name a remedy.
    final needingAttention = _needingAttention(held);
    final health = _healthOf(
      updateRequired: updateRequired,
      held: needingAttention,
      quarantined: quarantined,
      lastAttemptFailed: lastAttemptFailed,
      lastAttemptUnreachable: lastAttemptUnreachable,
      stale: stale,
    );
    final severity = _severityOf(
      updateRequired: updateRequired,
      held: needingAttention,
      quarantined: quarantined,
      severityOf: severityOf,
    );
    return SyncStatus(
      activity: activity,
      health: health,
      loudness: _loudnessOf(
        health: health,
        severity: severity,
        stale: stale,
        stuck: stuck,
      ),
      severity: severity,
      remedy: health == SyncHealth.healthy
          ? SyncRemedy.none
          : _remedyOf(
              updateRequired: updateRequired,
              held: needingAttention,
              quarantined: quarantined,
            ),
      lastSuccessfulSync: lastSuccessfulSync,
      pendingChanges: pendingChanges,
      held: held,
      quarantined: quarantined,
      updateRequired: updateRequired,
      isStale: stale,
      isStuck: stuck,
      lastAttemptFailed: lastAttemptFailed,
      isOffline: lastAttemptUnreachable,
    );
  }

  /// What the surface shows before the first read comes back.
  ///
  /// Not a fourth health value: [observed] says the facts have not been read
  /// yet, which is a different claim from any of them. It matters only for
  /// the frame or two before the read that replaces it — that read is a
  /// database count started when the modules are built, long before the tree
  /// renders — and it exists so those frames do not show a checkmark over an
  /// account nothing has looked at.
  static const SyncStatus unknown = SyncStatus(
    activity: SyncActivity.idle,
    health: SyncHealth.healthy,
    loudness: SyncLoudness.calm,
    severity: SyncSeverity.local,
    remedy: SyncRemedy.none,
    lastSuccessfulSync: null,
    pendingChanges: 0,
    held: [],
    quarantined: [],
    updateRequired: false,
    isStale: false,
    isStuck: false,
    lastAttemptFailed: false,
    isOffline: false,
    observed: false,
  );

  /// What sync is doing now, held visible for a beat by `SyncActivityLatch`
  /// so a sub-second flush is something a user can see.
  final SyncActivity activity;

  /// Whether sync can happen at all.
  final SyncHealth health;

  /// How loudly to say it — the colour, and nothing else.
  final SyncLoudness loudness;

  /// What the worst outstanding hold costs the account. Meaningful when
  /// [health] is [SyncHealth.broken], where it decides [loudness];
  /// otherwise it is [SyncSeverity.local] and nothing reads it.
  final SyncSeverity severity;

  final SyncRemedy remedy;

  /// When a flush last finished, or null if this device has never had one.
  final DateTime? lastSuccessfulSync;

  /// Changes this device still owes the server, held rows included: a held
  /// row is undelivered precisely because it was not delivered.
  final int pendingChanges;

  /// Every row the gate is holding back, in outbox order — the faults and
  /// the one hold that is not one.
  ///
  /// Carried rather than counted, because the screen that names a record and
  /// the icon that counts them must be the same fact: a list loaded beside
  /// the status is how the two came to disagree before `F001`.
  final List<OutboxHoldDetail> held;

  /// Every version this device pulled and could not apply, in `seq` order.
  final List<QuarantineDetail> quarantined;

  final bool updateRequired;

  /// Nothing has synced for longer than the staleness window — measured from
  /// the last success, or from when this device started watching if it has
  /// never had one.
  ///
  /// Carried rather than recomputed by whoever renders it: the window is the
  /// tracker's to set, and a second copy of the threshold in a widget is how
  /// an icon and its sentence come to disagree.
  final bool isStale;

  /// Nothing has synced for longer than the second window, at which point a
  /// state a retry might fix reads as loudly as one it cannot.
  final bool isStuck;

  /// The last attempt failed for a reason that is not connectivity, and
  /// nothing has succeeded since.
  final bool lastAttemptFailed;

  /// The last attempt could not reach the server.
  final bool isOffline;

  /// Whether the facts behind this have been read at all. False only on
  /// [unknown].
  final bool observed;

  /// Whether sync can happen and nothing is outstanding in either direction.
  bool get isSettled =>
      health == SyncHealth.healthy &&
      activity == SyncActivity.idle &&
      pendingChanges == 0;

  /// The held rows that are somebody's problem.
  ///
  /// **Two of the six are not.** A row its owning domain is holding clears
  /// when that domain releases it, which is the user closing the note they
  /// are typing in (`doc/adr/0030-versions-arriving-under-a-live-editor.md`);
  /// a row waiting on its blobs clears when the upload finishes, which is
  /// the device getting a connection
  /// (`doc/adr/0034-attachments-are-a-list-on-the-note-record.md`). Neither
  /// is anything gone wrong, and reporting them would make typing and
  /// attaching a photograph look like errors.
  ///
  /// Both are still undelivered changes, so they stay inside
  /// [pendingChanges] and the shell says an edit is waiting rather than
  /// looking synced.
  List<OutboxHoldDetail> get needingAttention => _needingAttention(held);

  /// How many rows are held for a reason worth reporting.
  int get heldRows => needingAttention.length;

  int get quarantinedVersions => quarantined.length;

  static List<OutboxHoldDetail> _needingAttention(
    List<OutboxHoldDetail> held,
  ) => held
      .where(
        (row) =>
            row.hold != OutboxHold.frozenByOwningDomain &&
            row.hold != OutboxHold.blobsNotYetStored,
      )
      .toList(growable: false);

  /// Whether sync can happen, worst first.
  ///
  /// A record set aside in either direction is [SyncHealth.broken] whatever
  /// its remedy turns out to be: the account is provably missing something,
  /// and how bad that is is [severity]'s answer rather than this one.
  /// Everything a later attempt may clear on its own is
  /// [SyncHealth.blocked], and queued work on a working connection is
  /// neither.
  static SyncHealth _healthOf({
    required bool updateRequired,
    required List<OutboxHoldDetail> held,
    required List<QuarantineDetail> quarantined,
    required bool lastAttemptFailed,
    required bool lastAttemptUnreachable,
    required bool stale,
  }) {
    if (updateRequired || held.isNotEmpty || quarantined.isNotEmpty) {
      return SyncHealth.broken;
    }
    if (lastAttemptFailed || lastAttemptUnreachable || stale) {
      return SyncHealth.blocked;
    }
    return SyncHealth.healthy;
  }

  /// The ladder, and the only place colour is decided
  /// (`doc/adr/0032-what-the-app-says-about-sync.md` §2).
  ///
  /// Being offline is calm while it is recent, because it is the normal
  /// state of an offline-first app and a warning that is usually correct is
  /// one people stop reading. It escalates on time alone: the first window
  /// says the notes on screen may be out of date, the second that this is
  /// not a connection which comes back on its own.
  static SyncLoudness _loudnessOf({
    required SyncHealth health,
    required SyncSeverity severity,
    required bool stale,
    required bool stuck,
  }) => switch (health) {
    SyncHealth.healthy => SyncLoudness.calm,
    SyncHealth.broken => switch (severity) {
      SyncSeverity.local => SyncLoudness.warn,
      SyncSeverity.systemic => SyncLoudness.alarm,
    },
    SyncHealth.blocked when stuck => SyncLoudness.alarm,
    SyncHealth.blocked when stale => SyncLoudness.warn,
    SyncHealth.blocked => SyncLoudness.calm,
  };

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

  /// By value, down to the rows.
  ///
  /// The tracker republishes every five seconds whether anything moved or
  /// not, and every surface rebuilds on a status that differs — so equality
  /// is what keeps the tick from rebuilding the tree. **Nothing that moves
  /// with the clock may be a field here**, which is why the next attempt's
  /// instant is not one. The lists are compared with `listEquals` from
  /// Flutter's own foundation rather than `package:collection`, which is a
  /// transitive dependency only and would trip
  /// `depend_on_referenced_packages`.
  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is SyncStatus &&
          other.activity == activity &&
          other.health == health &&
          other.loudness == loudness &&
          other.severity == severity &&
          other.remedy == remedy &&
          other.lastSuccessfulSync == lastSuccessfulSync &&
          other.pendingChanges == pendingChanges &&
          listEquals(other.held, held) &&
          listEquals(other.quarantined, quarantined) &&
          other.updateRequired == updateRequired &&
          other.isStale == isStale &&
          other.isStuck == isStuck &&
          other.lastAttemptFailed == lastAttemptFailed &&
          other.isOffline == isOffline &&
          other.observed == observed;

  @override
  int get hashCode => Object.hash(
    activity,
    health,
    loudness,
    severity,
    remedy,
    lastSuccessfulSync,
    pendingChanges,
    Object.hashAll(held),
    Object.hashAll(quarantined),
    updateRequired,
    Object.hash(isStale, isStuck),
    lastAttemptFailed,
    isOffline,
    observed,
  );

  @override
  String toString() =>
      'SyncStatus(${activity.name}, ${health.name}, ${loudness.name}, '
      '${severity.name}, ${remedy.name}, last $lastSuccessfulSync, '
      '$pendingChanges pending, $heldRows held, '
      '$quarantinedVersions quarantined'
      '${updateRequired ? ', update required' : ''})';
}
