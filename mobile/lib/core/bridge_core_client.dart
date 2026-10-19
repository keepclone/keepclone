import 'dart:async';

import 'package:logging/logging.dart';

import 'core_bindings.dart';
import 'core_client.dart';
import 'secure_store_adapter.dart';

final _logger = Logger('BridgeCoreClient');

/// [CoreClient] over the real bridge.
///
/// It mints the command id, which is what lets a screen recognise its
/// own echo: an event carrying `Origin.local(commandId:)` is this
/// shell's own command coming back, and it reaches the stream before
/// the reply does.
///
/// **It hands the bindings one command of its lane at a time**, the next
/// once the previous one's reply has completed, with a value or an
/// error; the commands answered by a call of their own go beside the
/// lane ([send]). frb runs each `dispatch` as a task of its own on its
/// async runtime and two of them race to the actor's mailbox, and their
/// replies race back
/// (`core/doc/architecture/bindings.md`, "Two `dispatch` calls are not
/// ordered by frb"); the editor sends every keystroke unawaited and
/// counts the next one's offsets as if the last had landed. Waiting for
/// the reply is what orders them: this isolate learns of nothing
/// earlier that says the command was posted.
///
/// **The lane starts once `start()` has answered**, however it
/// answered. `start()` is a job on frb's thread pool and `dispatch` a
/// task on its runtime, so a command handed over earlier could reach the
/// core first: on a re-subscribe it would raise into the stream being
/// dropped, and on a cold start it would be refused `NotStarted`.
///
/// **A start that was refused is every command's answer.** Each one
/// sent after it throws what `start()` threw and none reaches the
/// bindings: there is no core to dispatch to, and the start's refusal
/// names why, where `dispatch` would answer only `NotStarted`.
final class BridgeCoreClient implements CoreClient {
  /// [started] is what `start()` answered: the stream the core raises
  /// into, once the core holds it.
  BridgeCoreClient(this._bindings, Future<Stream<CoreEvent>> started)
    : _events = Stream.fromFuture(
        started.catchError(_nothingRaised),
      ).asyncExpand((raised) => raised).asBroadcastStream() {
    _lastAnswered = started.then(_handOver, onError: _keepTheRefusal);
  }

  /// Starts the core over `store` and hands back the client on it, at
  /// once: [events] can be listened to and commands sent before the
  /// core has started, and they reach it after.
  ///
  /// The core raises nothing unasked before the shell's first command,
  /// so a listener attached before `Command.start` misses nothing. One
  /// attached after it misses what that command announced — the phase,
  /// the status and every unacknowledged notice — and there is no way
  /// to ask for them again but a second `Command.start`.
  ///
  /// [mover] is `CoreBindings.start`'s: who carries a picture's upload.
  factory BridgeCoreClient.starting({
    required CoreBindings bindings,
    required String databasePath,
    required UploadMover mover,
    required ShellSecureStore store,
  }) {
    return BridgeCoreClient(
      bindings,
      bindings.start(
        databasePath: databasePath,
        mover: mover,
        read: store.read,
        write: store.write,
        remove: store.remove,
      ),
    );
  }

  /// Starts over on a phone whose notes would not open, and answers the
  /// client on the core that starts after it: the database at
  /// [databasePath] is removed and bound again from [store]'s kept
  /// entries (`CoreBindings.startOver`), and only once that has
  /// answered is the core started, as [BridgeCoreClient.starting]
  /// starts it — over the same path, the same mover and the same store.
  ///
  /// A refused removal is thrown, as `CoreStartOverError`, and nothing
  /// is started. No command goes to any client on the way.
  static Future<BridgeCoreClient> startingOver({
    required CoreBindings bindings,
    required String databasePath,
    required UploadMover mover,
    required ShellSecureStore store,
  }) async {
    await bindings.startOver(
      databasePath: databasePath,
      read: store.read,
      write: store.write,
      remove: store.remove,
    );
    return BridgeCoreClient.starting(
      bindings: bindings,
      databasePath: databasePath,
      mover: mover,
      store: store,
    );
  }

  /// A core that did not start raises nothing, so [events] closes
  /// rather than carrying the refusal: a stream that can carry an error
  /// is one every screen has to remember an `onError` for.
  static Stream<CoreEvent> _nothingRaised(Object _) => const Stream.empty();

  static void _handOver(Stream<CoreEvent> _) {}

  /// A core that did not start is logged here, once, and kept: each
  /// command after it throws [refusal], so a screen meets the reason
  /// where it already handles refusals.
  void _keepTheRefusal(Object refusal) {
    _logger.warning('the core did not start: ${_described(refusal)}');
    _refusedStart = refusal;
  }

  /// `CoreUnavailable` has no `toString` of its own, so its kind and
  /// message are spelled here.
  static String _described(Object refusal) => switch (refusal) {
    CoreUnavailable(:final kind, :final message) => '${kind.name}: $message',
    _ => '$refusal',
  };

  final CoreBindings _bindings;
  final Stream<CoreEvent> _events;

  /// The id crosses as a `u32`, so it wraps rather than growing past
  /// what the bridge can carry. An id in flight twice at once would
  /// need four billion commands between them.
  static const _idLimit = 0x100000000;

  int _lastCommandId = 0;

  /// Completes when the last command sent has answered, however it
  /// answered — or, before the first, when `start()` has. The next
  /// command is handed over after it.
  late Future<void> _lastAnswered;

  /// What `start()` threw, once it has; `null` while it has not
  /// answered and after it started a core.
  Object? _refusedStart;

  @override
  Stream<CoreEvent> get events => _events;

  /// Mints the id and answers it at once; the command itself reaches
  /// the bindings once `start()` and every command sent before it have
  /// answered. After a refused start it never does, and its reply
  /// throws that refusal.
  ///
  /// **A command whose work is a call is sent outside the lane**
  /// ([answeredByItsCall]): the device list, a revocation, a picture's
  /// bytes, a passphrase, the recovery kit, an API key. The core parks
  /// each on its call and answers it when the network does, so it waits
  /// for the commands before it — bytes asked right after an attach
  /// still see the picture — and nothing after it waits for its answer.
  ///
  /// **Nothing the core does may wait on a command sent later**, or
  /// both wait for ever. None does: the core calls out only to the
  /// secure store, which sends no command.
  @override
  Sent send(Command command) {
    final commandId = _lastCommandId = (_lastCommandId + 1) % _idLimit;
    if (answeredByItsCall(command)) {
      final reply = _lastAnswered.then((_) => _dispatch(commandId, command));
      return Sent(commandId, reply);
    }
    // A completer of its own rather than a handler on `reply`: a
    // handler there would mark a failed reply handled, and a send nobody
    // awaits would lose its error silently.
    final answered = Completer<void>();
    final reply = _lastAnswered
        .then((_) => _dispatch(commandId, command))
        .whenComplete(answered.complete);
    _lastAnswered = answered.future;
    return Sent(commandId, reply);
  }

  /// Asks the bindings at once, whether the core started or not: the
  /// answer needs only the library.
  ///
  /// **Throws nothing.** The core's function is pure and cannot fail,
  /// so a throw is a defect in the bridge; it is logged and answered 0,
  /// which leaves the return as the keyboard drew it. A throw out of
  /// here would stop the editor before it sent the return at all.
  @override
  int removedByReturn(String line) {
    try {
      return _bindings.removedByReturn(line);
    } on Object catch (went, stackTrace) {
      _logger.severe('the core did not answer a return', went, stackTrace);
      return 0;
    }
  }

  /// Asks the bindings at once, as [removedByReturn] does.
  ///
  /// **Throws nothing**, for the same reason: a throw is logged and
  /// answered with [text] as asked and nothing cut, which leaves the
  /// keystroke as the keyboard drew it. The core still holds the title
  /// to its rule when the insert reaches it.
  @override
  TitleInsertion titleInsertion(int titleLength, String text) {
    try {
      return _bindings.titleInsertion(titleLength, text);
    } on Object catch (went, stackTrace) {
      _logger.severe(
        'the core did not answer a title insert',
        went,
        stackTrace,
      );
      return TitleInsertion(text: text, cut: false);
    }
  }

  /// Hands [command] to the bindings, or throws the start's refusal
  /// when there is no core to hand it to.
  Future<Reply> _dispatch(int commandId, Command command) {
    final refusal = _refusedStart;
    if (refusal != null) {
      return Future.error(refusal);
    }
    return _bindings.dispatch(commandId: commandId, command: command);
  }
}
