import 'dart:async';

import 'package:checks/checks.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/core/network/api_client.dart';
import 'package:keepclone/sync/domain/account_storage.dart';
import 'package:keepclone/sync/domain/attachment_transfers.dart';
import 'package:keepclone/sync/domain/sync_activation.dart';
import 'package:keepclone/sync/domain/sync_codec.dart';
import 'package:keepclone/sync/domain/sync_engine.dart';
import 'package:keepclone/sync/domain/sync_outcome.dart';
import 'package:keepclone/sync/domain/sync_scheduler.dart';
import 'package:logging/logging.dart';

/// An engine that takes as long as the test says and fails how the test
/// says, so the scheduler can be exercised without a network, a database or
/// a widget tree -- which is the whole point of extracting it.
class _FakeEngine implements SyncEngine {
  _FakeEngine({this.duration = Duration.zero, this.throws});

  final Duration duration;
  final Object? throws;

  int flushes = 0;

  @override
  bool get reachedEndOfLog => true;

  @override
  Future<void> flush() async {
    flushes++;
    if (duration > Duration.zero) await Future<void>.delayed(duration);
    final error = throws;
    if (error != null) throw error;
  }
}

/// A transfer pass that takes as long as the test says, or never ends, and
/// counts what the scheduler asked of it.
class _FakeTransfers implements AttachmentTransfers {
  _FakeTransfers({this.duration = Duration.zero, this.endless = false});

  final Duration duration;

  /// A pass whose request never answers, standing in for an upload the
  /// network holds for as long as it likes.
  final bool endless;

  int runs = 0;
  int cancels = 0;
  int askedForEveryWantedNow = 0;

  @override
  Future<void> run() async {
    if (runs == 0) retriedBeforeRunning = retriedTooLargeOnce > 0;
    runs++;
    if (endless) return Completer<void>().future;
    if (duration > Duration.zero) await Future<void>.delayed(duration);
  }

  @override
  void cancel() => cancels++;

  @override
  void askForEveryWantedNow() => askedForEveryWantedNow++;

  @override
  void retryTooLargeOnce() => retriedTooLargeOnce++;

  int retriedTooLargeOnce = 0;

  /// Whether the first run had been asked to retry too-large pictures by the
  /// time it started.
  bool retriedBeforeRunning = false;
}

/// An account's storage that counts what the scheduler asked of it and reads
/// nothing.
class _FakeStorage implements AccountStorage {
  int tries = 0;
  int reads = 0;

  @override
  bool get isFull => false;

  @override
  AccountStorageFigure? get figure => null;

  @override
  void tryOnce() => tries++;

  @override
  Future<void> refused() async {}

  @override
  Future<bool> mayAddBytes() async => true;

  @override
  Future<void> freed() async {}

  @override
  Future<void> read() async => reads++;
}

/// A scheduler with its activation stream, its outcomes and its log records
/// collected.
///
/// The log is read from [Logger.root] rather than from the scheduler's own
/// logger because `package:logging` publishes to the root only, while
/// `hierarchicalLoggingEnabled` is false.
class _Harness {
  /// [async] is passed only by a test that asks the scheduler what time it
  /// is. `fake_async` moves timers, not `DateTime.now`, so the clock has to
  /// be read from its elapsed duration or the two disagree.
  _Harness({Duration interval = const Duration(seconds: 5), FakeAsync? async}) {
    scheduler = SyncScheduler(
      activation: activations.stream,
      interval: interval,
      now: async == null ? DateTime.now : () => epoch.add(async.elapsed),
      logger: Logger(_loggerName),
    );
    _outcomes = scheduler.outcomes.listen(outcomes.add);
    _records = Logger.root.onRecord
        .where((record) => record.loggerName == _loggerName)
        .listen(logged.add);
  }

  static const _loggerName = 'test.SyncScheduler';

  final activations = StreamController<SyncActivation>();
  final outcomes = <SyncOutcome>[];
  final logged = <LogRecord>[];

  late final SyncScheduler scheduler;
  late final StreamSubscription<SyncOutcome> _outcomes;
  late final StreamSubscription<LogRecord> _records;

  int releases = 0;
  int blobsClosed = 0;

  Iterable<LogRecord> get severe =>
      logged.where((record) => record.level == Level.SEVERE);

  void activate(
    SyncEngine engine, {
    AttachmentTransfers? transfers,
    AccountStorage? storage,
  }) => activations.add(
    SyncActive(
      engine: engine,
      transfers: transfers ?? _FakeTransfers(),
      storage: storage ?? _FakeStorage(),
      release: () async => releases++,
      closeBlobs: () async => blobsClosed++,
    ),
  );

  void suspend() => activations.add(const SyncSuspended());

  /// Tears down inside the fake clock, so the teardown's own awaits resolve.
  void disposeWith(FakeAsync async) {
    unawaited(_close());
    async.elapse(const Duration(minutes: 1));
  }

  Future<void> _close() async {
    await scheduler.dispose();
    await _outcomes.cancel();
    await _records.cancel();
    await activations.close();
  }
}

/// Where a faked clock starts, so an instant the scheduler names can be
/// compared against one the test wrote down.
final epoch = DateTime.utc(2026, 8, 19, 12);

void main() {
  test('there is no next attempt while there is no loop', () {
    fakeAsync((async) {
      final harness = _Harness(async: async);

      check(harness.scheduler.nextAttemptAt).isNull();

      harness.disposeWith(async);
    });
  });

  test('the next attempt is one interval past the last firing', () {
    fakeAsync((async) {
      final harness = _Harness(async: async);
      harness.activate(_FakeEngine());
      async.flushMicrotasks();

      // The loop has just started, so the first firing is an interval out.
      check(harness.scheduler.nextAttemptAt) //
          .equals(epoch.add(const Duration(seconds: 5)));

      async.elapse(const Duration(seconds: 5));
      async.flushMicrotasks();

      check(harness.scheduler.nextAttemptAt) //
          .equals(epoch.add(const Duration(seconds: 10)));

      harness.disposeWith(async);
    });
  });

  test('a suspended scheduler names no next attempt', () {
    fakeAsync((async) {
      final harness = _Harness(async: async);
      harness.activate(_FakeEngine());
      async.flushMicrotasks();

      harness.suspend();
      async.flushMicrotasks();

      check(harness.scheduler.nextAttemptAt).isNull();

      harness.disposeWith(async);
    });
  });

  test('a throwing sync step is logged and published, not swallowed', () {
    fakeAsync((async) {
      final harness = _Harness();
      harness.activate(
        _FakeEngine(throws: const SyncCodecException('no keys loaded')),
      );
      async.flushMicrotasks();

      async.elapse(const Duration(seconds: 5));
      async.flushMicrotasks();

      check(harness.outcomes.length).equals(1);
      check(harness.outcomes.first).isA<SyncFailed>();
      check(harness.severe.length).equals(1);

      harness.disposeWith(async);
    });
  });

  test('an unreachable server is not reported as a failure', () {
    fakeAsync((async) {
      final harness = _Harness();
      harness.activate(
        _FakeEngine(
          throws: const ApiException(message: 'could not reach the server'),
        ),
      );
      async.flushMicrotasks();

      async.elapse(const Duration(seconds: 5));
      async.flushMicrotasks();

      check(harness.outcomes.first).isA<SyncUnreachable>();
      check(harness.severe).isEmpty();

      harness.disposeWith(async);
    });
  });

  test('a refused token is published quietly; auth has already acted', () {
    fakeAsync((async) {
      final harness = _Harness();
      harness.activate(
        _FakeEngine(throws: const SessionRejected(message: 'invalid_token')),
      );
      async.flushMicrotasks();

      async.elapse(const Duration(seconds: 5));
      async.flushMicrotasks();

      check(harness.outcomes.first).isA<SyncSessionRejected>();
      check(harness.severe).isEmpty();

      harness.disposeWith(async);
    });
  });

  test('content the server will never accept is not a defect', () {
    // The permanent axis: the request was fine and the answer was "never",
    // so the rows the engine held are the story rather than a stack trace
    // (`doc/adr/0028-outbox-gate.md` §3).
    fakeAsync((async) {
      final harness = _Harness();
      harness.activate(
        _FakeEngine(
          throws: const ApiException(message: 'too large', statusCode: 400),
        ),
      );
      async.flushMicrotasks();

      async.elapse(const Duration(seconds: 5));
      async.flushMicrotasks();

      check(harness.outcomes.first).isA<SyncRejected>();
      check(harness.severe).isEmpty();

      harness.disposeWith(async);
    });
  });

  test('a client below the API floor is told to update, not blamed', () {
    // Neither temporary nor permanent: it blames no queued row, and the
    // queue drains after the upgrade
    // (`doc/adr/0029-api-version-negotiation.md` §4).
    fakeAsync((async) {
      final harness = _Harness();
      harness.activate(
        _FakeEngine(
          throws: const ApiException(message: 'too old', statusCode: 426),
        ),
      );
      async.flushMicrotasks();

      async.elapse(const Duration(seconds: 5));
      async.flushMicrotasks();

      check(harness.outcomes.first).isA<SyncUpdateRequired>();
      check(harness.severe).isEmpty();

      harness.disposeWith(async);
    });
  });

  test('the loop stops after a 426 rather than provoking it every tick', () {
    // Nothing this process can do changes the answer, so retrying would
    // reproduce the identical refusal forever
    // (`doc/adr/0029-api-version-negotiation.md` §4).
    fakeAsync((async) {
      final harness = _Harness();
      final engine = _FakeEngine(
        throws: const ApiException(message: 'too old', statusCode: 426),
      );
      harness.activate(engine);
      async.flushMicrotasks();

      async.elapse(const Duration(minutes: 5));
      async.flushMicrotasks();

      check(engine.flushes).equals(1);
      check(harness.scheduler.updateRequired.value).isTrue();
      check(harness.outcomes.whereType<SyncUpdateRequired>().length).equals(1);

      harness.disposeWith(async);
    });
  });

  test('a requested sync below the floor reports the precondition, and pushes '
      'nothing', () {
    // The user pressing "sync now" cannot fix it either, and telling them
    // "update the app" beats a second identical refusal.
    fakeAsync((async) {
      final harness = _Harness();
      final engine = _FakeEngine(
        throws: const ApiException(message: 'too old', statusCode: 426),
      );
      harness.activate(engine);
      async.flushMicrotasks();
      async.elapse(const Duration(seconds: 5));
      async.flushMicrotasks();

      SyncOutcome? requested;
      unawaited(harness.scheduler.syncNow().then((it) => requested = it));
      async.flushMicrotasks();

      check(engine.flushes).equals(1);
      check(requested)
          .isNotNull()
          .isA<SyncSkipped>()
          .has((skip) => skip.reason, 'reason')
          .equals(SyncSkipReason.updateRequired);

      harness.disposeWith(async);
    });
  });

  test('re-enrolling clears the floor, which may belong to another server', () {
    fakeAsync((async) {
      final harness = _Harness();
      harness.activate(
        _FakeEngine(
          throws: const ApiException(message: 'too old', statusCode: 426),
        ),
      );
      async.flushMicrotasks();
      async.elapse(const Duration(seconds: 5));
      async.flushMicrotasks();

      final elsewhere = _FakeEngine();
      harness.activate(elsewhere);
      async.flushMicrotasks();
      async.elapse(const Duration(seconds: 5));
      async.flushMicrotasks();

      check(harness.scheduler.updateRequired.value).isFalse();
      check(elsewhere.flushes).equals(1);

      harness.disposeWith(async);
    });
  });

  test('a server that is merely broken is reported as before', () {
    // Temporary behaviour is unchanged by the permanent axis: a 5xx is a
    // defect from this side and the rows stay queued for the next tick.
    fakeAsync((async) {
      final harness = _Harness();
      harness.activate(
        _FakeEngine(
          throws: const ApiException(message: 'oops', statusCode: 500),
        ),
      );
      async.flushMicrotasks();

      async.elapse(const Duration(seconds: 5));
      async.flushMicrotasks();

      check(harness.outcomes.first).isA<SyncFailed>();

      harness.disposeWith(async);
    });
  });

  test('a 401 the boundary did not raise is an ordinary failure', () {
    // The status code alone means nothing here. Only `ApiClient` knows
    // whether a token was sent, so a bare 401 reaching the classifier is a
    // defect rather than a revocation, and must not pass for one.
    fakeAsync((async) {
      final harness = _Harness();
      harness.activate(
        _FakeEngine(throws: const ApiException(message: 'no', statusCode: 401)),
      );
      async.flushMicrotasks();

      async.elapse(const Duration(seconds: 5));
      async.flushMicrotasks();

      check(harness.outcomes.first).isA<SyncFailed>();

      harness.disposeWith(async);
    });
  });

  test('a flush slower than the interval produces one flush, not two', () {
    fakeAsync((async) {
      final harness = _Harness();
      final engine = _FakeEngine(duration: const Duration(seconds: 12));
      harness.activate(engine);
      async.flushMicrotasks();

      // Ticks at 5s and 10s; the first flush is still running at both.
      async.elapse(const Duration(seconds: 11));

      check(engine.flushes).equals(1);
      check(
        harness.outcomes.whereType<SyncSkipped>().map((it) => it.reason),
      ).deepEquals([SyncSkipReason.alreadyRunning]);

      harness.disposeWith(async);
    });
  });

  test('a requested sync joins the flush in flight rather than starting a '
      'second', () {
    fakeAsync((async) {
      final harness = _Harness();
      final engine = _FakeEngine(duration: const Duration(seconds: 12));
      harness.activate(engine);
      async.flushMicrotasks();
      async.elapse(const Duration(seconds: 5));

      SyncOutcome? requested;
      unawaited(harness.scheduler.syncNow().then((it) => requested = it));
      // Past the flush that was already running, but short of the tick
      // after it, which would legitimately start a second one.
      async.elapse(const Duration(seconds: 13));

      check(engine.flushes).equals(1);
      check(requested).isNotNull().isA<SyncCompleted>();

      harness.disposeWith(async);
    });
  });

  test('a suspension stops the loop and a later activation restarts it', () {
    fakeAsync((async) {
      final harness = _Harness();
      final first = _FakeEngine();
      harness.activate(first);
      async.flushMicrotasks();
      async.elapse(const Duration(seconds: 5));

      harness.suspend();
      async.flushMicrotasks();
      async.elapse(const Duration(seconds: 30));

      check(first.flushes).equals(1);
      check(harness.releases).equals(1);

      final second = _FakeEngine();
      harness.activate(second);
      async.flushMicrotasks();
      async.elapse(const Duration(seconds: 5));

      check(second.flushes).equals(1);

      harness.disposeWith(async);
    });
  });

  test('an outcome arriving after the stack was released is dropped', () {
    fakeAsync((async) {
      final harness = _Harness();
      harness.activate(
        _FakeEngine(
          duration: const Duration(seconds: 10),
          throws: StateError('record ids need the account keys'),
        ),
      );
      async.flushMicrotasks();
      async.elapse(const Duration(seconds: 5));

      harness.suspend();
      async.flushMicrotasks();
      async.elapse(const Duration(seconds: 30));

      // The flush belonged to a session that has since gone: reporting it
      // would blame the user for a failure nobody is in a position to fix.
      check(harness.outcomes).isEmpty();
      check(harness.severe).isEmpty();

      harness.disposeWith(async);
    });
  });

  test('dispose does not complete while a flush is still in flight', () {
    fakeAsync((async) {
      final harness = _Harness();
      harness.activate(_FakeEngine(duration: const Duration(seconds: 10)));
      async.flushMicrotasks();
      async.elapse(const Duration(seconds: 5));

      var disposed = false;
      unawaited(harness.scheduler.dispose().then((_) => disposed = true));

      async.elapse(const Duration(seconds: 4));
      check(disposed).isFalse();

      async.elapse(const Duration(seconds: 10));
      check(disposed).isTrue();
      check(harness.releases).equals(1);

      harness.disposeWith(async);
    });
  });

  group('the transfer pass', () {
    test('a tick starts one beside the flush', () {
      fakeAsync((async) {
        final harness = _Harness();
        final engine = _FakeEngine();
        final transfers = _FakeTransfers();
        harness.activate(engine, transfers: transfers);
        async.flushMicrotasks();

        async.elapse(const Duration(seconds: 5));

        check(engine.flushes).equals(1);
        check(transfers.runs).equals(1);

        harness.disposeWith(async);
      });
    });

    test('a tick during a long upload still flushes, and starts no second '
        'pass', () {
      fakeAsync((async) {
        final harness = _Harness();
        final engine = _FakeEngine();
        final transfers = _FakeTransfers(duration: const Duration(seconds: 12));
        harness.activate(engine, transfers: transfers);
        async.flushMicrotasks();

        // Ticks at 5s and 10s; the pass that started at 5s is still running.
        async.elapse(const Duration(seconds: 11));

        check(engine.flushes).equals(2);
        check(transfers.runs).equals(1);
        check(
          harness.outcomes.whereType<SyncSkipped>().map((it) => it.reason),
        ).isEmpty();

        harness.disposeWith(async);
      });
    });

    test('a tick during a long flush still starts the next pass', () {
      fakeAsync((async) {
        final harness = _Harness();
        final engine = _FakeEngine(duration: const Duration(seconds: 12));
        final transfers = _FakeTransfers();
        harness.activate(engine, transfers: transfers);
        async.flushMicrotasks();

        async.elapse(const Duration(seconds: 11));

        check(engine.flushes).equals(1);
        check(transfers.runs).equals(2);

        harness.disposeWith(async);
      });
    });

    test('a requested sync starts one and asks for every wanted picture '
        'now, before it runs', () {
      fakeAsync((async) {
        final harness = _Harness();
        final transfers = _FakeTransfers();
        harness.activate(_FakeEngine(), transfers: transfers);
        async.flushMicrotasks();

        unawaited(harness.scheduler.syncNow());
        async.flushMicrotasks();

        check(transfers.askedForEveryWantedNow).equals(1);
        check(transfers.runs).equals(1);

        harness.disposeWith(async);
      });
    });

    test('a requested sync leaves a full account for its attempt and lets '
        'too-large pictures go once, before the pass runs', () {
      fakeAsync((async) {
        final harness = _Harness();
        final transfers = _FakeTransfers();
        final storage = _FakeStorage();
        harness.activate(
          _FakeEngine(duration: const Duration(seconds: 1)),
          transfers: transfers,
          storage: storage,
        );
        async.flushMicrotasks();

        unawaited(harness.scheduler.syncNow());
        async.flushMicrotasks();

        check(storage.tries).equals(1);
        check(transfers.retriedTooLargeOnce).equals(1);
        check(transfers.retriedBeforeRunning).isTrue();
        // Not while the flush is out: only once it is over.
        check(storage.reads).equals(0);

        async.elapse(const Duration(seconds: 1));
        check(storage.reads).equals(1);

        harness.disposeWith(async);
      });
    });

    test('a tick neither tries once nor reads storage', () {
      fakeAsync((async) {
        final harness = _Harness();
        final transfers = _FakeTransfers();
        final storage = _FakeStorage();
        harness.activate(_FakeEngine(), transfers: transfers, storage: storage);
        async.flushMicrotasks();

        async.elapse(const Duration(seconds: 16));

        check(transfers.runs).equals(3);
        check(storage.tries).equals(0);
        check(storage.reads).equals(0);
        check(transfers.retriedTooLargeOnce).equals(0);

        harness.disposeWith(async);
      });
    });

    test('a requested sync that met a refused session reads nothing '
        'after it', () {
      fakeAsync((async) {
        final harness = _Harness();
        final storage = _FakeStorage();
        harness.activate(
          _FakeEngine(throws: const SessionRejected(message: 'revoked')),
          storage: storage,
        );
        async.flushMicrotasks();

        unawaited(harness.scheduler.syncNow());
        async.flushMicrotasks();

        check(storage.reads).equals(0);

        harness.disposeWith(async);
      });
    });

    test('a flush asked for on the way out starts none', () {
      fakeAsync((async) {
        final harness = _Harness();
        final engine = _FakeEngine();
        final transfers = _FakeTransfers();
        harness.activate(engine, transfers: transfers);
        async.flushMicrotasks();

        unawaited(harness.scheduler.flushNow());
        async.flushMicrotasks();

        check(engine.flushes).equals(1);
        check(transfers.runs).equals(0);
        check(transfers.askedForEveryWantedNow).equals(0);

        harness.disposeWith(async);
      });
    });

    test('none starts below the API floor', () {
      fakeAsync((async) {
        final harness = _Harness();
        final transfers = _FakeTransfers();
        harness.activate(
          _FakeEngine(
            throws: const ApiException(message: 'too old', statusCode: 426),
          ),
          transfers: transfers,
        );
        async.flushMicrotasks();
        async.elapse(const Duration(seconds: 5));
        check(transfers.runs).equals(1);

        unawaited(harness.scheduler.syncNow());
        async.elapse(const Duration(seconds: 30));

        check(transfers.runs).equals(1);

        harness.disposeWith(async);
      });
    });

    test('a release cancels the pass in flight and does not wait for it', () {
      fakeAsync((async) {
        final harness = _Harness();
        final transfers = _FakeTransfers(endless: true);
        harness.activate(_FakeEngine(), transfers: transfers);
        async.flushMicrotasks();
        async.elapse(const Duration(seconds: 5));

        harness.suspend();
        async.flushMicrotasks();

        check(transfers.cancels).equals(1);
        check(harness.releases).equals(1);

        harness.disposeWith(async);
      });
    });

    test('and the next stack starts a pass of its own although the cancelled '
        'one never finished', () {
      fakeAsync((async) {
        final harness = _Harness();
        harness.activate(
          _FakeEngine(),
          transfers: _FakeTransfers(endless: true),
        );
        async.flushMicrotasks();
        async.elapse(const Duration(seconds: 5));
        harness.suspend();
        async.flushMicrotasks();

        final next = _FakeTransfers();
        harness.activate(_FakeEngine(), transfers: next);
        async.flushMicrotasks();
        async.elapse(const Duration(seconds: 5));

        check(next.runs).equals(1);

        harness.disposeWith(async);
      });
    });

    test('dispose does not wait for a pass that never ends', () {
      fakeAsync((async) {
        final harness = _Harness();
        final transfers = _FakeTransfers(endless: true);
        harness.activate(_FakeEngine(), transfers: transfers);
        async.flushMicrotasks();
        async.elapse(const Duration(seconds: 5));

        var disposed = false;
        unawaited(harness.scheduler.dispose().then((_) => disposed = true));
        async.flushMicrotasks();

        check(disposed).isTrue();
        check(transfers.cancels).equals(1);

        harness.disposeWith(async);
      });
    });
  });

  group('the cut-off a sign-out asks for', () {
    test('releases the stack before the flush and the pass in flight have '
        'finished, and completes once both have', () {
      fakeAsync((async) {
        final harness = _Harness();
        harness.activate(
          _FakeEngine(duration: const Duration(seconds: 10)),
          transfers: _FakeTransfers(duration: const Duration(seconds: 12)),
        );
        async.flushMicrotasks();
        // The tick at 5 s starts a flush until 15 s and a pass until 17 s.
        async.elapse(const Duration(seconds: 5));

        var cutOff = false;
        unawaited(harness.scheduler.cutOff().then((_) => cutOff = true));
        async.flushMicrotasks();

        // Released first: in the app that closes the client, which is what
        // lets both unwind without the server.
        check(harness.releases).equals(1);
        check(harness.blobsClosed).equals(1);
        check(cutOff).isFalse();

        async.elapse(const Duration(seconds: 11));
        check(cutOff).isFalse();

        async.elapse(const Duration(seconds: 2));
        check(cutOff).isTrue();

        harness.disposeWith(async);
      });
    });

    test('closes the stack\'s blobs, which a release does not', () {
      fakeAsync((async) {
        final harness = _Harness();
        harness.activate(_FakeEngine());
        async.flushMicrotasks();
        harness.suspend();
        async.flushMicrotasks();
        check(harness.blobsClosed).equals(0);

        harness.activate(_FakeEngine());
        async.flushMicrotasks();
        unawaited(harness.scheduler.cutOff());
        async.flushMicrotasks();

        check(harness.blobsClosed).equals(1);

        harness.disposeWith(async);
      });
    });

    test('with nothing running, completes at once', () {
      fakeAsync((async) {
        final harness = _Harness();
        harness.activate(_FakeEngine());
        async.flushMicrotasks();

        var cutOff = false;
        unawaited(harness.scheduler.cutOff().then((_) => cutOff = true));
        async.flushMicrotasks();

        check(cutOff).isTrue();
        check(harness.releases).equals(1);

        harness.disposeWith(async);
      });
    });

    test('leaves no loop, and a requested sync reports the '
        'precondition', () {
      fakeAsync((async) {
        final harness = _Harness();
        final engine = _FakeEngine();
        final transfers = _FakeTransfers();
        harness.activate(engine, transfers: transfers);
        async.flushMicrotasks();

        unawaited(harness.scheduler.cutOff());
        async.elapse(const Duration(seconds: 30));
        SyncOutcome? requested;
        unawaited(harness.scheduler.syncNow().then((it) => requested = it));
        async.flushMicrotasks();

        check(engine.flushes).equals(0);
        check(transfers.runs).equals(0);
        check(harness.scheduler.nextAttemptAt).isNull();
        check(requested)
            .isA<SyncSkipped>()
            .has((it) => it.reason, 'reason')
            .equals(SyncSkipReason.suspended);

        harness.disposeWith(async);
      });
    });

    test('and the suspension that follows releases nothing twice, while the '
        'next activation runs', () {
      fakeAsync((async) {
        final harness = _Harness();
        harness.activate(_FakeEngine());
        async.flushMicrotasks();
        unawaited(harness.scheduler.cutOff());
        async.flushMicrotasks();

        harness.suspend();
        async.flushMicrotasks();
        check(harness.releases).equals(1);

        final next = _FakeEngine();
        harness.activate(next);
        async.flushMicrotasks();
        async.elapse(const Duration(seconds: 5));

        check(next.flushes).equals(1);

        harness.disposeWith(async);
      });
    });
  });

  test('syncNow with no session reports the precondition, and does not '
      'throw', () async {
    final harness = _Harness();

    final outcome = await harness.scheduler.syncNow();

    check(outcome)
        .isA<SyncSkipped>()
        .has((skip) => skip.reason, 'reason')
        .equals(SyncSkipReason.suspended);

    await harness._close();
  });
}
