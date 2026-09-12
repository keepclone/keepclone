import 'dart:typed_data';

import 'package:checks/checks.dart';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/core/network/api_client.dart';
import 'package:keepclone/core/transactor.dart';
import 'package:keepclone/database/app_database.dart';
import 'package:keepclone/sync/data/blob_repository.dart';
import 'package:keepclone/sync/data/quarantine_repository.dart';
import 'package:keepclone/sync/data/snapshot_queue.dart';
import 'package:keepclone/sync/data/sync_repository.dart';
import 'package:keepclone/sync/domain/blob_collector.dart';
import 'package:keepclone/sync/domain/blob_reclaim.dart';
import 'package:keepclone/sync/domain/blob_store.dart';
import 'package:keepclone/sync/domain/blob_transport.dart';
import 'package:keepclone/sync/domain/fork_outcome.dart';
import 'package:keepclone/sync/domain/record_fetch.dart';
import 'package:keepclone/sync/domain/record_gateway.dart';
import 'package:keepclone/sync/domain/record_handler.dart';
import 'package:keepclone/sync/domain/record_kind.dart';
import 'package:keepclone/sync/domain/sync_severity.dart';

import '../support/test_blobs.dart';

const _noteRecord = '1b4e28ba-2fa1-4d3b-a3f5-cc2b7f9e1a01';

/// An address of the shape the server enforces, so nothing in these tests
/// passes only because a hash was short.
String _address(int seed) => seed.toRadixString(16).padLeft(64, '0');

/// The account's blob store without the wire: it answers with whatever a test
/// put in it and records every proposal it was handed.
class _FakeBlobTransport implements BlobTransport {
  final Map<String, int> stored = {};

  /// Every proposal, in the order it arrived, as (observedSeq, hashes).
  final List<({int observedSeq, List<String> hashes})> proposals = [];

  /// Addresses the server keeps rather than collects — rail 4 sparing a young
  /// blob.
  final Set<String> keeps = {};

  /// Set to make the listing fail, standing in for a device that is offline.
  ApiException? listingFails;

  /// Set to make every proposal come back refused under rail 3.
  bool accountMoved = false;

  @override
  Future<void> upload(String ciphertextHash, List<int> bytes) async =>
      throw StateError('the sweep never uploads');

  @override
  Future<Uint8List?> download(String ciphertextHash) async =>
      throw StateError('the sweep never downloads');

  @override
  Future<List<StoredBlob>> storedSet() async {
    final failure = listingFails;
    if (failure != null) throw failure;
    return [
      for (final entry in stored.entries)
        StoredBlob(ciphertextHash: entry.key, sizeBytes: entry.value),
    ];
  }

  @override
  Future<CollectionOutcome> collect({
    required int observedSeq,
    required List<String> ciphertextHashes,
  }) async {
    proposals.add((observedSeq: observedSeq, hashes: ciphertextHashes));
    if (accountMoved) throw const BlobProposalStale();
    final kept = ciphertextHashes.where(keeps.contains).toSet();
    final collected = ciphertextHashes.toSet().difference(kept);
    stored.removeWhere((hash, _) => collected.contains(hash));
    return CollectionOutcome(collected: collected, kept: kept);
  }
}

/// A domain that names exactly the blobs a test says it does.
///
/// It stands in for the notes domain because what the sweep asks of a domain
/// is two questions and neither is about notes: which hashes are referenced,
/// and is a version being held.
class _StubHandler extends RecordHandler<String> {
  /// Both are rewritten per test, which is why neither is a constructor
  /// argument: a sweep is arranged and then run, not built.
  Set<String> referenced = const {};
  bool holdingAVersion = false;

  @override
  RecordKind get kind => RecordKind.note;

  @override
  SyncSeverity get holdSeverity => SyncSeverity.local;

  @override
  RecordFetch get fetchedWhen => RecordFetch.withTheCursorScan;

  @override
  int get supportedGeneration => 1;

  @override
  Set<String> get payloadFields => const {'value'};

  @override
  bool get keepsOnlyNewestVersion => false;

  @override
  Future<Set<String>> referencedBlobs() async => referenced;

  @override
  Future<bool> holdsUnappliedVersion() async => holdingAVersion;

  @override
  Future<String> addressOf(String? subject) async => subject ?? _noteRecord;

  @override
  Future<String?> knownAddress() async => null;

  @override
  Future<ForkOutcome> resolveFork(String recordId, Map<String, Object?> json) =>
      Future.value(ForkOutcome.pushAnyway);

  @override
  Future<List<String>> purgeable() async => const [];

  @override
  Future<void> forget(String recordId) async {}

  @override
  Map<String, Object?> payloadToJson(String payload) => {'value': payload};

  @override
  String jsonToPayload(Map<String, Object?> json) => '${json['value']}';
}

void main() {
  late AppDatabase database;
  late SnapshotQueue queue;
  late SyncRepository syncRepository;
  late QuarantineRepository quarantine;
  late BlobStore blobStore;
  late InMemoryBlobBytes blobBytes;
  late RecordGateway gateway;
  late _StubHandler notes;
  late _FakeBlobTransport transport;
  late List<BlobReclaim> reported;
  late DateTime clock;

  setUp(() {
    database = AppDatabase(NativeDatabase.memory());
    queue = SnapshotQueue(database, debounce: const Duration(hours: 1));
    syncRepository = SyncRepository(database);
    quarantine = QuarantineRepository(database);
    blobBytes = InMemoryBlobBytes();
    blobStore = BlobStore(
      repository: BlobRepository(database),
      bytes: blobBytes,
    );
    gateway = RecordGateway(queue, transactor: DatabaseTransactor(database));
    notes = _StubHandler();
    gateway.register(notes);
    notes.bind(
      apply: (recordId, payload) async {},
      assemble: (id) async => null,
    );
    transport = _FakeBlobTransport();
    reported = [];
    clock = DateTime.utc(2026, 9, 12, 10);
  });

  tearDown(() async {
    queue.dispose();
    await database.close();
  });

  BlobCollector collectorWith({
    Duration interval = const Duration(hours: 24),
    int proposalChunkSize = 200,
  }) {
    return BlobCollector(
      transport: transport,
      store: blobStore,
      recordGateway: gateway,
      quarantine: quarantine,
      syncRepository: syncRepository,
      interval: interval,
      proposalChunkSize: proposalChunkSize,
      now: () => clock,
      onSwept: reported.add,
    );
  }

  /// A sweep with every rail satisfied, which is the state a caught-up device
  /// with an empty outbox is in.
  Future<void> sweepCaughtUp(BlobCollector collector, {int seq = 7}) =>
      collector.sweep(observedSeq: seq, drained: true);

  /// A blob this device holds the bytes for, confirmed by the server.
  Future<void> deviceHolds(String ciphertextHash) => blobStore.storeFetched(
    ciphertextHash: ciphertextHash,
    plaintextHash: 'plain-$ciphertextHash',
    bytes: const [1, 2, 3],
  );

  Future<void> quarantineAVersion() => quarantine.hold(
    seq: 4,
    recordId: _noteRecord,
    kind: RecordKind.note,
    clientChangeId: 'change-1',
    envelope: 'sealed',
    errorType: 'unreadable_payload',
    failedInAppVersion: '1.0.0',
  );

  Future<void> queueAnOutboxRow() async {
    await database
        .into(database.recordSnapshots)
        .insert(
          RecordSnapshotsCompanion.insert(
            clientChangeId: 'change-2',
            recordId: _noteRecord,
            kind: RecordKind.note,
            contentJson: '{}',
            createdAt: clock,
            parentChangeId: const Value(null),
          ),
        );
  }

  Future<bool> isPending(String ciphertextHash) async =>
      (await blobStore.pendingUploads()).contains(ciphertextHash);

  group('proposing what nothing references', () {
    test(
      'a caught-up device proposes the stored blobs no record names',
      () async {
        transport.stored[_address(1)] = 100;
        transport.stored[_address(2)] = 200;
        transport.stored[_address(3)] = 400;
        notes.referenced = {_address(2)};

        await sweepCaughtUp(collectorWith());

        check(transport.proposals).length.equals(1);
        check(
          transport.proposals.single.hashes.toSet(),
        ).deepEquals({_address(1), _address(3)});
      },
    );

    test(
      'the proposal carries the position the pull left the cursor at',
      () async {
        transport.stored[_address(1)] = 100;

        await sweepCaughtUp(collectorWith(), seq: 42);

        check(transport.proposals.single.observedSeq).equals(42);
      },
    );

    test('nothing is proposed when every stored blob is referenced', () async {
      transport.stored[_address(1)] = 100;
      notes.referenced = {_address(1)};

      await sweepCaughtUp(collectorWith());

      check(transport.proposals).isEmpty();
    });

    test('what was collected is reported as bytes freed', () async {
      transport.stored[_address(1)] = 100;
      transport.stored[_address(2)] = 250;

      await sweepCaughtUp(collectorWith());

      check(reported.single.freedBytes).equals(350);
    });

    test('a large proposal goes out in chunks', () async {
      for (var seed = 1; seed <= 5; seed++) {
        transport.stored[_address(seed)] = 10;
      }

      await sweepCaughtUp(collectorWith(proposalChunkSize: 2));

      check(
        transport.proposals.map((each) => each.hashes.length).toList(),
      ).deepEquals([2, 2, 1]);
      check(reported.single.freedBytes).equals(50);
    });
  });

  group('the rails gate the proposal', () {
    test('a device whose pull did not drain proposes nothing', () async {
      transport.stored[_address(1)] = 100;

      await collectorWith().sweep(observedSeq: 7, drained: false);

      check(transport.proposals).isEmpty();
    });

    test('a device holding a quarantined version proposes nothing', () async {
      transport.stored[_address(1)] = 100;
      await quarantineAVersion();

      await sweepCaughtUp(collectorWith());

      check(transport.proposals).isEmpty();
    });

    test('a device whose domain holds a version proposes nothing', () async {
      transport.stored[_address(1)] = 100;
      notes.holdingAVersion = true;

      await sweepCaughtUp(collectorWith());

      check(transport.proposals).isEmpty();
    });

    test('a device with anything in its outbox proposes nothing', () async {
      transport.stored[_address(1)] = 100;
      await queueAnOutboxRow();

      await sweepCaughtUp(collectorWith());

      check(transport.proposals).isEmpty();
    });

    test(
      'an abstention is a sweep that freed nothing, not a failure',
      () async {
        transport.stored[_address(1)] = 100;
        await queueAnOutboxRow();

        await sweepCaughtUp(collectorWith());

        check(reported.single.freedBytes).equals(0);
        check(transport.stored).length.equals(1);
      },
    );
  });

  group('the self-heal', () {
    test('re-pins a referenced blob the account has lost', () async {
      await deviceHolds(_address(9));
      notes.referenced = {_address(9)};

      await sweepCaughtUp(collectorWith());

      check(await isPending(_address(9))).isTrue();
    });

    test('leaves a blob the account still holds alone', () async {
      await deviceHolds(_address(9));
      transport.stored[_address(9)] = 100;
      notes.referenced = {_address(9)};

      await sweepCaughtUp(collectorWith());

      check(await isPending(_address(9))).isFalse();
    });

    test('does not pin a blob neither side holds', () async {
      notes.referenced = {_address(9)};

      await sweepCaughtUp(collectorWith());

      check(await blobStore.pendingUploads()).isEmpty();
    });

    test('runs under a pull that did not drain', () async {
      await deviceHolds(_address(9));
      notes.referenced = {_address(9)};

      await collectorWith().sweep(observedSeq: 7, drained: false);

      check(await isPending(_address(9))).isTrue();
    });

    test('runs with a quarantined version held', () async {
      await deviceHolds(_address(9));
      notes.referenced = {_address(9)};
      await quarantineAVersion();

      await sweepCaughtUp(collectorWith());

      check(await isPending(_address(9))).isTrue();
    });

    test('runs with a domain holding a version', () async {
      await deviceHolds(_address(9));
      notes.referenced = {_address(9)};
      notes.holdingAVersion = true;

      await sweepCaughtUp(collectorWith());

      check(await isPending(_address(9))).isTrue();
    });

    test('runs with a non-empty outbox', () async {
      await deviceHolds(_address(9));
      notes.referenced = {_address(9)};
      await queueAnOutboxRow();

      await sweepCaughtUp(collectorWith());

      check(await isPending(_address(9))).isTrue();
    });
  });

  group('what the server answers', () {
    test('a kept blob is left alone and is not counted as freed', () async {
      transport.stored[_address(1)] = 100;
      transport.stored[_address(2)] = 250;
      transport.keeps.add(_address(1));

      await sweepCaughtUp(collectorWith());

      check(transport.stored.keys).deepEquals([_address(1)]);
      check(reported.single.freedBytes).equals(250);
    });

    test('a proposal against a moved account loses nothing', () async {
      transport.stored[_address(1)] = 100;
      transport.accountMoved = true;

      await sweepCaughtUp(collectorWith());

      check(transport.stored).length.equals(1);
      check(reported.single.freedBytes).equals(0);
    });

    test(
      'a refused proposal stops the sweep rather than the next chunk',
      () async {
        for (var seed = 1; seed <= 5; seed++) {
          transport.stored[_address(seed)] = 10;
        }
        transport.accountMoved = true;

        await sweepCaughtUp(collectorWith(proposalChunkSize: 2));

        check(transport.proposals).length.equals(1);
      },
    );

    test('a listing this device cannot reach writes nothing', () async {
      transport.listingFails = const ApiException(
        message: 'could not reach the server',
      );
      await deviceHolds(_address(9));
      notes.referenced = {_address(9)};

      await sweepCaughtUp(collectorWith());

      check(reported).isEmpty();
      check(await syncRepository.loadLastBlobSweep()).isNull();
      check(await isPending(_address(9))).isFalse();
    });

    test(
      'a refused session ends the flush rather than being swallowed',
      () async {
        transport.listingFails = const SessionRejected(message: 'revoked');

        await check(sweepCaughtUp(collectorWith())).throws<SessionRejected>();
      },
    );
  });

  group('the cadence', () {
    test('the first sweep of a run runs', () async {
      transport.stored[_address(1)] = 100;

      await sweepCaughtUp(collectorWith());

      check(transport.proposals).length.equals(1);
    });

    test('a second flush moments later sweeps nothing', () async {
      transport.stored[_address(1)] = 100;
      final collector = collectorWith();

      await sweepCaughtUp(collector);
      transport.stored[_address(2)] = 100;
      clock = clock.add(const Duration(seconds: 5));
      await sweepCaughtUp(collector);

      check(transport.proposals).length.equals(1);
    });

    test('a flush a day later sweeps again', () async {
      transport.stored[_address(1)] = 100;
      final collector = collectorWith();

      await sweepCaughtUp(collector);
      transport.stored[_address(2)] = 100;
      clock = clock.add(const Duration(hours: 24, minutes: 1));
      await sweepCaughtUp(collector);

      check(transport.proposals).length.equals(2);
    });

    test(
      'a reclaim somebody asked for sweeps whatever the cadence says',
      () async {
        transport.stored[_address(1)] = 100;
        final collector = collectorWith();

        await sweepCaughtUp(collector);
        transport.stored[_address(2)] = 100;
        clock = clock.add(const Duration(seconds: 5));
        collector.reclaimOnNextSweep();
        await sweepCaughtUp(collector);

        check(transport.proposals).length.equals(2);
      },
    );

    test(
      'a reclaim that was asked for is spent by the sweep it caused',
      () async {
        transport.stored[_address(1)] = 100;
        final collector = collectorWith();

        collector.reclaimOnNextSweep();
        await sweepCaughtUp(collector);
        clock = clock.add(const Duration(seconds: 5));
        await sweepCaughtUp(collector);

        check(transport.proposals).length.equals(1);
      },
    );

    test('a listing that failed leaves the cadence unspent', () async {
      transport.stored[_address(1)] = 100;
      transport.listingFails = const ApiException(message: 'offline');
      final collector = collectorWith();

      await sweepCaughtUp(collector);
      transport.listingFails = null;
      clock = clock.add(const Duration(seconds: 5));
      await sweepCaughtUp(collector);

      check(transport.proposals).length.equals(1);
    });
  });

  group('what the sweep writes down', () {
    test(
      'the instant and the figure survive the process that wrote them',
      () async {
        transport.stored[_address(1)] = 4096;

        await sweepCaughtUp(collectorWith());

        final stored = await syncRepository.loadLastBlobSweep();
        check(stored).isNotNull();
        check(stored!.at).equals(clock);
        check(stored.freedBytes).equals(4096);
      },
    );

    test(
      'a later sweep replaces the figure rather than adding to it',
      () async {
        transport.stored[_address(1)] = 4096;
        final collector = collectorWith();

        await sweepCaughtUp(collector);
        clock = clock.add(const Duration(hours: 25));
        await sweepCaughtUp(collector);

        check((await syncRepository.loadLastBlobSweep())!.freedBytes).equals(0);
      },
    );
  });
}
