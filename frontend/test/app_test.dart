import 'package:checks/checks.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/auth/data/database_local_account_data.dart';
import 'package:keepclone/auth/data/keyring_store.dart';
import 'package:keepclone/auth/data/session_store.dart';
import 'package:keepclone/auth/data/device_name_repository.dart';
import 'package:keepclone/auth/domain/keyring.dart';
import 'package:keepclone/auth/domain/keyring_vault.dart';
import 'package:keepclone/core/crypto/crypto_suite.dart';
import 'package:keepclone/database/app_database.dart';
import 'package:keepclone/notes/data/document_repository.dart';
import 'package:keepclone/notes/data/label_repository.dart';
import 'package:keepclone/notes/data/note_repository.dart';
import 'package:keepclone/settings/data/settings_repository.dart';
import 'package:keepclone/sync/data/snapshot_queue.dart';
import 'package:keepclone/sync/data/sync_repository.dart';
import 'package:keepclone/auth/domain/auth_service.dart';
import 'package:keepclone/app.dart';
import 'support/test_keys.dart';

/// A session store pre-loaded with a session, so [AuthService.restore]
/// signs the app straight in without a real login round trip.
class _SignedInSessionStore implements SessionStore {
  _SignedInSessionStore(this.session);
  Session? session;

  @override
  Future<Session?> read() async => session;

  @override
  Future<void> write(Session value) async => session = value;

  @override
  Future<void> clear() async => session = null;
}

/// Pre-loaded with keys, because the app's gate wants both: a session without
/// a keyring cannot read a single record, so it is sent back to enrolment
/// (`doc/adr/0005-end-to-end-encryption-is-always-on.md`).
class _LoadedKeyringStore implements KeyringStore {
  Keyring? keyring = testKeyring();

  @override
  Future<Keyring?> read() async => keyring;

  @override
  Future<void> write(Keyring value) async => keyring = value;

  @override
  Future<void> clear() async => keyring = null;
}

void main() {
  testWidgets(
    'opening a note from the FAB finds the repositories the editor needs',
    (tester) async {
      final database = AppDatabase(NativeDatabase.memory());
      final snapshotQueue = SnapshotQueue(
        database,
        debounce: const Duration(milliseconds: 20),
      );
      final settingsRepository = SettingsRepository(
        database,
        snapshotQueue,
        recordIds: testRecordIds,
      );
      final noteRepository = NoteRepository(database, snapshotQueue);
      final labelRepository = LabelRepository(
        database,
        snapshotQueue,
        settingsRepository,
      );
      final documentRepository = DocumentRepository(database, snapshotQueue);
      final syncRepository = SyncRepository(
        database,
        deviceId: 'device-1',
        labelRepository: labelRepository,
        settingsRepository: settingsRepository,
        deviceNameRepository: DeviceNameRepository(
          database,
          snapshotQueue,
          settingsRepository,
        ),
      );
      final authService = AuthService(
        sessionStore: _SignedInSessionStore(
          Session(
            serverUrl: Uri.parse('http://10.0.2.2:8080'),
            token: 't',
            accountId: 'acc-1',
          ),
        ),
        keyringStore: _LoadedKeyringStore(),
        keyringVault: KeyringVault(Aead1CryptoSuite()),
        localAccountData: DatabaseLocalAccountData(database),
        deviceId: 'device-1',
      );
      await authService.restore();
      addTearDown(authService.dispose);

      await tester.pumpWidget(
        App(
          cryptoSuite: Aead1CryptoSuite(),
          noteRepository: noteRepository,
          labelRepository: labelRepository,
          documentRepository: documentRepository,
          syncRepository: syncRepository,
          settingsRepository: settingsRepository,
          deviceNameRepository: DeviceNameRepository(
            database,
            snapshotQueue,
            settingsRepository,
          ),
          authService: authService,
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byIcon(Icons.add));
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      check(find.widgetWithText(TextField, 'Title').evaluate()).isNotEmpty();

      await tester.pumpWidget(const SizedBox());
      await tester.pump(Duration.zero);
      await database.close();
    },
  );
}
