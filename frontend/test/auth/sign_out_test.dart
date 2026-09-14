import 'dart:async';
import 'dart:convert';

import 'package:appflowy_editor/appflowy_editor.dart';
import 'package:checks/checks.dart';
import 'package:drift/drift.dart' show Table, TableInfo;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:keepclone/auth/data/auth_api_client.dart';
import 'package:keepclone/auth/data/database_local_account_data.dart';
import 'package:keepclone/auth/data/keyring_store.dart';
import 'package:keepclone/auth/data/session_store.dart';
import 'package:keepclone/auth/domain/account_data_writer.dart';
import 'package:keepclone/auth/domain/auth_service.dart';
import 'package:keepclone/auth/domain/keyring.dart';
import 'package:keepclone/auth/domain/keyring_vault.dart';
import 'package:keepclone/auth/domain/local_account_data.dart';
import 'package:keepclone/core/database/key_value_table.dart';
import 'package:keepclone/core/network/api_client.dart';
import 'package:keepclone/database/app_database.dart';
import 'package:keepclone/notes/data/held_note_version_repository.dart';
import 'package:keepclone/notes/domain/editor_session.dart';
import 'package:keepclone/notes/domain/note_attachment.dart';
import 'package:keepclone/notes/domain/note_service.dart';
import 'package:keepclone/notes/domain/note_snapshot.dart';
import 'package:keepclone/sync/data/blob_repository.dart';
import 'package:keepclone/sync/data/quarantine_repository.dart';
import 'package:keepclone/sync/data/snapshot_queue.dart';
import 'package:keepclone/sync/data/sync_repository.dart';
import 'package:keepclone/sync/domain/blob_bytes.dart';
import 'package:keepclone/sync/domain/blob_envelope.dart';
import 'package:keepclone/sync/domain/blob_store.dart';
import 'package:keepclone/sync/domain/sync_codec.dart';
import 'package:keepclone/sync/sync_module.dart';

import '../notes/attachable_image_test.dart' show aPng;
import '../support/test_blobs.dart';
import '../support/test_keys.dart';
import '../support/test_services.dart';

// What these tests are about is the moment signing out empties the
// database, and whatever lands after it: the note of a pull that was still
// being answered, the bytes of a blob still being stored, the row of an edit
// still being debounced. Every one of them goes through the real
// `AuthService` and the real `SyncModule` over one database, because the
// defect was never in either alone but in the order between them.

const _pulledNoteId = '5f8c6cfe-6ce5-4b7f-8d79-0a6fbd3c5e05';

final _serverUrl = Uri.parse('http://sync.test');

class _StoredSessionStore implements SessionStore {
  Session? session = Session(
    serverUrl: _serverUrl,
    token: 'token-1',
    accountId: 'account-1',
  );

  @override
  Future<Session?> read() async => session;

  @override
  Future<void> write(Session value) async => session = value;

  @override
  Future<void> clear() async => session = null;
}

class _StoredKeyringStore implements KeyringStore {
  Keyring? keyring = testKeyring();

  @override
  Future<Keyring?> read() async => keyring;

  @override
  Future<void> write(Keyring value) async => keyring = value;

  @override
  Future<void> clear() async => keyring = null;
}

/// The real binding over the real database, which also says when the clear
/// began.
class _WatchedAccountData implements LocalAccountData {
  _WatchedAccountData(AppDatabase database)
    : _real = DatabaseLocalAccountData(database);

  final DatabaseLocalAccountData _real;

  bool clearStarted = false;

  @override
  Future<String?> accountId() => _real.accountId();

  @override
  Future<void> bindTo(String accountId) => _real.bindTo(accountId);

  @override
  Future<void> clear() {
    clearStarted = true;
    return _real.clear();
  }

  @override
  Future<bool> hasUndeliveredChanges() => _real.hasUndeliveredChanges();

  @override
  Future<void> forgetPullPosition() => _real.forgetPullPosition();

  @override
  Future<void> markRejoinReconciliation() => _real.markRejoinReconciliation();
}

/// One thing held until the test lets it go.
class _Hold {
  final Completer<void> _arrived = Completer<void>();
  final Completer<void> _released = Completer<void>();

  /// Completes once what is held has reached the hold.
  Future<void> get arrived => _arrived.future;

  void release() {
    if (!_released.isCompleted) _released.complete();
  }
}

/// Blob bytes whose next write can be held for as long as a seal of a
/// photograph takes, and which remember every write landing after the clear
/// began.
class _HeldBytes implements BlobBytes {
  _HeldBytes(this._clearStarted);

  final bool Function() _clearStarted;
  final InMemoryBlobBytes _bytes = InMemoryBlobBytes();
  _Hold? _next;

  final List<String> writtenAfterClear = [];

  _Hold holdNextWrite() => _next = _Hold();

  @override
  Future<void> write(String ciphertextHash, List<int> bytes) async {
    final hold = _next;
    _next = null;
    if (hold != null) {
      hold._arrived.complete();
      await hold._released.future;
    }
    await _bytes.write(ciphertextHash, bytes);
    if (_clearStarted()) writtenAfterClear.add(ciphertextHash);
  }

  @override
  Future<List<int>?> read(String ciphertextHash) => _bytes.read(ciphertextHash);

  @override
  Future<void> remove(String ciphertextHash) => _bytes.remove(ciphertextHash);
}

/// One session's server: it can hold its first pull or every blob call open
/// and serve a note or a blob, and it fails what it holds when its client is
/// closed -- which is what `IOClient.close` does to a request in flight. A
/// fake that ignored the close would prove nothing about cutting one off.
class _Server extends http.BaseClient {
  _Server({
    this.holdFirstPull = false,
    this.pullsANote = false,
    this.holdBlobs = false,
    this.answersBlobsLate = false,
    this.blobs = const {},
  });

  final bool holdFirstPull;
  final bool pullsANote;
  final bool holdBlobs;

  /// Whether a blob call is held until released even once the client has
  /// closed: an answer that was already on its way, standing in for bytes
  /// that arrived just before the close and were still being opened.
  final bool answersBlobsLate;

  /// The sealed bytes this server holds, by address.
  final Map<String, List<int>> blobs;

  final _Hold _hold = _Hold();
  final Completer<void> _closed = Completer<void>();

  /// The cursor every pull asked from, in order.
  final List<Object?> pullCursors = [];

  /// The record id of every snapshot this server was pushed.
  final List<String> pushed = [];

  bool get closed => _closed.isCompleted;

  /// Completes once a call is being held.
  Future<void> get holding => _hold.arrived;

  /// Lets a held call answer, if its client is still open.
  void release() => _hold.release();

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final path = request.url.path;
    if (path == '/sync/pull') return _pull(request);
    if (path == '/sync/push') return _push(request);
    if (path.startsWith('/attachment/blobs/')) return _blob(request);
    return _answer(request, _emptyPageAt(null));
  }

  Future<http.StreamedResponse> _pull(http.BaseRequest request) async {
    final body = await _bodyOf(request);
    pullCursors.add((body['cursor'] as Map<String, Object?>)['value']);
    final first = pullCursors.length == 1;
    if (first && holdFirstPull) await _held(request);
    if (first && pullsANote) {
      return _answer(request, await _pageWithOneNote());
    }
    return _answer(request, _emptyPageAt(pullsANote ? '1' : null));
  }

  Future<http.StreamedResponse> _push(http.BaseRequest request) async {
    final snapshots = (await _bodyOf(request))['snapshots'] as List<Object?>;
    final ack = <String, int>{};
    for (final snapshot in snapshots.cast<Map<String, Object?>>()) {
      pushed.add(snapshot['record_id']! as String);
      ack[snapshot['client_change_id']! as String] = pushed.length;
    }
    return _answer(request, jsonEncode({'seq_by_client_change_id': ack}));
  }

  Future<http.StreamedResponse> _blob(http.BaseRequest request) async {
    if (holdBlobs) await _held(request);
    if (answersBlobsLate) {
      _hold._arrived.complete();
      await _hold._released.future;
    }
    if (request.method != 'GET') return _answer(request, '{}');
    final address = request.url.pathSegments.last;
    return http.StreamedResponse(
      Stream.value(blobs[address]!),
      200,
      request: request,
    );
  }

  Future<void> _held(http.BaseRequest request) async {
    _hold._arrived.complete();
    await Future.any([_hold._released.future, _closed.future]);
    if (closed) throw http.ClientException('the client was closed');
  }

  Future<Map<String, Object?>> _bodyOf(http.BaseRequest request) async =>
      jsonDecode(await request.finalize().transform(utf8.decoder).join())
          as Map<String, Object?>;

  String _emptyPageAt(String? cursor) => jsonEncode({
    'snapshots': const [],
    'next_cursor': {'value': cursor},
  });

  Future<String> _pageWithOneNote() async {
    final codec = Aead1SyncCodec(suite: testSuite(), keyring: testKeyring());
    final payload = _aVersion('from the account');
    return jsonEncode({
      'snapshots': [
        {
          'seq': 1,
          'record_id': _pulledNoteId,
          'deleted': false,
          'client_change_id': 'change-1',
          'content_json': await codec.encode(payload, recordId: _pulledNoteId),
        },
      ],
      'next_cursor': {'value': '1'},
    });
  }

  http.StreamedResponse _answer(http.BaseRequest request, String body) =>
      http.StreamedResponse(
        Stream.value(utf8.encode(body)),
        200,
        request: request,
      );

  @override
  void close() {
    if (!_closed.isCompleted) _closed.complete();
    super.close();
  }
}

/// A version of a note as another device pushed it.
String _aVersion(String title, {List<NoteAttachment> attachments = const []}) {
  final now = DateTime.now();
  return NoteSnapshot(
    rank: 'n',
    title: title,
    pinned: false,
    archived: false,
    labelIds: const [],
    createdAt: now,
    updatedAt: now,
    attachments: attachments,
    document: null,
  ).encode();
}

/// Where another account enrols: it hands out a token for `account-2`, and
/// the account has no keys yet, so enrolling adopts it.
http.Client _anotherAccount() => MockClient((request) async {
  final json = {'content-type': 'application/json'};
  return switch ((request.method, request.url.path)) {
    ('GET', '/account/key-material') => http.Response(
      '{"error":"no_key_material"}',
      404,
      headers: json,
    ),
    ('POST', '/account/key-material') => http.Response('{}', 204),
    _ => http.Response(
      jsonEncode({
        'token': 'token-2',
        'account_id': 'account-2',
        'device_id': 'device-1',
      }),
      200,
      headers: json,
    ),
  };
});

/// `app.dart`'s adapter, over the service rather than the module.
class _NotesWriter implements AccountDataWriter {
  const _NotesWriter(this._notes);

  final NoteService _notes;

  @override
  Future<void> settle() => _notes.settleSessions();

  @override
  Future<void> stop() => _notes.stopWriting();

  @override
  Future<void> resume() async => _notes.resumeWriting();
}

/// Something registered after sync, whose stop is the moment between sync
/// stopping and the clear.
class _AfterSync implements AccountDataWriter {
  _AfterSync(this._onStop);

  final Future<void> Function() _onStop;

  @override
  Future<void> settle() async {}

  @override
  Future<void> stop() => _onStop();

  @override
  Future<void> resume() async {}
}

/// A device with the real [AuthService] and the real [SyncModule] over one
/// database, wired as `app.dart` wires them.
class _Device {
  /// Each session the device signs in to talks to the next of [servers].
  _Device({
    List<_Server>? servers,
    Duration debounce = const Duration(hours: 1),
  }) : servers = servers ?? [_Server()] {
    queue = SnapshotQueue(database, debounce: debounce);
    services = TestServices(
      database,
      queue,
      blobService: () => module.blobService,
    );
    accountData = _WatchedAccountData(database);
    bytes = _HeldBytes(() => accountData.clearStarted);
    blobStore = BlobStore(repository: BlobRepository(database), bytes: bytes);
    auth = _authService();
    module = _syncModule();
    auth.addAccountDataWriter(_NotesWriter(services.notes));
    auth.addAccountDataWriter(module);
  }

  final List<_Server> servers;
  final AppDatabase database = AppDatabase(NativeDatabase.memory());
  late final SnapshotQueue queue;
  late final TestServices services;
  late final _WatchedAccountData accountData;
  late final _HeldBytes bytes;
  late final BlobStore blobStore;
  late final AuthService auth;
  late final SyncModule module;
  var _sessions = 0;

  AuthService _authService() => AuthService(
    sessionStore: _StoredSessionStore(),
    keyringStore: _StoredKeyringStore(),
    keyringVault: KeyringVault(testSuite()),
    localAccountData: accountData,
    deviceId: 'device-1',
    authApiClientFactory: (url) => AuthApiClient(
      ApiClient.anonymous(baseUrl: url, httpClient: _anotherAccount()),
    ),
    accountApiClientFactory: (url, token) => AccountApiClient(
      ApiClient.authenticated(
        baseUrl: url,
        token: token,
        httpClient: _anotherAccount(),
      ),
    ),
  );

  SyncModule _syncModule() => SyncModule(
    session: auth.session,
    keyring: () => auth.keyring,
    cryptoSuite: testSuite(),
    syncRepository: SyncRepository(database),
    quarantine: QuarantineRepository(database),
    recordGateway: services.gateway,
    beforeFirstPull: services.beforeFirstPull,
    transactor: services.transactor,
    snapshotQueue: queue,
    blobStore: blobStore,
    unnamedBlobsDropped: Future<void>.value(),
    keepsEveryAttachment: true,
    createApiClient: (baseUrl, token) => ApiClient.authenticated(
      baseUrl: baseUrl,
      token: token,
      httpClient: servers[_sessions++],
    ),
    openRecord: (context, kind, recordId) =>
        throw StateError('nothing here opens a record'),
    interval: const Duration(hours: 1),
  );

  /// Binds the database and restores the session, as a launch does, and
  /// lets the module assemble its stack.
  Future<void> signIn() async {
    await accountData.bindTo('account-1');
    await auth.restore();
    await pumpEventQueue();
  }

  /// Signs out while the first session's first pull, which carries a note,
  /// is held open, and then lets the server answer it.
  Future<void> signOutDuringAPull() async {
    final flush = module.syncNow();
    await servers.first.holding;
    await auth.signOut();
    servers.first.release();
    await flush;
    await pumpEventQueue();
  }

  Future<void> enrolIntoAnotherAccount() async {
    await auth.enrol(serverUrl: _serverUrl, apiKey: 'kc_other');
    await pumpEventQueue();
  }

  Future<EditorSession> openEditor(String noteId) => EditorSession.open(
    noteId: noteId,
    noteService: services.notes,
    labelService: services.labels,
    blobService: () => module.blobService,
  );

  /// A picture sealed through the session's own pipeline, on a new note.
  Future<(String, String)> aNoteWithAPicture() async {
    final address = await module.blobService!.attach(
      List<int>.generate(128, (i) => i % 256),
    );
    final note = await services.notes.createNote();
    await services.notes.attach(note.id, _attachmentAt(address));
    return (note.id, address);
  }

  Future<List<String>> keys() async => [
    for (final row in await database.select(database.keyValueEntries).get())
      row.key,
  ];

  Future<int> rowsIn(TableInfo<Table, Object?> table) async =>
      (await database.select(table).get()).length;

  Future<void> close() async {
    module.dispose();
    await module.teardown;
    queue.dispose();
    auth.dispose();
    await database.close();
  }
}

NoteAttachment _attachmentAt(String address) => NoteAttachment(
  ciphertextHash: address,
  mime: 'image/png',
  width: 8,
  height: 8,
);

void main() {
  // A picture is measured through the engine's own reader.
  TestWidgetsFlutterBinding.ensureInitialized();

  test('signing out while a pull is held open leaves no note, no cursor and '
      'no binding, and nothing lands when the pull answers', () async {
    final device = _Device(
      servers: [_Server(holdFirstPull: true, pullsANote: true)],
    );
    await device.signIn();

    await device.signOutDuringAPull();

    check(await device.rowsIn(device.database.notes)).equals(0);
    check(await device.keys())
      ..not((it) => it.contains(syncCursorKey))
      ..not((it) => it.contains(accountIdKey));

    await device.close();
  });

  test('signing out while a transfer pass is storing a fetched blob waits '
      'for it, and no blob row or bytes land after the clear', () async {
    final sealed = await BlobEnvelope(
      suite: testSuite(),
      keyring: testKeyring(),
    ).seal([1, 2, 3, 4]);
    final device = _Device(
      servers: [
        _Server(blobs: {sealed.ciphertextHash: sealed.bytes}),
      ],
    );
    await device.signIn();
    device.blobStore.want(sealed.ciphertextHash);
    final storing = device.bytes.holdNextWrite();
    unawaited(device.module.syncNow());
    await storing.arrived;

    var signedOut = false;
    final signingOut = device.auth.signOut().then((_) => signedOut = true);
    await pumpEventQueue();
    check(signedOut).isFalse();
    check(device.accountData.clearStarted).isFalse();

    storing.release();
    await signingOut;

    check(await device.rowsIn(device.database.blobs)).equals(0);
    check(device.bytes.writtenAfterClear).isEmpty();

    await device.close();
  });

  test('a picture being drawn whose download is answered after signing out '
      'keeps nothing, and signing out does not wait for it', () async {
    final sealed = await BlobEnvelope(
      suite: testSuite(),
      keyring: testKeyring(),
    ).seal([5, 6, 7, 8]);
    final device = _Device(
      servers: [
        _Server(
          answersBlobsLate: true,
          blobs: {sealed.ciphertextHash: sealed.bytes},
        ),
      ],
    );
    await device.signIn();
    final drawing = device.module.blobService!.open(sealed.ciphertextHash);
    await device.servers.single.holding;

    // The assertion is that this returns while the download is still out.
    await device.auth.signOut();
    device.servers.single.release();
    await drawing;
    await pumpEventQueue();

    check(await device.rowsIn(device.database.blobs)).equals(0);
    check(device.bytes.writtenAfterClear).isEmpty();

    await device.close();
  });

  group('signing out against a server that never answers returns', () {
    test('with a pull held open', () async {
      final device = _Device(servers: [_Server(holdFirstPull: true)]);
      await device.signIn();
      final flush = device.module.syncNow();
      await device.servers.single.holding;

      // The assertion is that this returns at all.
      await device.auth.signOut();

      check(device.servers.single.closed).isTrue();
      await flush;
      await device.close();
    });

    test('with an upload held open', () async {
      final device = _Device(servers: [_Server(holdBlobs: true)]);
      await device.signIn();
      await device.aNoteWithAPicture();
      unawaited(device.module.syncNow());
      await device.servers.single.holding;

      await device.auth.signOut();

      check(device.servers.single.closed).isTrue();
      await device.close();
    });
  });

  test(
    'an edit still in the debounce buffer is counted once settled',
    () async {
      final device = _Device();
      await device.signIn();
      await device.services.notes.createNote();
      check(await device.module.pendingChangeCount()).equals(0);

      await device.auth.settleAccountDataWriters();

      check(await device.module.pendingChangeCount()).equals(1);

      await device.close();
    },
  );

  test('an edit whose debounce would fire after signing out writes nothing, '
      'and leaves no row', () async {
    const debounce = Duration(milliseconds: 20);
    final device = _Device(debounce: debounce);
    await device.signIn();
    await device.services.labels.idForName('Work');

    await device.auth.signOut();
    await Future<void>.delayed(debounce * 3);

    check(await device.rowsIn(device.database.recordSnapshots)).equals(0);
    check(await device.rowsIn(device.database.scheduledSnapshots)).equals(0);

    await device.close();
  });

  test('a picture a closed editor is still sealing is counted once settled, '
      'and not before the seal has finished', () async {
    final device = _Device();
    await device.signIn();
    final note = await device.services.notes.createNote();
    await device.services.notes.flushPending(note.id);
    await device.database.delete(device.database.recordSnapshots).go();
    final session = await device.openEditor(note.id);
    final sealing = device.bytes.holdNextWrite();
    final attaching = session.attachImage(await aPng(width: 8, height: 8));
    await sealing.arrived;
    session.dispose();

    var settled = false;
    final settling = device.auth.settleAccountDataWriters().then(
      (_) => settled = true,
    );
    await pumpEventQueue();
    check(settled).isFalse();

    sealing.release();
    await settling;
    await attaching;

    check(await device.module.pendingChangeCount()).equals(1);
    check(await device.module.pendingUploadCount()).equals(1);

    await device.close();
  });

  test('leaving the foreground between the stop and the clear writes no row '
      'and sends nothing', () async {
    final device = _Device();
    await device.signIn();
    await device.services.notes.createNote();
    int? queuedOnTheWayOut;
    device.auth.addAccountDataWriter(
      _AfterSync(() async {
        await device.module.deliverOnTheWayOut();
        queuedOnTheWayOut = await device.rowsIn(
          device.database.recordSnapshots,
        );
      }),
    );

    await device.auth.signOut();

    check(queuedOnTheWayOut).equals(0);
    check(device.servers.single.pushed).isEmpty();

    await device.close();
  });

  test('the launch\'s resumption of scheduled snapshots, reached during a '
      'sign-out, writes no row', () async {
    final device = _Device();
    await device.signIn();
    await device.services.notes.createNote();
    int? queuedWhileResuming;
    device.auth.addAccountDataWriter(
      _AfterSync(() async {
        await device.queue.resumeScheduled();
        queuedWhileResuming = await device.rowsIn(
          device.database.recordSnapshots,
        );
      }),
    );

    await device.auth.signOut();

    check(queuedWhileResuming).equals(0);

    await device.close();
  });

  test('signing out right after closing an editor that is still sealing a '
      'picture waits for it, and nothing of the note lands after the '
      'clear', () async {
    final device = _Device();
    await device.signIn();
    final note = await device.services.notes.createNote();
    final session = await device.openEditor(note.id);
    await session.editorState.apply(
      session.editorState.transaction
        ..insertNode([0], paragraphNode(text: 'with a picture')),
    );
    final sealing = device.bytes.holdNextWrite();
    final attaching = session.attachImage(await aPng(width: 8, height: 8));
    await sealing.arrived;
    session.dispose();

    var signedOut = false;
    final signingOut = device.auth.signOut().then((_) => signedOut = true);
    await pumpEventQueue();
    check(signedOut).isFalse();
    check(device.accountData.clearStarted).isFalse();

    sealing.release();
    await signingOut;
    await attaching;
    await pumpEventQueue();

    check(await device.rowsIn(device.database.notes)).equals(0);
    check(await device.rowsIn(device.database.documents)).equals(0);
    check(await device.rowsIn(device.database.noteAttachments)).equals(0);
    check(await device.rowsIn(device.database.blobs)).equals(0);
    check(device.bytes.writtenAfterClear).isEmpty();

    await device.close();
  });

  test('signing out while the launch\'s release of a held version is sealing '
      'the copy\'s picture waits for it, and no blob, bytes or copy land '
      'after the clear', () async {
    final device = _Device();
    await device.signIn();
    final (noteId, address) = await device.aNoteWithAPicture();
    await HeldNoteVersionRepository(device.database).hold(
      noteId,
      contentJson: _aVersion(
        'from the laptop',
        attachments: [_attachmentAt(address)],
      ),
      supersedes: null,
    );
    final sealing = device.bytes.holdNextWrite();
    final release = device.services.notes.releaseHeldVersions();
    await sealing.arrived;

    var signedOut = false;
    final signingOut = device.auth.signOut().then((_) => signedOut = true);
    await pumpEventQueue();
    check(signedOut).isFalse();
    check(device.accountData.clearStarted).isFalse();

    sealing.release();
    await signingOut;
    await release;
    await pumpEventQueue();

    check(await device.rowsIn(device.database.notes)).equals(0);
    check(await device.rowsIn(device.database.blobs)).equals(0);
    check(device.bytes.writtenAfterClear).isEmpty();

    await device.close();
  });

  group('after a sign-out a pull was still being answered in', () {
    test('enrolling into another account shows none of the previous '
        'account\'s notes, and its first pull starts from the '
        'beginning', () async {
      final device = _Device(
        servers: [_Server(holdFirstPull: true, pullsANote: true), _Server()],
      );
      await device.signIn();
      await device.signOutDuringAPull();

      await device.enrolIntoAnotherAccount();
      await device.module.syncNow();

      check(await device.rowsIn(device.database.notes)).equals(0);
      check(device.servers.last.pullCursors).isNotEmpty();
      check(device.servers.last.pullCursors.first).isNull();
      check(await device.accountData.accountId()).equals('account-2');

      await device.close();
    });

    test('the next sign-in syncs and takes edits as before', () async {
      final device = _Device(
        servers: [_Server(holdFirstPull: true, pullsANote: true), _Server()],
      );
      await device.signIn();
      await device.signOutDuringAPull();

      await device.enrolIntoAnotherAccount();
      final note = await device.services.notes.createNote();
      await device.module.deliverOnTheWayOut();

      check(device.servers.last.pushed).contains(note.id);

      await device.close();
    });
  });
}
