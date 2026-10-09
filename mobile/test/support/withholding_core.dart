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
/// the screen went, a later read finishing first, a pass still running.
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

  /// Holds no command: the default, and what [release] sets.
  static bool nothing(Command command) => false;

  /// Picks every command.
  static bool everything(Command command) => true;

  /// How many answers are held.
  int get holding => _held.length;

  /// Hands over the held answers [which] picks, every one by default, in
  /// the order they were asked, and keeps holding what [withholds] picks.
  void letThrough([bool Function(Command command) which = everything]) {
    final picked = _held.where((held) => which(held.command)).toList();
    _held.removeWhere((held) => which(held.command));
    for (final held in picked) {
      held.gate.complete();
    }
  }

  /// Hands over the oldest held answer, as the core answers in the order
  /// it was asked. Throws a [RangeError] when nothing is held.
  void releaseOldest() => _held.removeAt(0).gate.complete();

  /// Hands over every held answer and holds nothing more.
  void release() {
    withholds = nothing;
    letThrough();
  }

  @override
  Stream<CoreEvent> get events => inner.events;

  @override
  Sent send(Command command) {
    final sent = inner.send(command);
    if (!withholds(command)) {
      return sent;
    }
    final reply = sent.reply;
    // Marked handled at once, so a failure is not reported as uncaught
    // while it is held; the caller still gets it through the gate.
    reply.ignore();
    final gate = Completer<void>();
    _held.add((command: command, gate: gate));
    return Sent(sent.commandId, gate.future.then((_) => reply));
  }
}
