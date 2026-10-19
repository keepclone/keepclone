import 'dart:convert';
import 'dart:io';

import 'package:checks/checks.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/core/bridge_core_client.dart';
import 'package:keepclone/core/core_account.dart';
import 'package:keepclone/core/core_bindings.dart';
import 'package:keepclone/core/secure_store_adapter.dart';

import 'support/measure.dart';

/// Starting over on a phone whose notes will not open, over the real
/// library on the host: a start refused over a file SQLite cannot read,
/// then `startOver`, then a start that settles where the kept entries
/// say.
///
/// What no Rust test and no widget test reaches is the bridge itself:
/// `startOver` is a job on frb's thread pool that waits while the
/// secret store's reads — Dart callbacks — are answered on this isolate.
/// A bridge where they could not be would hang here.
///
/// It needs the library and nothing else. **It is a file of its own**
/// because one process holds one session, and this test leaves its core
/// running: a second test in the process would find it.
///
/// ```sh
/// cd core && cargo build -p keepclone-flutter
/// cd mobile && fvm flutter test tool/measure/start_over_test.dart
/// ```
void main() {
  late Directory workspace;

  setUpAll(() async {
    workspace = Directory.systemTemp.createTempSync('keepclone-b176-');
    await loadCoreLibrary(coreLibraryPath());
  });

  tearDownAll(() {
    workspace.deleteSync(recursive: true);
  });

  test('a file the core cannot open is replaced, and the account is bound '
      'again from the kept entries', () async {
    final path = '${workspace.path}/keepclone.sqlite';
    File(path).writeAsStringSync(_notADatabase);
    final store = _HeldEntries({
      'keyring': _aKeyringDocument(),
      'device_token': 'a-token-the-server-never-saw',
      'server_base_url': 'https://notes.example.org',
      'shell.theme_mode': 'dark',
    });
    final kept = Map.of(store.entries);
    final refused = BridgeCoreClient.starting(
      bindings: const GeneratedCoreBindings(),
      databasePath: path,
      mover: const UploadMover.core(),
      store: store,
    );
    await check(refused.startSession()).throws<CoreUnavailable>(
      (it) => it
          .has((it) => it.kind, 'kind')
          .equals(CoreUnavailableKind.cannotOpen),
    );

    final next = await BridgeCoreClient.startingOver(
      bindings: const GeneratedCoreBindings(),
      databasePath: path,
      mover: const UploadMover.core(),
      store: store,
    );
    await next.startSession();

    check(
      because: 'the kept keyring, token and address bound the new file',
      await next.phase(),
    ).equals(Phase.enrolled());
    check(store.entries).deepEquals(kept);
    check(
      because: 'the file SQLite could not read is gone',
      File(path).readAsStringSync(encoding: latin1).contains(_notADatabase),
    ).isFalse();

    // The core that start over made room for is live now, and holds
    // the new database: a second start over is refused and removes
    // nothing.
    await check(
      const GeneratedCoreBindings().startOver(
        databasePath: path,
        read: store.read,
        write: store.write,
        remove: store.remove,
      ),
    ).throws<CoreStartOverError>(
      (it) => it
          .has((it) => it.kind, 'kind')
          .equals(CoreStartOverErrorKind.coreRunning),
    );
    check(await next.phase()).equals(Phase.enrolled());
  }, timeout: const Timeout(Duration(minutes: 1)));
}

/// What the test writes over the database file.
const _notADatabase = 'these bytes are not a SQLite database';

/// The keyring of the crypto crate's first wrap vector, as the document
/// the secret store holds: one the core decodes, so a start over has an
/// account to bind the new file to.
String _aKeyringDocument() {
  final vectors = File(
    '../core/crates/keepclone-crypto/vectors/keyring_wrap.json',
  ).readAsStringSync();
  final first = (jsonDecode(vectors) as List<Object?>).first;
  return jsonEncode((first! as Map<String, Object?>)['keyring']);
}

/// The keystore's stand-in, holding what an enrolment left.
final class _HeldEntries implements ShellSecureStore {
  _HeldEntries(this.entries);

  final Map<String, String> entries;

  @override
  Future<StoreEntry> read(String name) async =>
      StoreEntry.value(value: entries[name]);

  @override
  Future<StoreWrite> write(String name, String value) async {
    entries[name] = value;
    return const StoreWrite.done();
  }

  @override
  Future<StoreWrite> remove(String name) async {
    entries.remove(name);
    return const StoreWrite.done();
  }
}
