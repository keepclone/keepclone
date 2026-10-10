import 'package:flutter/material.dart';

import '../core/core_account.dart';
import '../core/core_bindings.dart' hide Card;
import '../core/core_client.dart';
import '../core/core_settings.dart';
import 'recovery_kit_dialog.dart';
import 'secret_crossing.dart';

/// Asks whether to show the recovery kit, if the account has not
/// recorded it as saved.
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
/// **Each call asks, while the kit is unsaved; when to call is the
/// caller's.** Nothing here remembers an answer:
/// `Settings.account.recoveryKitSaved` is the only fact kept, and for
/// the one unrecoverable loss in this product, asking again is the right
/// side to err on. The composition root calls this once per opening of
/// the account, so `Not now`, a dismissal — the barrier, the back
/// gesture — and a settings read that did not answer all hold until the
/// account opens again. The standing row in settings is `F121`'s, and is
/// the way back to the kit in between.
///
/// **Nothing goes quiet.** A kit the core would not mint is said in this
/// offer's own words, because by then the person has asked for it and
/// is waiting.
///
/// **Nothing is shown once the account has closed.** [context] is the
/// host's, and outlives the opening it asks for; [stillOpen] answers
/// whether that opening is still the current one, and is read before
/// each dialog. A server's sign-out can be what answers `RecoveryKit`,
/// and the core moves the phase before that answer lands: a `mounted`
/// check alone would push "could not be made" over the connect screen.
///
/// **The question is asked over the host's own screen only.** A slow
/// settings read can answer after the person has opened Settings, the
/// account or a note; the host's route is then not on top, and the
/// question waits for the next opening rather than covering it.
/// Settings shows the kit row first while it is unsaved. The dialogs
/// after `Show the kit` are not held back this way: a key is minted by
/// then, and the person asked to see it.
Future<void> offerRecoveryKit({
  required BuildContext context,
  required CoreClient core,
  required bool Function() stillOpen,
  SecretCrossing crossing = const SecretCrossing(),
}) async {
  final Settings settings;
  try {
    settings = await core.settings();
  } on Object {
    // Nobody was asked anything: the next opening reads them again.
    return;
  }
  if (settings.account.recoveryKitSaved) return;
  if (!context.mounted || !stillOpen()) return;
  if (ModalRoute.isCurrentOf(context) == false) return;
  final showIt = await showDialog<bool>(
    context: context,
    builder: (_) => const _AskFirst(),
  );
  if (showIt != true || !context.mounted || !stillOpen()) return;
  await _mintAndShow(
    context: context,
    core: core,
    crossing: crossing,
    stillOpen: stillOpen,
  );
}

/// What `Show the kit` does: the mint, then the kit or the sentence
/// that it could not be made.
Future<void> _mintAndShow({
  required BuildContext context,
  required CoreClient core,
  required SecretCrossing crossing,
  required bool Function() stillOpen,
}) async {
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
