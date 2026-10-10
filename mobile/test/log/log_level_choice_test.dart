import 'package:checks/checks.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/core/core_bindings.dart';
import 'package:keepclone/core/secure_store_adapter.dart';
import 'package:keepclone/log/log_level_choice.dart';

/// The level the log records is this device's, kept in the keystore
/// under a name of the shell's own, as the theme mode is.
void main() {
  test('before anything is chosen the log records information', () async {
    final choice = LogLevelChoice(LogLevelStore(_Keystore()));

    await choice.load();

    check(choice.value).equals(LogLevelOption.information);
  });

  test('a choice is read back by the next launch', () async {
    final keystore = _Keystore();
    await LogLevelChoice(
      LogLevelStore(keystore),
    ).choose(LogLevelOption.errorsOnly);

    final relaunched = LogLevelChoice(LogLevelStore(keystore));
    await relaunched.load();

    check(relaunched.value).equals(LogLevelOption.errorsOnly);
    check(keystore.entries['shell.log_level']).equals('errorsOnly');
  });

  test('a keystore that does not answer leaves the default', () async {
    final store = LogLevelStore(
      _Keystore(answers: false),
      timeout: const Duration(milliseconds: 10),
    );

    check(await store.read()).equals(LogLevelOption.information);
  });

  test('a value this build does not know reads as the default', () async {
    final keystore = _Keystore()..entries['shell.log_level'] = 'verbose';

    check(
      await LogLevelStore(keystore).read(),
    ).equals(LogLevelOption.information);
  });
}

final class _Keystore implements ShellSecureStore {
  _Keystore({this.answers = true});

  final bool answers;
  final entries = <String, String>{};

  @override
  Future<StoreEntry> read(String name) async {
    if (!answers) {
      await Future<void>.delayed(const Duration(seconds: 1));
    }
    return StoreEntry.value(value: entries[name]);
  }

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
