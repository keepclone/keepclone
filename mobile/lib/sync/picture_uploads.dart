import 'dart:async';

import 'package:logging/logging.dart';

import '../core/core_bindings.dart';
import '../core/core_client.dart';
import '../core/core_secrets.dart';
import '../core/core_sync.dart';
import '../core/core_uploads.dart';
import 'picture_upload_channel.dart';
import 'sync_words.dart';

final _logger = Logger('PictureUploads');

/// Carries picture uploads between the core and the platform, and reads
/// neither side's words (ADR-0014 §7, ADR-0021).
///
/// The core hands out orders and cancels them as events; this passes
/// them to the platform in the order they came. The platform brings
/// back answers; this passes each to the core and tells the platform it
/// was taken once the core answered `Done`. Which answer is a success,
/// a failure or a retry is the core's.
///
/// **One per core client, alive for the whole process**, built before
/// the first `Command.start`: a sign-out's cancel comes in the command
/// that ends the open phase, after anything inside that phase is gone.
///
/// **The report comes first in each opening.** [opened] sends the
/// platform's holdings as `Command.uploadsHeld`; an answer that came
/// before the core replied waits for that reply, and one the report
/// already carried is not sent again. The core writes nothing an answer
/// says before its report (`core/doc/architecture/attachments.md`).
///
/// **Every call to the platform and every command it sends go one at a
/// time, in the order they arose**, so a cancel never overtakes the
/// order it cancels.
final class PictureUploads {
  /// Starts listening at once. [reveal] is the one place an order's
  /// `Authorization` is read in Dart; [resumed] says whether the app is
  /// in front, which is when the sync screen says a failure and no
  /// notice is needed.
  PictureUploads({
    required CoreClient core,
    required PictureUploadPlatform platform,
    required bool Function() resumed,
    Future<String> Function(SecretString secret) reveal = plaintextOf,
  }) : _core = core,
       _platform = platform,
       _resumed = resumed,
       _reveal = reveal {
    _subscriptions = [
      core.events.listen(_followed),
      platform.answers.listen(_answered),
    ];
  }

  final CoreClient _core;
  final PictureUploadPlatform _platform;
  final bool Function() _resumed;
  final Future<String> Function(SecretString secret) _reveal;
  late final List<StreamSubscription<Object?>> _subscriptions;

  /// What runs after everything sent before it has answered.
  Future<void> _lane = Future.value();

  /// The current opening; a report for an earlier one ends nothing.
  var _opening = 0;

  /// Whether the current opening's report has been answered `Done`.
  var _reported = false;

  /// Answers that came before the current opening's report answered.
  final List<PlatformAnswer> _waiting = [];

  /// Whether [close] was called: nothing is sent from then on.
  var _closed = false;

  /// The account opened on this client: sends the report. Answers once
  /// it is answered, refused or could not be sent; a refusal is logged
  /// and the next opening sends it again.
  Future<void> opened() {
    if (_closed) {
      return Future.value();
    }
    final opening = ++_opening;
    _reported = false;
    return _inTurn('the report', () => _report(opening));
  }

  /// [client], with every attach it sends announced to the platform
  /// first (`PictureUploadPlatform.expect`). The screens send through
  /// it; the relay itself sends through its own client.
  ///
  /// The core hands an attach's order out only once the picture is
  /// sealed, which can end after the person pressed Home, and Android
  /// refuses to start the job then. An attach is sent from a visible
  /// screen, so the job is started at the send instead. The command
  /// itself goes on unchanged, and nothing here reads its reply.
  CoreClient watching(CoreClient client) =>
      _AttachWatchingClient(client, _attachSent);

  void _attachSent() {
    if (_closed) {
      return;
    }
    unawaited(
      _platform.expect().catchError((Object went) {
        _logger.warning('the platform expects no upload: ${went.runtimeType}');
      }),
    );
  }

  /// Stops listening; nothing more is sent to the core or the platform.
  /// For a client a start over replaced.
  Future<void> close() async {
    _closed = true;
    for (final subscription in _subscriptions) {
      await subscription.cancel();
    }
    _waiting.clear();
  }

  Future<void> _report(int opening) async {
    final held = await _platform.held();
    await _core.uploadsHeld(held);
    if (opening != _opening) {
      return;
    }
    _reported = true;
    final carried = {
      for (final entry in held)
        if (entry.answer != null) entry.address,
    };
    for (final address in carried) {
      await _platform.taken(address);
    }
    final waiting = List.of(_waiting);
    _waiting.clear();
    for (final answer in waiting) {
      if (!carried.contains(answer.address)) {
        await _passOn(answer);
      }
    }
  }

  void _followed(CoreEvent event) {
    switch (event) {
      case CoreEvent_UploadsOrdered(:final orders):
        unawaited(_inTurn('a hand-out', () => _handOut(orders)));
      case CoreEvent_UploadsCancelled(:final cancelled):
        _forgetWaiting(cancelled);
        unawaited(_inTurn('a cancel', () => _platform.cancel(cancelled)));
      default:
    }
  }

  /// Hands [orders] over with their tokens revealed. A platform that
  /// would not take them has not started their send, which the core
  /// reads as `notConnected`: the picture stays owed.
  Future<void> _handOut(List<UploadOrder> orders) async {
    final revealed = [
      for (final order in orders)
        RevealedOrder(order, await _reveal(order.authorization)),
    ];
    try {
      await _platform.handOut(revealed);
    } on Object catch (refusal) {
      _logger.warning(
        'the platform took no upload: ${refusal.runtimeType}; '
        '${orders.length} answered as not connected',
      );
      for (final order in orders) {
        _answered((
          address: order.address,
          answer: const UploadAnswer.notConnected(),
        ));
      }
      return;
    }
    _logger.info('handed ${orders.length} picture upload(s) to the platform');
  }

  void _answered(PlatformAnswer answer) {
    if (!_reported) {
      _waiting.add(answer);
      return;
    }
    unawaited(_inTurn('an answer', () => _passOn(answer)));
  }

  /// The core's reply to [answer], then `taken` on `Done`; on a refusal
  /// the platform keeps it for the next report.
  Future<void> _passOn(PlatformAnswer answer) async {
    final before = _resumed() ? null : await _statusOrNull();
    try {
      await _core.uploadAnswered(answer.address, answer.answer);
    } on Object catch (refusal) {
      _logger.warning(
        'an upload answer for ${answer.address} was not taken: $refusal',
      );
      return;
    }
    await _platform.taken(answer.address);
    if (before != null) {
      await _tellWhatNeedsThePerson(before);
    }
  }

  /// One notice, when the answer just taken left the account full or a
  /// note newly holding a picture too large — and the app is not in
  /// front to say it.
  Future<void> _tellWhatNeedsThePerson(Status before) async {
    final after = await _statusOrNull();
    final words = after == null ? null : failureWordsFor(before, after);
    if (words != null) {
      await _platform.showFailure(words);
    }
  }

  Future<Status?> _statusOrNull() async {
    try {
      return await _core.status();
    } on Object catch (refusal) {
      _logger.warning('no status for an upload notice: $refusal');
      return null;
    }
  }

  void _forgetWaiting(CancelledUploads cancelled) {
    switch (cancelled) {
      case CancelledUploads_Listed(:final addresses):
        _waiting.removeWhere((answer) => addresses.contains(answer.address));
      case CancelledUploads_Every():
        _waiting.clear();
    }
  }

  /// Runs [step] after every step before it, whatever they answered,
  /// unless the relay was closed by then; a step that throws is logged
  /// by [what] and its type alone, so no order's header, token or path
  /// reaches the log.
  Future<void> _inTurn(String what, Future<void> Function() step) {
    final done = _lane.then((_) => _closed ? null : step()).catchError((
      Object went,
    ) {
      _logger.warning('$what for picture uploads failed: ${went.runtimeType}');
    });
    _lane = done;
    return done;
  }
}

/// A [CoreClient] that calls [_attachSent] before it sends an attach,
/// and is the client it wraps in every other way.
final class _AttachWatchingClient implements CoreClient {
  _AttachWatchingClient(this._client, this._attachSent);

  final CoreClient _client;
  final void Function() _attachSent;

  @override
  Stream<CoreEvent> get events => _client.events;

  @override
  Sent send(Command command) {
    if (command case Command_Edit(operation: Operation_AttachPicture())) {
      _attachSent();
    }
    return _client.send(command);
  }

  @override
  int removedByReturn(String line) => _client.removedByReturn(line);

  @override
  TitleInsertion titleInsertion(int titleLength, String text) =>
      _client.titleInsertion(titleLength, text);
}

/// What the notice says when the account turned full, or a note joined
/// the too-large list, between [before] and [after]; `null` for any
/// other change. The sync screen's own words, so the two cannot drift.
/// A note already too large before says nothing again.
String? failureWordsFor(Status before, Status after) {
  if (before.accountState != AccountState.full &&
      after.accountState == AccountState.full) {
    return remedySentenceFor(Remedy.freeSpace);
  }
  final known = {
    for (final note in before.notesWithPicturesTooLarge) note.noteId,
  };
  final newly = after.notesWithPicturesTooLarge
      .where((note) => !known.contains(note.noteId))
      .fold(0, (count, note) => count + note.pictureCount);
  return newly == 0 ? null : picturesTooLargeFor(newly);
}
