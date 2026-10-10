import 'package:checks/checks.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/core/core_bindings.dart';
import 'package:keepclone/core/core_client.dart';

import '../notes/editor/note_fixture.dart';
import '../support/fake_core_client.dart';
import '../support/golden_path.dart';

void main() {
  group('a read of a note no session holds is refused NoteNotOpen', () {
    test('with no OpenNote sent', () async {
      final core = _answeringEveryRead();

      check(await _read(core, 'a')).equals(_notOpen('a'));
    });

    test('after its CloseNote', () async {
      final core = _answeringEveryRead();
      await core.send(const Command.openNote(noteId: 'a')).reply;
      await core.send(const Command.closeNote(noteId: 'a')).reply;

      check(await _read(core, 'a')).equals(_notOpen('a'));
    });

    test('after a Start', () async {
      final core = _answeringEveryRead();
      await core.send(const Command.openNote(noteId: 'a')).reply;
      await core.send(const Command.start()).reply;

      check(await _read(core, 'a')).equals(_notOpen('a'));
    });

    test('after an OpenNote the core refused', () async {
      final core = FakeCoreClient(
        answering: (command) => switch (command) {
          Command_OpenNote(:final noteId) => Reply.refused(
            failure: Failure.noSuchNote(noteId: noteId),
          ),
          _ => Reply.noteRead(note: noteSaying('milk')),
        },
      );
      await core.send(const Command.openNote(noteId: 'a')).reply;

      check(await _read(core, 'a')).equals(_notOpen('a'));
    });

    test('for another note than the one held', () async {
      final core = _answeringEveryRead();
      await core.send(const Command.openNote(noteId: 'a')).reply;

      check(await _read(core, 'b')).equals(_notOpen('b'));
    });

    test('without asking the test for an answer', () async {
      final asked = <Command>[];
      final core = FakeCoreClient(
        answering: (command) {
          asked.add(command);
          return const Reply.done();
        },
      );

      await _read(core, 'a');

      check(asked).isEmpty();
      check(core.commands).deepEquals([const Command.note(noteId: 'a')]);
    });
  });

  test(
    'a read between an OpenNote and its CloseNote is the test\'s answer',
    () async {
      final core = _answeringEveryRead();
      await core.send(const Command.openNote(noteId: 'a')).reply;

      check(await _read(core, 'a')).equals(_milk);
    },
  );

  test('a read of a note the core just made is the test\'s answer, as the '
      'core holds a session over it', () async {
    final core = FakeCoreClient(
      answering: (command) => switch (command) {
        Command_CreateNote() => const Reply.noteCreated(noteId: 'a'),
        Command_Note() => _milk,
        _ => FakeCoreClient.plainly(command),
      },
    );
    await core.send(const Command.createNote()).reply;

    check(await _read(core, 'a')).equals(_milk);
  });

  test('a CloseNote of a note no session holds is answered Done, as the '
      'core answers it', () async {
    final core = _answeringEveryRead();

    final closed = await core.send(const Command.closeNote(noteId: 'a')).reply;

    check(closed).equals(const Reply.done());
  });

  test('an answer that fails reaches the caller as a failed reply, and '
      'send returns, as over the bridge', () async {
    const stopped = CoreUnavailable(
      kind: CoreUnavailableKind.stopped,
      message: 'the core is gone',
    );
    final core = FakeCoreClient(answering: (command) => throw stopped);

    final sent = core.send(const Command.settings());

    check(sent.commandId).equals(1);
    await check(sent.reply).throws<CoreUnavailable>();
  });

  test('a replayed walk answers a read as recorded, whatever was '
      'opened', () async {
    final walk = GoldenPath([
      GoldenStep(
        what: 'a read with no OpenNote before it',
        command: const Command.note(noteId: 'a'),
        reply: _milk,
        events: const [],
      ),
    ]);
    final core = FakeCoreClient.replaying(walk);

    check(await _read(core, 'a')).equals(_milk);
  });
}

final _milk = Reply.noteRead(note: noteSaying('milk'));

/// A test's answer that reads every note as "milk", so only the session
/// rule can make a read differ.
FakeCoreClient _answeringEveryRead() => FakeCoreClient(
  answering: (command) => switch (command) {
    Command_Note() => _milk,
    _ => FakeCoreClient.plainly(command),
  },
);

Future<Reply> _read(CoreClient core, String noteId) =>
    core.send(Command.note(noteId: noteId)).reply;

Reply _notOpen(String noteId) =>
    Reply.refused(failure: Failure.noteNotOpen(noteId: noteId));
