import 'package:flutter/material.dart';

import '../core/core_account.dart';
import '../core/core_bindings.dart';
import '../core/core_client.dart';
import 'recovery_kit_dialog.dart';
import 'secret_crossing.dart';
import 'widgets/refusal_text.dart';

/// Mints the recovery kit and shows it: the one path a person who asked
/// for the kit takes, from the account screen or from settings' row.
///
/// **Only a tap calls this.** `RecoveryKit` mints a fresh API key on the
/// server, so nothing may send it for a screen merely being opened.
///
/// [onMinted] runs once the core has answered the mint, either way, and
/// before the dialog: a caller holding its rows busy while the key is
/// made lets go of them there. A refusal is said on the nearest
/// `ScaffoldMessenger` in the core's own words, and the dialog is not
/// shown. It answers true once a dialog was shown and closed, which is
/// when a caller reads `Settings` again to learn whether the kit was
/// saved; false when there was no kit to show.
///
/// The dialog opens only while the caller's route is still the top one:
/// back, or the open phase ending, can pop it during the mint, and a
/// popped route stays mounted through its exit animation. A kit minted
/// for a screen already left is not shown, as one dismissed is not;
/// the account's row goes on saying it is not saved.
Future<bool> showRecoveryKit({
  required BuildContext context,
  required CoreClient core,
  SecretCrossing crossing = const SecretCrossing(),
  VoidCallback? onMinted,
}) async {
  final route = ModalRoute.of(context);
  final kit = await _minted(ScaffoldMessenger.of(context), core);
  onMinted?.call();
  if (kit == null || !context.mounted) return false;
  if (route != null && !route.isCurrent) return false;
  await showRecoveryKitDialog(
    context: context,
    core: core,
    crossing: crossing,
    kit: kit,
  );
  return true;
}

Future<Reply_RecoveryKit?> _minted(
  ScaffoldMessengerState messenger,
  CoreClient core,
) async {
  try {
    return await core.recoveryKit();
  } on CoreRefused catch (refused) {
    messenger.showSnackBar(
      SnackBar(content: Text(refusalSentence(refused.failure))),
    );
  } on Object {
    messenger.showSnackBar(const SnackBar(content: Text(nothingChanged)));
  }
  return null;
}
