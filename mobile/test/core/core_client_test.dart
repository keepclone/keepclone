import 'dart:async';
import 'dart:typed_data';

import 'package:checks/checks.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/core/bridge_core_client.dart';
import 'package:keepclone/core/core_account.dart';
import 'package:keepclone/core/core_bindings.dart';
import 'package:keepclone/core/core_client.dart';
import 'package:keepclone/core/core_notes.dart';
import 'package:keepclone/core/core_views.dart';
import 'package:keepclone/core/secure_store_adapter.dart';

import '../notes/editor/note_fixture.dart';
import '../support/fake_core_client.dart';

void main() {
  test('a command is given an id before its reply lands', () async {
    final bindings = _RecordingBindings(answering: (_) => Completer<Reply>());
    final client = BridgeCoreClient(bindings, const Stream.empty());

    final first = client.send(const Command.phase());
    final second = client.send(const Command.phase());

    check(first.commandId).equals(1);
    check(second.commandId).equals(2);
    check(bindings.commandIds).deepEquals([1, 2]);
  });

  test('the id is known while the reply is still pending', () async {
    final pending = Completer<Reply>();
    final bindings = _RecordingBindings(answering: (_) => pending);
    final client = BridgeCoreClient(bindings, const Stream.empty());

    final sent = client.send(const Command.phase());
    var answered = false;
    unawaited(sent.reply.then((_) => answered = true));
    await pumpEventQueue();

    check(
      because: 'an event carrying this id can land before the reply does',
      sent.commandId,
    ).equals(1);
    check(answered).isFalse();
    pending.complete(const Reply.phase(phase: Phase.noAccount()));
  });

  test('a command raises its events as it is sent', () async {
    final core = FakeCoreClient(
      answering: (_) => const Reply.viewOpened(viewId: 'v1'),
    );
    final seen = <CoreEvent>[];
    core.events.listen(seen.add);
    core.raisesNext.add(const CoreEvent.statusChanged());

    core.send(
      const Command.openView(
        sort: ViewSort.manual(),
        filter: ViewFilter.notes(),
      ),
    );
    await pumpEventQueue();

    check(seen).deepEquals([const CoreEvent.statusChanged()]);
  });

  test('a refused command throws CoreRefused carrying the failure', () async {
    final core = FakeCoreClient(
      answering: (_) =>
          const Reply.refused(failure: Failure.noSuchView(viewId: 'v1')),
    );

    await check(core.closeView('v1')).throws<CoreRefused>();
  });

  test('a reply the command cannot have answered is a defect', () async {
    final core = FakeCoreClient(answering: (_) => const Reply.done());

    await check(core.phase()).throws<CoreAnsweredOtherwise>();
  });

  test('a mismatched reply names both cases and prints neither payload, '
      'since it is written to the log', () {
    final mismatch = CoreAnsweredOtherwise(
      Command.edit(
        noteId: 'note-1',
        operation: Operation.attachPicture(
          bytes: Uint8List.fromList([201, 202, 203]),
          width: 3,
          height: 1,
          mime: 'image/png',
        ),
        view: 1,
      ),
      Reply.noteRead(note: noteSaying('buy oat milk')),
    );

    final written = '$mismatch';

    check(written).equals(
      'CoreAnsweredOtherwise('
      'Command_Edit(Operation_AttachPicture) -> Reply_NoteRead)',
    );
  });

  test('a core that will not start leaves no error on the stream', () async {
    final refusal = const CoreUnavailable(
      kind: CoreUnavailableKind.cannotOpen,
      message: 'the database would not open',
    );
    final bindings = _RecordingBindings(
      answering: (_) => Completer<Reply>()..completeError(refusal),
      starting: Stream<CoreEvent>.error(refusal),
    );
    final client = BridgeCoreClient.starting(
      bindings: bindings,
      databasePath: 'unused',
      store: _NoStore(),
    );

    final seen = <CoreEvent>[];
    // No `onError`, which is what a screen writes and what this is
    // about: the verdict on `start()` reaches it as the refusal every
    // command throws, and an unhandled async error beside that is a
    // thing nobody should have to remember.
    client.events.listen(seen.add);
    await pumpEventQueue();

    check(seen).isEmpty();
    await check(client.phase()).throws<CoreUnavailable>();
  });

  test('the typed surface answers the value a screen wants', () async {
    final core = FakeCoreClient(
      answering: (_) => const Reply.phase(phase: Phase.enrolled()),
    );

    check(await core.phase()).equals(Phase.enrolled());
    check(core.lastCommand).equals(const Command.phase());
  });

  test('which labels a set of notes carries is asked by their ids', () async {
    const carried = [
      CarriedLabel(id: 'l-work', name: 'Work', coverage: LabelCoverage.some),
    ];
    final core = FakeCoreClient(
      answering: (_) => const Reply.labelsCarried(labels: carried),
    );

    final labels = await core.labelsCarried(['note-1', 'note-2']);

    check(labels).deepEquals(carried);
    check(
      core.lastCommand,
    ).equals(const Command.labelsCarried(noteIds: ['note-1', 'note-2']));
  });
}

/// The generated free functions, as a test drives them: no core library
/// is opened and none is needed.
final class _RecordingBindings implements CoreBindings {
  _RecordingBindings({
    required this.answering,
    this.starting = const Stream.empty(),
  });

  final Completer<Reply> Function(Command command) answering;

  /// What `start()` answers — a `Stream` and not a `Future`, so the
  /// verdict on starting arrives on it.
  final Stream<CoreEvent> starting;
  final List<int> commandIds = [];

  @override
  Stream<CoreEvent> start({
    required String databasePath,
    required Future<StoreEntry> Function(String name) read,
    required Future<StoreWrite> Function(String name, String value) write,
    required Future<StoreWrite> Function(String name) remove,
  }) => starting;

  @override
  Future<Reply> dispatch({required int commandId, required Command command}) {
    commandIds.add(commandId);
    return answering(command).future;
  }
}

/// A store nothing reaches: `start()` here never gets as far as asking.
final class _NoStore implements ShellSecureStore {
  @override
  Future<StoreEntry> read(String name) async =>
      const StoreEntry.value(value: null);

  @override
  Future<StoreWrite> write(String name, String value) async =>
      const StoreWrite.done();

  @override
  Future<StoreWrite> remove(String name) async => const StoreWrite.done();
}
