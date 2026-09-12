import 'dart:convert';

import 'package:checks/checks.dart';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/core/transactor.dart';
import 'package:keepclone/database/app_database.dart';
import 'package:logging/logging.dart';
import 'package:keepclone/notes/domain/label_entry.dart';
import 'package:keepclone/notes/domain/label_service.dart';
import 'package:keepclone/notes/domain/note_service.dart';
import 'package:keepclone/settings/domain/settings_service.dart';
import 'package:keepclone/core/app_version.dart';
import 'package:keepclone/sync/data/quarantine_repository.dart';
import 'package:keepclone/sync/data/snapshot_queue.dart';
import 'package:keepclone/sync/data/sync_repository.dart';
import 'package:keepclone/notes/domain/labels_snapshot.dart';
import 'package:keepclone/notes/domain/note_snapshot.dart';
import 'package:keepclone/sync/domain/before_first_pull.dart';
import 'package:keepclone/sync/domain/outbox_hold.dart';
import 'package:keepclone/sync/domain/record_gateway.dart';
import 'package:keepclone/sync/domain/record_kind.dart';
import 'package:keepclone/sync/domain/record_payload.dart';
import 'package:keepclone/settings/domain/settings_snapshot.dart';
import 'package:keepclone/sync/domain/sync_activity.dart';
import 'package:keepclone/sync/domain/sync_engine.dart';
import 'package:keepclone/sync/domain/sync_transport.dart';
import 'package:keepclone/sync/domain/unreadable_record.dart';
import '../support/test_keys.dart';
import '../support/test_services.dart';

/// A server that allocates sequences the way the real one does: one
/// contiguous counter per account, and a pull that hands back everything
/// after the cursor including the caller's own writes.
///
/// It also deduplicates on `clientChangeId` the way the real one does, which
/// is what makes replaying a push whose ack was lost testable here.
class _FakeServer implements SyncTransport {
  _FakeServer();

  final List<QueuedSnapshot> pushed = [];

  /// What each push claimed it was superseding, one entry per call.
  final List<Map<String, int>> pushedExpectations = [];
  final List<RemoteSnapshot> log = [];
  final List<String> purged = [];
  final List<int> purgedSeqs = [];
  final List<String> calls = [];

  /// What another device lands the instant this device pushes, by record id.
  ///
  /// The race the expectation exists to catch, and the only way to stage it:
  /// the pusher pulled, its parent was the head, its gate released the row,
  /// and the account moved between that read and the request arriving.
  final Map<String, String> landsDuringNextPush = {};

  /// Makes the next push fail *after* storing, which is what losing an ack
  /// looks like from the client: the server kept the write, the client never
  /// heard so.
  bool failNextPush = false;

  /// Makes the next push fail *before* storing, which is the other half of a
  /// failed push: the request never arrived, so the row it carried is still
  /// the only copy of the change there is.
  bool loseNextRequest = false;

  /// Makes the next pull fail, so what a flush did before reaching it can be
  /// asserted on its own.
  bool failNextPull = false;

  /// Records whose envelopes this device cannot open — a keyring that has
  /// not arrived, a scheme this build does not implement. Nothing here
  /// encrypts, so being locked is simply declared, and removing an id from
  /// this set is what "the key arrived" looks like.
  final Set<String> locked = {};

  final Map<String, int> _storedSeqByClientChangeId = {};
  int _nextSeq = 0;

  /// Simulates another device having written while we were away, and hands
  /// back the change id that version is known by -- which is what a later
  /// edit names as its parent.
  String writeFromSibling(
    String noteId,
    NoteSnapshot snapshot, {
    String? parentChangeId,
  }) => writeRecordFromSibling(
    noteId,
    payloadOf(snapshot, parentChangeId: parentChangeId),
  );

  /// Simulates a record of any kind already being on the server.
  String writeRecordFromSibling(String recordId, String contentJson) {
    final clientChangeId = 'sibling-change-${_nextSeq + 1}';
    log.add(
      RemoteSnapshot(
        seq: ++_nextSeq,
        recordId: recordId,
        deleted: false,
        clientChangeId: clientChangeId,
        content: _contentOf(recordId, contentJson),
      ),
    );
    return clientChangeId;
  }

  void tombstoneFromSibling(String noteId) {
    log.add(
      RemoteSnapshot(
        seq: ++_nextSeq,
        recordId: noteId,
        deleted: true,
        clientChangeId: 'tombstone-$_nextSeq',
      ),
    );
  }

  @override
  Future<PushAck> push(
    List<QueuedSnapshot> snapshots, {
    required Map<String, int> expectedSeqByRecordId,
  }) async {
    calls.add('push');
    pushed.addAll(snapshots);
    pushedExpectations.add(expectedSeqByRecordId);

    if (loseNextRequest) {
      loseNextRequest = false;
      throw StateError('the push never reached the server');
    }

    for (final entry in landsDuringNextPush.entries) {
      writeRecordFromSibling(entry.key, entry.value);
    }
    landsDuringNextPush.clear();

    final raced = _racedRecords(snapshots, expectedSeqByRecordId);
    final rejected = <RejectedSnapshot>[];
    final seqByClientChangeId = <String, int>{};
    int? firstSeq;
    int? lastSeq;
    for (final snapshot in snapshots) {
      if (raced.contains(snapshot.recordId)) {
        rejected.add(
          RejectedSnapshot(
            clientChangeId: snapshot.clientChangeId,
            reason: recordVersionMoved,
          ),
        );
        continue;
      }
      final stored = _storedSeqByClientChangeId[snapshot.clientChangeId];
      if (stored != null) {
        // A replay: the server answers with where it already put it and
        // allocates nothing, so the ack reports no new range.
        seqByClientChangeId[snapshot.clientChangeId] = stored;
        continue;
      }

      final seq = ++_nextSeq;
      firstSeq ??= seq;
      lastSeq = seq;
      _storedSeqByClientChangeId[snapshot.clientChangeId] = seq;
      seqByClientChangeId[snapshot.clientChangeId] = seq;
      log.add(
        RemoteSnapshot(
          seq: seq,
          recordId: snapshot.recordId,
          deleted: false,
          clientChangeId: snapshot.clientChangeId,
          content: _contentOf(snapshot.recordId, snapshot.contentJson),
        ),
      );
    }

    if (failNextPush) {
      failNextPush = false;
      throw StateError('the ack never made it back');
    }

    return PushAck(
      seqByClientChangeId: seqByClientChangeId,
      firstSeq: firstSeq,
      lastSeq: lastSeq,
      rejected: rejected,
    );
  }

  /// The records another writer moved past what this push named, decided the
  /// way the backend decides it: over `seq`, tombstones ignored, and the
  /// batch's own versions excluded so a replay still stores.
  Set<String> _racedRecords(
    List<QueuedSnapshot> snapshots,
    Map<String, int> expectedSeqByRecordId,
  ) {
    final ownChangeIds = <String, Set<String>>{};
    for (final snapshot in snapshots) {
      ownChangeIds
          .putIfAbsent(snapshot.recordId, () => {})
          .add(snapshot.clientChangeId);
    }
    final raced = <String>{};
    for (final entry in ownChangeIds.entries) {
      final expected = expectedSeqByRecordId[entry.key];
      if (expected == null) continue;
      final moved = log.any(
        (stored) =>
            stored.recordId == entry.key &&
            !stored.deleted &&
            stored.seq > expected &&
            !entry.value.contains(stored.clientChangeId),
      );
      if (moved) raced.add(entry.key);
    }
    return raced;
  }

  @override
  Future<PullResult> pull(SyncCursor cursor) async {
    calls.add('pull');
    if (failNextPull) {
      failNextPull = false;
      throw StateError('the pull never made it out');
    }
    final after = cursor.position;
    final due = log.where((s) => s.seq > after);
    return PullResult(
      // Re-read through the codec on the way out, so a record locked after
      // it was stored arrives unreadable and one unlocked since arrives
      // readable.
      snapshots: due.map(_asDelivered).toList(),
      nextCursor: SyncCursor(value: _nextSeq.toString()),
    );
  }

  @override
  Future<RemoteContent> reopen(
    String envelope, {
    required String recordId,
  }) async => _contentOf(recordId, envelope);

  /// What the client sees when it opens this record's envelope.
  ///
  /// Nothing here seals anything, so the envelope is its own payload and
  /// "cannot open it" is a property of the record rather than of the bytes.
  RemoteContent _contentOf(String recordId, String envelope) =>
      locked.contains(recordId)
      ? UnreadableContent(envelope: envelope, errorType: undecryptableEnvelope)
      : ReadableContent(envelope: envelope, payloadJson: envelope);

  RemoteSnapshot _asDelivered(RemoteSnapshot stored) {
    final content = stored.content;
    if (content == null) return stored;
    return RemoteSnapshot(
      seq: stored.seq,
      recordId: stored.recordId,
      deleted: stored.deleted,
      clientChangeId: stored.clientChangeId,
      content: _contentOf(stored.recordId, content.envelope),
    );
  }

  @override
  Future<List<RemoteSnapshot>> fetchRecords(List<String> recordIds) async {
    calls.add('fetch');
    final newest = <String, RemoteSnapshot>{};
    for (final snapshot in log) {
      if (recordIds.contains(snapshot.recordId)) {
        newest[snapshot.recordId] = _asDelivered(snapshot);
      }
    }
    return newest.values.toList();
  }

  @override
  Future<void> purgeRecord(String noteId) async {
    purged.add(noteId);
    log.removeWhere((s) => s.recordId == noteId);
    tombstoneFromSibling(noteId);
  }

  @override
  Future<void> purgeSnapshots(List<int> seqs) async {
    // The real server refuses to drop a record's newest version; asserting
    // that here is what makes a broken purge fail loudly in this test.
    for (final seq in seqs) {
      final row = log.firstWhere((s) => s.seq == seq);
      final newest = log
          .where((s) => s.recordId == row.recordId)
          .map((s) => s.seq)
          .reduce((a, b) => a > b ? a : b);
      if (seq == newest) {
        throw StateError('refused to purge the newest version of a record');
      }
    }
    purgedSeqs.addAll(seqs);
    log.removeWhere((s) => seqs.contains(s.seq));
  }
}

/// A note's payload as it travels, naming the version it was written on
/// top of.
String payloadOf(NoteSnapshot snapshot, {String? parentChangeId}) {
  final json = Map<String, Object?>.from(
    jsonDecode(snapshot.encode()) as Map<String, Object?>,
  );
  if (parentChangeId != null) json[parentChangeIdKey] = parentChangeId;
  return jsonEncode(json);
}

NoteSnapshot snapshotOf(String title, {DateTime? trashedAt}) {
  final now = DateTime.now();
  return NoteSnapshot(
    rank: 'n',
    title: title,
    pinned: false,
    archived: false,
    labelIds: const [],
    createdAt: now,
    updatedAt: now,
    trashedAt: trashedAt,
    document: {'text': title},
  );
}

void main() {
  late AppDatabase database;
  late SnapshotQueue queue;
  late RecordGateway gateway;
  late BeforeFirstPull beforeFirstPull;
  late Transactor transactor;
  late SettingsService settingsService;
  late LabelService labelService;
  late SyncRepository syncRepository;
  late QuarantineRepository quarantine;
  late _FakeServer server;
  late SyncEngine syncEngine;
  late NoteService noteService;
  late List<LogRecord> logged;
  late List<SyncActivity> reported;

  setUp(() {
    database = AppDatabase(NativeDatabase.memory());
    queue = SnapshotQueue(database, debounce: Duration.zero);
    final services = TestServices(database, queue);
    gateway = services.gateway;
    beforeFirstPull = services.beforeFirstPull;
    transactor = services.transactor;
    settingsService = services.settings;
    labelService = services.labels;
    noteService = services.notes;
    syncRepository = SyncRepository(database);
    server = _FakeServer();
    logged = [];
    reported = [];
    final logger = Logger.detached('test.SyncEngine')
      ..level = Level.ALL
      ..onRecord.listen(logged.add);
    quarantine = QuarantineRepository(database);
    syncEngine = SyncEngine(
      syncRepository: syncRepository,
      quarantine: quarantine,
      recordGateway: services.gateway,
      beforeFirstPull: services.beforeFirstPull,
      transport: server,
      transactor: services.transactor,
      appVersion: appVersion,
      // Recorded beside the wire calls, because what it has to prove is
      // where in the flush it runs and not what it did. The sweep is recorded
      // the same way, and carries the two facts it was handed, because where
      // it sits relative to the upload and the push is its whole contract.
      deliverPendingBlobs: () async => server.calls.add('blobs'),
      collectOrphanedBlobs: ({required observedSeq, required drained}) async {
        server.calls.add('collect($observedSeq, drained: $drained)');
      },
      pendingBlobUploads: () async => const <String>{},
      onActivity: reported.add,
      logger: logger,
    );
  });

  tearDown(() async {
    queue.dispose();
    await database.close();
  });

  var changeCounter = 0;

  /// Queues an edit and says what the server will know it by.
  ///
  /// [parentChangeId] is what makes a row an *edit* rather than a root: a
  /// note that already has a version on the server names the one it was
  /// typed on top of, and only such a row can fork.
  Future<String> queueLocalSnapshot(
    String noteId,
    String title, {
    String? parentChangeId,
  }) async {
    final clientChangeId = 'change-$noteId-${changeCounter++}';
    await database
        .into(database.recordSnapshots)
        .insert(
          RecordSnapshotsCompanion.insert(
            clientChangeId: clientChangeId,
            recordId: noteId,
            kind: RecordKind.note,
            contentJson: payloadOf(
              snapshotOf(title),
              parentChangeId: parentChangeId,
            ),
            createdAt: DateTime.now(),
            parentChangeId: Value(parentChangeId),
          ),
        );
    return clientChangeId;
  }

  Future<NoteRow?> localNote(String noteId) => (database.select(
    database.notes,
  )..where((t) => t.id.equals(noteId))).getSingleOrNull();

  test('flush pulls before it pushes', () async {
    await queueLocalSnapshot('note-1', 'local');

    await syncEngine.flush();

    // Pushing first would ship a body assembled before the sibling's edits
    // were known, reverting them under last-write-wins.
    final syncCalls = server.calls.where((call) => call != 'fetch');
    check(syncCalls.first).equals('pull');
    check(syncCalls).contains('push');
  });

  test('flush delivers attachments between the pull and the push', () async {
    await queueLocalSnapshot('note-1', 'local');

    await syncEngine.flush();

    // A record naming a blob is only worth pushing once the account has the
    // bytes, and the pull has to come first for the reason above.
    final syncCalls = server.calls.where((call) => call != 'fetch').toList();
    check(syncCalls.indexOf('blobs')).isGreaterThan(syncCalls.indexOf('pull'));
    check(syncCalls.indexOf('blobs')).isLessThan(syncCalls.indexOf('push'));
  });

  test('flush sweeps orphaned blobs after the delivery and before the '
      'push', () async {
    await queueLocalSnapshot('note-1', 'local');

    await syncEngine.flush();

    // After the delivery, so a blob this device has just handed over is in
    // the stored set and in the reference set rather than straddling them;
    // before the push, because a push moves the account past the position the
    // proposal names.
    final syncCalls = server.calls.where((call) => call != 'fetch').toList();
    final sweep = syncCalls.indexWhere((call) => call.startsWith('collect('));
    check(sweep).isGreaterThan(syncCalls.indexOf('blobs'));
    check(sweep).isLessThan(syncCalls.indexOf('push'));
  });

  test('the sweep is handed the drained pull and the position it left the '
      'cursor at', () async {
    server.writeFromSibling('note-1', snapshotOf('from the laptop'));

    await syncEngine.flush();

    // Rails 1 and 3 of ADR-0014, and the whole of what the engine owes the
    // sweep: a drained log with its high-water mark, which is the account's
    // `last_seq`.
    check(
      server.calls.where((call) => call.startsWith('collect(')),
    ).single.equals('collect(1, drained: true)');
  });

  test('a queued snapshot leaves the outbox once the push is acked', () async {
    await queueLocalSnapshot('note-1', 'local');
    check(await syncRepository.queuedSnapshots()).length.equals(1);

    await syncEngine.flush();

    check(server.pushed).length.equals(1);
    final rows = await database.select(database.recordSnapshots).get();
    check(rows).isEmpty();
  });

  test('a delivered snapshot is not pushed again', () async {
    await queueLocalSnapshot('note-1', 'local');
    await syncEngine.flush();
    await syncEngine.flush();

    check(server.pushed).length.equals(1);
  });

  test('a push names the version it supersedes, per record', () async {
    // The claim the server checks. A record this device has seen a version
    // of is claimed at that version; one it has never seen is claimed at
    // zero, the position before the first sequence.
    server.writeFromSibling('note-1', snapshotOf('from the laptop'));
    await syncEngine.flush();
    await queueLocalSnapshot('note-1', 'edited here');
    await queueLocalSnapshot('note-2', 'brand new');

    await syncEngine.flush();

    check(
      server.pushedExpectations.last,
    ).deepEquals({'note-1': 1, 'note-2': 0});
  });

  test('a push whose ack was lost is settled by its own version', () async {
    // Deleting the row before the ack would lose the change outright, so it
    // waits for proof the account has it. The version coming back under this
    // device's own change id is that proof, and it arrives before the next
    // push -- so the row is retired rather than sent a second time.
    await queueLocalSnapshot('note-1', 'local');
    server.failNextPush = true;

    await check(syncEngine.flush()).throws<StateError>();

    check(await syncRepository.queuedSnapshots()).length.equals(1);

    await syncEngine.flush();

    check(server.pushed).length.equals(1);
    check(server.log.where((s) => s.recordId == 'note-1')).length.equals(1);
    check(await syncRepository.queuedSnapshots()).isEmpty();
  });

  test('a push that never arrived leaves its row queued', () async {
    // The half this must not trade away: nothing is dropped until the
    // account has named it back, so a push that stored nothing costs the
    // change nothing either.
    await queueLocalSnapshot('note-1', 'local');
    server.loseNextRequest = true;

    await check(syncEngine.flush()).throws<StateError>();

    check(await syncRepository.queuedSnapshots()).length.equals(1);
    check(server.log).isEmpty();
  });

  test('a version this device did not push retires nothing', () async {
    // The proof is the change id, and it is minted here: another writer's
    // version of the same record settles nothing this device still owes.
    await queueLocalSnapshot('note-1', 'local');
    server.writeFromSibling('note-1', snapshotOf('from the laptop'));
    server.loseNextRequest = true;

    await check(syncEngine.flush()).throws<StateError>();

    check(await syncRepository.queuedSnapshots()).length.equals(1);
  });

  test(
    'a lost ack does not fork a linear edit against its own write',
    () async {
      // The version that comes back is this device's own, and it arrives by
      // the pull because there was no ack to skip it. Reading it as a second
      // device's edit would mint a conflict copy of the user's own text.
      final base = server.writeFromSibling('note-1', snapshotOf('shared'));
      await syncEngine.flush();
      await queueLocalSnapshot('note-1', 'typed here', parentChangeId: base);
      server.failNextPush = true;
      await check(syncEngine.flush()).throws<StateError>();

      await syncEngine.flush();

      check(await database.select(database.notes).get()).length.equals(1);
      check(await syncRepository.outboxRows()).isEmpty();
    },
  );

  test('a chain of edits whose ack was lost retires whole', () async {
    // Written on the change id rather than on the record's head, so both
    // rows go: only the newer of the two is the head, and the older would
    // still name a version this device had itself superseded.
    final base = server.writeFromSibling('note-1', snapshotOf('shared'));
    await syncEngine.flush();
    final first = await queueLocalSnapshot(
      'note-1',
      'typed here',
      parentChangeId: base,
    );
    await queueLocalSnapshot('note-1', 'and again', parentChangeId: first);
    server.failNextPush = true;
    await check(syncEngine.flush()).throws<StateError>();

    await syncEngine.flush();

    check(await database.select(database.notes).get()).length.equals(1);
    check(await syncRepository.outboxRows()).isEmpty();
  });

  test(
    'a delivered row is retired when its version arrives by a fetch',
    () async {
      // A device that pushed and then restarted meets its own write in the
      // prioritised fetch, before any cursor scan. The pull is cut off here so
      // that nothing but the fetch can be what retired the row.
      final base = server.writeFromSibling('note-1', snapshotOf('shared'));
      await syncEngine.flush();
      await queueLocalSnapshot('note-1', 'typed here', parentChangeId: base);
      server.failNextPush = true;
      await check(syncEngine.flush()).throws<StateError>();

      final restarted = SyncEngine(
        syncRepository: syncRepository,
        quarantine: quarantine,
        recordGateway: gateway,
        beforeFirstPull: const _Fetches(['note-1']),
        transport: server,
        transactor: transactor,
        appVersion: appVersion,
        deliverPendingBlobs: () async {},
        collectOrphanedBlobs:
            ({required observedSeq, required drained}) async {},
        pendingBlobUploads: () async => const <String>{},
      );
      server.failNextPull = true;
      await check(restarted.flush()).throws<StateError>();

      check(await syncRepository.outboxRows()).isEmpty();
      check(
        await syncRepository.headOf('note-1'),
      ).isNotNull().has((head) => head.seq, 'seq').equals(2);
    },
  );

  test('flush is a no-op when there is nothing to sync', () async {
    await syncEngine.flush();

    check(server.pushed).isEmpty();
  });

  test('a sibling snapshot is applied to local state', () async {
    server.writeFromSibling('note-1', snapshotOf('from the laptop'));

    await syncEngine.flush();

    final note = await localNote('note-1');
    check(
      note,
    ).isNotNull().has((n) => n.title, 'title').equals('from the laptop');
    final document = await (database.select(
      database.documents,
    )..where((t) => t.noteId.equals('note-1'))).getSingleOrNull();
    check(document).isNotNull();
  });

  test('the cursor persists, so a restart does not replay history', () async {
    server.writeFromSibling('note-1', snapshotOf('one'));
    await syncEngine.flush();

    final restarted = SyncEngine(
      syncRepository: syncRepository,
      quarantine: quarantine,
      recordGateway: gateway,
      beforeFirstPull: beforeFirstPull,
      transport: server,
      transactor: transactor,
      appVersion: appVersion,
      deliverPendingBlobs: () async {},
      collectOrphanedBlobs: ({required observedSeq, required drained}) async {},
      pendingBlobUploads: () async => const <String>{},
    );
    server.calls.clear();
    await restarted.flush();

    final pulls = await server.pull(await syncRepository.loadCursor());
    check(pulls.snapshots).isEmpty();
  });

  test(
    'a device does not re-apply its own snapshot after an interleave',
    () async {
      // A sibling writes first, so our push lands non-contiguously and we have
      // to pull our own row back rather than skipping it.
      server.writeFromSibling('note-2', snapshotOf('sibling'));
      await database
          .into(database.notes)
          .insert(
            NotesCompanion.insert(
              rank: 'n',
              id: 'note-1',
              title: const Value('mine'),
              titleFolded: 'mine',
              createdAt: DateTime.now(),
              updatedAt: DateTime.now(),
            ),
          );
      await queueLocalSnapshot('note-1', 'mine');
      await syncEngine.flush();

      // Local state moved on after the push; a re-applied echo would revert it.
      await (database.update(database.notes)
            ..where((t) => t.id.equals('note-1')))
          .write(const NotesCompanion(title: Value('typed after pushing')));

      await syncEngine.flush();

      final note = await localNote('note-1');
      check(
        note,
      ).isNotNull().has((n) => n.title, 'title').equals('typed after pushing');
    },
  );

  test('a tombstone removes the note locally', () async {
    server.writeFromSibling('note-1', snapshotOf('doomed'));
    await syncEngine.flush();
    check(await localNote('note-1')).isNotNull();

    server.tombstoneFromSibling('note-1');
    await syncEngine.flush();

    check(await localNote('note-1')).isNull();
  });

  test(
    'an unreadable snapshot is skipped rather than stalling the loop',
    () async {
      server.writeRecordFromSibling('broken', 'not json at all');
      server.writeFromSibling('note-2', snapshotOf('fine'));

      await syncEngine.flush();

      check(await localNote('broken')).isNull();
      check(await localNote('note-2')).isNotNull();
    },
  );

  test('a note past its trash retention is purged server-side', () async {
    final longAgo = DateTime.now().subtract(const Duration(days: 30));
    await database
        .into(database.notes)
        .insert(
          NotesCompanion.insert(
            rank: 'n',
            id: 'note-1',
            titleFolded: '',
            trashedAt: Value(longAgo),
            createdAt: longAgo,
            updatedAt: longAgo,
          ),
        );

    await syncEngine.flush();

    check(server.purged).deepEquals(['note-1']);
    check(await localNote('note-1')).isNull();
  });

  test('a trashed note within retention is left alone', () async {
    await database
        .into(database.notes)
        .insert(
          NotesCompanion.insert(
            rank: 'n',
            id: 'note-1',
            titleFolded: '',
            trashedAt: Value(DateTime.now()),
            createdAt: DateTime.now(),
            updatedAt: DateTime.now(),
          ),
        );

    await syncEngine.flush();

    check(server.purged).isEmpty();
    check(await localNote('note-1')).isNotNull();
  });

  test('retention runs from the trashing, not from the last edit', () async {
    // A note trashed long ago and written to since -- a label unlinked, or
    // the rewrite a label deleted for good forces -- is still due. Measured
    // from `updatedAt` it would get seven more days for a change nobody made
    // to it.
    final longAgo = DateTime.now().subtract(const Duration(days: 30));
    await database
        .into(database.notes)
        .insert(
          NotesCompanion.insert(
            rank: 'n',
            id: 'note-1',
            titleFolded: '',
            trashedAt: Value(longAgo),
            createdAt: longAgo,
            updatedAt: DateTime.now(),
          ),
        );

    await syncEngine.flush();

    check(server.purged).deepEquals(['note-1']);
  });

  test('a note trashed just now survives an old last edit', () async {
    // The other direction: a snapshot carries its writer's `updatedAt`, so a
    // note untouched for a month and trashed today would otherwise be purged
    // on the first sync that saw it -- without ever appearing in a trash view.
    final longAgo = DateTime.now().subtract(const Duration(days: 30));
    await database
        .into(database.notes)
        .insert(
          NotesCompanion.insert(
            rank: 'n',
            id: 'note-1',
            titleFolded: '',
            trashedAt: Value(DateTime.now()),
            createdAt: longAgo,
            updatedAt: longAgo,
          ),
        );

    await syncEngine.flush();

    check(server.purged).isEmpty();
    check(await localNote('note-1')).isNotNull();
  });

  test('a live note is never past its retention', () async {
    // No stamp is how a live note is expressed, and a null never compares
    // less than the cutoff -- but the note this protects is one nobody
    // touched for a month, so it is worth pinning.
    final longAgo = DateTime.now().subtract(const Duration(days: 30));
    await database
        .into(database.notes)
        .insert(
          NotesCompanion.insert(
            rank: 'n',
            id: 'note-1',
            titleFolded: '',
            createdAt: longAgo,
            updatedAt: longAgo,
          ),
        );

    await syncEngine.flush();

    check(server.purged).isEmpty();
    check(await localNote('note-1')).isNotNull();
  });

  test(
    'purging drops queued snapshots that would resurrect the note',
    () async {
      final longAgo = DateTime.now().subtract(const Duration(days: 30));
      await database
          .into(database.notes)
          .insert(
            NotesCompanion.insert(
              rank: 'n',
              id: 'note-1',
              titleFolded: '',
              trashedAt: Value(longAgo),
              createdAt: longAgo,
              updatedAt: longAgo,
            ),
          );
      await queueLocalSnapshot('note-1', 'stale edit');

      await syncEngine.flush();
      await syncEngine.flush();

      final queued = await syncRepository.queuedSnapshots();
      check(queued).isEmpty();
      check(await localNote('note-1')).isNull();
    },
  );

  test('a snapshot round-trips its payload unchanged', () async {
    final original = snapshotOf('Groceries');
    final payload = RecordPayload.decode(original.encode());
    final decoded = NoteSnapshot.fromJson(payload.json);

    check(payload.kind).equals(RecordKind.note);
    check(decoded.title).equals('Groceries');
    check(jsonEncode(decoded.document)).equals(jsonEncode(original.document));
  });

  test('pushing a labels record purges the version it replaced', () async {
    // Labels have no history requirement, so their steady state is one row.
    await labelService.create('work');
    await pumpEventQueue();
    await syncEngine.flush();

    await labelService.create('home');
    await pumpEventQueue();
    await syncEngine.flush();

    check(server.purgedSeqs).length.equals(1);
    check(server.log.where((s) => s.recordId != 'note-1')).length.equals(2);
  });

  test('a version a sibling pushed is purged once ours replaces it', () async {
    // The predecessor's seq is the one thing a purge needs, and a pull is the
    // only way this device learns a seq it did not write. Without tracking it
    // on the way in, the sibling's version would sit on the server until that
    // sibling happened to push again.
    // A v4 UUID because record ids are asserted to be one: an id shaped
    // unlike its neighbours is a landmark in a server-side dump.
    const labelsRecordId = '6f1c9d2a-3b4e-4a71-9c8d-0e5f2a7b6c31';
    const labelId = 'b2d7e4a0-9c1f-4e63-8a52-7d3c6f1b0e94';
    final entries = {
      labelId: ActiveLabel(
        id: labelId,
        name: 'work',
        updatedAt: DateTime.now(),
      ),
    };
    server.writeRecordFromSibling(
      labelsRecordId,
      LabelsSnapshot(entries).encode(),
    );

    await syncEngine.flush();
    final siblingSeq = server.log.single.seq;

    await labelService.create('home');
    await pumpEventQueue();
    await syncEngine.flush();

    check(server.purgedSeqs).deepEquals([siblingSeq]);
    check(
      server.log.where((s) => s.recordId == labelsRecordId),
    ).length.equals(1);
  });

  test('a note keeps every version it was pushed with', () async {
    await queueLocalSnapshot('note-1', 'first');
    await syncEngine.flush();
    await queueLocalSnapshot('note-1', 'second');
    await syncEngine.flush();

    check(server.purgedSeqs).isEmpty();
    check(server.log.where((s) => s.recordId == 'note-1')).length.equals(2);
  });

  test('bootstrap fetches settings, then the labels record it names', () async {
    // What a fresh device does before its first cursor scan: it can compute
    // the settings id, and the labels record id is inside it.
    const labelsRecordId = 'labels-record';
    server.writeRecordFromSibling(
      testRecordIds().settings,
      const SettingsSnapshot(labelsRecordId: labelsRecordId).encode(),
    );

    await syncEngine.flush();

    check(server.calls.take(2)).deepEquals(['fetch', 'fetch']);
    check(await settingsService.knownLabelsRecordId()).equals(labelsRecordId);
  });

  test('bootstrap runs once, not on every flush', () async {
    await syncEngine.flush();
    server.calls.clear();
    await syncEngine.flush();

    check(server.calls).not((it) => it.contains('fetch'));
  });

  group('a concurrent edit forks, and both sides are kept', () {
    // Record ids are v4 UUIDs, and the funnel these tests drive refuses
    // anything else: an id shaped unlike its neighbours is a landmark in a
    // server-side dump (`doc/security.md`).
    const sharedNoteId = '1b4e28ba-2fa1-4d3b-a3f5-cc2b7f9e1a01';
    const labelsOneId = '2c5f39cb-3ab2-4e4c-9a46-dd3c8a0b2b02';
    const labelsTwoId = '4e7b0d1c-5b2a-4d8e-9f1a-0b1c2d3e4f06';

    /// The state both devices start from: a note the account already has,
    /// and the change id its version is known by.
    Future<String> aSharedNote(String title) async {
      final base = server.writeFromSibling(sharedNoteId, snapshotOf(title));
      await syncEngine.flush();
      return base;
    }

    /// The copies this device kept without asking, by the title they carry.
    ///
    /// The cause on the record is the handle, not the title: a copy's title
    /// is the user's own text, unchanged, so it no longer tells a copy from
    /// the note it forked off
    /// (`doc/design-notes/2026-08-20-one-conflict-algorithm.md`).
    Future<List<NoteRow>> copiesTitled(String title) =>
        (database.select(database.notes)
              ..where((t) => t.title.equals(title))
              ..where((t) => t.copyCause.isNotNull()))
            .get();

    Map<String, Object?> newestPayloadFor(String recordId) {
      final newest = server.log
          .where((snapshot) => snapshot.recordId == recordId)
          .last;
      final content = newest.content! as ReadableContent;
      return RecordPayload.decode(content.payloadJson).json;
    }

    test(
      'the account keeps its version and this device keeps its own',
      () async {
        // D1 edits offline; D2 edits the same note later and syncs first.
        final base = await aSharedNote('shared');
        await noteService.updateTitle(sharedNoteId, 'typed here');
        await pumpEventQueue();
        server.writeFromSibling(
          sharedNoteId,
          snapshotOf('typed there'),
          parentChangeId: base,
        );

        await syncEngine.flush();
        await pumpEventQueue();
        await syncEngine.flush();

        // The version the account moved on to stands as the note...
        check(
          await localNote(sharedNoteId),
        ).isNotNull().has((n) => n.title, 'title').equals('typed there');
        // ...this device's own text is a note of its own, keeping the title
        // its user wrote and saying what it is on the record...
        final copies = await copiesTitled('typed here');
        check(copies).length.equals(1);
        check(copies.single.copyCause).equals('edited_in_two_places');
        // ...and nothing this device pushed claims to be a newer note-1.
        check(newestPayloadFor(sharedNoteId)['title']).equals('typed there');
      },
    );

    test('a version that lands mid-push still keeps both sides', () async {
      // Everything this device could check said the edit was linear: it had
      // pulled, its parent was the head, and the gate released the row. The
      // account moved between that read and the push arriving, which is the
      // gap only the server can close.
      final base = await aSharedNote('shared');
      await noteService.updateTitle(sharedNoteId, 'typed here');
      await pumpEventQueue();
      server.landsDuringNextPush[sharedNoteId] = payloadOf(
        snapshotOf('typed there'),
        parentChangeId: base,
      );

      await syncEngine.flush();
      await pumpEventQueue();
      await syncEngine.flush();
      await pumpEventQueue();
      await syncEngine.flush();

      // The version the account moved on to stands as the note...
      check(
        await localNote(sharedNoteId),
      ).isNotNull().has((n) => n.title, 'title').equals('typed there');
      // ...this device's own text is a note of its own...
      final copies = await copiesTitled('typed here');
      check(copies).length.equals(1);
      check(copies.single.copyCause).equals('edited_in_two_places');
      // ...and the refused branch never reached the shared record.
      check(newestPayloadFor(sharedNoteId)['title']).equals('typed there');
    });

    test('the copy is a root that names what it forked from', () async {
      final base = await aSharedNote('shared');
      await noteService.updateTitle(sharedNoteId, 'typed here');
      await pumpEventQueue();
      server.writeFromSibling(
        sharedNoteId,
        snapshotOf('typed there'),
        parentChangeId: base,
      );

      await syncEngine.flush();
      await pumpEventQueue();
      await syncEngine.flush();

      final copyId = (await copiesTitled('typed here')).single.id;
      final payload = newestPayloadFor(copyId);
      // A root: it forked off a record, not off a version of itself, so
      // there is nothing for the gate to hold it against.
      check(payload[parentChangeIdKey]).isNull();
      check(payload['forked_from']).isA<Map<String, Object?>>().deepEquals({
        'record_id': sharedNoteId,
        'change_id': base,
      });
    });

    test('chained offline edits of one note are not a conflict', () async {
      // Each follows the one before it, so the chain is linear by
      // construction however long the device was away.
      await aSharedNote('shared');
      await noteService.updateTitle(sharedNoteId, 'first');
      await pumpEventQueue();
      await noteService.updateTitle(sharedNoteId, 'second');
      await pumpEventQueue();

      await syncEngine.flush();
      await pumpEventQueue();

      check(await copiesTitled('first')).isEmpty();
      check(await copiesTitled('second')).isEmpty();
      check(newestPayloadFor(sharedNoteId)['title']).equals('second');
    });

    test('a forked label set is rebuilt rather than pushed', () async {
      // Its apply already merged the account's entries into the local set,
      // so a payload assembled now holds both sides and the frozen one is
      // simply out of date.
      const labelsRecordId = '6f1c9d2a-3b4e-4a71-9c8d-0e5f2a7b6c31';
      server.writeRecordFromSibling(
        labelsRecordId,
        labelsFrom({'work'}).encode(),
      );
      await syncEngine.flush();

      await labelService.create('home');
      await pumpEventQueue();
      server.writeRecordFromSibling(
        labelsRecordId,
        labelsFrom({'work', 'chores'}).encode(),
      );

      await syncEngine.flush();
      await pumpEventQueue();
      await syncEngine.flush();

      final names = LabelsSnapshot.fromJson(
        newestPayloadFor(labelsRecordId),
      ).entries.values.whereType<ActiveLabel>().map((entry) => entry.name);
      check(names).unorderedEquals(['work', 'home', 'chores']);
    });

    test('a forked settings record goes out as it stands', () async {
      // Pointer-and-flag fields, write-once or monotonic, so a version
      // assembled before the account moved on says the same thing.
      final settingsRecord = testRecordIds().settings;
      server.writeRecordFromSibling(
        settingsRecord,
        const SettingsSnapshot(labelsRecordId: labelsOneId).encode(),
      );
      await syncEngine.flush();

      await settingsService.markRecoveryKitSaved();
      await pumpEventQueue();
      server.writeRecordFromSibling(
        settingsRecord,
        const SettingsSnapshot(labelsRecordId: labelsTwoId).encode(),
      );

      await syncEngine.flush();

      check(
        newestPayloadFor(settingsRecord)['recovery_kit_saved'],
      ).equals(true);
    });

    test('a note holding a version pushes nothing meanwhile', () async {
      // Its own stack: the note has to still owe a snapshot at the moment
      // the version arrives, and a zero debounce takes it before that can
      // happen (`doc/adr/0030-versions-arriving-under-a-live-editor.md`).
      final patientQueue = SnapshotQueue(
        database,
        debounce: const Duration(hours: 1),
      );
      addTearDown(patientQueue.dispose);
      final patient = TestServices(database, patientQueue);
      final engine = SyncEngine(
        syncRepository: syncRepository,
        quarantine: quarantine,
        recordGateway: patient.gateway,
        beforeFirstPull: patient.beforeFirstPull,
        transport: server,
        transactor: patient.transactor,
        appVersion: appVersion,
        deliverPendingBlobs: () async {},
        collectOrphanedBlobs:
            ({required observedSeq, required drained}) async {},
        pendingBlobUploads: () async => const <String>{},
      );

      server.writeFromSibling(sharedNoteId, snapshotOf('shared'));
      await engine.flush();

      patient.notes.beginSession(sharedNoteId);
      await patient.notes.updateTitle(sharedNoteId, 'first');
      await patient.notes.flushPending(sharedNoteId);
      await patient.notes.updateTitle(sharedNoteId, 'second');

      server.writeFromSibling(sharedNoteId, snapshotOf('from the laptop'));
      await engine.flush();

      // The row this device already froze would overwrite the version it
      // deliberately waited on, so it stays where it is -- held, under the
      // reason that says which fact holds it
      // (`doc/adr/0028-outbox-gate.md`).
      check(await patient.notes.isHolding(sharedNoteId)).isTrue();
      check(
        server.log.where((snapshot) => snapshot.recordId == sharedNoteId),
      ).length.equals(2);
      check(await syncRepository.queuedSnapshots()).isEmpty();
      final held = await syncRepository.outboxRows();
      check(held.single.hold).equals(OutboxHold.frozenByOwningDomain);
    });

    test(
      'a version superseding one it does not name is applied and reported',
      () async {
        // Defence in depth: a client without the gate pushed it. Seq order
        // is still the wire contract, so it lands -- loudly.
        final base = await aSharedNote('one');
        server.writeFromSibling(
          sharedNoteId,
          snapshotOf('two'),
          parentChangeId: base,
        );
        await syncEngine.flush();
        server.writeFromSibling(
          sharedNoteId,
          snapshotOf('three'),
          parentChangeId: base,
        );

        await syncEngine.flush();

        check(
          await localNote(sharedNoteId),
        ).isNotNull().has((n) => n.title, 'title').equals('three');
        final warnings = logged
            .where((record) => record.level >= Level.WARNING)
            .map((record) => record.message);
        check(warnings.where((m) => m.contains(sharedNoteId))).isNotEmpty();
      },
    );
  });

  group('what the engine says it is doing', () {
    // The shell shows an activity for at least a second, so an attempt that
    // announced a phase it had no work for would strobe the icon once every
    // five seconds forever (`doc/adr/0032-what-the-app-says-about-sync.md`
    // §4).

    test('an attempt with nothing to do says only that it is idle', () async {
      await syncEngine.flush();

      check(reported).deepEquals([SyncActivity.idle]);
    });

    test('a push with rows to send says it is uploading first', () async {
      await queueLocalSnapshot('note-1', 'one');

      await syncEngine.flush();

      check(reported).deepEquals([SyncActivity.uploading, SyncActivity.idle]);
    });

    test('a pull that delivers records says it is downloading', () async {
      server.writeFromSibling('note-1', snapshotOf('from the laptop'));

      await syncEngine.flush();

      check(reported).deepEquals([SyncActivity.downloading, SyncActivity.idle]);
    });

    test('this device\'s own writes coming back are not a download', () async {
      await queueLocalSnapshot('note-1', 'one');
      await syncEngine.flush();
      reported.clear();

      // The push left the cursor behind its own row, so the next pull hands
      // it straight back -- and an echo is not news arriving.
      await syncEngine.flush();

      check(reported).deepEquals([SyncActivity.idle]);
    });

    test('a lost ack coming back is not a download either', () async {
      final base = server.writeFromSibling('note-1', snapshotOf('shared'));
      await syncEngine.flush();
      await queueLocalSnapshot('note-1', 'typed here', parentChangeId: base);
      server.failNextPush = true;
      await check(syncEngine.flush()).throws<StateError>();
      reported.clear();

      // The row is retired before the page is weighed, so a pull carrying
      // nothing but this device's own write still says nothing.
      await syncEngine.flush();

      check(reported).deepEquals([SyncActivity.idle]);
    });

    test('a flush that throws still settles', () async {
      await queueLocalSnapshot('note-1', 'one');
      server.failNextPush = true;

      await check(syncEngine.flush()).throws<Object>();

      check(reported.last).equals(SyncActivity.idle);
    });
  });
}

/// A bootstrap that fetches exactly what it was built with.
///
/// `AccountBootstrap` reaches the settings record and the labels record it
/// names; this reaches whatever a test needs to arrive by `records:fetch`
/// rather than by the cursor scan.
class _Fetches implements BeforeFirstPull {
  const _Fetches(this.recordIds);

  final List<String> recordIds;

  @override
  Future<void> run(FetchRecords fetch) => fetch(recordIds);
}

/// A label set as a sibling would have published it.
LabelsSnapshot labelsFrom(Set<String> names) {
  final now = DateTime.now();
  return LabelsSnapshot({
    for (final name in names)
      'label-$name': ActiveLabel(id: 'label-$name', name: name, updatedAt: now),
  });
}
