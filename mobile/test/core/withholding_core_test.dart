import 'package:checks/checks.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/core/core_bindings.dart';
import 'package:keepclone/core/core_client.dart';

import '../support/fake_core_client.dart';
import '../support/withholding_core.dart';

void main() {
  test('a failed answer held, then let through, reaches the caller and '
      'not the test runner', () async {
    final core = WithholdingCore(
      _Failing(),
      withholds: WithholdingCore.everything,
    );

    final sent = core.send(const Command.settings());
    await _turns();
    core.release();

    await check(sent.reply).throws<CoreUnavailable>();
  });

  test('letThrough hands over only the answers it picks', () async {
    final core = WithholdingCore(
      FakeCoreClient(),
      withholds: WithholdingCore.everything,
    );
    final answered = _Answered()
      ..watch(core, const Command.note(noteId: 'a'))
      ..watch(core, const Command.settings());

    core.letThrough((command) => command is Command_Settings);
    await _turns();

    check(answered.commands).deepEquals([const Command.settings()]);
    check(core.holding).equals(1);
  });

  test(
    'releaseOldest hands over the oldest held answer, not the newest',
    () async {
      final core = WithholdingCore(
        FakeCoreClient(),
        withholds: WithholdingCore.everything,
      );
      final answered = _Answered()
        ..watch(core, const Command.note(noteId: 'oldest'))
        ..watch(core, const Command.note(noteId: 'newest'));

      core.releaseOldest();
      await _turns();

      check(
        answered.commands,
      ).deepEquals([const Command.note(noteId: 'oldest')]);
    },
  );

  test('release hands over every held answer and holds nothing more', () async {
    final core = WithholdingCore(
      FakeCoreClient(),
      withholds: WithholdingCore.everything,
    );
    final answered = _Answered()..watch(core, const Command.note(noteId: 'a'));

    core.release();
    answered.watch(core, const Command.settings());
    await _turns();

    check(
      answered.commands,
    ).deepEquals([const Command.note(noteId: 'a'), const Command.settings()]);
    check(core.holding).equals(0);
  });
}

/// Lets every pending microtask run.
Future<void> _turns() => Future<void>.delayed(Duration.zero);

/// The commands whose answers have reached the caller, in that order.
final class _Answered {
  final commands = <Command>[];

  void watch(CoreClient core, Command command) {
    core.send(command).reply.then((_) => commands.add(command));
  }
}

/// A core whose every answer fails, as one whose session has gone.
final class _Failing implements CoreClient {
  @override
  Stream<CoreEvent> get events => const Stream.empty();

  @override
  Sent send(Command command) => Sent(
    1,
    Future.error(
      const CoreUnavailable(
        kind: CoreUnavailableKind.stopped,
        message: 'the session has gone',
      ),
    ),
  );
}
