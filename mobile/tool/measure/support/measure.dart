import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/core/core_account.dart';
import 'package:keepclone/core/core_bindings.dart';
import 'package:keepclone/core/core_client.dart';
import 'package:keepclone/core/core_editor.dart';

/// What the measurement root needs of the machine around it: the built
/// library, the server, and the second device's binary.
///
/// Every one of them **fails rather than skips** when it is not there.
/// A measurement that quietly measured nothing is worse than none, and
/// `fvm flutter test` never collects this directory anyway.

/// The default host library, the one `cd core && cargo build -p
/// keepclone-flutter` writes. `KEEPCLONE_CORE_LIB` names another, and
/// the release build is what any quoted number has to come from.
const _debugLibrary = '../core/target/debug/libkeepclone_flutter.so';

/// Device B, as `cargo build --release -p keepclone-flutter --examples`
/// writes it.
const _secondDevice = '../core/target/release/examples/second_device';

String coreLibraryPath() {
  final path = Platform.environment['KEEPCLONE_CORE_LIB'] ?? _debugLibrary;
  if (!File(path).existsSync()) {
    fail(
      'no core library at $path; run '
      '`cd core && cargo build -p keepclone-flutter` first',
    );
  }
  return path;
}

/// Which build the numbers below came from, so none is ever quoted
/// without it: a debug library is about ten times slower.
String libraryBuild() {
  final path = Platform.environment['KEEPCLONE_CORE_LIB'] ?? _debugLibrary;
  final profile = path.contains('/release/') ? 'release' : 'debug';
  return '$profile ($path)';
}

/// The backend to enrol against. The machine-wide stack is `:8080`.
String serverUrl() =>
    Platform.environment['KEEPCLONE_SERVER_URL'] ?? 'http://localhost:8080';

/// What one keystroke costs over the bridge.
///
/// The whole round trip is measured — Dart to the actor thread, one
/// `Operation.insertText` through the document and the database, and the
/// reply back — because that is what a text field waits for.
final class Keystrokes {
  const Keystrokes(this.microseconds);

  final List<int> microseconds;

  int get samples => microseconds.length;

  int get median {
    final sorted = [...microseconds]..sort();
    return sorted[sorted.length ~/ 2];
  }

  int get slowest => microseconds.reduce((a, b) => a > b ? a : b);

  int get mean => microseconds.reduce((a, b) => a + b) ~/ microseconds.length;

  String asReported(String build, String what) =>
      '$what over the bridge, $samples samples, $build library: '
      'median ${median}us, mean ${mean}us, slowest ${slowest}us';
}

/// Types `count` characters into an open note, one command each.
///
/// The view is read once, outside the timing: a keystroke names the view
/// the field is showing, and nothing this loop types moves it.
Future<Keystrokes> timeKeystrokes(
  CoreClient core,
  String noteId,
  int count,
) async {
  final view = (await core.note(noteId)).view;
  return _timing(
    count,
    (at) => core.edit(
      noteId: noteId,
      operation: Operation.insertText(at: at, text: 'a'),
      view: view,
    ),
  );
}

/// What the crossing costs with nothing behind it.
///
/// `Command.phase` is the cheapest command the vocabulary has: it
/// re-reads nothing and answers what the last command settled. So this
/// is the round trip — Dart, the channel, the actor thread's mailbox and
/// back — and the difference between it and a keystroke is the core's
/// own work on an edit.
Future<Keystrokes> timeBridgeFloor(CoreClient core, int count) =>
    _timing(count, (_) => core.phase());

Future<Keystrokes> _timing(int count, Future<void> Function(int) call) async {
  final taken = <int>[];
  final clock = Stopwatch();
  for (var index = 0; index < count; index++) {
    clock
      ..reset()
      ..start();
    await call(index);
    clock.stop();
    taken.add(clock.elapsedMicroseconds);
  }
  return Keystrokes(taken);
}

/// Runs device B and waits for it. It enrols, opens the note by id,
/// types and pushes; anything else is a failure here with its output.
Future<void> runSecondDevice({
  required String serverUrl,
  required String apiKey,
  required String secret,
  required String noteId,
  required String text,
  required String databasePath,
}) async {
  final binary =
      Platform.environment['KEEPCLONE_SECOND_DEVICE'] ?? _secondDevice;
  if (!File(binary).existsSync()) {
    fail(
      'no second device at $binary; run `cd core && cargo build --release '
      '-p keepclone-flutter --examples` first',
    );
  }
  final ran = await Process.run(
    binary,
    const [],
    environment: {
      'KEEPCLONE_SERVER_URL': serverUrl,
      'KEEPCLONE_API_KEY': apiKey,
      'KEEPCLONE_SECRET': secret,
      'KEEPCLONE_NOTE_ID': noteId,
      'KEEPCLONE_TEXT': text,
      'KEEPCLONE_DATABASE': databasePath,
    },
  );
  if (ran.exitCode != 0) {
    fail(
      'device B stopped with ${ran.exitCode}:\n${ran.stdout}\n${ran.stderr}',
    );
  }
  stdout.writeln(ran.stdout.toString().trim());
}
