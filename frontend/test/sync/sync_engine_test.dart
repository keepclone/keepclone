import 'dart:convert';

import 'package:checks/checks.dart';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/database/app_database.dart';
import 'package:keepclone/sync/data/sync_repository.dart';
import 'package:keepclone/sync/domain/note_snapshot.dart';
import 'package:keepclone/sync/domain/sync_engine.dart';
import 'package:keepclone/sync/domain/sync_transport.dart';

/// A server that allocates sequences the way the real one does: one
/// contiguous counter per account, and a pull that hands back everything
/// after the cursor including the caller's own writes.
class _FakeServer implements SyncTransport {
  _FakeServer();

  final List<SnapshotRecord> pushed = [];
  final List<RemoteSnapshot> log = [];
  final List<String> purged = [];
  final List<String> calls = [];

  int _nextSeq = 0;

  /// Simulates another device having written while we were away.
  void writeFromSibling(String noteId, NoteSnapshot snapshot) {
    log.add(
      RemoteSnapshot(
        seq: ++_nextSeq,
        recordId: noteId,
        deleted: false,
        contentJson: snapshot.encode(),
      ),
    );
  }

  void tombstoneFromSibling(String noteId) {
    log.add(RemoteSnapshot(seq: ++_nextSeq, recordId: noteId, deleted: true));
  }

  @override
  Future<PushAck> push(List<SnapshotRecord> snapshots) async {
    calls.add('push');
    pushed.addAll(snapshots);

    final seqByClientChangeId = <String, int>{};
    int? firstSeq;
    for (final snapshot in snapshots) {
      final seq = ++_nextSeq;
      firstSeq ??= seq;
      seqByClientChangeId[snapshot.clientChangeId] = seq;
      log.add(
        RemoteSnapshot(
          seq: seq,
          recordId: snapshot.recordId,
          deleted: false,
          contentJson: snapshot.contentJson,
        ),
      );
    }
    return PushAck(
      seqByClientChangeId: seqByClientChangeId,
      firstSeq: firstSeq,
      lastSeq: _nextSeq,
    );
  }

  @override
  Future<PullResult> pull(SyncCursor cursor) async {
    calls.add('pull');
    final after = cursor.position;
    return PullResult(
      snapshots: log.where((s) => s.seq > after).toList(),
      nextCursor: SyncCursor(value: _nextSeq.toString()),
    );
  }

  @override
  Future<void> purgeRecord(String noteId) async {
    purged.add(noteId);
    log.removeWhere((s) => s.recordId == noteId);
    tombstoneFromSibling(noteId);
  }
}

NoteSnapshot snapshotOf(String title, {bool trashed = false}) {
  final now = DateTime.now();
  return NoteSnapshot(
    title: title,
    pinned: false,
    archived: false,
    labels: const [],
    createdAt: now,
    updatedAt: now,
    trashed: trashed,
    document: {'text': title},
  );
}

void main() {
  late AppDatabase database;
  late SyncRepository syncRepository;
  late _FakeServer server;
  late SyncEngine syncEngine;

  setUp(() {
    database = AppDatabase(NativeDatabase.memory());
    syncRepository = SyncRepository(database, deviceId: 'test-device');
    server = _FakeServer();
    syncEngine = SyncEngine(
      syncRepository: syncRepository,
      transport: server,
    );
  });

  tearDown(() => database.close());

  Future<void> queueLocalSnapshot(String noteId, String title) async {
    await database
        .into(database.noteSnapshots)
        .insert(
          NoteSnapshotsCompanion.insert(
            clientChangeId: 'change-$noteId-${DateTime.now().microsecond}',
            noteId: noteId,
            contentJson: snapshotOf(title).encode(),
            createdAt: DateTime.now(),
          ),
        );
  }

  Future<NoteRow?> localNote(String noteId) => (database.select(
    database.notes,
  )..where((t) => t.id.equals(noteId))).getSingleOrNull();

  test('flush pulls before it pushes', () async {
    await queueLocalSnapshot('note-1', 'local');

    await syncEngine.flush();

    // Pushing first would ship a body assembled before the sibling's edits
    // were known, reverting them under last-write-wins.
    check(server.calls.first).equals('pull');
    check(server.calls).contains('push');
  });

  test('flush pushes queued snapshots and marks them synced', () async {
    await queueLocalSnapshot('note-1', 'local');

    await syncEngine.flush();

    check(server.pushed).length.equals(1);
    final rows = await database.select(database.noteSnapshots).get();
    check(rows).single.has((r) => r.synced, 'synced').isTrue();
  });

  test('already-synced snapshots are not pushed again', () async {
    await queueLocalSnapshot('note-1', 'local');
    await syncEngine.flush();
    await syncEngine.flush();

    check(server.pushed).length.equals(1);
  });

  test('flush is a no-op when there is nothing to sync', () async {
    await syncEngine.flush();

    check(server.pushed).isEmpty();
  });

  test('a sibling snapshot is applied to local state', () async {
    server.writeFromSibling('note-1', snapshotOf('from the laptop'));

    await syncEngine.flush();

    final note = await localNote('note-1');
    check(note).isNotNull().has((n) => n.title, 'title').equals(
      'from the laptop',
    );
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
      transport: server,
    );
    server.calls.clear();
    await restarted.flush();

    final pulls = await server.pull(await syncRepository.loadCursor());
    check(pulls.snapshots).isEmpty();
  });

  test('a device does not re-apply its own snapshot after an interleave',
      () async {
    // A sibling writes first, so our push lands non-contiguously and we have
    // to pull our own row back rather than skipping it.
    server.writeFromSibling('note-2', snapshotOf('sibling'));
    await database
        .into(database.notes)
        .insert(
          NotesCompanion.insert(
            id: 'note-1',
            title: const Value('mine'),
            createdAt: DateTime.now(),
            updatedAt: DateTime.now(),
          ),
        );
    await queueLocalSnapshot('note-1', 'mine');
    await syncEngine.flush();

    // Local state moved on after the push; a re-applied echo would revert it.
    await (database.update(
      database.notes,
    )..where((t) => t.id.equals('note-1'))).write(
      const NotesCompanion(title: Value('typed after pushing')),
    );

    await syncEngine.flush();

    final note = await localNote('note-1');
    check(note).isNotNull().has((n) => n.title, 'title').equals(
      'typed after pushing',
    );
  });

  test('a tombstone removes the note locally', () async {
    server.writeFromSibling('note-1', snapshotOf('doomed'));
    await syncEngine.flush();
    check(await localNote('note-1')).isNotNull();

    server.tombstoneFromSibling('note-1');
    await syncEngine.flush();

    check(await localNote('note-1')).isNull();
  });

  test('an unreadable snapshot is skipped rather than stalling the loop',
      () async {
    server.log.add(
      const RemoteSnapshot(
        seq: 1,
        recordId: 'broken',
        deleted: false,
        contentJson: 'not json at all',
      ),
    );
    server.writeFromSibling('note-2', snapshotOf('fine'));

    await syncEngine.flush();

    check(await localNote('broken')).isNull();
    check(await localNote('note-2')).isNotNull();
  });

  test('a note past its trash retention is purged server-side', () async {
    final longAgo = DateTime.now().subtract(const Duration(days: 30));
    await database
        .into(database.notes)
        .insert(
          NotesCompanion.insert(
            id: 'note-1',
            trashed: const Value(true),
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
            id: 'note-1',
            trashed: const Value(true),
            createdAt: DateTime.now(),
            updatedAt: DateTime.now(),
          ),
        );

    await syncEngine.flush();

    check(server.purged).isEmpty();
    check(await localNote('note-1')).isNotNull();
  });

  test('purging drops queued snapshots that would resurrect the note',
      () async {
    final longAgo = DateTime.now().subtract(const Duration(days: 30));
    await database
        .into(database.notes)
        .insert(
          NotesCompanion.insert(
            id: 'note-1',
            trashed: const Value(true),
            createdAt: longAgo,
            updatedAt: longAgo,
          ),
        );
    await queueLocalSnapshot('note-1', 'stale edit');

    await syncEngine.flush();
    await syncEngine.flush();

    final unsynced = await syncRepository.unsyncedSnapshots();
    check(unsynced).isEmpty();
    check(await localNote('note-1')).isNull();
  });

  test('a snapshot round-trips its payload unchanged', () async {
    final original = snapshotOf('Groceries');
    final decoded = NoteSnapshot.decode(original.encode());

    check(decoded.title).equals('Groceries');
    check(jsonEncode(decoded.document)).equals(jsonEncode(original.document));
  });
}
