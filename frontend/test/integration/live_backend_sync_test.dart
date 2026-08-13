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

import 'dart:io';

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
import 'package:keepclone/sync/data/sync_api_client.dart';
import 'package:keepclone/notes/domain/label_service.dart';
import 'package:keepclone/notes/domain/note_service.dart';
import 'package:keepclone/settings/domain/settings_service.dart';
import 'package:keepclone/sync/data/snapshot_queue.dart';
import 'package:keepclone/core/app_version.dart';
import 'package:keepclone/sync/data/quarantine_repository.dart';
import 'package:keepclone/sync/data/sync_repository.dart';
import 'package:keepclone/auth/data/database_local_account_data.dart';
import 'package:keepclone/auth/domain/auth_service.dart';
import 'package:keepclone/sync/domain/http_sync_transport.dart';
import 'package:keepclone/sync/domain/record_ids.dart';
import 'package:keepclone/sync/domain/sync_codec.dart';
import 'package:keepclone/sync/domain/sync_engine.dart';
import 'package:keepclone/sync/domain/sync_transport.dart';

import '../support/test_services.dart';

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
      quarantine: QuarantineRepository(database),
      recordGateway: services.gateway,
      beforeFirstPull: services.beforeFirstPull,
      transactor: services.transactor,
      transport: _transport!,
      appVersion: appVersion,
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
  // **This file is the one that means to reach a real server, so it takes
  // the test binding's fake HTTP client back off.**
  //
  // `test/flutter_test_config.dart` initialises the widget-test binding for
  // every file in the suite, to set the timeout that makes a deadlock legible
  // (`B011`). That binding installs an `HttpOverrides` whose client answers
  // 400 to everything — the trap `frontend/doc/architecture.md` already
  // records for widget tests, which now reaches plain VM tests too. Left in
  // place it does not fail anything: `_backendIsUp` reads the 400 as "no
  // backend" and every test here skips itself, which looks exactly like a
  // machine with nothing running. Silence is the worst outcome for the only
  // test that catches the client and server disagreeing about the wire.
  HttpOverrides.global = null;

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

  test('a trashed note is purged once its window has run out', () async {
    if (!await _backendIsUp(serverUrl)) {
      markTestSkipped('no backend at $serverUrl');
      return;
    }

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
      (await deviceB.notes.watchTrash().first).map((n) => n.id),
    ).not((it) => it.contains(note.id));
  });

  test('a note deleted forever is dropped by the other device', () async {
    if (!await _backendIsUp(serverUrl)) {
      markTestSkipped('no backend at $serverUrl');
      return;
    }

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
      (await deviceB.notes.watchTrash().first).map((n) => n.id),
    ).not((it) => it.contains(note.id));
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

  test('a returning device with undelivered work re-reads too', () async {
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
    if (!await _backendIsUp(serverUrl)) {
      markTestSkipped('no backend at $serverUrl');
      return;
    }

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

    // B's text is a note of its own...
    const restoredTitle = 'Conflicted copy: Weekend plans, edited offline';
    final visible = await deviceB.notes.watchNotes(archived: false).first;
    final restored = visible.where((n) => n.title == restoredTitle);
    check(restored).length.equals(1);
    // ...the note the account deleted stays deleted here...
    check(await deviceB.notes.getNote(note.id)).isNull();
    // ...and the account never sees that id again, while the copy reaches
    // the device that deleted it.
    await deviceB.snapshots.flushAll();
    await deviceB.flush();
    await deviceC.flush();
    check(await deviceC.notes.getNote(note.id)).isNull();
    check(
      (await deviceC.notes.watchNotes(archived: false).first).map((n) => n.id),
    ).contains(restored.single.id);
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
