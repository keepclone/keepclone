import 'dart:async';
import 'dart:typed_data';

import 'package:checks/checks.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/core/bridge_core_client.dart';
import 'package:keepclone/core/core_account.dart';
import 'package:keepclone/core/core_bindings.dart';
import 'package:keepclone/core/core_client.dart';
import 'package:keepclone/core/core_notes.dart';
import 'package:keepclone/core/core_views.dart';
import 'package:keepclone/core/secure_store_adapter.dart';
import 'package:logging/logging.dart';

import '../notes/editor/note_fixture.dart';
import '../support/fake_core_client.dart';
import '../support/theme_fixture.dart';

void main() {
  test('a refusal names its case and none of what it carries', () {
    const refused = CoreRefused(
      Failure.labelNameInUse(name: 'Tax 2026 receipts', labelId: 'label-7'),
    );

    check(refused.toString()).equals('CoreRefused(Failure_LabelNameInUse)');
  });

  test('a command is given an id before its reply lands', () async {
    final bindings = _RecordingBindings(answering: (_) => Completer<Reply>());
    final client = BridgeCoreClient(bindings, _startedQuietly());

    final first = client.send(const Command.phase());
    final second = client.send(const Command.phase());
    await pumpEventQueue();

    check(first.commandId).equals(1);
    check(second.commandId).equals(2);
    check(
      because: 'the second waits for the first to answer',
      bindings.commandIds,
    ).deepEquals([1]);
  });

  group('commands reach the core in the order they were sent', () {
    test('a second command is handed to the bindings only once the first '
        'has answered', () async {
      final bindings = _HeldBindings();
      final client = BridgeCoreClient(bindings, _startedQuietly());

      client.send(const Command.phase());
      client.send(const Command.phase());
      await pumpEventQueue();
      final whileTheFirstIsOut = [...bindings.dispatched];
      bindings.answer(1);
      await pumpEventQueue();

      check(whileTheFirstIsOut).deepEquals([1]);
      check(bindings.dispatched).deepEquals([1, 2]);
    });

    test('ids are minted at send, in send order, and answered at once, '
        'while only the first has reached the bindings', () async {
      final bindings = _HeldBindings();
      final client = BridgeCoreClient(bindings, _startedQuietly());

      final ids = [
        for (var index = 0; index < 3; index++)
          client.send(const Command.phase()).commandId,
      ];
      await pumpEventQueue();

      check(ids).deepEquals([1, 2, 3]);
      check(bindings.dispatched).deepEquals([1]);
      bindings.answer(1);
      await pumpEventQueue();
      bindings.answer(2);
      await pumpEventQueue();
      check(bindings.dispatched).deepEquals([1, 2, 3]);
    });

    test('a command that throws, is refused or cannot be called does not '
        'hold up the next', () async {
      final bindings = _HeldBindings()..throwingWhenCalled.add(3);
      final client = BridgeCoreClient(bindings, _startedQuietly());
      const gone = CoreUnavailable(
        kind: CoreUnavailableKind.stopped,
        message: 'the core thread is gone',
      );

      final settled = [
        for (var index = 0; index < 4; index++)
          _settled(client.send(const Command.phase()).reply),
      ];
      await pumpEventQueue();
      check(bindings.dispatched).deepEquals([1]);
      bindings.fail(1, gone);
      await pumpEventQueue();
      bindings.answer(2, _refusal);
      await pumpEventQueue();
      bindings.answer(4);

      final [thrown, refused, uncalled, last] = await Future.wait(settled);
      check(thrown).equals(gone);
      check(refused).equals(_refusal);
      check(uncalled).isA<StateError>();
      check(last).equals(const Reply.done());
      check(bindings.dispatched).deepEquals([1, 2, 3, 4]);
    });

    test('a reply nobody awaited that fails is not swallowed: its error '
        'still surfaces from sent.reply', () async {
      final bindings = _HeldBindings();
      final client = BridgeCoreClient(bindings, _startedQuietly());
      const gone = CoreUnavailable(
        kind: CoreUnavailableKind.stopped,
        message: 'the core thread is gone',
      );
      final unhandled = <Object>[];

      await runZonedGuarded(() async {
        client.send(const Command.phase());
        await pumpEventQueue();
        bindings.fail(1, gone);
        await pumpEventQueue();
      }, (error, _) => unhandled.add(error));

      check(unhandled).deepEquals([gone]);
    });

    test('replies complete in the order the commands were sent', () async {
      final bindings = _HeldBindings()..answeringAtOnce.add(2);
      final client = BridgeCoreClient(bindings, _startedQuietly());
      final completed = <int>[];

      for (final _ in [1, 2]) {
        final sent = client.send(const Command.phase());
        unawaited(sent.reply.then((_) => completed.add(sent.commandId)));
      }
      await pumpEventQueue();
      bindings.answer(1);
      await pumpEventQueue();

      check(completed).deepEquals([1, 2]);
    });
  });

  group('a command answered by its own call goes beside the lane', () {
    test('it waits for the commands before it, so bytes asked after an '
        'attach see the picture', () async {
      for (final parked in _answeredByTheirCall()) {
        final bindings = _HeldBindings();
        final client = BridgeCoreClient(bindings, _startedQuietly());

        client.send(const Command.phase());
        client.send(parked);
        await pumpEventQueue();
        final whileTheFirstIsOut = [...bindings.dispatched];
        bindings.answer(1);
        await pumpEventQueue();

        check(because: '$parked', whileTheFirstIsOut).deepEquals([1]);
        check(because: '$parked', bindings.dispatched).deepEquals([1, 2]);
      }
    });

    test('nothing after it waits for its answer', () async {
      for (final parked in _answeredByTheirCall()) {
        final bindings = _HeldBindings();
        final client = BridgeCoreClient(bindings, _startedQuietly());

        client.send(parked);
        client.send(const Command.phase());
        await pumpEventQueue();

        check(
          because: '$parked holds nothing',
          bindings.dispatched,
        ).deepEquals([1, 2]);
      }
    });
  });

  group('no command reaches the core before start() has answered', () {
    test('on a cold start, the first command waits for it', () async {
      final bindings = _HeldBindings(holdingStarts: true);
      final client = _starting(bindings);

      client.send(const Command.start());
      await pumpEventQueue();
      final beforeTheAnswer = [...bindings.dispatched];
      bindings.starts.single.complete(const Stream.empty());
      await pumpEventQueue();

      check(
        because: 'it would be refused NotStarted',
        beforeTheAnswer,
      ).isEmpty();
      check(bindings.dispatched).deepEquals([1]);
    });

    test('on a re-subscribe, the new client\'s first command waits for its '
        'own start, not the first client\'s', () async {
      final bindings = _HeldBindings(holdingStarts: true);
      final first = _starting(bindings);
      bindings.starts.first.complete(const Stream.empty());
      first.send(const Command.phase());
      await pumpEventQueue();
      bindings.answer(1);

      final second = _starting(bindings);
      second.send(const Command.start());
      await pumpEventQueue();
      final beforeTheAnswer = [...bindings.dispatched];
      bindings.starts.last.complete(const Stream.empty());
      await pumpEventQueue();

      check(
        because: 'its events would go to the stream being dropped',
        beforeTheAnswer,
      ).deepEquals([1]);
      check(bindings.dispatched).deepEquals([1, 1]);
    });

    test('a command answered by its own call waits for it as well', () async {
      for (final parked in _answeredByTheirCall()) {
        final bindings = _HeldBindings(holdingStarts: true);
        final client = _starting(bindings);

        client.send(parked);
        await pumpEventQueue();
        final beforeTheAnswer = [...bindings.dispatched];
        bindings.starts.single.complete(const Stream.empty());
        await pumpEventQueue();

        check(because: '$parked', beforeTheAnswer).isEmpty();
        check(because: '$parked', bindings.dispatched).deepEquals([1]);
      }
    });

    test('every listener attached before it answered hears every event '
        'raised after', () async {
      final bindings = _HeldBindings(holdingStarts: true);
      final client = _starting(bindings);
      final route = <CoreEvent>[];
      final sync = <CoreEvent>[];
      client.events.listen(route.add);
      client.events.listen(sync.add);
      final raised = StreamController<CoreEvent>();
      const announced = [
        CoreEvent.phaseChanged(phase: Phase.enrolled()),
        CoreEvent.statusChanged(),
      ];

      bindings.starts.single.complete(raised.stream);
      announced.forEach(raised.add);
      await pumpEventQueue();

      check(route).deepEquals(announced);
      check(sync).deepEquals(announced);
      await raised.close();
    });
  });

  group('starting over', () {
    test('the database is replaced before a core is started, at the same '
        'path, with the same mover and over the same store', () async {
      final bindings = _RecordingBindings(answering: (_) => Completer<Reply>());
      final store = _NoStore();
      const mover = UploadMover.shell(directory: '/no-backup/outgoing');

      await BridgeCoreClient.startingOver(
        bindings: bindings,
        databasePath: 'the-notes.sqlite',
        mover: mover,
        store: store,
      );

      check(
        bindings.calls,
      ).deepEquals(['startOver the-notes.sqlite', 'start the-notes.sqlite']);
      check(bindings.stores).deepEquals([store.read, store.read]);
      check(bindings.movers).deepEquals([mover]);
    });

    test('a refused removal is thrown and no core is started', () async {
      const refused = CoreStartOverError(
        kind: CoreStartOverErrorKind.keystore,
        message: 'the keystore did not answer',
      );
      final bindings = _RecordingBindings(
        answering: (_) => Completer<Reply>(),
        startingOver: () => Future.error(refused),
      );

      final starting = BridgeCoreClient.startingOver(
        bindings: bindings,
        databasePath: 'the-notes.sqlite',
        mover: const UploadMover.core(),
        store: _NoStore(),
      );

      await check(starting).throws<CoreStartOverError>();
      check(bindings.calls).deepEquals(['startOver the-notes.sqlite']);
    });
  });

  group('what a return removes is answered at once', () {
    test('before start() has answered and with a command out', () {
      final bindings = _HeldBindings(holdingStarts: true);
      bindings.returnRemoves['• '] = 2;
      final client = _starting(bindings);
      client.send(const Command.start());

      final removed = client.removedByReturn('• ');

      check(removed).equals(2);
      check(client.removedByReturn('• milk')).equals(0);
    });

    test('a library that throws answers 0 and says so in the log', () async {
      final bindings = _HeldBindings()..returnThrows = true;
      final client = _starting(bindings);
      final logged = <String>[];
      final logging = Logger.root.onRecord.listen(
        (record) => logged.add(record.message),
      );

      final removed = client.removedByReturn('• ');
      await logging.cancel();

      check(removed).equals(0);
      check(logged).deepEquals(['the core did not answer a return']);
    });
  });

  group('what a title insert writes is answered at once', () {
    test('before start() has answered and with a command out', () {
      final bindings = _HeldBindings(holdingStarts: true);
      const cut = TitleInsertion(text: 'ab', cut: true);
      bindings.titleInsertions[(997, 'abc')] = cut;
      final client = _starting(bindings);
      client.send(const Command.start());

      final answer = client.titleInsertion(997, 'abc');

      check(answer).equals(cut);
    });

    test('a library that throws answers the insert as asked and says so '
        'in the log', () async {
      final bindings = _HeldBindings()..returnThrows = true;
      final client = _starting(bindings);
      final logged = <String>[];
      final logging = Logger.root.onRecord.listen(
        (record) => logged.add(record.message),
      );

      final answer = client.titleInsertion(999, 'x');
      await logging.cancel();

      check(answer).equals(const TitleInsertion(text: 'x', cut: false));
      check(logged).deepEquals(['the core did not answer a title insert']);
    });
  });

  test('the id is known while the reply is still pending', () async {
    final pending = Completer<Reply>();
    final bindings = _RecordingBindings(answering: (_) => pending);
    final client = BridgeCoreClient(bindings, _startedQuietly());

    final sent = client.send(const Command.phase());
    var answered = false;
    unawaited(sent.reply.then((_) => answered = true));
    await pumpEventQueue();

    check(
      because: 'an event carrying this id can land before the reply does',
      sent.commandId,
    ).equals(1);
    check(answered).isFalse();
    pending.complete(const Reply.phase(phase: Phase.noAccount()));
  });

  test('a command raises its events as it is sent', () async {
    final core = FakeCoreClient(
      answering: (_) => const Reply.viewOpened(viewId: 'v1'),
    );
    final seen = <CoreEvent>[];
    core.events.listen(seen.add);
    core.raisesNext.add(const CoreEvent.statusChanged());

    core.send(
      const Command.openView(
        sort: ViewSort.manual(),
        filter: ViewFilter.notes(),
      ),
    );
    await pumpEventQueue();

    check(seen).deepEquals([const CoreEvent.statusChanged()]);
  });

  test('a refused command throws CoreRefused carrying the failure', () async {
    final core = FakeCoreClient(
      answering: (_) =>
          const Reply.refused(failure: Failure.noSuchView(viewId: 'v1')),
    );

    await check(core.closeView('v1')).throws<CoreRefused>();
  });

  test('a reply the command cannot have answered is a defect', () async {
    final core = FakeCoreClient(answering: (_) => const Reply.done());

    await check(core.phase()).throws<CoreAnsweredOtherwise>();
  });

  test('a mismatched reply names both cases and prints neither payload, '
      'since it is written to the log', () {
    final mismatch = CoreAnsweredOtherwise(
      Command.edit(
        noteId: 'note-1',
        operation: Operation.attachPicture(
          bytes: Uint8List.fromList([201, 202, 203]),
          width: 3,
          height: 1,
          mime: 'image/png',
        ),
        view: 1,
      ),
      Reply.noteRead(note: noteSaying('buy oat milk')),
    );

    final written = '$mismatch';

    check(written).equals(
      'CoreAnsweredOtherwise('
      'Command_Edit(Operation_AttachPicture) -> Reply_NoteRead)',
    );
  });

  test('a core that will not start leaves no error uncaught and none on '
      'the stream, logs why once, and every command throws the start\'s '
      'own refusal without reaching the bindings', () async {
    const refusal = CoreUnavailable(
      kind: CoreUnavailableKind.schemaAhead,
      message: 'the database is at schema version 999, this build knows 7',
    );
    const notStarted = CoreUnavailable(
      kind: CoreUnavailableKind.notStarted,
      message: 'the core has not been started',
    );
    final bindings = _RecordingBindings(
      answering: (_) => Completer<Reply>()..completeError(notStarted),
      starting: () => Future.error(refusal),
    );
    final unhandled = <Object>[];
    final seen = <CoreEvent>[];
    var closed = false;
    final logged = <String>[];
    final logging = Logger.root.onRecord.listen(
      (record) => logged.add(record.message),
    );
    final thrown = <Object>[];

    await runZonedGuarded(() async {
      final client = _starting(bindings);
      // No `onError`, which is what a screen writes and what this is
      // about: a stream that could carry the refusal is one every
      // screen would have to remember an `onError` for.
      client.events.listen(seen.add, onDone: () => closed = true);
      final beforeItAnswered = _settled(
        client.send(const Command.start()).reply,
      );
      await pumpEventQueue();
      thrown.addAll(
        await Future.wait([
          beforeItAnswered,
          _settled(client.send(const Command.phase()).reply),
          _settled(client.send(const Command.devices()).reply),
        ]),
      );
    }, (error, _) => unhandled.add(error));
    await logging.cancel();

    check(unhandled).isEmpty();
    check(seen).isEmpty();
    check(because: 'a core that did not start raises nothing', closed).isTrue();
    check(
      because: 'in the lane, after it, and beside it',
      thrown,
    ).deepEquals([refusal, refusal, refusal]);
    check(bindings.commandIds).isEmpty();
    check(logged).deepEquals([
      'the core did not start: schemaAhead: '
          'the database is at schema version 999, this build knows 7',
    ]);
  });

  test('the typed surface answers the value a screen wants', () async {
    final core = FakeCoreClient(
      answering: (_) => const Reply.phase(phase: Phase.enrolled()),
    );

    check(await core.phase()).equals(Phase.enrolled());
    check(core.lastCommand).equals(const Command.phase());
  });

  group('the three ways onto an account carry the confirmation unchanged', () {
    for (final confirmed in [true, false]) {
      test(
        'plainHttpConfirmed: $confirmed reaches the core as given',
        () async {
          const address = 'http://nas.lan:8080';
          final key = _Handle();
          final core = FakeCoreClient(
            answering: (command) => switch (command) {
              Command_CreateAccount() => Reply.accountCreated(
                accountId: 'account',
                apiKey: key,
              ),
              _ => const Reply.enrolled(accountId: 'account', deviceId: 'd'),
            },
          );

          await core.createAccount(address, plainHttpConfirmed: confirmed);
          await core.enrol(
            baseUrl: address,
            apiKey: key,
            plainHttpConfirmed: confirmed,
          );
          await core.restoreKeysAndEnrol(
            baseUrl: address,
            apiKey: key,
            plainHttpConfirmed: confirmed,
          );

          check(core.commands).deepEquals([
            Command.createAccount(
              baseUrl: address,
              plainHttpConfirmed: confirmed,
            ),
            Command.enrol(
              baseUrl: address,
              apiKey: key,
              plainHttpConfirmed: confirmed,
            ),
            Command.restoreKeysAndEnrol(
              baseUrl: address,
              apiKey: key,
              plainHttpConfirmed: confirmed,
            ),
          ]);
        },
      );
    }
  });

  group('the verdict on a typed address is the core\'s, as it answered', () {
    for (final verdict in AddressVerdict.values) {
      test('${verdict.name} comes back as itself', () async {
        final core = FakeCoreClient(
          answering: (_) => Reply.addressVerdict(verdict: verdict),
        );

        check(
          await core.addressVerdict(' http://nas.lan '),
        ).equals((verdict: verdict, completedAddress: null));
        check(
          core.lastCommand,
        ).equals(const Command.addressVerdict(typed: ' http://nas.lan '));
      });
    }

    test('a completed address comes back beside its verdict', () async {
      final core = FakeCoreClient(
        answering: (_) => const Reply.addressVerdict(
          verdict: AddressVerdict.https,
          completedAddress: 'https://nas.lan:8080',
        ),
      );

      check(await core.addressVerdict('nas.lan:8080')).equals((
        verdict: AddressVerdict.https,
        completedAddress: 'https://nas.lan:8080',
      ));
    });

    test('any other reply is a defect', () async {
      final core = FakeCoreClient(answering: (_) => const Reply.done());

      await check(
        core.addressVerdict('https://notes.test'),
      ).throws<CoreAnsweredOtherwise>();
    });
  });

  test('which labels a set of notes carries is asked by their ids', () async {
    const carried = [
      CarriedLabel(id: 'l-work', name: 'Work', coverage: LabelCoverage.some),
    ];
    final core = FakeCoreClient(
      answering: (_) => const Reply.labelsCarried(labels: carried),
    );

    final labels = await core.labelsCarried(['note-1', 'note-2']);

    check(labels).deepEquals(carried);
    check(
      core.lastCommand,
    ).equals(const Command.labelsCarried(noteIds: ['note-1', 'note-2']));
  });

  test('a label search sends the text as typed and answers the core\'s '
      'labels', () async {
    const zurich = Label(
      id: 'l-zurich',
      name: 'Zürich',
      trashed: false,
      aliases: [],
    );
    final core = FakeCoreClient(
      answering: (_) => const Reply.labels(labels: [zurich]),
    );

    final labels = await core.labelsMatching(' zur');

    check(labels).deepEquals([zurich]);
    check(core.lastCommand).equals(const Command.labelsMatching(query: ' zur'));
  });

  test('a label search answered otherwise throws', () async {
    final core = FakeCoreClient(answering: (_) => const Reply.done());

    await check(core.labelsMatching('zur')).throws<CoreAnsweredOtherwise>();
  });

  test('a batch is one command, and its answer names each note applied or '
      'refused', () async {
    const gone = Failure.noSuchNote(noteId: 'note-2');
    final core = FakeCoreClient(
      answering: (_) => const Reply.actedOnNotes(
        applied: ['note-1', 'note-3'],
        refused: [NoteRefusal(noteId: 'note-2', failure: gone)],
      ),
    );

    final outcome = await core.actOnNotes([
      'note-1',
      'note-2',
      'note-3',
    ], const NoteAction.trash());

    check(core.commands).deepEquals([
      const Command.actOnNotes(
        noteIds: ['note-1', 'note-2', 'note-3'],
        action: NoteAction.trash(),
      ),
    ]);
    check(outcome.applied).deepEquals(['note-1', 'note-3']);
    check(outcome.refused).deepEquals({'note-2': gone});
  });

  test('a batch refused whole is every note it named refused with that '
      'failure', () async {
    final core = FakeCoreClient(
      answering: (_) => const Reply.refused(failure: Failure.accountNotOpen()),
    );

    final outcome = await core.actOnNotes([
      'note-1',
      'note-2',
    ], const NoteAction.setPinned(pinned: true));

    check(outcome.applied).isEmpty();
    check(outcome.refused).deepEquals({
      'note-1': const Failure.accountNotOpen(),
      'note-2': const Failure.accountNotOpen(),
    });
  });

  test('an emptying answers the notes deleted and the notes kept', () async {
    const unread = Failure.noteHasUnreadChange(noteId: 'note-2');
    final core = FakeCoreClient(
      answering: (_) => const Reply.actedOnNotes(
        applied: ['note-1'],
        refused: [NoteRefusal(noteId: 'note-2', failure: unread)],
      ),
    );

    final outcome = await core.emptyTrash();

    check(core.commands).deepEquals([const Command.emptyTrash()]);
    check(outcome.applied).deepEquals(['note-1']);
    check(outcome.refused).deepEquals({'note-2': unread});
  });

  test('an emptying refused whole throws, since it deleted nothing', () async {
    final core = FakeCoreClient(
      answering: (_) =>
          const Reply.refused(failure: Failure.internal(message: 'a fault')),
    );

    await check(core.emptyTrash()).throws<CoreRefused>();
  });
}

/// The generated free functions, as a test drives them: no core library
/// is opened and none is needed.
final class _RecordingBindings implements CoreBindings {
  _RecordingBindings({
    required this.answering,
    this.starting = _startedQuietly,
    this.startingOver = _replacedQuietly,
  });

  final Completer<Reply> Function(Command command) answering;

  /// What `start()` answers, made when it is called: a future made
  /// earlier and failed would be an unhandled error before the client
  /// could listen to it.
  final Future<Stream<CoreEvent>> Function() starting;

  /// What `startOver()` answers, made when it is called, for the same
  /// reason.
  final Future<void> Function() startingOver;
  final List<int> commandIds = [];

  /// Each `start` and `startOver`, in the order called, by name and the
  /// path it was given.
  final List<String> calls = [];

  /// The store's read function each of those was handed.
  final List<Object> stores = [];

  /// The mover each `start` was handed.
  final List<UploadMover> movers = [];

  @override
  Future<Stream<CoreEvent>> start({
    required String databasePath,
    required UploadMover mover,
    required Future<StoreEntry> Function(String name) read,
    required Future<StoreWrite> Function(String name, String value) write,
    required Future<StoreWrite> Function(String name) remove,
  }) {
    calls.add('start $databasePath');
    stores.add(read);
    movers.add(mover);
    return starting();
  }

  @override
  Future<void> startOver({
    required String databasePath,
    required Future<StoreEntry> Function(String name) read,
    required Future<StoreWrite> Function(String name, String value) write,
    required Future<StoreWrite> Function(String name) remove,
  }) {
    calls.add('startOver $databasePath');
    stores.add(read);
    return startingOver();
  }

  @override
  Future<Reply> dispatch({required int commandId, required Command command}) {
    commandIds.add(commandId);
    return answering(command).future;
  }

  @override
  Future<String> version() => Future.value('0.0.0-test');

  @override
  Future<ThemeColours> theme() => Future.value(ThemeFixture.colours);

  @override
  int removedByReturn(String line) => 0;

  @override
  TitleInsertion titleInsertion(int titleLength, String text) =>
      TitleInsertion(text: text, cut: false);
}

const _refusal = Reply.refused(failure: Failure.noSuchView(viewId: 'v1'));

/// A `start()` that has answered, over a core that raises nothing.
Future<Stream<CoreEvent>> _startedQuietly() =>
    Future.value(const Stream.empty());

/// A `startOver()` that replaced the database.
Future<void> _replacedQuietly() => Future.value();

/// The client as the app makes it, over [bindings].
BridgeCoreClient _starting(CoreBindings bindings) => BridgeCoreClient.starting(
  bindings: bindings,
  databasePath: 'unused',
  mover: const UploadMover.core(),
  store: _NoStore(),
);

/// What a reply settled on, its value or its error, listened to from
/// the start so an error is not left unhandled while it waits.
Future<Object> _settled(Future<Reply> reply) =>
    reply.then<Object>((answered) => answered, onError: (Object went) => went);

/// Bindings whose every reply is held until the test gives it, so what
/// reached them while an earlier one was out can be read.
final class _HeldBindings implements CoreBindings {
  _HeldBindings({this.holdingStarts = false});

  /// Whether `start()`'s answer is held too, in [starts], rather than
  /// given at once over a core that raises nothing.
  final bool holdingStarts;

  /// Each held `start()`'s answer, in the order they were called.
  final List<Completer<Stream<CoreEvent>>> starts = [];

  /// The ids handed over, in the order they were.
  final List<int> dispatched = [];

  /// Ids whose call throws before it returns a future, as the generated
  /// call does when the library was never loaded.
  final Set<int> throwingWhenCalled = {};

  /// Ids answered `Reply.done` at once rather than held.
  final Set<int> answeringAtOnce = {};

  /// What a return on a line removes, as the library would answer it;
  /// a line not in it answers 0.
  final Map<String, int> returnRemoves = {};

  /// What a title insert writes, as the library would answer it; an
  /// insert not in it is answered as asked, with nothing cut.
  final Map<(int, String), TitleInsertion> titleInsertions = {};

  /// Whether asking what a return removes, or what a title insert
  /// writes, throws, as a panic in the library reaches Dart.
  var returnThrows = false;

  final _held = <int, Completer<Reply>>{};

  void answer(int commandId, [Reply reply = const Reply.done()]) =>
      _held.remove(commandId)!.complete(reply);

  void fail(int commandId, Object error) =>
      _held.remove(commandId)!.completeError(error);

  @override
  Future<Stream<CoreEvent>> start({
    required String databasePath,
    required UploadMover mover,
    required Future<StoreEntry> Function(String name) read,
    required Future<StoreWrite> Function(String name, String value) write,
    required Future<StoreWrite> Function(String name) remove,
  }) {
    if (!holdingStarts) {
      return _startedQuietly();
    }
    final started = Completer<Stream<CoreEvent>>();
    starts.add(started);
    return started.future;
  }

  @override
  Future<void> startOver({
    required String databasePath,
    required Future<StoreEntry> Function(String name) read,
    required Future<StoreWrite> Function(String name, String value) write,
    required Future<StoreWrite> Function(String name) remove,
  }) => _replacedQuietly();

  @override
  Future<Reply> dispatch({required int commandId, required Command command}) {
    dispatched.add(commandId);
    if (throwingWhenCalled.contains(commandId)) {
      throw StateError('the library was never loaded');
    }
    if (answeringAtOnce.contains(commandId)) {
      return Future.value(const Reply.done());
    }
    return (_held[commandId] = Completer<Reply>()).future;
  }

  @override
  Future<String> version() => Future.value('0.0.0-test');

  @override
  Future<ThemeColours> theme() => Future.value(ThemeFixture.colours);

  @override
  int removedByReturn(String line) {
    if (returnThrows) {
      throw StateError('the library panicked');
    }
    return returnRemoves[line] ?? 0;
  }

  @override
  TitleInsertion titleInsertion(int titleLength, String text) {
    if (returnThrows) {
      throw StateError('the library panicked');
    }
    return titleInsertions[(titleLength, text)] ??
        TitleInsertion(text: text, cut: false);
  }
}

/// Every command the core parks on its call over the network: the
/// device list, a revocation, a picture's bytes, and the account's
/// passphrase, repair, recovery kit and API key commands.
List<Command> _answeredByTheirCall() => [
  const Command.devices(),
  const Command.revokeDevice(deviceRowId: 'a-row'),
  const Command.attachmentBytes(hash: 'a-picture'),
  const Command.passphrase(),
  Command.setPassphrase(current: null, passphrase: _Handle()),
  Command.removePassphrase(current: _Handle()),
  const Command.restoreKeys(),
  const Command.recoveryKit(),
  const Command.apiKeys(),
  const Command.mintApiKey(),
  const Command.revokeApiKey(keyId: 'a-key'),
];

/// An API key as it crosses: a handle the test compares by identity.
final class _Handle implements SecretString {
  @override
  void dispose() {}

  @override
  bool get isDisposed => false;
}

/// A store nothing reaches: `start()` here never gets as far as asking.
final class _NoStore implements ShellSecureStore {
  @override
  Future<StoreEntry> read(String name) async =>
      const StoreEntry.value(value: null);

  @override
  Future<StoreWrite> write(String name, String value) async =>
      const StoreWrite.done();

  @override
  Future<StoreWrite> remove(String name) async => const StoreWrite.done();
}
