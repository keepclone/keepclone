import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:checks/checks.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/core/bridge_core_client.dart';
import 'package:keepclone/core/core_account.dart';
import 'package:keepclone/core/core_bindings.dart';
import 'package:keepclone/core/core_client.dart';
import 'package:keepclone/core/core_editor.dart';
import 'package:keepclone/core/core_notes.dart';
import 'package:keepclone/core/core_secrets.dart';
import 'package:keepclone/core/core_views.dart';
import 'package:keepclone/core/secure_store_adapter.dart';

import 'support/measure.dart';

/// The whole seam against the real core and a real server: `U008`'s
/// slice, driven from `mobile/lib/core/` with nothing faked but the
/// keystore, which this host has none of.
///
/// It is a test root of its own because it needs a built library and a
/// running backend; `fvm flutter test` collects neither. What it proves
/// is the half no host unit test can: that the typed surface, the actor
/// thread, the event stream and the secret store work together against
/// a server, that unawaited edits land in the order they were sent,
/// and what a keystroke and a burst of them cost when the library is a
/// release build.
///
/// ```sh
/// cd core && cargo build --release -p keepclone-flutter --lib --examples
/// cd mobile && KEEPCLONE_CORE_LIB=../core/target/release/libkeepclone_flutter.so \
///   fvm flutter test tool/measure
/// ```
void main() {
  late Directory workspace;

  setUpAll(() async {
    workspace = Directory.systemTemp.createTempSync('keepclone-f110-');
    await loadCoreLibrary(coreLibraryPath());
  });

  tearDownAll(() {
    workspace.deleteSync(recursive: true);
  });

  test(
    'the slice U008 drove runs over the real bridge',
    () async {
      final store = MemorySecureStore();
      final core = BridgeCoreClient.starting(
        bindings: const GeneratedCoreBindings(),
        databasePath: '${workspace.path}/device-a.sqlite',
        mover: const UploadMover.core(),
        store: store,
      );
      final seen = EventLog(core);

      await core.startSession();
      check(await core.phase()).equals(Phase.noAccount());

      final server = serverUrl();
      final described = await core.serverInfo(server);
      check(described.apiVersion).isGreaterThan(0);

      // The stack this runs against is plain http://, and the core's
      // verdict, which the connect screen draws its warning from, says so.
      check(
        await core.addressVerdict(server),
      ).equals((verdict: AddressVerdict.http, completedAddress: null));
      check(
        await core.addressVerdict('https://notes.example.com'),
      ).equals((verdict: AddressVerdict.https, completedAddress: null));
      // A name with no scheme is the core's to complete, not the screen's.
      check(await core.addressVerdict(' nas.lan:8080/ ')).equals((
        verdict: AddressVerdict.https,
        completedAddress: 'https://nas.lan:8080/',
      ));
      final account = await core.createAccount(
        server,
        plainHttpConfirmed: true,
      );
      final enrolled = await core.enrol(
        baseUrl: server,
        apiKey: account.apiKey,
        plainHttpConfirmed: true,
      );
      check(enrolled.deviceId).isNotEmpty();
      check(await core.phase()).equals(Phase.enrolled());

      await core.openAccount('f110-measure');
      check(await core.phase()).equals(Phase.open());

      // The list: a view, a note in it, and a window over it.
      final viewId = await core.openView(
        sort: const ViewSort.lastEdited(oldestFirst: false),
        filter: const ViewFilter.notes(),
      );
      final noteId = await core.createNote();
      await core.openNote(noteId);
      await core.edit(
        noteId: noteId,
        operation: const Operation.titleInsert(at: 0, text: 'Shopping'),
        view: 0,
      );
      final cards = await core.viewWindow(viewId: viewId, offset: 0, count: 20);
      check(cards.map((card) => card.id)).contains(noteId);

      // A keystroke, timed, and then the pass that seals what it wrote.
      // `Command.phase` is timed beside it because it is the cheapest
      // command there is — it re-reads nothing — so what it costs is the
      // round trip alone, and the difference is the core's own work.
      final floor = await timeBridgeFloor(core, 200);
      stdout.writeln(floor.asReported(libraryBuild(), 'Command.phase'));
      final keystroke = await timeKeystrokes(core, noteId, 200);
      stdout.writeln(keystroke.asReported(libraryBuild(), 'one keystroke'));

      // Typing as the editor types: a thousand edits none of which is
      // awaited, each counted as if the one before had landed. Only an
      // order kept from `send` to the actor spells the text back.
      final typed = await core.createNote();
      await core.openNote(typed);
      final burst = await burstEdits(core, typed, 1000);
      stdout.writeln(burst.asReported(libraryBuild()));
      check(burst.refused).equals(0);
      check(burst.answeredOutOfOrder).equals(0);
      check(burst.readBack).equals(burst.spelled);
      await core.closeNote(typed);

      await _synced(core, seen);

      // Device B, on the same account, typing into the same note.
      final kit = await core.recoveryKit();
      seen.clear();
      await runSecondDevice(
        serverUrl: server,
        apiKey: await plaintextOf(kit.apiKey),
        secret: await plaintextOf(kit.recoveryCode),
        noteId: noteId,
        text: 'from the other device: ',
        databasePath: '${workspace.path}/device-b.sqlite',
      );
      await _synced(core, seen);

      final landed = seen.of<CoreEvent_NoteChanged>().where(
        (event) => event.noteId == noteId && event.origin is Origin_Remote,
      );
      check(landed).length.equals(1);

      // No reopen: `Command.note` is refused for a note no session holds,
      // so an answer here is the session that was opened before device B
      // existed still holding it — with the other device's text in it.
      final note = await core.note(noteId);
      check(note.lines.first.spans.first.text).startsWith('from the other');

      await core.closeNote(noteId);
      await core.closeView(viewId);
      await seen.stop();
    },
    timeout: const Timeout(Duration(minutes: 3)),
  );

  /// What a keystroke waits for while a picture goes up: the core
  /// answers the transfer `Accepted` and serves keystrokes while the
  /// upload is out, and the pass's end arrives as `PassFinished`. The
  /// time from `Accepted` to that event is what one keystroke sent
  /// behind the pass waited when a pass held the core to its end.
  test(
    'a keystroke is answered while a picture uploads',
    () async {
      final core = BridgeCoreClient.starting(
        bindings: const GeneratedCoreBindings(),
        databasePath: '${workspace.path}/uploading.sqlite',
        mover: const UploadMover.core(),
        store: MemorySecureStore(),
      );
      final seen = EventLog(core);
      await core.startSession();
      // The process's one session may be open on an account an earlier
      // test left; this test needs one of its own.
      if (await core.phase() is! Phase_NoAccount) {
        await core.signOut();
      }
      final server = serverUrl();
      final account = await core.createAccount(
        server,
        plainHttpConfirmed: true,
      );
      await core.enrol(
        baseUrl: server,
        apiKey: account.apiKey,
        plainHttpConfirmed: true,
      );
      await core.openAccount('f150-measure');
      final noteId = await core.createNote();
      await core.openNote(noteId);
      await core.edit(
        noteId: noteId,
        operation: Operation.attachPicture(
          bytes: _picture(8 * 1024 * 1024),
          width: 2000,
          height: 2000,
          mime: 'image/png',
        ),
        view: 0,
      );
      final steady = await timeKeystrokes(core, noteId, 50);
      seen.clear();

      final view = (await core.note(noteId)).view;
      final sent = core.send(const Command.transferPass());
      final pass = Stopwatch()..start();
      check(await sent.reply).equals(const Reply.accepted());
      final answeredAt = pass.elapsedMicroseconds;
      final whileOut = <int>[];
      var at = 0;
      while (_endOf(seen, sent.commandId) == null && whileOut.length < 5000) {
        final typing = Stopwatch()..start();
        await core.edit(
          noteId: noteId,
          operation: Operation.insertText(at: at++, text: 'a'),
          view: view,
        );
        whileOut.add(typing.elapsedMicroseconds);
        await pumpEventQueue(times: 1);
      }
      final uploadedAt = pass.elapsedMicroseconds;

      final ended = _endOf(seen, sent.commandId);
      check(ended).isA<PassEnded_Transfer>();
      check(
        because: 'keystrokes were answered while the upload was out',
        whileOut,
      ).isNotEmpty();
      final typed = Keystrokes(whileOut);
      stdout.writeln(steady.asReported(libraryBuild(), 'a steady keystroke'));
      stdout.writeln(
        typed.asReported(
          libraryBuild(),
          '${whileOut.length} keystrokes while an 8 MiB picture uploads',
        ),
      );
      stdout.writeln(
        '[${libraryBuild()}] the transfer: Accepted after '
        '${answeredAt}us, PassFinished after ${uploadedAt}us '
        '(what a keystroke behind a held pass waited)',
      );
      await core.closeNote(noteId);
      await seen.stop();
    },
    timeout: const Timeout(Duration(minutes: 2)),
  );

  /// What a keystroke waits for while a record pass is out: the core
  /// answers `SyncPass` `Accepted` and serves keystrokes while its push
  /// batches are at the server, each step's transaction the most one
  /// waits. The time from `Accepted` to the pass's `PassFinished` is
  /// what a keystroke sent behind it waited when a pass held the core.
  test(
    'a keystroke is answered while a record pass pushes',
    () async {
      final core = BridgeCoreClient.starting(
        bindings: const GeneratedCoreBindings(),
        databasePath: '${workspace.path}/pushing.sqlite',
        mover: const UploadMover.core(),
        store: MemorySecureStore(),
      );
      final seen = EventLog(core);
      await core.startSession();
      if (await core.phase() is! Phase_NoAccount) {
        await core.signOut();
      }
      final server = serverUrl();
      final account = await core.createAccount(
        server,
        plainHttpConfirmed: true,
      );
      await core.enrol(
        baseUrl: server,
        apiKey: account.apiKey,
        plainHttpConfirmed: true,
      );
      await core.openAccount('f151-measure');
      for (var index = 0; index < _owedNotes; index++) {
        final owed = await core.createNote();
        await core.openNote(owed);
        // Not 0: a note's first view is one past every log a close
        // dropped, so it is read.
        await core.edit(
          noteId: owed,
          operation: Operation.titleInsert(at: 0, text: 'note $index'),
          view: (await core.note(owed)).view,
        );
        await core.closeNote(owed);
      }
      final noteId = await core.createNote();
      await core.openNote(noteId);
      final steady = await timeKeystrokes(core, noteId, 50);
      seen.clear();

      final view = (await core.note(noteId)).view;
      final sent = core.send(const Command.syncPass());
      final pass = Stopwatch()..start();
      check(await sent.reply).equals(const Reply.accepted());
      final answeredAt = pass.elapsedMicroseconds;
      final whileOut = <int>[];
      var at = 0;
      while (_endOf(seen, sent.commandId) == null && whileOut.length < 5000) {
        final typing = Stopwatch()..start();
        await core.edit(
          noteId: noteId,
          operation: Operation.insertText(at: at++, text: 'a'),
          view: view,
        );
        whileOut.add(typing.elapsedMicroseconds);
        await pumpEventQueue(times: 1);
      }
      final pushedAt = pass.elapsedMicroseconds;

      check(
        _endOf(seen, sent.commandId),
      ).equals(const PassEnded.record(outcome: PassOutcome.completed()));
      check(
        because: 'keystrokes were answered while the push was out',
        whileOut,
      ).isNotEmpty();
      stdout.writeln(steady.asReported(libraryBuild(), 'a steady keystroke'));
      stdout.writeln(
        Keystrokes(whileOut).asReported(
          libraryBuild(),
          '${whileOut.length} keystrokes while $_owedNotes notes are pushed',
        ),
      );
      stdout.writeln(
        '[${libraryBuild()}] the record pass: Accepted after '
        '${answeredAt}us, PassFinished after ${pushedAt}us '
        '(what a keystroke behind a held pass waited)',
      );
      await core.closeNote(noteId);
      await seen.stop();
    },
    timeout: const Timeout(Duration(minutes: 3)),
  );

  /// What a Dart-only hot restart does, on the host.
  ///
  /// **One process holds one session**, so `databasePath` is read by the
  /// first `start()` of the process and by no later one; this test says
  /// nothing about which database it landed on. What it is about is the
  /// subscription — that events arrive again, that the stream nobody is
  /// on any more is closed rather than leaked, and that none of it
  /// throws.
  ///
  /// **It arranges the event it waits for.** `Command.start` raises a
  /// `PhaseChanged` only where the phase moved, so a second start over
  /// a device that is already where it was raises nothing and the test
  /// would wait for a silence. So it enrols first, and then starts again
  /// over an **empty** store: the next `Command.start` finds no secrets,
  /// the phase moves back to `noAccount`, and that is the event. It
  /// therefore stands on its own, whatever ran before it.
  test(
    'a second start re-subscribes and closes the first stream',
    () async {
      final path = '${workspace.path}/restarted.sqlite';
      final first = BridgeCoreClient.starting(
        bindings: const GeneratedCoreBindings(),
        databasePath: path,
        mover: const UploadMover.core(),
        store: MemorySecureStore(),
      );
      final before = <CoreEvent>[];
      final raised = <Object>[];
      var firstClosed = false;
      final subscription = first.events.listen(
        before.add,
        onDone: () => firstClosed = true,
        onError: raised.add,
      );
      await first.startSession();
      // Whatever ran before this left the process's one session
      // somewhere; `Command.signOut` is the one command every phase
      // accepts, and it puts this test back where it can enrol.
      if (await first.phase() is! Phase_NoAccount) {
        await first.signOut();
      }
      final server = serverUrl();
      final account = await first.createAccount(
        server,
        plainHttpConfirmed: true,
      );
      await first.enrol(
        baseUrl: server,
        apiKey: account.apiKey,
        plainHttpConfirmed: true,
      );
      check(
        because: 'the arrangement is a phase the next start will move',
        await first.phase(),
      ).equals(Phase.enrolled());
      final heardBefore = before.length;

      final second = BridgeCoreClient.starting(
        bindings: const GeneratedCoreBindings(),
        databasePath: path,
        mover: const UploadMover.core(),
        store: MemorySecureStore(),
      );
      final after = <CoreEvent>[];
      final listening = second.events.listen(after.add);
      await second.startSession();
      await pumpEventQueue();

      check(
        because: 'the second start answers rather than throwing',
        await second.phase(),
      ).equals(Phase.noAccount());
      check(
        because: 'events arrive again, on the new stream',
        after,
      ).deepEquals([const CoreEvent.phaseChanged(phase: Phase.noAccount())]);
      check(
        because: 'and nothing more reaches the old one',
        before.length,
      ).equals(heardBefore);
      check(because: 'the old stream is closed', firstClosed).isTrue();
      check(because: 'the old stream raised no error', raised).isEmpty();

      await subscription.cancel();
      await listening.cancel();
    },
    timeout: const Timeout(Duration(minutes: 2)),
  );
}

/// Notes created before the record pass is timed, each owed: enough
/// that the pass pushes more than one batch.
const _owedNotes = 500;

/// A record pass sent and waited for as a shell waits for one: accepted
/// at once, and over when the `PassFinished` naming it arrives. Fails
/// unless it completed.
Future<void> _synced(CoreClient core, EventLog seen) async {
  final sent = core.send(const Command.syncPass());
  check(await sent.reply).equals(const Reply.accepted());
  for (var waited = 0; waited < 3000; waited++) {
    if (_endOf(seen, sent.commandId) != null) break;
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
  check(
    _endOf(seen, sent.commandId),
  ).equals(const PassEnded.record(outcome: PassOutcome.completed()));
}

/// How the pass sent as [commandId] ended, once it has.
PassEnded? _endOf(EventLog seen, int commandId) {
  for (final event in seen.of<CoreEvent_PassFinished>()) {
    if (event.commandId == commandId) return event.ended;
  }
  return null;
}

/// A picture's worth of bytes the sniff reads as a PNG: its eight
/// leading bytes and a body no two runs compress alike.
Uint8List _picture(int size) {
  final bytes = Uint8List(size);
  bytes.setAll(0, const [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]);
  var state = 2463534242;
  for (var index = 8; index < size; index++) {
    state ^= (state << 13) & 0xffffffff;
    state ^= state >> 17;
    state ^= (state << 5) & 0xffffffff;
    bytes[index] = state & 0xff;
  }
  return bytes;
}

/// The keystore's stand-in: this host has none, and the port is the same
/// trait a phone fills.
final class MemorySecureStore implements ShellSecureStore {
  final _held = <String, String>{};

  @override
  Future<StoreEntry> read(String name) async =>
      StoreEntry.value(value: _held[name]);

  @override
  Future<StoreWrite> write(String name, String value) async {
    _held[name] = value;
    return const StoreWrite.done();
  }

  @override
  Future<StoreWrite> remove(String name) async {
    _held.remove(name);
    return const StoreWrite.done();
  }
}

/// Everything the core raised while this was listening.
final class EventLog {
  EventLog(CoreClient core) {
    _listening = core.events.listen(_raised.add);
  }

  final _raised = <CoreEvent>[];
  late final StreamSubscription<CoreEvent> _listening;

  void clear() => _raised.clear();

  Iterable<T> of<T extends CoreEvent>() => _raised.whereType<T>();

  Future<void> stop() => _listening.cancel();
}
