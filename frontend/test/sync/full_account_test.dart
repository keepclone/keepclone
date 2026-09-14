import 'package:checks/checks.dart';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/core/app_version.dart';
import 'package:keepclone/core/network/api_client.dart';
import 'package:keepclone/database/app_database.dart';
import 'package:keepclone/notes/domain/note_snapshot.dart';
import 'package:keepclone/sync/data/quarantine_repository.dart';
import 'package:keepclone/sync/data/snapshot_queue.dart';
import 'package:keepclone/sync/data/sync_repository.dart';
import 'package:keepclone/sync/domain/account_storage.dart';
import 'package:keepclone/sync/domain/outbox_hold.dart';
import 'package:keepclone/sync/domain/record_kind.dart';
import 'package:keepclone/sync/domain/sync_engine.dart';
import 'package:keepclone/sync/domain/sync_transport.dart';
import 'package:keepclone/sync/domain/unreadable_record.dart';

import '../support/test_services.dart';
import '../support/test_storage.dart';

const _noteRecord = '1b4e28ba-2fa1-4d3b-a3f5-cc2b7f9e1a01';
const _otherRecord = '3d6a4adc-4ac3-4f5d-8b57-ee4d9b1a3c03';
const _gigabyte = 1024 * 1024 * 1024;

/// Where the faked clock starts.
final _epoch = DateTime.utc(2026, 9, 14, 12);

/// An account with a ceiling, as the server answers a push: every record
/// that fits is stored, and every one that does not is named in `rejected`
/// with `account_full` (`doc/adr/0035-an-accounts-storage-is-bounded.md` §3).
///
/// It writes down every call in the order it arrived, beside the deletes the
/// flush sends first, because what these tests prove is which of them a full
/// account still makes.
class _BoundedServer implements SyncTransport {
  _BoundedServer(this.calls);

  final List<String> calls;

  /// The records the account has no room for.
  final Set<String> noRoomFor = {};

  /// What every push throws while it is set.
  Object? refuseWith;

  final List<String> stored = [];
  int _nextSeq = 0;

  @override
  Future<PushAck> push(
    List<QueuedSnapshot> snapshots, {
    required Map<String, int> expectedSeqByRecordId,
  }) async {
    calls.add('push');
    final refusal = refuseWith;
    if (refusal != null) throw refusal;
    final seqs = <String, int>{};
    final rejected = <RejectedSnapshot>[];
    int? firstSeq;
    int? lastSeq;
    for (final snapshot in snapshots) {
      if (noRoomFor.contains(snapshot.recordId)) {
        rejected.add(
          RejectedSnapshot(
            clientChangeId: snapshot.clientChangeId,
            reason: accountFull,
          ),
        );
        continue;
      }
      final seq = ++_nextSeq;
      firstSeq ??= seq;
      lastSeq = seq;
      seqs[snapshot.clientChangeId] = seq;
      stored.add(snapshot.recordId);
    }
    return PushAck(
      seqByClientChangeId: seqs,
      firstSeq: firstSeq,
      lastSeq: lastSeq,
      rejected: rejected,
    );
  }

  @override
  Future<PullResult> pull(SyncCursor cursor) async {
    calls.add('pull');
    return PullResult(
      snapshots: const [],
      nextCursor: SyncCursor(value: '$_nextSeq'),
    );
  }

  @override
  Future<RemoteContent> reopen(
    String envelope, {
    required String recordId,
  }) async => ReadableContent(envelope: envelope, payloadJson: envelope);

  @override
  Future<List<RemoteSnapshot>> fetchRecords(List<String> recordIds) async =>
      const [];

  @override
  Future<void> purgeRecord(String recordId) async =>
      calls.add('purge record $recordId');

  @override
  Future<void> purgeSnapshots(List<int> seqs) async =>
      calls.add('purge versions $seqs');
}

String _notePayload(String title) {
  final now = DateTime.now();
  return NoteSnapshot(
    rank: 'n',
    title: title,
    pinned: false,
    archived: false,
    labelIds: const [],
    createdAt: now,
    updatedAt: now,
    document: {'text': title},
  ).encode();
}

void main() {
  late AppDatabase database;
  late SnapshotQueue queue;
  late TestServices services;
  late SyncRepository syncRepository;
  late List<String> calls;
  late _BoundedServer server;
  late FakeAccountStorageServer storageServer;
  late DateTime now;
  late AccountStorage storage;
  late int deletesAnswered;
  late SyncEngine engine;

  setUp(() {
    database = AppDatabase(NativeDatabase.memory());
    queue = SnapshotQueue(database, debounce: const Duration(hours: 1));
    services = TestServices(database, queue);
    syncRepository = SyncRepository(database);
    calls = [];
    server = _BoundedServer(calls);
    storageServer = FakeAccountStorageServer()
      ..figure = const AccountStorageFigure(
        totalBytes: _gigabyte,
        limitBytes: _gigabyte,
      );
    now = _epoch;
    storage = AccountStorage(transport: storageServer, now: () => now);
    deletesAnswered = 0;
    engine = SyncEngine(
      syncRepository: syncRepository,
      quarantine: QuarantineRepository(database),
      recordGateway: services.gateway,
      beforeFirstPull: services.beforeFirstPull,
      transport: server,
      transactor: services.transactor,
      appVersion: appVersion,
      deliverBlobDeletes: () async {
        calls.add('deletes');
        return deletesAnswered;
      },
      accountStorage: storage,
    );
  });

  tearDown(() async {
    queue.dispose();
    await database.close();
  });

  var changeCounter = 0;

  Future<void> queueEdit(String recordId) async {
    await database
        .into(database.recordSnapshots)
        .insert(
          RecordSnapshotsCompanion.insert(
            clientChangeId: 'local-change-${++changeCounter}',
            recordId: recordId,
            kind: RecordKind.note,
            contentJson: _notePayload('typed here'),
            createdAt: DateTime.now(),
          ),
        );
  }

  Future<List<QueuedSnapshot>> rowsFor(String recordId) async => [
    for (final row in await syncRepository.outboxRows())
      if (row.recordId == recordId) row,
  ];

  /// A push the account had no room for, which leaves it full.
  Future<void> fillTheAccount() async {
    server.noRoomFor.add(_noteRecord);
    await queueEdit(_noteRecord);
    await engine.flush();
    calls.clear();
  }

  /// Another device, or this one, freed [bytes] on the account.
  void spaceFreed(int bytes) => storageServer.figure = AccountStorageFigure(
    totalBytes: _gigabyte - bytes,
    limitBytes: _gigabyte,
  );

  Future<void> purgeableEverywhere() async {
    // A version of a record that keeps only its newest, superseded.
    await syncRepository.trackServerVersion(_otherRecord, 1);
    await syncRepository.trackServerVersion(_otherRecord, 2);
    // A note whose time in the trash ran out long ago.
    final longAgo = DateTime.now().subtract(const Duration(days: 30));
    await database
        .into(database.notes)
        .insert(
          NotesCompanion.insert(
            rank: 'n',
            id: 'trashed-note',
            titleFolded: '',
            trashedAt: Value(longAgo),
            createdAt: longAgo,
            updatedAt: longAgo,
          ),
        );
  }

  group('a push refused as account_full', () {
    test('holds nothing, leaves the row queued, and makes the account '
        'full', () async {
      server.noRoomFor.add(_noteRecord);
      await queueEdit(_noteRecord);

      await engine.flush();

      final row = (await rowsFor(_noteRecord)).single;
      check(row.hold).isNull();
      check(await syncRepository.heldRowDetails()).isEmpty();
      check(storage.isFull).isTrue();
      check(storageServer.reads).equals(1);
    });

    test('delivers exactly the records that fit', () async {
      server.noRoomFor.add(_noteRecord);
      await queueEdit(_noteRecord);
      await queueEdit(_otherRecord);

      await engine.flush();

      check(server.stored).deepEquals([_otherRecord]);
      check(await rowsFor(_otherRecord)).isEmpty();
      check(await rowsFor(_noteRecord)).length.equals(1);
      check(storage.isFull).isTrue();
    });

    test('pushes nothing more until storage finds room, and then what waited '
        'goes out on its own', () async {
      await fillTheAccount();
      server.noRoomFor.clear();

      for (var second = 5; second < 60; second += 5) {
        now = _epoch.add(Duration(seconds: second));
        await engine.flush();
      }
      check(calls.where((call) => call == 'push')).isEmpty();

      spaceFreed(4096);
      now = _epoch.add(AccountStorage.readWhileFullEvery);
      await engine.flush();

      check(calls).contains('push');
      check(await rowsFor(_noteRecord)).isEmpty();
      check(storage.isFull).isFalse();
    });

    test('is read once a minute with nothing queued, and a sibling freeing '
        'space clears it', () async {
      await fillTheAccount();
      await syncRepository.forgetRecord(_noteRecord);
      final readsWhenFull = storageServer.reads;

      now = _epoch.add(const Duration(seconds: 59));
      await engine.flush();
      check(storageServer.reads).equals(readsWhenFull);

      spaceFreed(1);
      now = _epoch.add(AccountStorage.readWhileFullEvery);
      await engine.flush();

      check(storageServer.reads).equals(readsWhenFull + 1);
      check(storage.isFull).isFalse();
    });
  });

  group('while the account is full', () {
    test('a flush still sends the deletes, pulls and purges, and pushes '
        'nothing', () async {
      await fillTheAccount();
      await purgeableEverywhere();

      await engine.flush();

      check(calls).deepEquals([
        'deletes',
        'pull',
        'purge versions [1]',
        'purge record trashed-note',
      ]);
    });

    test('the gate still runs, so a hold is written down', () async {
      await fillTheAccount();
      await QuarantineRepository(database).hold(
        seq: 7,
        recordId: _otherRecord,
        kind: RecordKind.note,
        clientChangeId: 'sibling-change-7',
        envelope: '{}',
        errorType: undecryptableEnvelope,
        failedInAppVersion: appVersion,
      );
      await queueEdit(_otherRecord);

      await engine.flush();

      check(
        (await rowsFor(_otherRecord)).single.hold,
      ).equals(OutboxHold.frozenByQuarantine);
    });

    test('a delete that frees room reads storage, and the same flush '
        'pushes', () async {
      await fillTheAccount();
      server.noRoomFor.clear();
      spaceFreed(2048);
      deletesAnswered = 1;

      await engine.flush();

      check(storage.isFull).isFalse();
      check(calls).contains('push');
      check(await rowsFor(_noteRecord)).isEmpty();
    });

    test('a delete that answered nothing reads nothing', () async {
      await fillTheAccount();
      final reads = storageServer.reads;

      await engine.flush();

      check(storageServer.reads).equals(reads);
    });

    test('a purge that frees room reads storage, and the next flush '
        'pushes', () async {
      await fillTheAccount();
      server.noRoomFor.clear();
      await purgeableEverywhere();
      spaceFreed(2048);

      await engine.flush();
      check(storage.isFull).isFalse();
      check(calls).not((it) => it.contains('push'));

      await engine.flush();
      check(await rowsFor(_noteRecord)).isEmpty();
    });

    test('a storage read that does not come back fails nothing', () async {
      await fillTheAccount();
      storageServer.failWith = const ApiException(
        message: 'bad gateway',
        statusCode: 502,
      );
      deletesAnswered = 1;
      now = _epoch.add(AccountStorage.readWhileFullEvery);

      await engine.flush();

      check(calls).deepEquals(['deletes', 'pull']);
      check(storage.isFull).isTrue();
    });
  });

  test('a row an older build held permanently as account_full is released, '
      'and waits for room like any queued row', () async {
    await queueEdit(_noteRecord);
    final localId = (await rowsFor(_noteRecord)).single.localId;
    await syncRepository.holdRows(
      [localId],
      OutboxHold.rejectedPermanently,
      errorType: accountFull,
    );

    await engine.flush();

    check(await syncRepository.heldRowDetails()).isEmpty();
    check(await rowsFor(_noteRecord)).isEmpty();
    check(server.stored).deepEquals([_noteRecord]);
  });

  test('a row held permanently for anything else stays held', () async {
    await queueEdit(_noteRecord);
    final localId = (await rowsFor(_noteRecord)).single.localId;
    await syncRepository.holdRows(
      [localId],
      OutboxHold.rejectedPermanently,
      errorType: 'content_too_large',
    );

    await engine.flush();

    check(
      (await rowsFor(_noteRecord)).single.hold,
    ).equals(OutboxHold.rejectedPermanently);
    check(server.stored).isEmpty();
  });

  test('a rate-limited push leaves its rows queued, blames none, and the '
      'account not full', () async {
    server.refuseWith = const ApiException(
      message: 'too many requests',
      statusCode: 429,
    );
    await queueEdit(_noteRecord);

    await check(engine.flush()).throws<ApiException>();

    check((await rowsFor(_noteRecord)).single.hold).isNull();
    check(storage.isFull).isFalse();
    check(storageServer.reads).equals(0);
  });
}
