import 'package:flutter/material.dart';

import 'core/core_bindings.dart';
import 'core/core_client.dart';
import 'shared/confirm_step.dart';

/// Why a start stopped, as the start screen says it.
///
/// Each case is one sentence, fixed: the thrown value is never
/// rendered, because it names a platform's message, a `Failure`'s case
/// or nothing a person can act on.
enum StartStop {
  /// The keystore did not answer inside the adapter's bound: a phone
  /// slow after boot or under memory pressure. The next start re-reads
  /// both entries, so trying again is the cure.
  keystoreSilent(
    sentence: "The phone's keystore did not answer. Try again.",
    offersTryAgain: true,
    triesAgainAlone: true,
    offersStartOver: false,
  ),

  /// The keystore answered with an error. A second start is cheap and
  /// rarely cures it, so it is offered and not sent unasked.
  keystoreRefused(
    sentence:
        "The phone's keystore would not hand over keepclone's keys. "
        'Try again.',
    offersTryAgain: true,
    triesAgainAlone: false,
    offersStartOver: false,
  ),

  /// A newer build of keepclone wrote the notes database, and this
  /// build will not read it. Installing that build again opens it; the
  /// schema versions are in the log, since a person cannot map one to
  /// an app version.
  schemaAhead(
    sentence:
        'The notes on this phone were saved by a newer version of '
        'keepclone. Install that version again to open them.',
    offersTryAgain: false,
    triesAgainAlone: false,
    offersStartOver: false,
  ),

  /// The phone has no room for the database. Freeing space cures it,
  /// but Try again would send `Command.start` to the same client, which
  /// cannot open a new core: a new process runs the start again.
  deviceFull(
    sentence:
        "This phone has no room left for keepclone's notes. Free some "
        'space, then close keepclone and open it again.',
    offersTryAgain: false,
    triesAgainAlone: false,
    offersStartOver: false,
  ),

  /// The phone's storage would not carry the write-ahead log. Clearing
  /// the notes would not cure it, because the same storage answers the
  /// same.
  journalModeRefused(
    sentence: "This phone's storage cannot keep keepclone's notes safely.",
    offersTryAgain: false,
    triesAgainAlone: false,
    offersStartOver: false,
  ),

  /// There is no core to send a start to: its database or runtime would
  /// not open, or its thread is gone. `Command.start` cannot cure that;
  /// starting over, which replaces the database, can.
  noCore(
    sentence: 'keepclone could not open its notes on this phone.',
    offersTryAgain: false,
    triesAgainAlone: false,
    offersStartOver: true,
  ),

  /// Starting over did not finish. Each step of it is safe to repeat,
  /// so the same button is offered again.
  startOverFailed(
    sentence: 'keepclone could not remove the notes on this phone.',
    offersTryAgain: false,
    triesAgainAlone: false,
    offersStartOver: true,
  ),

  /// Any other refusal or throw: a defect, said plainly.
  other(
    sentence: 'keepclone did not start. Try again.',
    offersTryAgain: true,
    triesAgainAlone: false,
    offersStartOver: false,
  );

  const StartStop({
    required this.sentence,
    required this.offersTryAgain,
    required this.triesAgainAlone,
    required this.offersStartOver,
  });

  /// What the screen says.
  final String sentence;

  /// Whether the screen offers Try again, which sends one more start.
  final bool offersTryAgain;

  /// Whether the route sends the start again before stopping.
  final bool triesAgainAlone;

  /// Whether the screen offers Start over, which replaces the notes
  /// database and keeps the account ([confirmStartOver]).
  final bool offersStartOver;

  /// The case a start that threw [refusal] stopped on.
  static StartStop of(Object refusal) => switch (refusal) {
    CoreRefused(failure: Failure_SecureStoreUnavailable()) => keystoreSilent,
    CoreRefused(failure: Failure_SecureStoreRefused()) => keystoreRefused,
    CoreUnavailable(kind: CoreUnavailableKind.schemaAhead) => schemaAhead,
    CoreUnavailable(kind: CoreUnavailableKind.deviceFull) => deviceFull,
    CoreUnavailable(kind: CoreUnavailableKind.journalModeRefused) =>
      journalModeRefused,
    CoreUnavailable() => noCore,
    _ => other,
  };
}

/// What the route draws before there is a phase: the core starting, and
/// the start that stopped.
///
/// Pure presentation: the route owns the attempts, and this draws
/// [stopped] when there is one, a spinner otherwise — with a second line
/// once [slow] says a start has already failed and another is coming.
///
/// The column hangs from the top, so a line added under the first one
/// or a stop in its place moves nothing above it.
class StartScreen extends StatelessWidget {
  const StartScreen({
    required this.stopped,
    required this.slow,
    required this.onTryAgain,
    required this.onStartOver,
    super.key,
  });

  /// Why the start stopped; `null` while one is running or due.
  final StartStop? stopped;

  /// A start has failed and the route is about to send another.
  final bool slow;

  /// Sends one more start.
  final VoidCallback onTryAgain;

  /// Asks [confirmStartOver], and starts over on a yes.
  final VoidCallback onStartOver;

  @override
  Widget build(BuildContext context) {
    final stopped = this.stopped;
    return Scaffold(
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: Align(
            alignment: Alignment.topCenter,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 420),
              child: stopped == null
                  ? _Starting(slow: slow)
                  : _Stopped(
                      stopped: stopped,
                      onTryAgain: onTryAgain,
                      onStartOver: onStartOver,
                    ),
            ),
          ),
        ),
      ),
    );
  }
}

class _Starting extends StatelessWidget {
  const _Starting({required this.slow});

  final bool slow;

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        const CircularProgressIndicator(),
        const SizedBox(height: 24),
        const Text('Starting…'),
        if (slow) ...[
          const SizedBox(height: 8),
          Text(
            "The phone's keystore is slow to answer. Still trying…",
            textAlign: TextAlign.center,
            style: Theme.of(context).textTheme.bodySmall,
          ),
        ],
      ],
    );
  }
}

class _Stopped extends StatelessWidget {
  const _Stopped({
    required this.stopped,
    required this.onTryAgain,
    required this.onStartOver,
  });

  final StartStop stopped;
  final VoidCallback onTryAgain;
  final VoidCallback onStartOver;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          stopped.sentence,
          textAlign: TextAlign.center,
          style: theme.textTheme.bodyMedium?.copyWith(
            color: theme.colorScheme.error,
          ),
        ),
        if (stopped.offersTryAgain) ...[
          const SizedBox(height: 24),
          FilledButton(onPressed: onTryAgain, child: const Text('Try again')),
        ],
        if (stopped.offersStartOver) ...[
          const SizedBox(height: 24),
          FilledButton(onPressed: onStartOver, child: const Text('Start over')),
        ],
      ],
    );
  }
}

/// Whether the person confirmed starting over on a phone whose notes
/// would not open.
///
/// Built on the sign-out question: the notes on this device are removed
/// and the ones on the server come back, and changes that never reached
/// the server are lost. What sets it apart is that the person stays
/// signed in — both keys stay — so the recovery kit has nothing to do
/// with it and is not named.
Future<bool> confirmStartOver(BuildContext context) {
  return confirmStep(
    context,
    title: 'Start over?',
    message:
        'Every note on this device is removed. You stay signed in, and '
        'the notes that reached the server download again.\n\n'
        'Changes that have not reached the server yet are lost.',
    action: 'Start over and delete',
  );
}
