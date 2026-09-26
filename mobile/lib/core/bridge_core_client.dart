import 'dart:async';

import 'core_bindings.dart';
import 'core_client.dart';
import 'secure_store_adapter.dart';

/// [CoreClient] over the real bridge.
///
/// It mints the command id, which is what lets a screen recognise its
/// own echo: an event carrying `Origin.local(commandId:)` is this
/// shell's own command coming back, and it reaches the stream before
/// the reply does.
///
/// **It hands the bindings one command of its lane at a time**, the next
/// once the previous one's reply has completed, with a value or an
/// error; the three commands answered by a call of their own go beside
/// the lane ([send]). frb
/// runs each `dispatch` as a task of its own on its async runtime and
/// two of them race to the actor's mailbox, and their replies race back
/// (`core/doc/architecture/bindings.md`, "Two `dispatch` calls are not
/// ordered by frb"); the editor sends every keystroke unawaited and
/// counts the next one's offsets as if the last had landed. Waiting for
/// the reply is what orders them: this isolate learns of nothing
/// earlier that says the command was posted.
final class BridgeCoreClient implements CoreClient {
  BridgeCoreClient(this._bindings, Stream<CoreEvent> raised)
    : _events = raised.handleError(_theVerdictOnStart).asBroadcastStream();

  /// Starts the core over `store` and hands back the client on it.
  ///
  /// The core raises nothing unasked before the shell's first command,
  /// so a listener attached before `Command.start` misses nothing. One
  /// attached after it misses what that command announced — the phase,
  /// the status and every unacknowledged notice — and there is no way
  /// to ask for them again but a second `Command.start`.
  factory BridgeCoreClient.starting({
    required CoreBindings bindings,
    required String databasePath,
    required ShellSecureStore store,
  }) {
    return BridgeCoreClient(
      bindings,
      bindings.start(
        databasePath: databasePath,
        read: store.read,
        write: store.write,
        remove: store.remove,
      ),
    );
  }

  /// `start()` has a `Stream` where its `Result` would be, so a core
  /// that could not open its database says so **as an error on that
  /// stream** rather than by throwing
  /// (`core/doc/architecture/bindings.md`). It stops here.
  ///
  /// Nothing is lost by stopping it: the same verdict is what every
  /// command then answers, as a thrown `CoreUnavailable` carrying the
  /// same `kind` and `message`, so a screen meets it where it is
  /// already handling refusals. Letting it through as well would give
  /// every listener an error to remember — and a screen that forgot
  /// would raise an unhandled async error beside the refusal it was
  /// drawing.
  static void _theVerdictOnStart(Object _) {}

  final CoreBindings _bindings;
  final Stream<CoreEvent> _events;

  /// The id crosses as a `u32`, so it wraps rather than growing past
  /// what the bridge can carry. An id in flight twice at once would
  /// need four billion commands between them.
  static const _idLimit = 0x100000000;

  int _lastCommandId = 0;

  /// Completes when the last command sent has answered, however it
  /// answered. The next command is handed over after it.
  Future<void> _lastAnswered = Future.value();

  @override
  Stream<CoreEvent> get events => _events;

  /// Mints the id and answers it at once; the command itself reaches
  /// the bindings once every command sent before it has answered.
  ///
  /// **A command whose work is a call is sent outside the lane**: the
  /// device list, a revocation, a picture's bytes. The core parks each
  /// on its call and answers it when the network does, so it waits for
  /// the commands before it — bytes asked right after an attach still see
  /// the picture — and nothing after it waits for its answer.
  ///
  /// **Nothing the core does may wait on a command sent later**, or
  /// both wait for ever. None does: the core calls out only to the
  /// secure store, which sends no command.
  @override
  Sent send(Command command) {
    final commandId = _lastCommandId = (_lastCommandId + 1) % _idLimit;
    if (_answeredByItsCall(command)) {
      final reply = _lastAnswered.then(
        (_) => _bindings.dispatch(commandId: commandId, command: command),
      );
      return Sent(commandId, reply);
    }
    // A completer of its own rather than a handler on `reply`: a
    // handler there would mark a failed reply handled, and a send nobody
    // awaits would lose its error silently.
    final answered = Completer<void>();
    final reply = _lastAnswered
        .then((_) => _bindings.dispatch(commandId: commandId, command: command))
        .whenComplete(answered.complete);
    _lastAnswered = answered.future;
    return Sent(commandId, reply);
  }

  static bool _answeredByItsCall(Command command) => switch (command) {
    Command_Devices() ||
    Command_RevokeDevice() ||
    Command_AttachmentBytes() => true,
    _ => false,
  };
}
