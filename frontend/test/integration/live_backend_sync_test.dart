/// Drives the real client sync stack against a real backend.
///
/// Everything else in `test/` stubs the network out, so this is the only
/// check that the client and server actually agree on the wire format -- the
/// thing most likely to break silently when either side changes.
///
/// Requires a backend on [_defaultServerUrl]:
///
/// ```shell
/// cd backend && docker compose up --build -d
/// cd frontend && fvm flutter test test/integration/live_backend_sync_test.dart \
///     --dart-define=KEEPCLONE_SERVER_URL=http://localhost:8080
/// ```
///
/// Skips itself when no backend is reachable, so `fvm flutter test` stays
/// green on a machine that has not started one.
library;

import 'package:checks/checks.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:keepclone/auth/data/keyring_store.dart';
import 'package:keepclone/auth/data/session_store.dart';
import 'package:keepclone/auth/data/device_name_repository.dart';
import 'package:keepclone/auth/domain/keyring.dart';
import 'package:keepclone/auth/domain/keyring_vault.dart';
import 'package:keepclone/core/crypto/crypto_suite.dart';
import 'package:keepclone/database/app_database.dart';
import 'package:keepclone/core/network/api_client.dart';
import 'package:keepclone/sync/data/sync_api_client.dart';
import 'package:keepclone/notes/data/document_repository.dart';
import 'package:keepclone/notes/data/label_repository.dart';
import 'package:keepclone/notes/data/note_repository.dart';
import 'package:keepclone/settings/data/settings_repository.dart';
import 'package:keepclone/sync/data/snapshot_queue.dart';
import 'package:keepclone/sync/data/sync_repository.dart';
import 'package:keepclone/auth/data/database_local_account_data.dart';
import 'package:keepclone/auth/domain/auth_service.dart';
import 'package:keepclone/sync/domain/http_sync_transport.dart';
import 'package:keepclone/sync/domain/record_ids.dart';
import 'package:keepclone/sync/domain/sync_codec.dart';
import 'package:keepclone/sync/domain/sync_engine.dart';
import 'package:keepclone/sync/domain/sync_transport.dart';

const _defaultServerUrl = String.fromEnvironment(
  'KEEPCLONE_SERVER_URL',
  defaultValue: 'http://localhost:8080',
);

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

/// One simulated device: its own database, repositories, and sync engine.
///
/// Running two of these logs a drift warning about `AppDatabase` being
/// constructed twice. It is expected here: each device has its own in-memory
/// executor, so there is no shared database to race on -- which is exactly
/// what makes this a believable stand-in for two phones.
class _Device {
  _Device(this.deviceId)
    : database = AppDatabase(NativeDatabase.memory()),
      _sessionStore = _InMemorySessionStore();

  final String deviceId;
  final AppDatabase database;
  final _InMemorySessionStore _sessionStore;

  late final SnapshotQueue snapshots = SnapshotQueue(
    database,
    debounce: const Duration(milliseconds: 10),
  );
  // Derived from this device's own keyring, so the two devices agree on the
  // settings record id only because they share an account's keys -- which is
  // the property worth checking against a real server.
  late final SettingsRepository settings = SettingsRepository(
    database,
    snapshots,
    recordIds: () => RecordIds.forAccount(auth.keyring!),
  );
  late final NoteRepository notes = NoteRepository(database, snapshots);
  late final LabelRepository labels = LabelRepository(
    database,
    snapshots,
    settings,
  );
  late final DocumentRepository documents = DocumentRepository(
    database,
    snapshots,
  );
  late final SyncRepository sync = SyncRepository(
    database,
    deviceId: deviceId,
    noteRepository: notes,
    labelRepository: labels,
    settingsRepository: settings,
    deviceNameRepository: DeviceNameRepository(database, snapshots, settings),
  );

  late final AuthService auth = AuthService(
    sessionStore: _sessionStore,
    keyringStore: _InMemoryKeyringStore(),
    keyringVault: KeyringVault(Aead1CryptoSuite()),
    localAccountData: DatabaseLocalAccountData(database),
    deviceId: deviceId,
  );

  ApiClient? _apiClient;
  SyncEngine? _engine;
  HttpSyncTransport? _transport;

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
    _transport = HttpSyncTransport(
      apiClient: SyncApiClient(_apiClient!),
      // The codec the app ships, so what crosses the wire here is real
      // ciphertext and the server is being handed exactly what it will get in
      // production.
      codec: Aead1SyncCodec(suite: Aead1CryptoSuite(), keyring: auth.keyring!),
    );
    _engine = SyncEngine(
      syncRepository: sync,
      settingsRepository: settings,
      transport: _transport!,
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

Future<bool> _backendIsUp(Uri serverUrl) async {
  try {
    final response = await http
        .get(serverUrl.resolve('/actuator/health'))
        .timeout(const Duration(seconds: 3));
    return response.statusCode == 200;
  } on Object {
    return false;
  }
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

  setUp(() {
    deviceA = _Device('integration-device-a');
    deviceB = _Device('integration-device-b');
  });

  tearDown(() async {
    await deviceA.dispose();
    await deviceB.dispose();
  });

  test(
    'a note edited on one device reaches another through the backend',
    () async {
      if (!await _backendIsUp(serverUrl)) {
        markTestSkipped('no backend at $serverUrl');
        return;
      }

      await _connectBoth(serverUrl, deviceA, deviceB);

      // Device A writes a note the way the UI does.
      final note = await deviceA.notes.createNote();
      await deviceA.notes.updateTitle(note.id, 'Groceries');
      await deviceA.documents.recordTransaction(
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
      await deviceA.documents.flushPending(note.id);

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
        await deviceB.documents.loadDocumentJson(note.id),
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
    if (!await _backendIsUp(serverUrl)) {
      markTestSkipped('no backend at $serverUrl');
      return;
    }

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
      (await deviceB.notes.watchNotes(archived: false).first).map((n) => n.id),
    ).not((it) => it.contains(note.id));
    check(
      (await deviceB.notes.watchTrash().first).map((n) => n.id),
    ).contains(note.id);
  });

  test('a label created on one device reaches another with no note', () async {
    if (!await _backendIsUp(serverUrl)) {
      markTestSkipped('no backend at $serverUrl');
      return;
    }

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
        (note) => note.labelIds,
      ),
    ).not((it) => it.contains(labelId));
  });

  test('a label renamed on one device is renamed on the other', () async {
    if (!await _backendIsUp(serverUrl)) {
      markTestSkipped('no backend at $serverUrl');
      return;
    }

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
    if (!await _backendIsUp(serverUrl)) {
      markTestSkipped('no backend at $serverUrl');
      return;
    }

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
    if (!await _backendIsUp(serverUrl)) {
      markTestSkipped('no backend at $serverUrl');
      return;
    }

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

  test('a returning device with undelivered work keeps its place', () async {
    if (!await _backendIsUp(serverUrl)) {
      markTestSkipped('no backend at $serverUrl');
      return;
    }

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
    final before = (await deviceB.sync.loadCursor()).position;
    check(before).isGreaterThan(0);

    // An edit that never reached the account. Re-reading the log would
    // rewrite the tables this snapshot was assembled from, so the position
    // stands until `F012` can reconcile the two.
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

    check((await deviceB.sync.loadCursor()).position).equals(before);
  });

  test('a second push of the same queue is harmless', () async {
    if (!await _backendIsUp(serverUrl)) {
      markTestSkipped('no backend at $serverUrl');
      return;
    }

    await deviceA.createAccount(serverUrl);
    final note = await deviceA.notes.createNote();
    await deviceA.notes.togglePinned(note.id);

    await deviceA.flush();
    await deviceA.flush();

    check(await deviceA.sync.pendingChangeCount()).equals(0);
  });
}
