import 'dart:async';
import 'dart:convert';

import 'package:drift/drift.dart';
import 'package:logging/logging.dart';
import 'package:uuid/uuid.dart';

import '../domain/record_ids.dart';
import '../domain/record_kind.dart';
import '../domain/record_payload.dart';
import '../../database/app_database.dart';

/// Turns a record that has gone quiet into the payload that goes out, or null
/// when there is nothing left to say.
///
/// Supplied by `RecordGateway`, which is the only thing that knows which
/// feature owns which kind. It hands back the payload as a map rather than as
/// encoded JSON, because the queue still has one thing to add to it: which
/// version the edit started from
/// (`doc/adr/0027-fork-detection-and-resolution.md`), which is sync's
/// bookkeeping and no domain's business.
typedef RecordAssembler =
    Future<Map<String, Object?>?> Function(String recordId, RecordKind kind);

class _DirtyRecord {
  _DirtyRecord(this.kind);

  final RecordKind kind;

  Timer? timer;
}

/// When local state becomes something to sync.
///
/// It holds two things and no domain knowledge: the debounce that decides
/// *when* a version is worth taking, and the durable dirty row that makes a
/// promise survive the process that made it. What the record then says is
/// asked of `RecordGateway` at flush time
/// (`doc/adr/0023-records-route-to-their-domain.md`).
///
/// Assembling at flush time rather than at [markDirty] matters: a burst of
/// edits coalesces into a single record holding the latest of everything,
/// instead of several racing partial ones.
///
/// A dirty record outlives the process that noticed it. Buffering in memory
/// is what makes the coalescing possible and is also the one place an edit
/// could be lost, so every record marked dirty is written to
/// `scheduled_snapshots` and removed again when its snapshot is taken;
/// [resumeScheduled] takes whatever a process that ended left behind
/// (`doc/adr/0016-snapshot-cadence-and-retention.md`).
///
/// **Mark dirty inside the transaction that wrote the change.** [markDirty]
/// writes a row and is awaited for that reason: a service that commits its
/// own write and its promise separately can be killed between them, and the
/// version it wrote would then wait for the next edit to be noticed. Drift
/// resolves a statement through the current zone, so a caller only has to
/// wrap both in `Transactor.run` -- nothing has to be handed to this class
/// for its write to join. `RecordGateway.markDirty` is where that rule is
/// enforced.
class SnapshotQueue {
  SnapshotQueue(
    this._db, {
    Duration debounce = const Duration(seconds: 5),
    Uuid? uuid,
    Logger? logger,
  }) : _debounce = (() => debounce),
       _uuid = uuid ?? const Uuid(),
       _logger = logger ?? Logger('SnapshotQueue'),
       _ownZone = Zone.current;

  final AppDatabase _db;

  /// Asked at every [markDirty] rather than held as a value, because the
  /// cadence is a setting the account can change while this queue is running
  /// (`doc/adr/0016-snapshot-cadence-and-retention.md`).
  Duration Function() _debounce;

  final Uuid _uuid;
  final Logger _logger;

  /// The zone this queue was built in, which is never a caller's
  /// transaction.
  ///
  /// Drift resolves every statement through `Zone.current`, which is what
  /// lets a dirty row join the write it belongs to. The same mechanism turns
  /// a debounce timer armed inside that transaction into a flush that runs
  /// against it minutes after it committed, and drift rejects that. Timers
  /// are created here so a flush always reaches the database itself.
  final Zone _ownZone;

  final Map<String, _DirtyRecord> _dirty = {};

  /// Whether signing out has stopped this queue. See [stop].
  bool _stopped = false;

  /// Every snapshot being taken right now, past the point where [stop]
  /// could still refuse it.
  final Set<Future<void>> _snapshotsUnderWay = {};

  RecordAssembler? _assemble;

  void Function()? _onQueued;

  /// How this queue turns a dirty record into a payload.
  ///
  /// Installed by `RecordGateway`'s constructor rather than taken here, so
  /// that a queue and the gateway that carries it are tied together in one
  /// place instead of at every construction site.
  void assembleWith(RecordAssembler assemble) => _assemble = assemble;

  /// Where this queue reads the cadence, once there is a settings service to
  /// read it from.
  ///
  /// Installed the way [assembleWith] is, and for the same reason: this queue
  /// is built before any module exists -- it outlives all of them and belongs
  /// to none -- so it cannot take the service in its constructor.
  ///
  /// A timer already armed is left alone; the next [markDirty] on that record
  /// uses the new value. The alternative is re-arming every pending timer to
  /// shorten a window the user did not ask to shorten.
  void debounceWith(Duration Function() debounce) => _debounce = debounce;

  /// Told when a snapshot has become a row the server is owed.
  ///
  /// Installed the way [assembleWith] and [debounceWith] are, and for the
  /// same reason: this queue outlives every module, so it cannot take a
  /// collaborator in its constructor. `SyncModule` installs a status
  /// refresh — the outbox depth is a fact the sync surface shows, and
  /// nothing else tells it a row appeared, so the checkmark stayed wrong
  /// from the moment the debounce fired until the next tick published an
  /// outcome.
  ///
  /// A bare `void Function()`: the queue must go on knowing nothing about
  /// sync, which record was written or what anyone does with the news.
  void onQueuedWith(void Function() onQueued) => _onQueued = onQueued;

  /// Notes that [recordId] is owed to the account, and takes its snapshot
  /// once it has been quiet for the debounce window.
  ///
  /// Five seconds by default rather than one: it cuts queued rows roughly
  /// fivefold, and every queued row becomes a retained server-side version
  /// (`doc/adr/0016-snapshot-cadence-and-retention.md`). It is the account's
  /// to change, which is what [debounceWith] carries. The domain tables still
  /// update on every keystroke; what this awaits is the promise, not the
  /// snapshot.
  ///
  /// While [stop]ped the row is still written, in the caller's transaction
  /// beside the write it belongs to, and nothing is buffered.
  Future<void> markDirty(String recordId, RecordKind kind) async {
    requireRecordIdShape(recordId);
    // Written down only for a record that was not already dirty: a repeat
    // would say nothing new, and this runs on every keystroke. And written
    // before the buffer holds it, so that a caller's transaction rolling back
    // cannot leave the buffer claiming a durability the table never got.
    if (!_dirty.containsKey(recordId)) {
      await _recordDirty(recordId, kind);
    }
    if (_stopped) return;
    final dirty = _dirty.putIfAbsent(recordId, () => _DirtyRecord(kind));
    dirty.timer?.cancel();
    dirty.timer = _ownZone.createTimer(
      _debounce(),
      () => unawaited(flush(recordId)),
    );
  }

  /// Queues [recordId] immediately, bypassing the debounce window.
  ///
  /// Called when an editor closes on a dirty note. That version is the one a
  /// user would recognise as "what I wrote", where the debounced ones are
  /// backups; it is also the version that would otherwise be lost to a timer
  /// that never got to fire.
  ///
  /// A no-op when the record has nothing outstanding. That matters: opening a
  /// note and closing it again must not deposit a version identical to the
  /// last one, or history fills with edits nobody made. A no-op while
  /// [stop]ped, too.
  Future<void> flush(String recordId) async {
    if (_stopped) return;
    final dirty = _dirty.remove(recordId);
    if (dirty == null) return;
    dirty.timer?.cancel();

    // Held from here, synchronously after the check: a record taken out of
    // the buffer is one [stop] can no longer drop, so it waits for this.
    await _heldByStop(_take(recordId, dirty));
  }

  /// Runs [work] as something [stop] waits for.
  Future<void> _heldByStop(Future<void> work) async {
    _snapshotsUnderWay.add(work);
    try {
      await work;
    } finally {
      _snapshotsUnderWay.remove(work);
    }
  }

  /// Assembles [dirty] and writes the row it becomes, in one transaction
  /// with dropping its promise.
  Future<void> _take(String recordId, _DirtyRecord dirty) async {
    final payload = await _assembler(recordId, dirty.kind);

    var queued = false;
    await _db.transaction(() async {
      // Not while the record is dirty again: assembling is asynchronous, so
      // an edit arriving during it has already written a fresh row, and
      // dropping that one would leave the new promise with nothing to
      // recover it from.
      if (!_dirty.containsKey(recordId)) {
        await (_db.delete(
          _db.scheduledSnapshots,
        )..where((t) => t.recordId.equals(recordId))).go();
      }
      if (payload == null) return;

      // Read inside the transaction the row is written in, so the version
      // this one claims to follow is the one it actually follows.
      final parentChangeId = await _parentOf(recordId);
      final carried = await _carriedFieldsOf(recordId);
      await _db
          .into(_db.recordSnapshots)
          .insert(
            RecordSnapshotsCompanion.insert(
              clientChangeId: _uuid.v4(),
              recordId: recordId,
              kind: dirty.kind,
              // **The order is the precedence.** The domain's payload wins
              // over a carried field of the same name, so a field left out
              // of a kind's `payloadFields` is a stale carry rather than a
              // record whose content is overwritten by an older copy of
              // itself; the stamp wins over both, because nothing a payload
              // carries may declare its own generation.
              contentJson: jsonEncode({
                ...carried,
                ...stampRecordPayload(payload),
                if (parentChangeId != null) parentChangeIdKey: parentChangeId,
              }),
              createdAt: DateTime.now(),
              parentChangeId: Value(parentChangeId),
            ),
          );
      queued = true;
    });
    // After the commit, and only for a payload that became a row: told
    // early, a listener would read an outbox that does not hold the change
    // yet — and a rolled-back transaction would have announced one that
    // never existed.
    if (queued) _onQueued?.call();
  }

  /// The version an edit taken now started from.
  ///
  /// The newest row this device has already queued for the record, if there
  /// is one: an offline stretch chains versions, and each is based on the one
  /// before it rather than on anything the server holds. Otherwise the
  /// record's head, which is where the local tables came from. Null for a
  /// record nobody has pushed and nothing has queued -- a root, which by
  /// definition cannot conflict
  /// (`doc/adr/0027-fork-detection-and-resolution.md`).
  Future<String?> _parentOf(String recordId) async {
    final queued =
        await (_db.select(_db.recordSnapshots)
              ..where((t) => t.recordId.equals(recordId))
              ..orderBy([(t) => OrderingTerm.desc(t.id)])
              ..limit(1))
            .getSingleOrNull();
    if (queued != null) return queued.clientChangeId;

    final head = await (_db.select(
      _db.recordHeads,
    )..where((t) => t.recordId.equals(recordId))).getSingleOrNull();
    return head?.clientChangeId;
  }

  /// The fields a newer writer left on this record that no domain here can
  /// read, to be written back out unchanged.
  ///
  /// Read here rather than assembled by the domain, for the reason the
  /// parent is: it is sync's bookkeeping about a record, and the feature
  /// that owns the record is precisely the thing that does not understand
  /// these fields (`doc/adr/0026-payload-format-versioning.md` §3). Empty
  /// for every record until a generation newer than this build writes one.
  Future<Map<String, Object?>> _carriedFieldsOf(String recordId) async {
    final row = await (_db.select(
      _db.appliedRecordFormats,
    )..where((t) => t.recordId.equals(recordId))).getSingleOrNull();
    if (row == null) return const {};
    return (jsonDecode(row.unknownFields) as Map).cast<String, Object?>();
  }

  /// Whether this record still owes a snapshot nobody has taken.
  ///
  /// Read from the buffer rather than from `scheduled_snapshots`: the two
  /// agree except between a process starting and [resumeScheduled] running,
  /// and that window closes before anything syncs.
  bool isScheduled(String recordId) => _dirty.containsKey(recordId);

  /// Whether this device is holding an edit that is not a queue row yet.
  ///
  /// [isScheduled] answers for one record; this answers for the device, and
  /// it answers **synchronously**, which is the whole reason it exists: a
  /// closing browser tab is asked inside a `beforeunload` handler, and that
  /// handler cannot await a query
  /// (`doc/adr/0037-web-is-a-supported-target.md` r5).
  ///
  /// **Both halves of the window.** [flush] takes a record out of the
  /// buffer before it assembles anything, so a buffer-only answer would say
  /// nothing is outstanding for the whole of the write that follows — which
  /// is exactly the moment an editor closing on a note is in.
  bool get hasUnqueuedEdits =>
      _dirty.isNotEmpty || _snapshotsUnderWay.isNotEmpty;

  /// Drops everything this record still owes: the queued rows and the
  /// promise of another snapshot.
  ///
  /// For a caller whose domain has taken the content elsewhere -- a note
  /// whose local branch has become a conflict copy. It is the one way a
  /// pending snapshot is abandoned rather than taken, so it says so loudly
  /// rather than looking like a flush.
  Future<void> withdraw(String recordId) async {
    _dirty.remove(recordId)?.timer?.cancel();
    await _db.transaction(() async {
      await (_db.delete(
        _db.recordSnapshots,
      )..where((t) => t.recordId.equals(recordId))).go();
      await (_db.delete(
        _db.scheduledSnapshots,
      )..where((t) => t.recordId.equals(recordId))).go();
    });
  }

  /// Flushes every record with work outstanding, e.g. as the app backgrounds.
  ///
  /// Throws what the first flush that failed threw, and the records after
  /// it stay buffered.
  Future<void> flushAll() async {
    for (final recordId in _dirty.keys.toList()) {
      await flush(recordId);
    }
  }

  /// Makes this queue write nothing of its own until [reopen]: what is
  /// buffered is dropped, no debounce fires, and [flush], [flushAll] and
  /// [resumeScheduled] do nothing.
  ///
  /// For signing out, which empties the database once every writer has
  /// stopped. The buffer is dropped rather than flushed because the
  /// sign-out already made it durable and counted it, and a stop that wrote
  /// would be a writer the clear races.
  ///
  /// **Completes only once a snapshot already being taken has committed or
  /// given up.** [flush] takes a record out of the buffer before it
  /// assembles, so dropping the buffer alone would miss one assembling right
  /// now, and its row would land after the clear. A failure of that
  /// snapshot is its own caller's, and this completes either way.
  Future<void> stop() async {
    _stopped = true;
    for (final dirty in _dirty.values) {
      dirty.timer?.cancel();
    }
    _dirty.clear();
    final underWay = List.of(_snapshotsUnderWay);
    // Never awaited when there is nothing to wait for: a pre-completed
    // future's continuation belongs to the root zone and never runs under a
    // widget test's clock (`frontend/doc/architecture/testing.md`).
    if (underWay.isEmpty) return;
    await Future.wait(
      underWay.map((taking) => taking.then((_) {}, onError: (Object _) {})),
    );
  }

  /// Lets this queue buffer and write again after [stop].
  ///
  /// What the stop dropped stays dropped. A record it dropped still has its
  /// row in `scheduled_snapshots`, unless the database was emptied, and
  /// [resumeScheduled] takes it at the next launch.
  void reopen() => _stopped = false;

  /// Takes the snapshots a process that ended never got to take.
  ///
  /// A dirty record outlives the process that noticed it --
  /// `scheduled_snapshots` holds every record this device buffered and did
  /// not write -- so an app killed inside the debounce window resumes owing
  /// those versions rather than waiting for the next edit to the note
  /// (`doc/adr/0016-snapshot-cadence-and-retention.md`).
  ///
  /// Called once per launch, and deliberately **not** before the first
  /// frame: nothing on screen reads a queue row, so a launch must not spend
  /// time here. `app.dart` calls it after the first frame, and it takes the
  /// snapshots immediately rather than re-arming a debounce, because the
  /// quiet these records were waiting out ended when the process did.
  ///
  /// Never throws, and **fails one row at a time**. One record whose payload
  /// cannot be assembled — a malformed id, a domain that throws — must not
  /// abort the recovery of every other record that was owed
  /// (`doc/adr/0028-outbox-gate.md` §7). Nothing above can act on a failure
  /// either way, and no edit is lost by one: the rows that did not make it
  /// stay where they are and the next launch tries again. Loud rather than
  /// swallowed, matching how the sync loop reports what it cannot fix
  /// (`frontend/doc/architecture/sync-scheduler.md`).
  ///
  /// While [stop]ped it takes nothing. A stop landing part-way waits for the
  /// row being taken and ends the rest: each is a write of its own, outside
  /// any transaction, and a sign-out's clear would race it.
  Future<void> resumeScheduled() async {
    if (_stopped) return;
    final List<ScheduledSnapshotRow> rows;
    try {
      rows = await _db.select(_db.scheduledSnapshots).get();
    } catch (error, stackTrace) {
      _logger.severe(
        'reading the scheduled snapshots failed',
        error,
        stackTrace,
      );
      return;
    }

    for (final row in rows) {
      if (_stopped) return;
      try {
        // Held by a stop as one piece: its promise is a write of its own,
        // outside any transaction.
        await _heldByStop(_resumeOne(row));
      } catch (error, stackTrace) {
        _logger.severe(
          'resuming the scheduled snapshot for ${row.recordId} failed',
          error,
          stackTrace,
        );
      }
    }
  }

  Future<void> _resumeOne(ScheduledSnapshotRow row) async {
    await markDirty(row.recordId, row.kind);
    await flush(row.recordId);
  }

  /// Writes the promise down, so it survives the process that made it.
  ///
  /// Runs in whatever transaction the caller opened -- drift resolves the
  /// statement through the current zone -- so a service that wraps its own
  /// write and its promise together commits both or neither.
  Future<void> _recordDirty(String recordId, RecordKind kind) => _db
      .into(_db.scheduledSnapshots)
      .insertOnConflictUpdate(
        ScheduledSnapshotsCompanion.insert(recordId: recordId, kind: kind),
      );

  Future<Map<String, Object?>?> _assembler(String recordId, RecordKind kind) {
    final assemble = _assemble;
    if (assemble == null) {
      throw StateError(
        'no RecordGateway is carrying this queue, so a dirty '
        '${kind.wireName} record has nothing to assemble it',
      );
    }
    return assemble(recordId, kind);
  }

  /// Drops every buffered promise without writing it.
  ///
  /// A pending timer holds a reference to the database, so it has to be
  /// cancelled before that database is closed -- otherwise it fires against
  /// a closed connection. Use [flushAll] when the buffered edits still
  /// matter.
  ///
  /// The rows in `scheduled_snapshots` are deliberately left standing: what
  /// is dropped here is the buffer, not the knowledge that something was
  /// owed, and [resumeScheduled] takes those snapshots at the next start.
  void dispose() {
    for (final dirty in _dirty.values) {
      dirty.timer?.cancel();
    }
    _dirty.clear();
  }
}
