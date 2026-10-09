import 'dart:async';

import 'package:keepclone/core/core_bindings.dart';
import 'package:keepclone/core/core_client.dart';

import 'golden_path.dart';

/// The core, as a test writes it.
///
/// **The shared fake of the core's seam**, and with the harness and
/// `WithholdingCore` beside it the deliberate exception to the rule that
/// a fake lives in the file that uses it: five screen units share this
/// seam, and a fake copied five times is five fakes that disagree.
///
/// It implements the two members [CoreClient] has. Everything typed is
/// an extension over that interface, so the typed surface a screen calls
/// is the same code here as over the bridge.
final class FakeCoreClient implements CoreClient {
  FakeCoreClient({Reply Function(Command command)? answering})
    : _answer = answering ?? _alwaysDone,
      _script = null;

  /// The core as `core/crates/keepclone-core/fixtures/golden-path.json`
  /// records it: every command in the order the file has them, each
  /// answered by what a real `Session` answered and preceded by the
  /// events that real `Session` raised.
  ///
  /// A send out of that order is a failure naming both commands, because
  /// a screen that drives the path differently is not driving the path
  /// the core's own test proved.
  FakeCoreClient.replaying([GoldenPath? path])
    : _answer = _alwaysDone,
      _script = path ?? GoldenPath.read();

  final Reply Function(Command command) _answer;
  final GoldenPath? _script;
  var _step = 0;
  final _raised = StreamController<CoreEvent>.broadcast();

  /// Every command this client was sent, in order.
  final List<Command> commands = [];

  /// The id each of those was given.
  final List<int> commandIds = [];

  /// What the next command raises **before** it answers, which is the
  /// order the bridge keeps. The send that follows takes them.
  final List<CoreEvent> raisesNext = [];

  @override
  Stream<CoreEvent> get events => _raised.stream;

  @override
  Sent send(Command command) {
    final commandId = commands.length + 1;
    commands.add(command);
    commandIds.add(commandId);
    final answer = _script == null ? _answer(command) : _replay(command);
    for (final event in raisesNext) {
      _raised.add(event);
    }
    raisesNext.clear();
    return Sent(commandId, Future.value(answer));
  }

  /// The next step of the golden path, checked against what was sent.
  Reply _replay(Command command) {
    final script = _script!;
    if (_step >= script.steps.length) {
      throw StateError('the golden path has no step after $command');
    }
    final step = script.steps[_step++];
    if (step.command != command) {
      throw StateError(
        'the golden path expects ${step.what}\n'
        '  ${step.command}\n'
        'and the shell sent\n'
        '  $command',
      );
    }
    raisesNext.addAll(step.events);
    return step.reply;
  }

  /// An event nobody asked for: a pass landing, another device's edit.
  void raise(CoreEvent event) => _raised.add(event);

  Command get lastCommand => commands.last;

  Future<void> close() => _raised.close();

  static Reply _alwaysDone(Command command) => const Reply.done();
}
