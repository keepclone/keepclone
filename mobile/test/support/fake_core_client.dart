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
/// It implements the four members [CoreClient] has. Everything typed
/// is an extension over that interface, so the typed surface a screen
/// calls is the same code here as over the bridge.
///
/// **It knows no list marker.** What a return removes is answered from
/// [returnRemoves], which a test fills with the core's answer for the
/// lines it types on, and is 0 for every other line.
///
/// **It knows no title limit and no fold.** What a title insert writes
/// is answered from [titleInsertions], which a test fills with the
/// core's answer for the inserts it makes; any other insert is answered
/// as asked, with nothing cut.
///
/// **A read of a note no session holds is refused `NoteNotOpen`**,
/// before the test's answer is asked, as the core refuses it
/// (`application/editor.rs` `read_note`). A session is held from an
/// `OpenNote` answered `Done`, or a `CreateNote` answered with the new
/// note's id (the core holds a session over the note it makes,
/// `account/notes.rs` `create_note`), until a `CloseNote` of that note,
/// however that close was answered, or any `Start`, which closes every
/// session.
/// A fake that answered any read would pass an editor that reads after
/// its close, where the device keeps every empty new note and never
/// says "Empty note discarded". A replayed walk is not checked: its
/// answers are the core's own.
final class FakeCoreClient implements CoreClient {
  FakeCoreClient({Reply Function(Command command)? answering})
    : _answer = answering ?? plainly,
      _script = null;

  /// The core as one walk under
  /// `core/crates/keepclone-core/fixtures/golden-path/` records it: every
  /// command in the order the walk has them, each answered by what a
  /// real `Session` answered, in the binding's order: the events the
  /// command raised before the reply, and a pass's events, up to its
  /// `passFinished`, after it.
  ///
  /// A send out of that order is a failure naming both commands, because
  /// a screen that drives the walk differently is not driving the walk
  /// the core's own test proved. A screen that sends in an order of its
  /// own answers with [GoldenPath.reply] instead.
  FakeCoreClient.replaying(GoldenPath walk) : _answer = plainly, _script = walk;

  final Reply Function(Command command) _answer;
  final GoldenPath? _script;
  var _step = 0;
  final _raised = StreamController<CoreEvent>.broadcast();

  /// The notes a session holds open, as the core keeps them.
  final Set<String> _held = {};

  /// Every command this client was sent, in order.
  final List<Command> commands = [];

  /// The id each of those was given.
  final List<int> commandIds = [];

  /// What the next command raises **before** it answers, which is the
  /// order the bridge keeps. The send that follows takes them.
  final List<CoreEvent> raisesNext = [];

  /// What the core answers [removedByReturn] for a line, as the test
  /// writes it down; a line not in it answers 0.
  final Map<String, int> returnRemoves = {};

  /// Every line [removedByReturn] was asked about, in order.
  final List<String> returnsAsked = [];

  /// What the core answers [titleInsertion] for a title's length and an
  /// insert, as the test writes it down.
  final Map<(int, String), TitleInsertion> titleInsertions = {};

  /// Every title insert [titleInsertion] was asked about, in order.
  final List<(int, String)> titleInsertionsAsked = [];

  /// What a replayed pass raises **after** its reply, as the binding
  /// sends a pass's calls' events once the command has answered.
  final List<CoreEvent> _raisesAfterReply = [];

  @override
  Stream<CoreEvent> get events => _raised.stream;

  @override
  int removedByReturn(String line) {
    returnsAsked.add(line);
    return returnRemoves[line] ?? 0;
  }

  @override
  TitleInsertion titleInsertion(int titleLength, String text) {
    titleInsertionsAsked.add((titleLength, text));
    return titleInsertions[(titleLength, text)] ??
        TitleInsertion(text: text, cut: false);
  }

  /// Records [command] and answers it.
  ///
  /// **A test's answer that throws fails the reply; `send` returns**, as
  /// `BridgeCoreClient.send` does, whose reply fails with
  /// `CoreUnavailable` and never throws out of the call. So an answer
  /// that stands for a stopped core throws that `CoreUnavailable`, and
  /// a screen that sends without awaiting meets it as an unhandled
  /// failure here as it would on the device. A replayed walk's order
  /// check is the one throw out of `send`: it is the test failing, not
  /// the core.
  @override
  Sent send(Command command) {
    final commandId = commands.length + 1;
    commands.add(command);
    commandIds.add(commandId);
    final Reply answer;
    if (_script != null) {
      answer = _replay(command);
    } else {
      try {
        answer = _answered(command);
      } on Object catch (failure, stackTrace) {
        return Sent(commandId, Future.error(failure, stackTrace));
      }
    }
    for (final event in raisesNext) {
      _raised.add(event);
    }
    raisesNext.clear();
    final reply = Future.value(answer);
    _raiseOnceAnswered(reply);
    return Sent(commandId, reply);
  }

  /// The test's answer to [command], under the core's session rule.
  Reply _answered(Command command) {
    if (command case Command_Note(:final noteId) when !_held.contains(noteId)) {
      return Reply.refused(failure: Failure.noteNotOpen(noteId: noteId));
    }
    final answer = _answer(command);
    _keepSessions(command, answer);
    return answer;
  }

  void _keepSessions(Command command, Reply answer) {
    switch (command) {
      case Command_OpenNote(:final noteId) when answer is Reply_Done:
        _held.add(noteId);
      case Command_CreateNote():
        if (answer case Reply_NoteCreated(:final noteId)) {
          _held.add(noteId);
        }
      case Command_CloseNote(:final noteId):
        _held.remove(noteId);
      case Command_Start():
        _held.clear();
      default:
    }
  }

  /// Raises what waits for the reply on a turn of the event loop after
  /// [reply] has completed, as the binding's events reach Dart on a
  /// channel of their own. A microtask would not do: a broadcast stream
  /// hands its events over one microtask at a time, interleaved with the
  /// caller resuming, so the order would be an accident.
  void _raiseOnceAnswered(Future<Reply> reply) {
    if (_raisesAfterReply.isEmpty) {
      return;
    }
    final later = List.of(_raisesAfterReply);
    _raisesAfterReply.clear();
    unawaited(reply.then((_) => Timer.run(() => _raiseAll(later))));
  }

  void _raiseAll(List<CoreEvent> events) {
    if (_raised.isClosed) {
      return;
    }
    events.forEach(_raised.add);
  }

  /// The next step of the walk, checked against what was sent.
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
    _raisesAfterReply.addAll(step.eventsAfterReply);
    return step.reply;
  }

  /// An event nobody asked for: a pass landing, another device's edit.
  void raise(CoreEvent event) => _raised.add(event);

  /// Whether anything still listens to [events]: false once every
  /// screen that listened has cancelled, which is how a test sees a
  /// subscription that outlived its screen.
  bool get hasListeners => _raised.hasListener;

  Command get lastCommand => commands.last;

  Future<void> close() => _raised.close();

  /// What the core answers a command that goes through: a batch applied
  /// to every note it named, an emptying that found the trash empty,
  /// a verdict on a typed address, and `done` for everything else. A
  /// test answering a few commands of its own falls back on this for
  /// the rest.
  static Reply plainly(Command command) => switch (command) {
    Command_ActOnNotes(:final noteIds) => Reply.actedOnNotes(
      applied: noteIds,
      refused: const [],
    ),
    Command_EmptyTrash() => const Reply.actedOnNotes(applied: [], refused: []),
    Command_AddressVerdict(:final typed) => _addressVerdict(typed),
    _ => const Reply.done(),
  };

  /// This fake's reading of a typed address: text with no `://` and
  /// something in it completes to `https://`, and the rest is read by
  /// [_verdictOn]. The rule is the core's, and its table test
  /// (`core/crates/keepclone-core/tests/plain_http.rs`) is what owns it;
  /// a screen test needs only the answers' shapes.
  static Reply _addressVerdict(String typed) {
    final text = typed.trim();
    final completed = text.isEmpty || text.contains('://')
        ? null
        : 'https://$text';
    return Reply.addressVerdict(
      verdict: _verdictOn(completed ?? text),
      completedAddress: completed,
    );
  }

  /// The scheme and whether anything follows it, and nothing more.
  static AddressVerdict _verdictOn(String typed) {
    final text = typed.trim().toLowerCase();
    if (text.isEmpty) {
      return AddressVerdict.empty;
    }
    for (final (scheme, verdict) in [
      ('https://', AddressVerdict.https),
      ('http://', AddressVerdict.http),
    ]) {
      if (text.startsWith(scheme) && text.length > scheme.length) {
        return verdict;
      }
    }
    return AddressVerdict.unusable;
  }
}
