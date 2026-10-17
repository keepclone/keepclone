import 'core_bindings.dart';

/// The whole seam between this shell and the core: one stream out, one
/// send in, and two questions answered at once.
///
/// Four members and not seventy, so a hand-written fake is four
/// members too. Everything typed is an extension over this interface,
/// written once beside it, so the fake gets the typed surface for free
/// and cannot drift from what the bridge does.
abstract interface class CoreClient {
  /// Everything the shell did not ask for, in the order the core raised
  /// it: the views, then the open note, then the notices, then the
  /// status. A broadcast stream — several screens listen at once.
  ///
  /// **It carries events and nothing else.** It never carries an error,
  /// so a listener needs no `onError` and a screen cannot forget one;
  /// what it can do is close, which is what a second `start()` does to
  /// the stream nobody is on any more. A core that will not start closes
  /// it rather than reporting there — every command answers that, by
  /// throwing the `CoreUnavailable` the start was refused with.
  Stream<CoreEvent> get events;

  /// Sends a command and answers its id before its reply.
  ///
  /// **Commands are served, and answered, in the order they were
  /// sent**, awaited or not: a screen may send the next before the last
  /// has answered and count on the core having applied the last first.
  /// Over the bridge that order is `BridgeCoreClient`'s to keep, since
  /// frb does not (`core/doc/architecture/bindings.md`). The commands
  /// [answeredByItsCall] picks are served in that order and answered
  /// when their call is.
  Sent send(Command command);

  /// How many characters — Unicode scalar values — a return on [line]
  /// removes while the note's checkboxes are hidden: the whole line
  /// where that return ends a list, 0 on any other line. The rule is
  /// the core's; the shell asks it and decides nothing.
  ///
  /// **Answered at once, on this thread**, unlike every command: a text
  /// field asks it inside the keyboard's report and draws the answer in
  /// the frame the return would otherwise be drawn in. It reads no note,
  /// changes nothing and is not ordered with [send]
  /// (`core/doc/architecture/bindings.md`).
  int removedByReturn(String line);

  /// What a title insert of [text] writes into a title of
  /// [titleLength] characters — Unicode scalar values — counted without
  /// the range the same edit deletes: [text] with its line breaks
  /// folded into spaces and cut to the room left below the title's
  /// limit, and whether anything was cut. The rule and the limit are the
  /// core's; the shell asks and holds neither.
  ///
  /// **Answered at once, on this thread**, as [removedByReturn] is: the
  /// title field asks it before it draws a keystroke or a paste.
  TitleInsertion titleInsertion(int titleLength, String text);
}

/// Whether the core answers [command] when its call over the network
/// does, rather than in its turn: the commands whose whole work is a
/// call, which the core parks there while it serves every other command
/// (`core/doc/architecture/application-api.md`). A command sent after
/// one of these may be answered first.
///
/// **The shell's one list of them.** `BridgeCoreClient` sends these
/// beside its ordered lane and the test seam that holds answers holds
/// them beside its order, so the two cannot name different commands.
bool answeredByItsCall(Command command) => switch (command) {
  Command_Devices() ||
  Command_RevokeDevice() ||
  Command_AttachmentBytes() ||
  Command_Passphrase() ||
  Command_SetPassphrase() ||
  Command_RemovePassphrase() ||
  Command_RestoreKeys() ||
  Command_RecoveryKit() ||
  Command_ApiKeys() ||
  Command_MintApiKey() ||
  Command_RevokeApiKey() => true,
  _ => false,
};

/// A command on its way, and the id its events will carry.
///
/// The id is readable before the reply lands, which is the point: the
/// core puts a command's events on the stream *before* it answers, so a
/// screen that waited for the reply to learn the id would have missed
/// its own echo.
final class Sent {
  const Sent(this.commandId, this.reply);

  final int commandId;
  final Future<Reply> reply;
}

/// The core refused a command, with the reason it gives.
///
/// Thrown by the typed extensions, never by [CoreClient.send] — a
/// caller that wants to match on the whole reply sends and
/// pattern-matches it.
final class CoreRefused implements Exception {
  const CoreRefused(this.failure);

  final Failure failure;

  /// The failure's case by name and nothing of what it carries: this
  /// reaches `logcat` and the log a person shares, and a failure can
  /// carry a label's name (`labelNameInUse`). A caller that needs a
  /// field reads [failure].
  @override
  String toString() => 'CoreRefused(${failure.runtimeType})';
}

/// The reply a command of this shape should have answered did not
/// arrive. It is a defect in this file or in `api.rs`, never a state a
/// screen recovers from.
final class CoreAnsweredOtherwise implements Exception {
  const CoreAnsweredOtherwise(this.command, this.reply);

  final Command command;
  final Reply reply;

  /// The two cases by name and nothing of what they carry: this reaches
  /// `logcat`, and a payload can be a picture's plaintext bytes, a note
  /// or a recovery kit. An edit also names its operation's case.
  @override
  String toString() {
    final sent = switch (command) {
      Command_Edit(:final operation) =>
        '${command.runtimeType}(${operation.runtimeType})',
      _ => '${command.runtimeType}',
    };
    return 'CoreAnsweredOtherwise($sent -> ${reply.runtimeType})';
  }
}

/// What every typed extension is built on: send, await, and turn a
/// refusal into a throw.
extension CoreCall on CoreClient {
  /// The reply to `command`, with [CoreRefused] raised for a refusal.
  Future<Reply> answerTo(Command command) async {
    final reply = await send(command).reply;
    return switch (reply) {
      Reply_Refused(:final failure) => throw CoreRefused(failure),
      _ => reply,
    };
  }

  /// The reply read through `read`, which answers `null` for a reply
  /// this command cannot have answered.
  Future<T> reading<T>(Command command, T? Function(Reply reply) read) async {
    final reply = await answerTo(command);
    final value = read(reply);
    if (value == null) {
      throw CoreAnsweredOtherwise(command, reply);
    }
    return value;
  }

  /// A command whose only successful answer is `Reply.done`.
  Future<void> doing(Command command) async {
    final reply = await answerTo(command);
    if (reply is! Reply_Done) {
      throw CoreAnsweredOtherwise(command, reply);
    }
  }
}
