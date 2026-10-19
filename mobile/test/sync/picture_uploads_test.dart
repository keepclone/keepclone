import 'dart:async';

import 'package:checks/checks.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/core/core_bindings.dart';
import 'package:keepclone/core/core_client.dart';
import 'package:keepclone/sync/picture_upload_channel.dart';
import 'package:keepclone/sync/picture_uploads.dart';
import 'package:logging/logging.dart';

import '../support/fake_core_client.dart';
import '../support/withholding_core.dart';
import 'status_fixture.dart';

/// The relay between the core's picture upload orders and the
/// platform that sends them: it reads neither side's words.
void main() {
  final orderA = _order('blob-a', token: 'token-a');
  final orderB = _order('blob-b', token: 'token-b');
  final orderC = _order('blob-c', token: 'token-c');
  final created = UploadAnswer.response(
    status: 201,
    body: Uint8List.fromList([123, 125]),
  );

  group('orders', () {
    test('reach the platform as the core built them, in order, with the '
        'Authorization revealed', () async {
      final run = _Run();

      run.core.raise(CoreEvent.uploadsOrdered(orders: [orderA, orderB]));
      run.core.raise(CoreEvent.uploadsOrdered(orders: [orderC]));
      await pumpEventQueue();

      check(
        run.platform.handedOut.map((it) => it.order),
      ).deepEquals([orderA, orderB, orderC]);
      check(
        run.platform.handedOut.map((it) => it.authorization),
      ).deepEquals(['Bearer token-a', 'Bearer token-b', 'Bearer token-c']);
    });

    test('a platform that will not take one answers it not connected, so '
        'the picture stays owed', () async {
      final run = _Run();
      run.platform.refusesHandOut = true;
      await run.relay.opened();

      run.core.raise(CoreEvent.uploadsOrdered(orders: [orderA]));
      await pumpEventQueue();

      check(run.answersSent).deepEquals([
        const Command.uploadAnswered(
          address: 'blob-a',
          answer: UploadAnswer.notConnected(),
        ),
      ]);
    });

    test('cross the channel with every field, the headers in their order '
        'and the token revealed', () {
      final channel = orderOnTheChannel(RevealedOrder(orderA, 'Bearer x'));

      check(channel).deepEquals({
        'address': 'blob-a',
        'url': 'https://notes.test/api/blobs/blob-a',
        'headers': [
          {'name': 'X-Keepclone-Api', 'value': '3'},
          {'name': 'Content-Type', 'value': 'application/octet-stream'},
        ],
        'authorization': 'Bearer x',
        'filePath': '/no-backup/outgoing/blob-a',
        'length': 4096,
        'connectMillis': 10000,
        'headersMillis': 60000,
        'bodyMillis': 10000,
      });
    });

    test('a cancel, some or every, reaches the platform', () async {
      final run = _Run();

      run.core.raise(
        const CoreEvent.uploadsCancelled(
          cancelled: CancelledUploads.listed(addresses: ['blob-a']),
        ),
      );
      run.core.raise(
        const CoreEvent.uploadsCancelled(cancelled: CancelledUploads.every()),
      );
      await pumpEventQueue();

      check(run.platform.cancelled).deepEquals([
        const CancelledUploads.listed(addresses: ['blob-a']),
        const CancelledUploads.every(),
      ]);
    });

    test("a sign-out's cancel reaches the platform although the open phase "
        'ends in that command', () async {
      final run = _Run();
      await run.relay.opened();
      run.core.raise(CoreEvent.uploadsOrdered(orders: [orderA]));

      run.core.raise(
        const CoreEvent.uploadsCancelled(cancelled: CancelledUploads.every()),
      );
      run.core.raise(const CoreEvent.phaseChanged(phase: Phase.noAccount()));
      await pumpEventQueue();

      check(
        run.platform.calls,
      ).deepEquals(['held', 'handOut blob-a', 'cancel every']);
    });
  });

  group('answers', () {
    test('reach the core unchanged, and the platform is told one was taken '
        'only once the core answered Done', () async {
      final run = _Run(
        withholds: (command) => command is Command_UploadAnswered,
      );
      await run.relay.opened();

      run.platform.answer('blob-a', created);
      await pumpEventQueue();
      check(run.answersSent).deepEquals([
        Command.uploadAnswered(address: 'blob-a', answer: created),
      ]);
      check(run.platform.calls).not((it) => it.contains('taken blob-a'));

      run.held.release();
      await pumpEventQueue();

      check(run.platform.calls.last).equals('taken blob-a');
    });

    test('a refused answer is not taken: the platform keeps it for the next '
        'report', () async {
      final run = _Run(
        answering: (command) => switch (command) {
          Command_UploadAnswered() => const Reply.refused(
            failure: Failure.internal(message: 'storage'),
          ),
          _ => FakeCoreClient.plainly(command),
        },
      );
      await run.relay.opened();

      run.platform.answer('blob-a', created);
      await pumpEventQueue();

      check(run.answersSent).length.equals(1);
      check(run.platform.calls).not((it) => it.contains('taken blob-a'));
    });
  });

  group('the report', () {
    test('is sent once per opening, with what the platform holds', () async {
      final run = _Run();
      run.platform.holding = [
        const HeldUpload(address: 'blob-a'),
        HeldUpload(address: 'blob-b', answer: created),
      ];

      await run.relay.opened();
      await run.relay.opened();

      check(run.core.commands.whereType<Command_UploadsHeld>()).deepEquals([
        Command_UploadsHeld(held: run.platform.holding),
        Command_UploadsHeld(held: run.platform.holding),
      ]);
    });

    test('goes before any answer: one that came first waits for its '
        'reply', () async {
      final run = _Run(withholds: (command) => command is Command_UploadsHeld);
      run.platform.answer('blob-a', created);
      await pumpEventQueue();
      check(run.answersSent).isEmpty();

      final reported = run.relay.opened();
      run.platform.answer('blob-b', created);
      await pumpEventQueue();
      check(run.answersSent).isEmpty();
      run.held.release();
      await reported;
      await pumpEventQueue();

      check(run.uploadCommands).deepEquals([
        'UploadsHeld',
        'UploadAnswered blob-a',
        'UploadAnswered blob-b',
      ]);
    });

    test('an answer it carried is taken and not sent again', () async {
      final run = _Run();
      run.platform.answer('blob-a', created);
      await pumpEventQueue();
      run.platform.holding = [HeldUpload(address: 'blob-a', answer: created)];

      await run.relay.opened();
      await pumpEventQueue();

      check(run.uploadCommands).deepEquals(['UploadsHeld']);
      check(run.platform.calls).deepEquals(['held', 'taken blob-a']);
    });

    test(
      'an answer waiting for it whose order was cancelled is dropped',
      () async {
        final run = _Run();
        run.platform.answer('blob-a', created);
        await pumpEventQueue();

        run.core.raise(
          const CoreEvent.uploadsCancelled(
            cancelled: CancelledUploads.listed(addresses: ['blob-a']),
          ),
        );
        await pumpEventQueue();
        await run.relay.opened();
        await pumpEventQueue();

        check(run.uploadCommands).deepEquals(['UploadsHeld']);
      },
    );

    test(
      'a refused report holds every answer until the next opening',
      () async {
        var refusing = true;
        final run = _Run(
          answering: (command) => switch (command) {
            Command_UploadsHeld() when refusing => const Reply.refused(
              failure: Failure.noAccount(),
            ),
            _ => FakeCoreClient.plainly(command),
          },
        );
        await run.relay.opened();
        run.platform.answer('blob-a', created);
        await pumpEventQueue();
        check(run.answersSent).isEmpty();

        refusing = false;
        await run.relay.opened();
        await pumpEventQueue();

        check(
          run.uploadCommands,
        ).deepEquals(['UploadsHeld', 'UploadsHeld', 'UploadAnswered blob-a']);
      },
    );
  });

  test('a relay over the client a start over made has its own, and the '
      "first client's closed relay sends nothing", () async {
    final first = _Run();
    final second = FakeCoreClient();
    addTearDown(second.close);
    final next = first.relayOver(second);

    await first.relay.close();
    await first.relay.opened();
    await next.opened();
    first.platform.answer('blob-a', created);
    second.raise(CoreEvent.uploadsOrdered(orders: [orderA]));
    await pumpEventQueue();

    check(first.uploadCommands).isEmpty();
    check(
      second.commands.map((it) => it.runtimeType.toString()),
    ).deepEquals(['Command_UploadsHeld', 'Command_UploadAnswered']);
    check(first.platform.handedOut).length.equals(1);
  });

  group('an attach sent through the watched client', () {
    test('tells the platform an order is coming before the core gets it, '
        'and reaches the core unchanged', () {
      late final _Run run;
      run = _Run(
        answering: (command) {
          run.platform.calls.add('sent ${command.runtimeType}');
          return FakeCoreClient.plainly(command);
        },
      );
      final screens = run.relay.watching(run.core);

      screens.send(_attach);

      check(run.platform.calls).deepEquals(['expect', 'sent Command_Edit']);
      check(run.core.commands).deepEquals([_attach]);
    });

    for (final other in [
      const Command.edit(
        noteId: 'note-1',
        operation: Operation.removeAttachment(hash: 'blob-a'),
        view: 1,
      ),
      const Command.transferPass(),
      const Command.status(),
    ]) {
      test('${other.runtimeType} tells the platform nothing', () {
        final run = _Run();
        final screens = run.relay.watching(run.core);

        screens.send(other);

        check(run.platform.calls).isEmpty();
        check(run.core.commands).deepEquals([other]);
      });
    }

    test('of a closed relay tells the platform nothing and still goes '
        'out', () async {
      final run = _Run();
      final screens = run.relay.watching(run.core);
      await run.relay.close();

      screens.send(_attach);

      check(run.platform.calls).isEmpty();
      check(run.core.commands).deepEquals([_attach]);
    });

    test('goes out even when the platform cannot be told', () {
      final run = _Run();
      run.platform.refusesExpect = true;
      final screens = run.relay.watching(run.core);

      screens.send(_attach);

      check(run.core.commands).deepEquals([_attach]);
    });
  });

  group('the failure notice, while the app is not in front', () {
    test('says the account is out of storage when an answer filled '
        'it', () async {
      final run = _Run.changing(
        after: aStatus(accountState: AccountState.full),
      );
      await run.relay.opened();

      run.platform.answer('blob-a', _insufficientStorage);
      await pumpEventQueue();

      check(
        run.platform.notices,
      ).deepEquals(['Your account is out of storage.']);
    });

    test('says how many pictures are too large when an answer added a '
        'note to that list', () async {
      final run = _Run.changing(
        before: aStatus(notesWithPicturesTooLarge: [_tooLarge('note-1', 1)]),
        after: aStatus(
          notesWithPicturesTooLarge: [
            _tooLarge('note-1', 1),
            _tooLarge('note-2', 2),
          ],
        ),
      );
      await run.relay.opened();

      run.platform.answer('blob-a', _tooLargeAnswer);
      await pumpEventQueue();

      check(run.platform.notices).deepEquals([
        '2 pictures are too large for this server. Delete them from their '
            'note.',
      ]);
    });

    for (final quiet in _quietAnswers) {
      test('says nothing for ${quiet.what}', () async {
        final run = _Run.changing(
          before: quiet.before,
          after: quiet.after,
          resumed: quiet.resumed,
          refusingAnswers: quiet.refused,
        );
        await run.relay.opened();

        run.platform.answer('blob-a', quiet.answer);
        await pumpEventQueue();

        check(run.platform.notices).isEmpty();
      });
    }
  });

  test('no log line carries an order header, its token, its address on '
      'the server or its file', () async {
    final records = <LogRecord>[];
    final listening = Logger.root.onRecord.listen(records.add);
    addTearDown(listening.cancel);
    final run = _Run(
      answering: (command) => switch (command) {
        Command_UploadAnswered() => const Reply.refused(
          failure: Failure.internal(message: 'storage'),
        ),
        _ => FakeCoreClient.plainly(command),
      },
    );
    await run.relay.opened();
    run.core.raise(CoreEvent.uploadsOrdered(orders: [orderA]));
    await pumpEventQueue();
    run.platform.refusesHandOut = true;
    run.core.raise(CoreEvent.uploadsOrdered(orders: [orderB]));
    run.platform.answer('blob-a', created);
    await pumpEventQueue();

    final logged = records.map((it) => it.message).join('\n');
    check(records).isNotEmpty();
    for (final secret in [
      'token-a',
      'token-b',
      'application/octet-stream',
      'https://notes.test',
      '/no-backup/outgoing',
    ]) {
      check(logged).not((it) => it.contains(secret));
    }
  });
}

/// A relay over a fake core and a fake platform, built as `main` builds
/// one.
final class _Run {
  /// [withholds] picks the commands whose answers the relay's core
  /// holds until [held] lets them through.
  _Run({
    Reply Function(Command command)? answering,
    bool Function()? resumed,
    bool Function(Command command) withholds = WithholdingCore.nothing,
  }) : core = FakeCoreClient(answering: answering),
       _resumed = resumed ?? (() => true) {
    addTearDown(core.close);
    held = WithholdingCore(core, withholds: withholds);
    relay = relayOver(held);
  }

  /// A run whose core answers [before] to every `Status` until an
  /// answer is taken, and [after] from then on, with the app away
  /// unless [resumed].
  factory _Run.changing({
    Status? before,
    required Status after,
    bool resumed = false,
    bool refusingAnswers = false,
  }) {
    var answered = false;
    return _Run(
      resumed: () => resumed,
      answering: (command) => switch (command) {
        Command_Status() => Reply.status(
          status: answered ? after : before ?? aStatus(),
        ),
        Command_UploadAnswered() when refusingAnswers => const Reply.refused(
          failure: Failure.internal(message: 'storage'),
        ),
        Command_UploadAnswered() => _answeredDone(() => answered = true),
        _ => FakeCoreClient.plainly(command),
      },
    );
  }

  final FakeCoreClient core;
  late final WithholdingCore<FakeCoreClient> held;
  final bool Function() _resumed;
  final platform = _FakePlatform();
  late final PictureUploads relay;

  PictureUploads relayOver(CoreClient client) => PictureUploads(
    core: client,
    platform: platform,
    resumed: _resumed,
    reveal: (secret) async => (secret as _Token).plaintext,
  );

  /// Every answer this run's core was sent.
  List<Command> get answersSent =>
      core.commands.whereType<Command_UploadAnswered>().toList();

  /// The two upload commands this run's core was sent, in order, by
  /// name and the address an answer names.
  List<String> get uploadCommands => [
    for (final command in core.commands)
      if (command is Command_UploadsHeld)
        'UploadsHeld'
      else if (command case Command_UploadAnswered(:final address))
        'UploadAnswered $address',
  ];
}

Reply _answeredDone(void Function() then) {
  then();
  return const Reply.done();
}

/// The platform, as a test writes it: what it was handed and asked, in
/// order, and what it holds.
final class _FakePlatform implements PictureUploadPlatform {
  final List<String> calls = [];
  final List<RevealedOrder> handedOut = [];
  final List<CancelledUploads> cancelled = [];
  final List<String> notices = [];
  List<HeldUpload> holding = [];
  var refusesHandOut = false;
  var refusesExpect = false;
  final _answers = StreamController<PlatformAnswer>.broadcast();

  void answer(String address, UploadAnswer answer) =>
      _answers.add((address: address, answer: answer));

  @override
  Stream<PlatformAnswer> get answers => _answers.stream;

  @override
  Future<String> outgoingDirectory() async => '/no-backup/outgoing';

  @override
  Future<void> expect() async {
    if (refusesExpect) {
      throw PlatformException(code: 'refused');
    }
    calls.add('expect');
  }

  @override
  Future<void> handOut(List<RevealedOrder> orders) async {
    if (refusesHandOut) {
      throw PlatformException(code: 'refused');
    }
    handedOut.addAll(orders);
    calls.add('handOut ${orders.map((it) => it.order.address).join(',')}');
  }

  @override
  Future<void> cancel(CancelledUploads cancelled) async {
    this.cancelled.add(cancelled);
    calls.add(switch (cancelled) {
      CancelledUploads_Listed(:final addresses) => 'cancel $addresses',
      CancelledUploads_Every() => 'cancel every',
    });
  }

  @override
  Future<List<HeldUpload>> held() async {
    calls.add('held');
    return holding;
  }

  @override
  Future<void> taken(String address) async => calls.add('taken $address');

  @override
  Future<void> showFailure(String words) async => notices.add(words);
}

/// A token as it crosses, with the plaintext kept for the fake reveal.
final class _Token implements SecretString {
  _Token(this.plaintext);

  final String plaintext;

  @override
  void dispose() {}

  @override
  bool get isDisposed => false;
}

/// A picture put on a note, as the editor sends it.
final _attach = Command.edit(
  noteId: 'note-1',
  operation: Operation.attachPicture(
    bytes: Uint8List.fromList([1, 2, 3]),
    width: 1,
    height: 1,
    mime: 'image/jpeg',
  ),
  view: 1,
);

UploadOrder _order(String address, {required String token}) => UploadOrder(
  address: address,
  url: 'https://notes.test/api/blobs/$address',
  headers: const [
    OrderHeader(name: 'X-Keepclone-Api', value: '3'),
    OrderHeader(name: 'Content-Type', value: 'application/octet-stream'),
  ],
  authorization: _Token('Bearer $token'),
  filePath: '/no-backup/outgoing/$address',
  length: 4096,
  bounds: const OrderBounds(
    connectMillis: 10000,
    headersMillis: 60000,
    bodyMillis: 10000,
  ),
);

NoteWithPicturesTooLarge _tooLarge(String noteId, int pictures) =>
    NoteWithPicturesTooLarge(noteId: noteId, pictureCount: pictures);

final _insufficientStorage = UploadAnswer.response(
  status: 507,
  body: Uint8List(0),
);

final _tooLargeAnswer = UploadAnswer.response(status: 413, body: Uint8List(0));

/// Answers that leave the person nothing to do, or that the sync screen
/// says because the app is in front.
final _quietAnswers =
    <
      ({
        String what,
        UploadAnswer answer,
        Status? before,
        Status after,
        bool resumed,
        bool refused,
      })
    >[
      (
        what: 'no connection',
        answer: const UploadAnswer.notConnected(),
        before: null,
        after: aStatus(),
        resumed: false,
        refused: false,
      ),
      (
        what: 'a server error',
        answer: UploadAnswer.response(status: 503, body: Uint8List(0)),
        before: null,
        after: aStatus(),
        resumed: false,
        refused: false,
      ),
      (
        what: 'an answer the core refused',
        answer: _insufficientStorage,
        before: null,
        after: aStatus(accountState: AccountState.full),
        resumed: false,
        refused: true,
      ),
      (
        what: 'an account that filled while the app is in front',
        answer: _insufficientStorage,
        before: null,
        after: aStatus(accountState: AccountState.full),
        resumed: true,
        refused: false,
      ),
      (
        what: 'an account already full',
        answer: _insufficientStorage,
        before: aStatus(accountState: AccountState.full),
        after: aStatus(accountState: AccountState.full),
        resumed: false,
        refused: false,
      ),
      (
        what: 'a note already too large that gained another picture',
        answer: _tooLargeAnswer,
        before: aStatus(notesWithPicturesTooLarge: [_tooLarge('note-1', 1)]),
        after: aStatus(notesWithPicturesTooLarge: [_tooLarge('note-1', 2)]),
        resumed: false,
        refused: false,
      ),
    ];
