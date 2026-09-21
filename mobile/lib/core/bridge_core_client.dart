import 'core_bindings.dart';
import 'core_client.dart';
import 'secure_store_adapter.dart';

/// [CoreClient] over the real bridge.
///
/// It mints the command id, which is what lets a screen recognise its
/// own echo: an event carrying `Origin.local(commandId:)` is this
/// shell's own command coming back, and it reaches the stream before
/// the reply does.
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

  @override
  Stream<CoreEvent> get events => _events;

  @override
  Sent send(Command command) {
    final commandId = _lastCommandId = (_lastCommandId + 1) % _idLimit;
    return Sent(
      commandId,
      _bindings.dispatch(commandId: commandId, command: command),
    );
  }
}
