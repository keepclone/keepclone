import 'package:flutter/material.dart';

import '../core/core_account.dart';
import '../core/core_bindings.dart' hide Card;
import '../core/core_client.dart';
import '../core/core_settings.dart';
import 'recovery_kit_dialog.dart';
import 'secret_crossing.dart';

/// Offers the recovery kit once, if the account has not recorded it as
/// saved.
///
/// **The kit is the one thing that gets an account back if the phone is
/// lost, and it cannot be offered at enrolment**: the core raises
/// `PhaseChanged` before the `Open` reply lands, so the screen that
/// could ask is already being replaced. Whatever draws the open phase is
/// the only host there is, which is why this is a function the
/// composition root calls and not a screen of its own.
///
/// **It asks before it sends `RecoveryKit`.** That command mints a fresh
/// API key on the server, and dismissing a dialog does not take the key
/// back; an offer nobody asked for would leave a live key on the account
/// at every cold start. So the offer is a question whose affirmative
/// says what it does — `Show the kit` — and whose sentence says a fresh
/// key is made for it, so the disclosure is before the mint and not
/// after.
///
/// **Once per process, while it is unsaved.** Nothing in this tree
/// remembers anything across a launch, and
/// `Settings.account.recoveryKitSaved` is the only fact available; for
/// the one unrecoverable loss in this product, asking again is the right
/// side to err on. `Not now` is a decision and is remembered for this
/// process; a question dismissed without one — the barrier, the back
/// gesture — decided nothing and spends nothing, so the next open phase
/// asks again. The standing row in settings is `F121`'s, and is a
/// different affordance.
///
/// **Nothing goes quiet.** A settings read that did not answer spends no
/// offer, so the next open phase asks again; a kit the core would not
/// mint is said in this offer's own words, because by then the person
/// has asked for it and is waiting.
///
/// **Nothing is shown once the account has closed.** [context] is the
/// host's, and outlives the open phase; [stillOpen] answers whether the
/// phase is still open, and is read before each dialog. A server's
/// sign-out can be what answers `RecoveryKit`, and the core moves the
/// phase before that answer lands: a `mounted` check alone would push
/// "could not be made" over the connect screen.
Future<void> offerRecoveryKitOnce({
  required BuildContext context,
  required CoreClient core,
  required bool Function() stillOpen,
  SecretCrossing crossing = const SecretCrossing(),
}) async {
  if (_offeredThisProcess || _offerInFlight) return;
  _offerInFlight = true;
  try {
    await _offer(
      context: context,
      core: core,
      crossing: crossing,
      stillOpen: stillOpen,
    );
  } finally {
    _offerInFlight = false;
  }
}

Future<void> _offer({
  required BuildContext context,
  required CoreClient core,
  required SecretCrossing crossing,
  required bool Function() stillOpen,
}) async {
  final Settings settings;
  try {
    settings = await core.settings();
  } on Object {
    // Nobody was asked anything, so no offer was made: the next open
    // phase reads the settings again.
    return;
  }
  if (settings.account.recoveryKitSaved) return;
  if (!context.mounted || !stillOpen()) return;
  final showIt = await showDialog<bool>(
    context: context,
    builder: (_) => const _AskFirst(),
  );
  // A dismissed question took no decision, so it spends nothing.
  if (showIt == null) return;
  _offeredThisProcess = true;
  if (!showIt || !context.mounted || !stillOpen()) return;
  final Reply_RecoveryKit kit;
  try {
    kit = await core.recoveryKit();
  } on Object {
    if (context.mounted && stillOpen()) {
      await showDialog<void>(
        context: context,
        builder: (_) => const _CouldNotBeMade(),
      );
    }
    return;
  }
  if (!context.mounted || !stillOpen()) return;
  await showRecoveryKitDialog(
    context: context,
    core: core,
    crossing: crossing,
    kit: kit,
  );
}

/// The question, and the whole of what is sent before it is answered:
/// nothing.
class _AskFirst extends StatelessWidget {
  const _AskFirst();

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      scrollable: true,
      title: const Text('Save your recovery kit?'),
      content: const Text(
        'It is the only way back onto this account if this phone is '
        'lost — without it your notes cannot be read on a new device, '
        'not by you and not by whoever runs the server. Showing it '
        'makes a fresh key for this account.',
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(false),
          child: const Text('Not now'),
        ),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(true),
          child: const Text('Show the kit'),
        ),
      ],
    );
  }
}

/// The kit the core would not mint. The person asked for it, so they are
/// told; nothing of what the core answered is on screen.
class _CouldNotBeMade extends StatelessWidget {
  const _CouldNotBeMade();

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      scrollable: true,
      title: const Text('Your recovery kit'),
      content: const Text(
        'The kit could not be made just now. You can ask for it again '
        'at any time, under Account.',
      ),
      actions: [
        FilledButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Close'),
        ),
      ],
    );
  }
}

/// Whether this process has had an answer. It is deliberately not
/// reset: a second cold start is a second offer and nothing in between
/// is, which includes a `Not now` — that answer is remembered here and
/// nowhere else.
var _offeredThisProcess = false;

/// Whether an offer is on its way to the person right now, so a second
/// draw of the open phase does not start one behind the first.
var _offerInFlight = false;

/// Lets a test start from a process that has not offered yet.
@visibleForTesting
void resetRecoveryKitOffer() {
  _offeredThisProcess = false;
  _offerInFlight = false;
}
