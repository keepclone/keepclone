import 'dart:async';
import 'dart:convert';

import 'package:checks/checks.dart';
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:keepclone/auth/data/session_store.dart';
import 'package:keepclone/core/network/api_client.dart';
import 'package:keepclone/database/app_database.dart';
import 'package:keepclone/notes/domain/note_attachment.dart';
import 'package:keepclone/notes/domain/note_service.dart';
import 'package:keepclone/sync/data/snapshot_queue.dart';
import 'package:keepclone/sync/data/quarantine_repository.dart';
import 'package:keepclone/sync/data/sync_repository.dart';
import 'package:keepclone/sync/domain/account_storage.dart';
import 'package:keepclone/sync/domain/blob_store.dart';
import 'package:keepclone/sync/domain/record_kind.dart';
import 'package:keepclone/sync/domain/sync_outcome.dart';
import 'package:keepclone/sync/domain/sync_status.dart';
import 'package:keepclone/sync/sync_module.dart';
import '../support/test_keys.dart';
import '../support/test_services.dart';

/// A server that answers every sync call the same way, and remembers what it
/// was asked and whether its client was closed.
///
/// A real `ApiClient` over a fake `http.Client` rather than a fake
/// transport, because the assembly is what these tests are about: a stack
/// wired to the wrong URL or without a token would still pass against a
/// faked transport.
class _FakeServer extends http.BaseClient {
  _FakeServer({
    this.statusCode = 200,
    this.pushStatusCode,
    this.blobStatusCode,
    this.gate,
    this.noRoom = false,
  });

  final int statusCode;

  /// Whether the account has no room: every push names each snapshot as
  /// refused `account_full`, and the storage figure is at its limit.
  final bool noRoom;

  /// What `GET /account/storage` answers.
  static const storageFigure = {'total_bytes': 1024, 'limit_bytes': 1024};

  /// What the `/attachment` routes answer, when that has to differ from the
  /// rest — a server that syncs records and fails every transfer.
  final int? blobStatusCode;

  /// What `/sync/push` answers, when that has to differ from the rest — a
  /// server that pulls fine and refuses what this device sends.
  final int? pushStatusCode;

  /// When set, every call waits on it before answering: a server that has
  /// accepted the connection and then says nothing. It stalls the phase
  /// before the response headers, which is the one `ApiClient`'s aggressive
  /// bound governs — so a test either releases it, hands the client a bound
  /// short enough to give up on it, or closes the client.
  ///
  /// **Closing the client fails a call still waiting**, as `IOClient.close`
  /// does to a request in flight. A stop that only proves anything because
  /// closing aborts would pass here without cutting anything off otherwise.
  final Future<void>? gate;

  final Completer<void> _closed = Completer<void>();

  final List<Uri> requests = [];
  final List<String?> authorizations = [];

  /// The record id of every snapshot this server was pushed, in order.
  final List<String> pushed = [];

  bool closed = false;

  static const _emptyPull = '{"snapshots":[],"next_cursor":{"value":null}}';

  int _nextSeq = 0;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    requests.add(request.url);
    authorizations.add(request.headers['Authorization']);

    final path = request.url.path;
    final isPush = path == '/sync/push';
    final isBlob = path.startsWith('/attachment/');
    final isStorage = path == '/account/storage';
    var ack = '{"seq_by_client_change_id":{}}';
    if (isPush) {
      final snapshots = await _snapshotsOf(request);
      pushed.addAll([
        for (final snapshot in snapshots) snapshot['record_id'] as String,
      ]);
      ack = noRoom ? _noRoomFor(snapshots) : _ackFor(snapshots);
    }

    final waiting = gate;
    if (waiting != null) {
      await Future.any([waiting, _closed.future]);
      if (_closed.isCompleted) {
        throw http.ClientException('the client was closed', request.url);
      }
    }

    final code = isPush
        ? (pushStatusCode ?? statusCode)
        : isBlob
        ? (blobStatusCode ?? statusCode)
        : statusCode;
    final String body;
    if (code >= 400) {
      body = '{"error":"invalid_token"}';
    } else if (isPush) {
      body = ack;
    } else if (isStorage) {
      body = jsonEncode(storageFigure);
    } else {
      body = _emptyPull;
    }
    return http.StreamedResponse(
      Stream.value(utf8.encode(body)),
      code,
      request: request,
    );
  }

  Future<List<Map<String, dynamic>>> _snapshotsOf(
    http.BaseRequest request,
  ) async {
    final body = await request.finalize().transform(utf8.decoder).join();
    final snapshots =
        (jsonDecode(body) as Map<String, dynamic>)['snapshots']
            as List<Object?>;
    return [
      for (final snapshot in snapshots) snapshot! as Map<String, dynamic>,
    ];
  }

  /// An ack that names every snapshot it stored, the way the backend does.
  ///
  /// It has to: the client deletes only the rows the answer acknowledged,
  /// because a push is atomic per record and part of one can be refused
  /// (`doc/adr/0028-outbox-gate.md`). No sequence range, which is the shape
  /// a replay gets — what a range does to the cursor is `SyncEngine`'s test,
  /// not the module's.
  String _ackFor(List<Map<String, dynamic>> snapshots) => jsonEncode({
    'seq_by_client_change_id': {
      for (final snapshot in snapshots)
        snapshot['client_change_id'] as String: ++_nextSeq,
    },
  });

  /// Every snapshot refused for want of room, and none stored.
  String _noRoomFor(List<Map<String, dynamic>> snapshots) => jsonEncode({
    'seq_by_client_change_id': <String, int>{},
    'rejected': [
      for (final snapshot in snapshots)
        {
          'client_change_id': snapshot['client_change_id'],
          'reason': 'account_full',
        },
    ],
  });

  @override
  void close() {
    closed = true;
    if (!_closed.isCompleted) _closed.complete();
    super.close();
  }
}

/// A [SyncModule] over an in-memory database, with the pieces a test needs
/// to drive and observe it.
class _Fixture {
  _Fixture({
    Session? session,
    bool loadKeyring = true,
    int statusCode = 200,
    int? pushStatusCode,
    int? blobStatusCode,
    Future<void>? gate,
    Duration exitPushTimeout = const Duration(seconds: 2),
    Duration headersTimeout = const Duration(seconds: 10),
    Future<void>? unnamedBlobsDropped,
    bool keepsEveryAttachment = true,
    bool noRoom = false,
  }) : sessions = ValueNotifier<Session?>(session) {
    // A debounce long enough never to fire on its own: a test that wants the
    // buffer taken calls the thing that takes it, rather than racing a timer.
    snapshotQueue = SnapshotQueue(database, debounce: const Duration(hours: 1));
    final services = TestServices(database, snapshotQueue);
    notes = services.notes;
    blobStore = services.blobStore;
    syncRepository = SyncRepository(database);
    module = SyncModule(
      session: sessions,
      keyring: () => loadKeyring ? testKeyring() : null,
      cryptoSuite: testSuite(),
      syncRepository: syncRepository,
      quarantine: QuarantineRepository(database),
      recordGateway: services.gateway,
      beforeFirstPull: services.beforeFirstPull,
      transactor: services.transactor,
      snapshotQueue: snapshotQueue,
      blobStore: services.blobStore,
      unnamedBlobsDropped: unnamedBlobsDropped ?? Future<void>.value(),
      keepsEveryAttachment: keepsEveryAttachment,
      // Standing in for `AuthModule.authenticatedClient`, which is what
      // `app.dart` passes: the module has no revocation policy of its own
      // any more, it only syncs through whatever client it is handed.
      createApiClient: (baseUrl, token) {
        final server = _FakeServer(
          statusCode: statusCode,
          pushStatusCode: pushStatusCode,
          blobStatusCode: blobStatusCode,
          gate: gate,
          noRoom: noRoom,
        );
        servers.add(server);
        return ApiClient.authenticated(
          baseUrl: baseUrl,
          token: token,
          httpClient: server,
          onSessionRejected: (rejectedToken) async {
            rejections++;
            sessions.value = null;
          },
          headersTimeout: headersTimeout,
        );
      },
      openRecord: (context, kind, recordId) =>
          throw StateError('nothing here opens a record'),
      // Long enough never to fire: these tests drive `syncNow`, and what
      // the timer does is the scheduler's test.
      interval: const Duration(hours: 1),
      exitPushTimeout: exitPushTimeout,
    );
  }

  final AppDatabase database = AppDatabase(NativeDatabase.memory());
  final ValueNotifier<Session?> sessions;
  final List<_FakeServer> servers = [];

  late final SnapshotQueue snapshotQueue;
  late final NoteService notes;
  late final BlobStore blobStore;
  late final SyncRepository syncRepository;
  late final SyncModule module;
  int rejections = 0;

  /// Lets an activation the module has just emitted reach the scheduler.
  ///
  /// The link between them is a stream, so a request made in the same turn
  /// as a session change is one event early -- see [SyncModule.syncNow].
  Future<void> settle() => pumpEventQueue();

  /// A picture sealed through the session's own pipeline, and put on a new
  /// note when [named].
  Future<String> attachPicture({bool named = true}) async {
    final address = await module.blobService!.attach(
      List<int>.generate(128, (i) => i % 256),
    );
    if (!named) return address;
    final note = await notes.createNote();
    await notes.attach(
      note.id,
      NoteAttachment(
        ciphertextHash: address,
        mime: 'image/png',
        width: 40,
        height: 30,
      ),
    );
    return address;
  }

  /// Every blob route the session's server was asked for.
  Iterable<String> get blobRequests => servers.single.requests
      .map((it) => it.path)
      .where((path) => path.startsWith('/attachment/'));

  Future<void> close() async {
    module.dispose();
    await module.teardown;
    sessions.dispose();
    await database.close();
  }
}

/// A picture a note can name that neither this device nor the fake server
/// holds.
final _pictureNothingHolds = NoteAttachment(
  ciphertextHash: 'a' * 64,
  mime: 'image/png',
  width: 40,
  height: 30,
);

Session _session({String token = 'token-1'}) => Session(
  serverUrl: Uri.parse('http://sync.test'),
  token: token,
  accountId: 'account-1',
);

void main() {
  test('a session already restored assembles the stack, without waiting for '
      'a transition', () async {
    final fixture = _Fixture(session: _session());
    await fixture.settle();

    final outcome = await fixture.module.syncNow();

    check(outcome).isA<SyncCompleted>();
    check(fixture.servers.length).equals(1);
    check(
      fixture.servers.single.requests.map((it) => it.path),
    ).contains('/sync/pull');
    check(
      fixture.servers.single.authorizations,
    ).every((it) => it.equals('Bearer token-1'));

    await fixture.close();
  });

  test('a session already restored assembles no stack until the launch drop '
      'has finished, so nothing can seal before it', () async {
    final dropped = Completer<void>();
    final fixture = _Fixture(
      session: _session(),
      unnamedBlobsDropped: dropped.future,
    );
    await fixture.settle();

    check(fixture.module.blobService).isNull();
    check(await fixture.module.syncNow())
        .isA<SyncSkipped>()
        .has((it) => it.reason, 'reason')
        .equals(SyncSkipReason.suspended);
    check(fixture.servers).isEmpty();

    dropped.complete();
    await fixture.settle();

    check(fixture.module.blobService).isNotNull();
    check(await fixture.module.syncNow()).isA<SyncCompleted>();

    await fixture.close();
  });

  test('a module disposed while the launch drop runs assembles nothing '
      'once it finishes', () async {
    final dropped = Completer<void>();
    final fixture = _Fixture(
      session: _session(),
      unnamedBlobsDropped: dropped.future,
    );
    fixture.module.dispose();
    await fixture.module.teardown;

    dropped.complete();
    await fixture.settle();

    check(fixture.servers).isEmpty();
    check(fixture.module.blobService).isNull();

    await fixture.close();
  });

  test('a session arriving starts sync where there was none', () async {
    final fixture = _Fixture();

    check(await fixture.module.syncNow())
        .isA<SyncSkipped>()
        .has((it) => it.reason, 'reason')
        .equals(SyncSkipReason.suspended);

    fixture.sessions.value = _session();
    await fixture.settle();

    check(await fixture.module.syncNow()).isA<SyncCompleted>();

    await fixture.close();
  });

  test('a session going null suspends sync and closes its client', () async {
    final fixture = _Fixture(session: _session());
    await fixture.settle();
    await fixture.module.syncNow();

    fixture.sessions.value = null;
    await fixture.settle();

    check(fixture.servers.single.closed).isTrue();
    check(await fixture.module.syncNow())
        .isA<SyncSkipped>()
        .has((it) => it.reason, 'reason')
        .equals(SyncSkipReason.suspended);

    await fixture.close();
  });

  test('a session with no keyring assembles nothing', () async {
    // A device that has a token but no keys can neither read what it pulls
    // nor seal what it writes, so it may not sync at all -- today. `F031`
    // relaxes exactly this half, for pull only.
    final fixture = _Fixture(session: _session(), loadKeyring: false);
    await fixture.settle();

    check(await fixture.module.syncNow())
        .isA<SyncSkipped>()
        .has((it) => it.reason, 'reason')
        .equals(SyncSkipReason.suspended);
    check(fixture.servers).isEmpty();

    await fixture.close();
  });

  test('a refused token signs the device out, once', () async {
    final fixture = _Fixture(session: _session(), statusCode: 401);
    await fixture.settle();

    // The sign-out comes from the client, not from this outcome: the module
    // reads no status code and takes no action. The outcome exists only so
    // a user who pressed "Sync now" is told why nothing happened.
    check(await fixture.module.syncNow()).isA<SyncSessionRejected>();
    await fixture.settle();

    check(fixture.rejections).equals(1);
    check(fixture.sessions.value).isNull();

    await fixture.close();
  });

  test('disposal closes the client of the stack it was running', () async {
    final fixture = _Fixture(session: _session());
    await fixture.settle();
    await fixture.module.syncNow();

    fixture.module.dispose();
    await fixture.module.teardown;

    check(fixture.servers.single.closed).isTrue();

    await fixture.close();
  });

  test('a server that never answers is reported offline, not waited '
      'on', () async {
    // The regression this task exists to prevent. The chain from a
    // transport failure to `isOffline` was already right; what was
    // missing was the bound that lets the failure happen at all, so
    // nothing short of the platform's SYN-retry budget — measured at
    // 2 m 10 s — ever reached it, and the app bar said "everything is
    // synced" throughout.
    final gate = Completer<void>();
    final fixture = _Fixture(
      session: _session(),
      gate: gate.future,
      headersTimeout: const Duration(milliseconds: 20),
    );
    await fixture.settle();

    check(await fixture.module.syncNow()).isA<SyncUnreachable>();
    await pumpEventQueue();

    check(fixture.module.status.value.isOffline).isTrue();

    // Let the abandoned request finish, so teardown is not waiting on it.
    gate.complete();
    await fixture.close();
  });

  test('an edit reaching the outbox is counted without waiting for a '
      'tick', () async {
    // The other half of the same sentence: a fact the status rests on has
    // to reach it within one tick. The debounce holds an edit for five
    // seconds and the status was re-read only when an attempt published an
    // outcome, so the checkmark stayed wrong for the rest of the tick on
    // top of that.
    final fixture = _Fixture(session: _session());
    await fixture.settle();
    final note = await fixture.notes.createNote();
    check(fixture.module.status.value.pendingChanges).equals(0);

    await fixture.snapshotQueue.flush(note.id);
    await pumpEventQueue();

    check(fixture.module.status.value.pendingChanges).equals(1);
    // Nothing was asked of the server: the count moved because the row
    // appeared, not because an attempt reported one.
    check(fixture.servers.single.requests).isEmpty();

    await fixture.close();
  });

  group('the account\'s storage', () {
    test('is read when asked, and the figure goes with the session', () async {
      final fixture = _Fixture(session: _session());
      await fixture.settle();
      check(fixture.module.accountStorage.value).isNull();

      await fixture.module.readAccountStorage();

      check(
        fixture.module.accountStorage.value,
      ).equals(const AccountStorageFigure(totalBytes: 1024, limitBytes: 1024));

      fixture.sessions.value = null;
      await fixture.settle();
      check(fixture.module.accountStorage.value).isNull();

      await fixture.close();
    });

    test('is not read with nobody signed in', () async {
      final fixture = _Fixture();
      await fixture.settle();

      await fixture.module.readAccountStorage();

      check(fixture.module.accountStorage.value).isNull();
      check(fixture.servers).isEmpty();

      await fixture.close();
    });

    test('a push the account had no room for makes it full on the status, '
        'with the note waiting, and a release clears it', () async {
      final fixture = _Fixture(session: _session(), noRoom: true);
      await fixture.settle();
      final note = await fixture.notes.createNote();
      await fixture.notes.updateTitle(note.id, 'Groceries');
      await fixture.module.makeBufferedEditsDurable();

      await fixture.module.syncNow();
      await pumpEventQueue();

      check(fixture.module.accountFull.value).isTrue();
      final status = fixture.module.status.value;
      check(status.remedy).equals(SyncRemedy.freeSpace);
      check(status.waitingRecordIds).contains(note.id);
      check(status.held).isEmpty();

      fixture.sessions.value = null;
      await fixture.settle();
      await pumpEventQueue();

      check(fixture.module.accountFull.value).isFalse();
      check(fixture.module.status.value.accountFull).isFalse();

      await fixture.close();
    });

    test(
      'answers which note holds a picture too large for the server',
      () async {
        final fixture = _Fixture(session: _session());
        await fixture.settle();
        final address = await fixture.attachPicture();
        await fixture.attachPicture();
        await fixture.blobStore.markTooLarge(address);

        final holding = await fixture.module.recordsHoldingTooLargeUploads();

        final entries = await fixture.database
            .select(fixture.database.noteAttachments)
            .get();
        final noteId = entries
            .firstWhere((entry) => entry.ciphertextHash == address)
            .noteId;
        check(holding).length.equals(1);
        check(holding.single.kind).equals(RecordKind.note);
        check(holding.single.recordId).equals(noteId);
        check(holding.single.addresses).deepEquals({address});

        await fixture.close();
      },
    );
  });

  group('attachments', () {
    test('a requested sync sends a picture\'s bytes beside the flush, and '
        'the server confirming takes it out of the pending set', () async {
      final fixture = _Fixture(session: _session());
      await fixture.settle();
      final address = await fixture.attachPicture();

      await fixture.module.syncNow();
      await pumpEventQueue();

      check(fixture.blobRequests).deepEquals(['/attachment/blobs/$address']);
      check(await fixture.blobStore.pendingUploads()).isEmpty();

      await fixture.close();
    });

    test('a transfer the server fails leaves health as it was', () async {
      final fixture = _Fixture(session: _session(), blobStatusCode: 500);
      await fixture.settle();
      await fixture.attachPicture();

      check(await fixture.module.syncNow()).isA<SyncCompleted>();
      await pumpEventQueue();

      final status = fixture.module.status.value;
      check(fixture.blobRequests).length.equals(1);
      check(status.health).equals(SyncHealth.healthy);
      check(status.isOffline).isFalse();
      check(await fixture.blobStore.pendingUploads()).length.equals(1);

      await fixture.close();
    });

    test('what is pending is published while something listens, for the '
        'mark a picture wears', () async {
      final fixture = _Fixture(session: _session());
      await fixture.settle();
      final heard = <Set<String>>[];
      void listener() => heard.add(fixture.module.pendingUploads.value);
      fixture.module.pendingUploads.addListener(listener);

      final address = await fixture.attachPicture(named: false);
      await pumpEventQueue();

      check(fixture.module.pendingUploads.value).deepEquals({address});

      await fixture.blobStore.confirmUploaded(address);
      await pumpEventQueue();

      check(fixture.module.pendingUploads.value).isEmpty();
      check(heard.last).isEmpty();

      fixture.module.pendingUploads.removeListener(listener);
      await fixture.close();
    });

    test('a transfer pass publishes how many pictures are not on this device, '
        'and the count goes with the session', () async {
      final fixture = _Fixture(session: _session());
      await fixture.settle();
      check(fixture.module.attachmentsNotOnDevice.value).isNull();
      final note = await fixture.notes.createNote();
      await fixture.notes.attach(note.id, _pictureNothingHolds);

      await fixture.module.syncNow();
      await pumpEventQueue();

      check(fixture.module.attachmentsNotOnDevice.value).equals(1);

      fixture.sessions.value = null;
      await fixture.settle();

      check(fixture.module.attachmentsNotOnDevice.value).isNull();

      await fixture.close();
    });

    test('a build that keeps only what it draws publishes no count', () async {
      final fixture = _Fixture(
        session: _session(),
        keepsEveryAttachment: false,
      );
      await fixture.settle();
      final note = await fixture.notes.createNote();
      await fixture.notes.attach(note.id, _pictureNothingHolds);

      await fixture.module.syncNow();
      await pumpEventQueue();

      check(fixture.module.attachmentsNotOnDevice.value).isNull();
      check(fixture.blobRequests).isEmpty();

      await fixture.close();
    });

    test('counts a pending picture a note names as work, and not one no '
        'note names', () async {
      final fixture = _Fixture(session: _session());
      await fixture.settle();

      await fixture.attachPicture(named: false);
      check(await fixture.module.pendingUploadCount()).equals(0);

      await fixture.attachPicture();
      check(await fixture.module.pendingUploadCount()).equals(1);

      await fixture.close();
    });
  });

  group('what a closing tab is told', () {
    // Asked synchronously, because a browser tab cannot be waited for
    // (`doc/adr/0037-web-is-a-supported-target.md` r5). Two sources, and
    // the case that matters is the one only the first of them can see.

    test(
      'an edit is undelivered from the keystroke, not from the row',
      () async {
        final fixture = _Fixture(session: _session());
        await fixture.settle();

        final note = await fixture.notes.createNote();

        // Buffered and not a row, which is where a tab closed seconds after
        // typing finds the app: the status alone says nothing is owed.
        check(fixture.module.status.value.hasUndeliveredWork).isFalse();
        check(fixture.module.hasUndeliveredWork()).isTrue();

        await fixture.snapshotQueue.flush(note.id);
        await pumpEventQueue();

        // Now it is a row, and the status is what carries it.
        check(fixture.module.status.value.hasUndeliveredWork).isTrue();
        check(fixture.module.hasUndeliveredWork()).isTrue();

        await fixture.close();
      },
    );

    test('a device with nothing buffered and nothing queued is not', () async {
      final fixture = _Fixture();
      await fixture.settle();

      check(fixture.module.hasUndeliveredWork()).isFalse();

      await fixture.close();
    });

    test('a picture whose note has gone and whose bytes have not is', () async {
      // What a cut upload leaves: the row delivered, no transfer running,
      // and the only copy of the picture still on this device.
      final fixture = _Fixture(session: _session());
      await fixture.settle();
      await fixture.attachPicture();

      await fixture.module.deliverOnTheWayOut();
      await pumpEventQueue();
      await fixture.module.refreshStatus();

      check(await fixture.blobStore.pendingUploads()).length.equals(1);
      check(fixture.module.status.value.pendingChanges).equals(0);
      check(fixture.module.status.value.undeliveredAttachmentBytes).isTrue();
      check(fixture.module.hasUndeliveredWork()).isTrue();

      await fixture.close();
    });
  });

  group('on the way out', () {
    test('no transfer is started: a pending picture stays pending', () async {
      final fixture = _Fixture(session: _session());
      await fixture.settle();
      await fixture.attachPicture();

      await fixture.module.deliverOnTheWayOut();
      await pumpEventQueue();

      check(fixture.servers.single.pushed).isNotEmpty();
      check(fixture.blobRequests).isEmpty();
      check(await fixture.blobStore.pendingUploads()).length.equals(1);

      await fixture.close();
    });

    test(
      'an edit still in the debounce buffer goes out with the app',
      () async {
        final fixture = _Fixture(session: _session());
        await fixture.settle();
        final note = await fixture.notes.createNote();
        // Buffered and not yet a queue row, which is what makes this test about
        // the order: a push that ran before the flush would find the outbox
        // empty and carry nothing.
        check(await fixture.syncRepository.queuedSnapshots()).isEmpty();

        await fixture.module.deliverOnTheWayOut();

        check(fixture.servers.single.pushed).deepEquals([note.id]);
        check(await fixture.syncRepository.queuedSnapshots()).isEmpty();

        await fixture.close();
      },
    );

    test('a server that never answers is abandoned, not waited on', () async {
      final gate = Completer<void>();
      final fixture = _Fixture(
        session: _session(),
        gate: gate.future,
        exitPushTimeout: const Duration(milliseconds: 20),
      );
      await fixture.settle();
      final note = await fixture.notes.createNote();

      // The assertion is that this returns at all: without the timeout it
      // waits as long as the server stays silent, which is forever here.
      await fixture.module.deliverOnTheWayOut();

      check(await fixture.syncRepository.queuedSnapshots())
          .has((rows) => rows.map((it) => it.recordId), 'record ids')
          .deepEquals([note.id]);

      // Let the abandoned flush finish, so teardown is not waiting on it.
      gate.complete();
      await fixture.close();
    });

    test('a push the server refuses leaves its row queued', () async {
      final fixture = _Fixture(session: _session(), pushStatusCode: 500);
      await fixture.settle();
      final note = await fixture.notes.createNote();

      await fixture.module.deliverOnTheWayOut();

      // Sent, refused, and still owed: a row is forgotten on the ack, so a
      // push that failed cannot lose one.
      check(fixture.servers.single.pushed).deepEquals([note.id]);
      check(await fixture.syncRepository.queuedSnapshots())
          .has((rows) => rows.map((it) => it.recordId), 'record ids')
          .deepEquals([note.id]);

      await fixture.close();
    });

    test(
      'leaving with nobody signed in still makes the edit durable',
      () async {
        final fixture = _Fixture();
        await fixture.settle();
        final note = await fixture.notes.createNote();

        await fixture.module.deliverOnTheWayOut();

        check(fixture.servers).isEmpty();
        check(await fixture.syncRepository.queuedSnapshots())
            .has((rows) => rows.map((it) => it.recordId), 'record ids')
            .deepEquals([note.id]);

        await fixture.close();
      },
    );

    test(
      'a second call for the same exit does not send the edit twice',
      () async {
        // `hidden` and then an exit request is one exit, and both fire.
        final fixture = _Fixture(session: _session());
        await fixture.settle();
        final note = await fixture.notes.createNote();

        await fixture.module.deliverOnTheWayOut();
        await fixture.module.deliverOnTheWayOut();

        check(fixture.servers.single.pushed).deepEquals([note.id]);

        await fixture.close();
      },
    );
  });

  group('stopped for a sign-out', () {
    test('settling makes an edit still in the debounce buffer a queue row, '
        'which is what the warning counts', () async {
      final fixture = _Fixture(session: _session());
      await fixture.settle();
      await fixture.notes.createNote();
      check(await fixture.module.pendingChangeCount()).equals(0);

      await fixture.module.settle();

      check(await fixture.module.pendingChangeCount()).equals(1);
      check(fixture.servers.single.requests).isEmpty();

      await fixture.close();
    });

    test('a stopped module drops what is buffered, closes its client, and '
        'writes nothing on the way out', () async {
      final fixture = _Fixture(session: _session());
      await fixture.settle();
      await fixture.notes.createNote();

      await fixture.module.stop();
      await fixture.module.deliverOnTheWayOut();

      check(fixture.servers.single.closed).isTrue();
      check(await fixture.syncRepository.queuedSnapshots()).isEmpty();
      check(fixture.servers.single.pushed).isEmpty();
      check(await fixture.module.syncNow())
          .isA<SyncSkipped>()
          .has((it) => it.reason, 'reason')
          .equals(SyncSkipReason.suspended);

      await fixture.close();
    });

    test('a stop does not wait on a server that never answers', () async {
      final fixture = _Fixture(
        session: _session(),
        gate: Completer<void>().future,
      );
      await fixture.settle();
      final flush = fixture.module.syncNow();
      await pumpEventQueue();

      // The assertion is that this returns at all.
      await fixture.module.stop();

      check(fixture.servers.single.closed).isTrue();
      check(await flush).isA<SyncSkipped>();

      await fixture.close();
    });

    test('resumed after a sign-out that failed, it syncs the same session '
        'again on a client of its own', () async {
      final fixture = _Fixture(session: _session());
      await fixture.settle();
      await fixture.module.stop();

      await fixture.module.resume();
      await fixture.settle();
      final note = await fixture.notes.createNote();
      await fixture.module.deliverOnTheWayOut();

      check(fixture.servers.length).equals(2);
      check(fixture.servers.first.closed).isTrue();
      check(fixture.servers.last.closed).isFalse();
      check(
        fixture.servers.last.authorizations,
      ).every((it) => it.equals('Bearer token-1'));
      check(fixture.servers.last.pushed).deepEquals([note.id]);

      await fixture.close();
    });

    test('the session ending after a stop leaves the next sign-in syncing '
        'and taking edits as before', () async {
      final fixture = _Fixture(session: _session());
      await fixture.settle();
      await fixture.module.stop();
      fixture.sessions.value = null;
      await fixture.settle();

      fixture.sessions.value = _session(token: 'token-2');
      await fixture.settle();
      final note = await fixture.notes.createNote();
      await fixture.module.deliverOnTheWayOut();

      check(fixture.servers.length).equals(2);
      check(fixture.servers.last.pushed).deepEquals([note.id]);

      await fixture.close();
    });

    test('stopped before the launch drop has finished, it assembles nothing '
        'once the drop does', () async {
      final dropped = Completer<void>();
      final fixture = _Fixture(
        session: _session(),
        unnamedBlobsDropped: dropped.future,
      );
      await fixture.module.stop();

      dropped.complete();
      await fixture.settle();

      check(fixture.servers).isEmpty();
      check(fixture.module.blobService).isNull();

      await fixture.close();
    });
  });
}
