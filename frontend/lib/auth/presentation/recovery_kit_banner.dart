import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/network/api_client.dart';
import '../../settings/data/settings_repository.dart';
import '../auth_module.dart';
import '../domain/auth_service.dart';
import 'recovery_kit_dialog.dart';

/// The standing "you have not saved your recovery kit" prompt.
///
/// Deliberately a banner and **not a gate**. The account's keys are generated
/// rather than demanded, so nothing blocks the first note; what stops the kit
/// being forgotten is that this keeps asking until someone answers
/// (`doc/adr/0005-end-to-end-encryption-is-always-on.md`).
///
/// The answer lives in the settings record, so saying yes on one device stops
/// the prompt on all of them — it is the account's kit, not this device's.
class RecoveryKitBanner extends StatefulWidget {
  const RecoveryKitBanner({super.key});

  @override
  State<RecoveryKitBanner> createState() => _RecoveryKitBannerState();
}

class _RecoveryKitBannerState extends State<RecoveryKitBanner> {
  /// Null until the settings row has been read, so the banner does not flash
  /// into view on every launch before the answer is known.
  bool? _saved;

  /// Dismissed for this run only. Not persisted: "not now" is not an answer,
  /// and a prompt that never came back would be no prompt at all.
  bool _postponed = false;

  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final saved = await context.read<SettingsRepository>().recoveryKitSaved();
    if (mounted) setState(() => _saved = saved);
  }

  /// Shows the kit, which means minting a fresh API key.
  ///
  /// The key in the original kit cannot be read back — only its hash is
  /// stored — so showing a working kit again means issuing a new key and
  /// pairing it with the recovery code from this device's keyring
  /// (`doc/encryption.md`).
  Future<void> _showKit() async {
    final authService = context.read<AuthService>();
    final settings = context.read<SettingsRepository>();
    final account = context.read<AuthModule>().accountApi;
    final session = authService.session.value;
    final recoveryCode = authService.keyring?.recoveryCode;
    if (session == null || recoveryCode == null || account == null) return;

    setState(() => _busy = true);
    try {
      final minted = await account.mintApiKey();
      if (!mounted) return;

      final saved = await showRecoveryKitDialog(
        context: context,
        serverUrl: session.serverUrl,
        apiKey: minted.apiKey,
        recoveryCode: recoveryCode,
        purpose: RecoveryKitPurpose.reminder,
      );
      if (saved ?? false) await settings.markRecoveryKitSaved();
      if (mounted) setState(() => _saved = saved ?? false);
    } on SessionRejected {
      // The session is already ending (`auth/auth_module.dart`); a snackbar
      // about it would land on a tree the sign-in gate is replacing.
    } on ApiException catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(error.message)));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_saved != false || _postponed) return const SizedBox.shrink();

    final theme = Theme.of(context);
    return MaterialBanner(
      backgroundColor: theme.colorScheme.secondaryContainer,
      leading: Icon(
        Icons.key_outlined,
        color: theme.colorScheme.onSecondaryContainer,
      ),
      content: Text(
        'Save your recovery kit. It is the only way back into your notes if '
        'you lose this device — nobody, including your server, can recover '
        'them for you.',
        style: theme.textTheme.bodyMedium?.copyWith(
          color: theme.colorScheme.onSecondaryContainer,
        ),
      ),
      actions: [
        TextButton(
          onPressed: _busy ? null : () => setState(() => _postponed = true),
          child: const Text('Not now'),
        ),
        FilledButton(
          onPressed: _busy ? null : _showKit,
          child: const Text('Show my kit'),
        ),
      ],
    );
  }
}
