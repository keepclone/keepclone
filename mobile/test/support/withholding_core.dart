import 'dart:async';

import 'package:keepclone/core/core_bindings.dart';
import 'package:keepclone/core/core_client.dart';

/// A core whose answers to the commands [withholds] picks are held until
/// the test lets them through.
///
/// It changes only *when* the wrapped core answers, never what: each
/// command reaches [inner] at once and is answered as that core stands
/// when it was sent, and only the hand-over waits. That is the frame a
/// test needs to see a screen with a command out — a reply landing after
/// the screen went, a pass still running.
///
/// **Answers are handed over in the order the commands were sent**, as
/// over the bridge (ADR-0038, "Commands are answered in the order they
/// were sent"): a held answer also holds every answer sent after it,
/// and letting a later one through hands it over only once every earlier
/// one has been. The commands `answeredByItsCall` picks — the device
/// list, a picture's bytes, a passphrase, an API key — go beside that
/// order, as `BridgeCoreClient` sends them: each waits for the answers
/// sent before it, and nothing sent after it waits for its own.
///
/// A held answer that fails is held like any other: the failure reaches
/// the caller when the answer is let through, and never the test runner
/// while it waits.
///
/// It wraps any [CoreClient], `FakeCoreClient` or another of these, so
/// two can nest. What is held differs per test, and is a predicate here
/// rather than a decorator copied into each test file.
final class WithholdingCore<C extends CoreClient> implements CoreClient {
  WithholdingCore(this.inner, {this.withholds = nothing});

  /// The core that answers, typed as the test wrote it so its own
  /// members — a fake's record of commands — stay in reach.
  final C inner;

  /// Which commands have their answer held from now on. A command sent
  /// before a change keeps the hold it was sent under.
  bool Function(Command command) withholds;

  final _held = <({Command command, Completer<void> gate})>[];

  /// Completes once the answer of the last command sent in order has
  /// been handed over, however it answered.
  Future<void> _lastHandedOver = Future<void>.value();

  /// Holds no command: the default, and what [release] sets.
  static bool nothing(Command command) => false;

  /// Picks every command.
  static bool everything(Command command) => true;

  /// How many answers are held.
  int get holding => _held.length;

  /// Lets the held answers [which] picks through, every one by default,
  /// and keeps holding what [withholds] picks. Each is handed over once
  /// every answer sent before it has been.
  void letThrough([bool Function(Command command) which = everything]) {
    final picked = _held.where((held) => which(held.command)).toList();
    _held.removeWhere((held) => which(held.command));
    for (final held in picked) {
      held.gate.complete();
    }
  }

  /// Lets the oldest held answer through. Throws a [RangeError] when
  /// nothing is held.
  void releaseOldest() => _held.removeAt(0).gate.complete();

  /// Hands over every held answer and holds nothing more.
  void release() {
    withholds = nothing;
    letThrough();
  }

  @override
  Stream<CoreEvent> get events => inner.events;

  /// Asked of [inner] at once: no command answers it, so nothing holds
  /// it.
  @override
  int removedByReturn(String line) => inner.removedByReturn(line);

  /// Asked of [inner] at once, as [removedByReturn] is.
  @override
  TitleInsertion titleInsertion(int titleLength, String text) =>
      inner.titleInsertion(titleLength, text);

  @override
  Sent send(Command command) {
    final sent = inner.send(command);
    final reply = sent.reply;
    // Marked handled at once, so a failure is not reported as uncaught
    // while it waits for its turn; the caller still gets it below.
    reply.ignore();
    final released = _gateFor(command);
    final handedOver = _lastHandedOver.then((_) => released).then((_) => reply);
    if (answeredByItsCall(command)) {
      return Sent(sent.commandId, handedOver);
    }
    // A completer of its own, as in `BridgeCoreClient`: a handler on
    // `handedOver` would mark a failed answer handled.
    final done = Completer<void>();
    _lastHandedOver = done.future;
    return Sent(sent.commandId, handedOver.whenComplete(done.complete));
  }

  /// Completes when the test lets [command]'s answer through, or at
  /// once when [withholds] does not pick it.
  Future<void> _gateFor(Command command) {
    if (!withholds(command)) {
      return Future<void>.value();
    }
    final gate = Completer<void>();
    _held.add((command: command, gate: gate));
    return gate.future;
  }
}
