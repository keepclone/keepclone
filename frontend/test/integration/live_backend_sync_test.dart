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
import 'package:keepclone/core/auth/session_store.dart';
import 'package:keepclone/data/database/app_database.dart';
import 'package:keepclone/data/network/api_client.dart';
import 'package:keepclone/data/network/sync_api_client.dart';
import 'package:keepclone/data/repositories/document_repository.dart';
import 'package:keepclone/data/repositories/note_repository.dart';
import 'package:keepclone/data/repositories/snapshot_queue.dart';
import 'package:keepclone/data/repositories/sync_repository.dart';
import 'package:keepclone/domain/auth/auth_service.dart';
import 'package:keepclone/domain/sync/http_sync_transport.dart';
import 'package:keepclone/domain/sync/sync_engine.dart';
import 'package:keepclone/domain/sync/sync_transport.dart';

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
  late final NoteRepository notes = NoteRepository(database, snapshots);
  late final DocumentRepository documents = DocumentRepository(
    database,
    snapshots,
  );
  late final SyncRepository sync = SyncRepository(database, deviceId: deviceId);

  late final AuthService auth = AuthService(
    sessionStore: _sessionStore,
    deviceId: deviceId,
    deviceName: 'Integration $deviceId',
  );

  ApiClient? _apiClient;
  SyncEngine? _engine;
  HttpSyncTransport? _transport;

  Future<void> signIn({
    required Uri serverUrl,
    required String email,
    required String password,
    bool createAccount = false,
  }) async {
    if (createAccount) {
      await auth.register(
        serverUrl: serverUrl,
        email: email,
        password: password,
      );
    } else {
      await auth.login(serverUrl: serverUrl, email: email, password: password);
    }

    _apiClient = ApiClient(baseUrl: serverUrl);
    _transport = HttpSyncTransport(
      apiClient: SyncApiClient(
        api: _apiClient!,
        tokenProvider: () async => auth.token,
      ),
    );
    _engine = SyncEngine(syncRepository: sync, transport: _transport!);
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

void main() {
  final serverUrl = Uri.parse(_defaultServerUrl);
  final email = 'integration-${DateTime.now().microsecondsSinceEpoch}'
      '@example.test';
  const password = 'correct horse battery';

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

  test('a note edited on one device reaches another through the backend', () async {
    if (!await _backendIsUp(serverUrl)) {
      markTestSkipped('no backend at $serverUrl');
      return;
    }

    await deviceA.signIn(
      serverUrl: serverUrl,
      email: email,
      password: password,
      createAccount: true,
    );
    await deviceB.signIn(
      serverUrl: serverUrl,
      email: email,
      password: password,
    );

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
    check(landed).isNotNull().has((n) => n.title, 'title').equals('Groceries');
    check(await deviceB.documents.loadDocumentJson(note.id))
        .isNotNull()
        .contains('oat milk');

    // The server hands a device its own writes back -- it records no device
    // to filter on -- so device A's protection is its cursor, not the
    // server's. A second flush must not resurrect or duplicate anything.
    final ownView = await deviceA.pull();
    check(ownView.snapshots.where((s) => s.noteId == note.id)).isNotEmpty();
    await deviceA.flush();
    check(await deviceA.sync.pendingChangeCount()).equals(0);
  });

  test('a note trashed on one device disappears on the other', () async {
    if (!await _backendIsUp(serverUrl)) {
      markTestSkipped('no backend at $serverUrl');
      return;
    }

    await deviceA.signIn(
      serverUrl: serverUrl,
      email: email,
      password: password,
    );
    await deviceB.signIn(
      serverUrl: serverUrl,
      email: email,
      password: password,
    );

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

  test('a second push of the same queue is harmless', () async {
    if (!await _backendIsUp(serverUrl)) {
      markTestSkipped('no backend at $serverUrl');
      return;
    }

    await deviceA.signIn(
      serverUrl: serverUrl,
      email: email,
      password: password,
    );
    final note = await deviceA.notes.createNote();
    await deviceA.notes.togglePinned(note.id);

    await deviceA.flush();
    await deviceA.flush();

    check(await deviceA.sync.pendingChangeCount()).equals(0);
  });
}
