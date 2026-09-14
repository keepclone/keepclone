/// Drives the real client sync stack against a real backend.
///
/// Everything in `test/` stubs the network out, so this is the only check
/// that the client and server actually agree on the wire format -- the thing
/// most likely to break silently when either side changes.
///
/// **Run it on purpose, and run it when the wire changes:**
///
/// ```shell
/// cd backend  && docker compose up --build -d
/// cd frontend && fvm flutter test test_live/
/// ```
///
/// `--dart-define=KEEPCLONE_SERVER_URL=<url>` points it somewhere other than
/// [_defaultServerUrl] -- at a stack of your own, which is what to bring up
/// when the shared one is not built from this branch (`backend/README.md`).
///
/// **Two runs, one per kind of stack.** Without
/// `--dart-define=KEEPCLONE_STORAGE_LIMIT_BYTES=<n>` the stack must bound no
/// account, and everything but a full account is checked. With it, the stack
/// must have been started with `KEEPCLONE_ACCOUNT_STORAGE_DEFAULT_BYTES=<n>`,
/// and only what a full account does is checked: every other case here would
/// meet the ceiling first. Each run's first case asserts the stack it was
/// given, so a run pointed at the wrong kind fails rather than checking the
/// other kind's cases against nothing (`doc/toolbox.md`).
///
/// **This directory is not `test/`, and that is the whole mechanism.**
/// `flutter test` with no path scans `test/` and only `test/`, so nothing
/// here can join the default suite by being named the ordinary way. Two
/// things follow, and both are the point:
///
/// * `fvm flutter test` answers the same on every machine, whatever
///   containers happen to be running on it.
/// * Every state that is not "the wire agrees" is red here. A missing stack
///   fails in [setUpAll]; a stack older than this branch fails in the case
///   that needs it. Nothing skips, because a skip and a pass are told apart
///   by nobody.
///
/// There is deliberately no `flutter_test_config.dart` beside this file.
/// The suite-wide one initialises the widget binding, whose `HttpOverrides`
/// answers 400 to every request; out here the tool's search for a config
/// walks up and stops at `pubspec.yaml` without finding one, so real HTTP
/// works because of where this file lives rather than because something
/// switched the shield off (`frontend/doc/architecture/testing.md`).
library;

import 'dart:convert';
import 'dart:math';

import 'package:checks/checks.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:keepclone/auth/data/keyring_store.dart';
import 'package:keepclone/auth/data/session_store.dart';
import 'package:keepclone/auth/domain/keyring.dart';
import 'package:keepclone/auth/domain/keyring_vault.dart';
import 'package:keepclone/core/crypto/crypto_suite.dart';
import 'package:keepclone/database/app_database.dart';
import 'package:keepclone/core/network/api_client.dart';
import 'package:keepclone/core/network/api_version.dart';
import 'package:keepclone/sync/data/account_storage_api_client.dart';
import 'package:keepclone/sync/data/attachment_api_client.dart';
import 'package:keepclone/sync/data/sync_api_client.dart';
import 'package:keepclone/notes/domain/label_service.dart';
import 'package:keepclone/notes/domain/note_copy_cause.dart';
import 'package:keepclone/notes/domain/note_attachment.dart';
import 'package:keepclone/notes/domain/note_service.dart';
import 'package:keepclone/settings/domain/settings_service.dart';
import 'package:keepclone/sync/data/snapshot_queue.dart';
import 'package:keepclone/core/app_version.dart';
import 'package:keepclone/sync/data/quarantine_repository.dart';
import 'package:keepclone/sync/data/sync_repository.dart';
import 'package:keepclone/auth/data/database_local_account_data.dart';
import 'package:keepclone/auth/domain/auth_service.dart';
import 'package:keepclone/sync/domain/account_storage.dart';
import 'package:keepclone/sync/domain/account_storage_transport.dart';
import 'package:keepclone/sync/domain/blob_envelope.dart';
import 'package:keepclone/sync/domain/blob_transport.dart';
import 'package:keepclone/sync/domain/http_sync_transport.dart';
import 'package:keepclone/sync/domain/outbox_hold.dart';
import 'package:keepclone/sync/domain/record_ids.dart';
import 'package:keepclone/sync/domain/sync_codec.dart';
import 'package:keepclone/sync/domain/sync_engine.dart';
import 'package:keepclone/sync/domain/sync_transport.dart';

import '../test/support/test_services.dart';

const _defaultServerUrl = String.fromEnvironment(
  'KEEPCLONE_SERVER_URL',
  defaultValue: 'http://localhost:8080',
);

/// The storage limit the stack under test bounds every account at, or null
/// when this run was told the stack bounds none.
const int? _storageLimitBytes =
    bool.hasEnvironment('KEEPCLONE_STORAGE_LIMIT_BYTES')
    ? int.fromEnvironment('KEEPCLONE_STORAGE_LIMIT_BYTES')
    : null;

class _InMemorySessionStore implements SessionStore {
  Session? _session;

  @override
  Future<Session?> read() async => _session;

  @override
  Future<void> write(Session session) async => _session = session;

  @override
  Future<void> clear() async => _session = null;
}

class _InMemoryKeyringStore implements KeyringStore {
  Keyring? _keyring;

  @override
  Future<Keyring?> read() async => _keyring;

  @override
  Future<void> write(Keyring keyring) async => _keyring = keyring;

  @override
  Future<void> clear() async => _keyring = null;
}

/// The real transport, with a hook that lets another device land a version
/// in the gap between this one's pull and its push.
///
/// One network round trip is all the race needs, and nothing about it is
/// exotic -- but it happens only sometimes, and a check that fires only
/// sometimes is not one. Staging it here makes it fire every run, while
/// leaving both requests real ones against the real server.
class _RacedTransport implements SyncTransport {
  _RacedTransport(this.inner);

  final SyncTransport inner;

  /// Runs once, immediately before the next push leaves.
  Future<void> Function()? racesNextPush;

  @override
  Future<PushAck> push(
    List<QueuedSnapshot> snapshots, {
    required Map<String, int> expectedSeqByRecordId,
  }) async {
    final race = racesNextPush;
    racesNextPush = null;
    await race?.call();
    return inner.push(snapshots, expectedSeqByRecordId: expectedSeqByRecordId);
  }

  @override
  Future<PullResult> pull(SyncCursor cursor) => inner.pull(cursor);

  @override
  Future<RemoteContent> reopen(String envelope, {required String recordId}) =>
      inner.reopen(envelope, recordId: recordId);

  @override
  Future<List<RemoteSnapshot>> fetchRecords(List<String> recordIds) =>
      inner.fetchRecords(recordIds);

  @override
  Future<void> purgeRecord(String recordId) => inner.purgeRecord(recordId);

  @override
  Future<void> purgeSnapshots(List<int> seqs) => inner.purgeSnapshots(seqs);
}

/// One simulated device: its own database, repositories, and sync engine.
///
/// Running two of these logs a drift warning about `AppDatabase` being
/// constructed twice. It is expected here: each device has its own in-memory
/// executor, so there is no shared database to race on -- which is exactly
/// what makes this a believable stand-in for two phones.
class _Device {
  _Device(this.deviceId, {this.trashWindow = const Duration(days: 7)})
    : database = AppDatabase(NativeDatabase.memory()),
      _sessionStore = _InMemorySessionStore();

  final String deviceId;
  final AppDatabase database;
  final _InMemorySessionStore _sessionStore;

  /// How long this device keeps a trashed note before asking the account to
  /// drop it. Zero is a device that purges as soon as the trashed snapshot
  /// has been through sync, which is the only way to test a purge without
  /// waiting a week.
  final Duration trashWindow;

  late final SnapshotQueue snapshots = SnapshotQueue(
    database,
    debounce: const Duration(milliseconds: 10),
  );
  // Derived from this device's own keyring, so the two devices agree on the
  // settings record id only because they share an account's keys -- which is
  // the property worth checking against a real server.
  late final TestServices services = TestServices(
    database,
    snapshots,
    recordIds: () => RecordIds.forAccount(auth.keyring!),
    trashWindow: trashWindow,
  );
  late final SettingsService settings = services.settings;
  late final NoteService notes = services.notes;
  late final LabelService labels = services.labels;
  late final SyncRepository sync = SyncRepository(database);

  late final AuthService auth = AuthService(
    sessionStore: _sessionStore,
    keyringStore: _InMemoryKeyringStore(),
    keyringVault: KeyringVault(Aead1CryptoSuite()),
    localAccountData: DatabaseLocalAccountData(database),
    deviceId: deviceId,
  );

  ApiClient? _apiClient;
  SyncEngine? _engine;
  _RacedTransport? _transport;
  BlobTransport? _blobs;
  AccountStorage? _storage;

  /// This device's blob store over the real wire.
  ///
  /// Everything above it is faked in `test/sync/`; what only a real server
  /// can answer is how a deleted address and one never stored differ on the
  /// wire, so this is the port itself against one.
  BlobTransport get blobs => _blobs!;

  /// Whether this device's account is full, as its engine asks, over the
  /// real `GET /account/storage`.
  AccountStorage get storage => _storage!;

  /// Lets another device land a version between this device's pull and its
  /// push, which is the one gap its own gate cannot see into.
  set racesNextPush(Future<void> Function() race) =>
      _transport!.racesNextPush = race;

  /// Creates a fresh account and enrols this device, returning its API key so
  /// a second device can join the same account.
  Future<String> createAccount(Uri serverUrl) async {
    final apiKey = await auth.createAccount(serverUrl);
    _startSyncing(serverUrl);
    return apiKey;
  }

  Future<void> enrol({
    required Uri serverUrl,
    required String apiKey,
    required String recoveryCode,
  }) async {
    await auth.enrol(
      serverUrl: serverUrl,
      apiKey: apiKey,
      secret: recoveryCode,
    );
    _startSyncing(serverUrl);
  }

  void _startSyncing(Uri serverUrl) {
    // A device can enrol twice in one test, and the previous stack's client
    // is nobody else's to close.
    _apiClient?.close();
    // Both callers enrol first, so the token exists by now -- which is the
    // same order `SyncModule` assembles in.
    _apiClient = ApiClient.authenticated(
      baseUrl: serverUrl,
      token: auth.token!,
    );
    _blobs = HttpBlobTransport(apiClient: AttachmentApiClient(_apiClient!));
    _storage = AccountStorage(
      transport: HttpAccountStorageTransport(
        apiClient: AccountStorageApiClient(_apiClient!),
      ),
    );
    _transport = _RacedTransport(
      HttpSyncTransport(
        apiClient: SyncApiClient(_apiClient!),
        // The codec the app ships, so what crosses the wire here is real
        // ciphertext and the server is being handed exactly what it will get
        // in production.
        codec: Aead1SyncCodec(
          suite: Aead1CryptoSuite(),
          keyring: auth.keyring!,
        ),
      ),
    );
    _engine = SyncEngine(
      syncRepository: sync,
      quarantine: QuarantineRepository(database),
      recordGateway: services.gateway,
      beforeFirstPull: services.beforeFirstPull,
      transactor: services.transactor,
      transport: _transport!,
      appVersion: appVersion,
      // Nothing here attaches anything, and a default nobody read is
      // exactly what this callback exists to prevent.
      deliverBlobDeletes: () async => 0,
      accountStorage: _storage!,
    );
  }

  Future<void> flush() => _engine!.flush();

  Future<PullResult> pull() => _transport!.pull(const SyncCursor());

  Future<void> dispose() async {
    snapshots.dispose();
    auth.dispose();
    _apiClient?.close();
    await database.close();
  }
}

/// Whether the backend at [serverUrl] enforces a push's `expected_seq`
/// claim, asked by pushing a record twice and claiming the second time that
/// the account has no version of it.
///
/// **Server-side only, on purpose.** It speaks raw HTTP rather than going
/// through this device's transport, so a client that stopped sending the
/// claim cannot make the check that tests it quietly stand down.
///
/// What it buys is a diagnosis rather than a verdict. The case below fails
/// either way against a server that does not enforce the claim; asking
/// first is what turns "the client kept both sides and should not have"
/// into "the stack you pointed this at is older than the branch".
Future<bool> _backendEnforcesTheClaim(Uri serverUrl, String token) async {
  final recordId = _uuid();
  Future<http.Response> push(Object body) => http.post(
    serverUrl.resolve('/sync/push'),
    headers: {
      'Content-Type': 'application/json',
      'Authorization': 'Bearer $token',
      apiVersionHeader: '$apiVersion',
    },
    body: jsonEncode(body),
  );

  await push({
    'snapshots': [
      {
        'client_change_id': _uuid(),
        'record_id': recordId,
        'content_json': 'probe-one',
      },
    ],
  });
  final second = await push({
    'snapshots': [
      {
        'client_change_id': _uuid(),
        'record_id': recordId,
        'content_json': 'probe-two',
      },
    ],
    'expected_seq_by_record_id': {recordId: 0},
  });
  final rejected =
      (jsonDecode(second.body) as Map<String, Object?>)['rejected'] as List?;
  return rejected != null && rejected.isNotEmpty;
}

/// A v4 UUID, which is the only record id shape a push accepts.
String _uuid() {
  final random = Random();
  String block(int length) =>
      List.generate(length, (_) => random.nextInt(16).toRadixString(16)).join();
  return '${block(8)}-${block(4)}-4${block(3)}-'
      '${'89ab'[random.nextInt(4)]}${block(3)}-${block(12)}';
}

/// Fails the whole file when nothing is serving at [serverUrl].
///
/// The failure is the feature. A check that stands down when its
/// precondition is missing reports the same thing whether the wire agrees
/// or was never asked, and nobody can tell those apart afterwards.
Future<void> _requireBackend(Uri serverUrl) async {
  Object? reason;
  try {
    final response = await http
        .get(serverUrl.resolve('/actuator/health'))
        .timeout(const Duration(seconds: 3));
    if (response.statusCode == 200) return;
    reason = 'it answered ${response.statusCode}';
  } on Object catch (error) {
    reason = error;
  }
  throw StateError(
    'no keepclone backend at $serverUrl ($reason).\n'
    'Start one:      cd backend && docker compose up --build -d\n'
    'Or your own:    cd backend && BACKEND_PORT=8091 '
    'docker compose -p keepclone-mine up --build -d\n'
    'and point this check at it with '
    '--dart-define=KEEPCLONE_SERVER_URL=http://localhost:8091',
  );
}

/// Puts both devices on one fresh account: A creates it, B joins with A's
/// recovery kit, which is exactly how a user adds a second device.
///
/// Both halves of the kit are used, and they do different jobs: the API key
/// gets B a token from the server, and the recovery code opens the account's
/// keys, which the server never sees (`doc/encryption.md`).
Future<void> _connectBoth(Uri serverUrl, _Device a, _Device b) async {
  final apiKey = await a.createAccount(serverUrl);
  await b.enrol(
    serverUrl: serverUrl,
    apiKey: apiKey,
    recoveryCode: a.auth.keyring!.recoveryCode,
  );
}

void main() {
  final serverUrl = Uri.parse(_defaultServerUrl);
  late _Device deviceA;
  late _Device deviceB;

  setUpAll(() => _requireBackend(serverUrl));

  setUp(() {
    deviceA = _Device('integration-device-a');
    deviceB = _Device('integration-device-b');
  });

  tearDown(() async {
    await deviceA.dispose();
    await deviceB.dispose();
  });

  test('the stack bounds an account exactly as this run was told', () async {
    await deviceA.createAccount(serverUrl);

    await deviceA.storage.read();

    // Parsed from the real answer: absent limit fields are an unbounded
    // account, not a limit of zero.
    check(deviceA.storage.figure)
        .isNotNull()
        .has((figure) => figure.limitBytes, 'limit_bytes')
        .equals(_storageLimitBytes);
  });

  const limit = _storageLimitBytes;
  if (limit != null) {
    _aFullAccount(serverUrl, limit, () => deviceA);
    return;
  }

  test(
    'a note edited on one device reaches another through the backend',
    () async {
      await _connectBoth(serverUrl, deviceA, deviceB);

      // Device A writes a note the way the UI does.
      final note = await deviceA.notes.createNote();
      await deviceA.notes.updateTitle(note.id, 'Groceries');
      await deviceA.notes.recordTransaction(
        noteId: note.id,
        documentJson: {
          'document': {
            'type': 'page',
            'children': [
              {
                'type': 'paragraph',
                'data': {
                  'delta': [
                    {'insert': 'oat milk'},
                  ],
                },
              },
            ],
          },
        },
      );
      await deviceA.notes.flushPending(note.id);

      await deviceA.flush();

      // Everything queued locally is now acknowledged.
      check(await deviceA.sync.pendingChangeCount()).equals(0);

      // Device B applies it through its own engine, end to end.
      await deviceB.flush();

      final landed = await deviceB.notes.getNote(note.id);
      check(
        landed,
      ).isNotNull().has((n) => n.title, 'title').equals('Groceries');
      check(
        await deviceB.notes.loadDocumentJson(note.id),
      ).isNotNull().contains('oat milk');

      // The server hands a device its own writes back -- it records no device
      // to filter on -- so device A's protection is its cursor, not the
      // server's. A second flush must not resurrect or duplicate anything.
      final ownView = await deviceA.pull();
      check(ownView.snapshots.where((s) => s.recordId == note.id)).isNotEmpty();
      await deviceA.flush();
      check(await deviceA.sync.pendingChangeCount()).equals(0);
    },
  );

  test('a note trashed on one device disappears on the other', () async {
    await _connectBoth(serverUrl, deviceA, deviceB);

    final note = await deviceA.notes.createNote();
    await deviceA.notes.updateTitle(note.id, 'Temporary');
    await deviceA.snapshots.flush(note.id);
    await deviceA.flush();
    await deviceB.flush();
    check(await deviceB.notes.getNote(note.id)).isNotNull();

    // Trashing is an ordinary snapshot: deletion converges through sync,
    // not through the server-side purge.
    await deviceA.notes.trash(note.id);
    await deviceA.snapshots.flush(note.id);
    await deviceA.flush();
    await deviceB.flush();

    // Assert about this note specifically: these devices share one account
    // across the whole file, so earlier tests' notes are legitimately here.
    check(
      (await deviceB.notes.watchNotes(archived: false).first).map(
        (i) => i.note.id,
      ),
    ).not((it) => it.contains(note.id));
    check(
      (await deviceB.notes.watchTrash().first).map((i) => i.note.id),
    ).contains(note.id);
  });

  test('a trashed note is purged once its window has run out', () async {
    // The whole deletion path in one test, which is what `F007` wiring the
    // editor's delete made reachable: the trashed snapshot, the retention
    // window, `DELETE /sync/records/{id}`, and the tombstone that tells the
    // sibling (`doc/adr/0013-deletion-via-tombstone-and-purge.md`).
    //
    // The deleting device keeps nothing in its trash, so the purge is due as
    // soon as the note is trashed. Negative rather than zero because
    // `trashed_at` is stored to the second.
    final deviceD = _Device(
      'integration-device-d',
      trashWindow: const Duration(seconds: -2),
    );
    addTearDown(deviceD.dispose);

    final apiKey = await deviceD.createAccount(serverUrl);
    await deviceB.enrol(
      serverUrl: serverUrl,
      apiKey: apiKey,
      recoveryCode: deviceD.auth.keyring!.recoveryCode,
    );

    final note = await deviceD.notes.createNote();
    await deviceD.notes.updateTitle(note.id, 'Shopping list');
    await deviceD.snapshots.flush(note.id);
    await deviceD.flush();
    await deviceB.flush();
    check(await deviceB.notes.getNote(note.id)).isNotNull();

    // What the editor's delete does, and nothing more.
    await deviceD.notes.trash(note.id);
    await deviceD.snapshots.flush(note.id);

    // The trashed snapshot goes out, and the purge follows it in the same
    // pass: the window has already elapsed by the time the push is done.
    await deviceD.flush();
    check(await deviceD.notes.getNote(note.id)).isNull();

    // The account no longer offers the record, only the tombstone naming it.
    final log = await deviceD.pull();
    final left = log.snapshots.where((s) => s.recordId == note.id);
    check(left).every((s) => s.has((it) => it.deleted, 'deleted').isTrue());

    // And the sibling drops it: trashed on the way through, then purged.
    await deviceB.flush();
    check(await deviceB.notes.getNote(note.id)).isNull();
    check(
      (await deviceB.notes.watchTrash().first).map((i) => i.note.id),
    ).not((it) => it.contains(note.id));
  });

  test('a note deleted forever is dropped by the other device', () async {
    // The same path the test above walks, reached by the other trigger a
    // purge now has: the trash screen's "delete forever" rather than the
    // window elapsing (`doc/adr/0013-deletion-via-tombstone-and-purge.md`).
    // Both devices keep the shipped seven-day window, so nothing here is
    // due -- what makes the note purgeable is that the user asked.
    await _connectBoth(serverUrl, deviceA, deviceB);

    final note = await deviceA.notes.createNote();
    await deviceA.notes.updateTitle(note.id, 'Shopping list');
    await deviceA.snapshots.flush(note.id);
    await deviceA.flush();
    await deviceB.flush();
    check(await deviceB.notes.getNote(note.id)).isNotNull();

    await deviceA.notes.trash(note.id);
    await deviceA.snapshots.flush(note.id);
    await deviceA.flush();

    // What the trash screen does, and nothing more.
    await deviceA.notes.deleteForever(note.id);
    check(await deviceA.notes.trashedPastWindow()).contains(note.id);

    await deviceA.flush();
    check(await deviceA.notes.getNote(note.id)).isNull();

    // The account no longer offers the record, only the tombstone naming it.
    final log = await deviceA.pull();
    final left = log.snapshots.where((s) => s.recordId == note.id);
    check(left).every((s) => s.has((it) => it.deleted, 'deleted').isTrue());

    // And the sibling drops it, whose own window has not run out at all.
    await deviceB.flush();
    check(await deviceB.notes.getNote(note.id)).isNull();
    check(
      (await deviceB.notes.watchTrash().first).map((i) => i.note.id),
    ).not((it) => it.contains(note.id));
  });

  test('a label created on one device reaches another with no note', () async {
    await _connectBoth(serverUrl, deviceA, deviceB);

    // The assertion this whole record model exists for: a label with no
    // notes had nowhere to live on the wire before, so it stayed on the
    // device that made it.
    final labelId = await deviceA.labels.create('holidays');
    await deviceA.snapshots.flushAll();
    await deviceA.flush();

    await deviceB.flush();

    final index = await deviceB.labels.index();
    check(index.nameOf(labelId!)).equals('holidays');
    // And it got there without any note carrying it.
    check(
      (await deviceB.notes.watchNotes(archived: false).first).expand(
        (item) => item.note.labelIds,
      ),
    ).not((it) => it.contains(labelId));
  });

  test('a label renamed on one device is renamed on the other', () async {
    await _connectBoth(serverUrl, deviceA, deviceB);

    final labelId = (await deviceA.labels.create('erands'))!;
    final note = await deviceA.notes.createNote();
    await deviceA.notes.addLabel(noteId: note.id, labelId: labelId);
    await deviceA.snapshots.flushAll();
    await deviceA.flush();
    await deviceB.flush();

    await deviceA.labels.rename(id: labelId, name: 'errands');
    await deviceA.snapshots.flushAll();
    await deviceA.flush();
    await deviceB.flush();

    // The note was never rewritten -- it still holds the id it was given --
    // and it reads as renamed anyway.
    final landed = await deviceB.notes.getNote(note.id);
    check(
      landed,
    ).isNotNull().has((n) => n.labelIds, 'labelIds').deepEquals([labelId]);
    check((await deviceB.labels.index()).nameOf(labelId)).equals('errands');
  });

  test('the labels record settles at one version on the server', () async {
    await deviceA.createAccount(serverUrl);

    final labelsRecordId = await deviceA.settings.labelsRecordId();
    for (final name in ['one', 'two', 'three']) {
      await deviceA.labels.create(name);
      await deviceA.snapshots.flushAll();
      await deviceA.flush();
    }

    // Labels have no history requirement, so each push takes its
    // predecessor with it.
    final all = await deviceA.pull();
    check(
      all.snapshots.where((s) => s.recordId == labelsRecordId),
    ).length.equals(1);
  });

  test('a device the server signed out re-reads the log on return', () async {
    final apiKey = await deviceA.createAccount(serverUrl);
    final recoveryCode = deviceA.auth.keyring!.recoveryCode;
    await deviceB.enrol(
      serverUrl: serverUrl,
      apiKey: apiKey,
      recoveryCode: recoveryCode,
    );

    final note = await deviceA.notes.createNote();
    await deviceA.notes.updateTitle(note.id, 'Survives a sign-out');
    await deviceA.snapshots.flush(note.id);
    await deviceA.flush();

    await deviceB.snapshots.flushAll();
    await deviceB.flush();
    check(await deviceB.sync.pendingChangeCount()).equals(0);
    check((await deviceB.sync.loadCursor()).position).isGreaterThan(0);

    // What revocation and the inactivity sign-out both leave behind: no
    // session, every note and key still here.
    await deviceB.auth.signOutAfterRevocation();
    await deviceB.enrol(
      serverUrl: serverUrl,
      apiKey: apiKey,
      recoveryCode: recoveryCode,
    );

    // While it was gone the server stopped counting its cursor, so tombstones
    // it never pulled may already be collected. Starting over is the only
    // reading of the log that cannot miss one.
    check((await deviceB.sync.loadCursor()).position).equals(0);

    // And the re-read is harmless: the whole log applies again, idempotently.
    await deviceB.flush();
    check((await deviceB.sync.loadCursor()).position).isGreaterThan(0);
    check(
      await deviceB.notes.getNote(note.id),
    ).isNotNull().has((n) => n.title, 'title').equals('Survives a sign-out');
  });

  test('a returning device with undelivered work re-reads too', () async {
    final apiKey = await deviceA.createAccount(serverUrl);
    final recoveryCode = deviceA.auth.keyring!.recoveryCode;
    await deviceB.enrol(
      serverUrl: serverUrl,
      apiKey: apiKey,
      recoveryCode: recoveryCode,
    );
    // Something in the log, so the position under test is a real one.
    await deviceA.notes.createNote();
    await deviceA.snapshots.flushAll();
    await deviceA.flush();

    await deviceB.snapshots.flushAll();
    await deviceB.flush();
    check((await deviceB.sync.loadCursor()).position).isGreaterThan(0);

    // An edit that never reached the account. It used to keep this device at
    // its position, because re-reading the log would rewrite the tables the
    // snapshot was assembled from; the re-read now leaves versions this
    // device has already applied alone, so the position goes with everyone
    // else's.
    final note = await deviceB.notes.createNote();
    await deviceB.notes.updateTitle(note.id, 'Never pushed');
    await deviceB.snapshots.flush(note.id);
    check(await deviceB.sync.pendingChangeCount()).isGreaterThan(0);

    await deviceB.auth.signOutAfterRevocation();
    await deviceB.enrol(
      serverUrl: serverUrl,
      apiKey: apiKey,
      recoveryCode: recoveryCode,
    );

    check((await deviceB.sync.loadCursor()).position).equals(0);
    check(await deviceB.sync.rejoinNeedsReconciling()).isTrue();

    await deviceB.flush();

    // A note this device made and the account never had is pushed as it
    // stands, not re-created: nothing deleted it, because nothing had it.
    check(
      await deviceB.notes.getNote(note.id),
    ).isNotNull().has((n) => n.title, 'title').equals('Never pushed');
    check(await deviceB.sync.rejoinNeedsReconciling()).isFalse();
    await deviceA.flush();
    check(
      await deviceA.notes.getNote(note.id),
    ).isNotNull().has((n) => n.title, 'title').equals('Never pushed');
  });

  test('an edit for a note the account deleted comes back new', () async {
    // The device that deletes keeps nothing in its trash, so the purge is due
    // as soon as the note is trashed rather than in a week. Negative rather
    // than zero: `trashed_at` is stored to the second, so a note trashed in
    // the same second as the check is not yet strictly older than a window of
    // none.
    final deviceC = _Device(
      'integration-device-c',
      trashWindow: const Duration(seconds: -2),
    );
    addTearDown(deviceC.dispose);

    final apiKey = await deviceC.createAccount(serverUrl);
    final recoveryCode = deviceC.auth.keyring!.recoveryCode;
    await deviceB.enrol(
      serverUrl: serverUrl,
      apiKey: apiKey,
      recoveryCode: recoveryCode,
    );

    final note = await deviceC.notes.createNote();
    await deviceC.notes.updateTitle(note.id, 'Weekend plans');
    await deviceC.snapshots.flush(note.id);
    await deviceC.flush();
    await deviceB.flush();
    check(await deviceB.notes.getNote(note.id)).isNotNull();

    // B edits it offline and never gets to deliver that edit.
    await deviceB.notes.updateTitle(note.id, 'Weekend plans, edited offline');
    await deviceB.snapshots.flush(note.id);
    check(await deviceB.sync.pendingChangeCount()).isGreaterThan(0);

    // C deletes it for good, which drops every row of the note and leaves a
    // tombstone.
    await deviceC.notes.trash(note.id);
    await deviceC.snapshots.flush(note.id);
    await deviceC.flush();
    check(await deviceC.notes.getNote(note.id)).isNull();

    // The server signs B out for inactivity, and B comes back.
    await deviceB.auth.signOutAfterRevocation();
    await deviceB.enrol(
      serverUrl: serverUrl,
      apiKey: apiKey,
      recoveryCode: recoveryCode,
    );
    await deviceB.flush();

    // B's text is a note of its own, under the title B wrote and marked as
    // a copy on the record rather than in that title.
    final visible = await deviceB.notes.watchNotes(archived: false).first;
    final restored = visible.where(
      (i) => i.note.copyCause == NoteCopyCause.deletedElsewhere,
    );
    check(restored).length.equals(1);
    check(restored.single.note.title).equals('Weekend plans, edited offline');
    // ...the note the account deleted stays deleted here...
    check(await deviceB.notes.getNote(note.id)).isNull();
    // ...and the account never sees that id again, while the copy reaches
    // the device that deleted it.
    await deviceB.snapshots.flushAll();
    await deviceB.flush();
    await deviceC.flush();
    check(await deviceC.notes.getNote(note.id)).isNull();
    check(
      (await deviceC.notes.watchNotes(archived: false).first).map(
        (i) => i.note.id,
      ),
    ).contains(restored.single.note.id);
  });

  test('a note raced between two devices keeps both sides', () async {
    await _connectBoth(serverUrl, deviceA, deviceB);
    if (!await _backendEnforcesTheClaim(serverUrl, deviceA.auth.token!)) {
      throw StateError(
        'the backend at $serverUrl predates the push claim, so this case '
        'cannot be checked against it.\n'
        'Give it a stack built from this branch: cd backend && '
        'BACKEND_PORT=8091 docker compose -p keepclone-mine up --build -d',
      );
    }

    final note = await deviceA.notes.createNote();
    await deviceA.notes.updateTitle(note.id, 'Groceries');
    await deviceA.snapshots.flush(note.id);
    await deviceA.flush();
    await deviceB.flush();
    check(await deviceB.notes.getNote(note.id)).isNotNull();

    // Everything A can check says its edit is linear: it has pulled, its
    // parent is the head, and its gate releases the row. B writes in the gap
    // between that read and A's request arriving.
    await deviceA.notes.updateTitle(note.id, 'Groceries, from the phone');
    await deviceA.snapshots.flush(note.id);
    deviceA.racesNextPush = () async {
      await deviceB.notes.updateTitle(note.id, 'Groceries, from the laptop');
      await deviceB.snapshots.flush(note.id);
      await deviceB.flush();
    };

    await deviceA.flush();

    // The server refused the record, so A holds the change as a conflict
    // rather than having overwritten a version it never saw.
    final held = (await deviceA.sync.heldRowDetails()).where(
      (detail) => detail.recordId == note.id,
    );
    check(held).length.equals(1);
    check(held.single.hold).equals(OutboxHold.conflict);
    check(held.single.errorType).equals(recordVersionMoved);

    // The next pass pulls the version that won, finds the fork against it,
    // and keeps both sides.
    await deviceA.flush();
    await deviceA.snapshots.flushAll();
    await deviceA.flush();
    await deviceB.flush();

    check(await deviceA.notes.getNote(note.id))
        .isNotNull()
        .has((n) => n.title, 'title')
        .equals('Groceries, from the laptop');
    final copies = (await deviceA.notes.watchNotes(archived: false).first)
        .where((i) => i.note.copyCause == NoteCopyCause.editedInTwoPlaces);
    check(copies).length.equals(1);
    check(copies.single.note.title).equals('Groceries, from the phone');
    // ...and the copy reaches B, so neither side was lost anywhere.
    check(
      (await deviceB.notes.watchNotes(archived: false).first).map(
        (item) => item.note.id,
      ),
    ).contains(copies.single.note.id);
  });

  test('a deleted blob is told as deleted, and refuses its bytes', () async {
    await deviceA.createAccount(serverUrl);
    final bytes = List<int>.generate(2048, (i) => (i * 31) % 256);
    final address = sha256Hex(bytes);
    await deviceA.blobs.upload(address, bytes);

    await deviceA.blobs.delete(address);

    // "Deleted", not "not yet": the answer that tells a device to stop
    // asking rather than to wait for the bytes.
    check(await deviceA.blobs.download(address)).isA<BlobDeletedOnAccount>();
    await check(deviceA.blobs.upload(address, bytes)).throws<ApiException>(
      (it) => it.has((failure) => failure.error, 'error').equals(blobDeleted),
    );
    // A second delete answers as the first did.
    await deviceA.blobs.delete(address);
  });

  test('an address not yet stored is told apart from a deleted one', () async {
    await deviceA.createAccount(serverUrl);
    final address = sha256Hex(const [1, 2, 3]);

    check(await deviceA.blobs.download(address)).isA<BlobNotYetOnAccount>();
  });

  test('a note goes out before its picture, and the picture follows on its '
      'own', () async {
    await _connectBoth(serverUrl, deviceA, deviceB);
    final bytes = List<int>.generate(2048, (i) => (i * 17) % 256);
    final address = sha256Hex(bytes);
    final note = await deviceA.notes.createNote();
    await deviceA.notes.attach(
      note.id,
      NoteAttachment(
        ciphertextHash: address,
        mime: 'image/png',
        width: 40,
        height: 30,
      ),
    );
    await deviceA.snapshots.flush(note.id);

    // Nothing uploaded: the flush carries the note and no bytes.
    await deviceA.flush();
    check(await deviceA.sync.pendingChangeCount()).equals(0);

    await deviceB.flush();
    check(
      (await deviceB.notes.snapshot(
        note.id,
      ))?.attachments.map((attachment) => attachment.ciphertextHash),
    ).isNotNull().deepEquals([address]);
    // "Not yet", which a device asks again about, and not "deleted".
    check(await deviceB.blobs.download(address)).isA<BlobNotYetOnAccount>();

    await deviceA.blobs.upload(address, bytes);

    check(await deviceB.blobs.download(address))
        .isA<BlobArrived>()
        .has((arrived) => arrived.bytes, 'bytes')
        .deepEquals(bytes);
  });

  test('a second push of the same queue is harmless', () async {
    await deviceA.createAccount(serverUrl);
    final note = await deviceA.notes.createNote();
    await deviceA.notes.togglePinned(note.id);

    await deviceA.flush();
    await deviceA.flush();

    check(await deviceA.sync.pendingChangeCount()).equals(0);
  });
}

/// What a full account does over the real wire, against a stack that bounds
/// every account at [limit] bytes.
///
/// The account is filled to within a few bytes of its limit with a note
/// that can be purged and a blob whose size is exact, so what does not fit
/// next is known rather than guessed from the size of a ciphertext.
void _aFullAccount(Uri serverUrl, int limit, _Device Function() device) {
  test('a push the account has no room for waits queued, an upload is '
      'refused, and a purge lets what waited out', () async {
    final deviceA = device();
    await deviceA.createAccount(serverUrl);
    await deviceA.flush();

    // Room enough for the filler, and a note bigger than the one that waits.
    final filler = await deviceA.notes.createNote();
    await deviceA.notes.updateTitle(filler.id, 'filler ${'x' * 400}');
    await deviceA.snapshots.flush(filler.id);
    await deviceA.flush();
    check(await deviceA.sync.pendingChangeCount()).equals(0);
    await deviceA.storage.read();
    final used = deviceA.storage.figure!.totalBytes;
    check(
      used,
      because:
          'the limit leaves no room for the filler; raise it in both '
          'the compose variable and the dart-define',
    ).isLessThan(limit - _slackBytes);

    final fill = List<int>.generate(limit - used - _slackBytes, (i) => i % 251);
    await deviceA.blobs.upload(sha256Hex(fill), fill);

    final waiting = await deviceA.notes.createNote();
    await deviceA.notes.updateTitle(waiting.id, 'waits for room');
    await deviceA.snapshots.flush(waiting.id);
    await deviceA.flush();

    check(deviceA.storage.isFull).isTrue();
    check(await deviceA.sync.heldRowDetails()).isEmpty();
    check(
      (await deviceA.sync.outboxRows()).map((row) => row.recordId),
    ).deepEquals([waiting.id]);

    final more = List<int>.generate(64, (i) => 255 - i);
    await check(
      deviceA.blobs.upload(sha256Hex(more), more),
    ).throws<ApiException>(
      (it) => it
        ..has((failure) => failure.statusCode, 'status').equals(507)
        ..has((failure) => failure.error, 'error').equals(accountFull),
    );

    // What the trash screen does; the purge frees what the filler held.
    await deviceA.notes.trash(filler.id);
    await deviceA.notes.deleteForever(filler.id);
    await deviceA.flush();
    check(deviceA.storage.isFull).isFalse();

    await deviceA.flush();
    check(await deviceA.sync.outboxRows()).isEmpty();
    final log = await deviceA.pull();
    check(
      log.snapshots.where((snapshot) => snapshot.recordId == waiting.id),
    ).isNotEmpty();
  });
}

/// How much room the fill leaves: less than any note's snapshot takes.
const _slackBytes = 16;
