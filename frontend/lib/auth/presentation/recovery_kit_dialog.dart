import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// Shows the recovery kit: the one artifact a user has to keep.
///
/// It is deliberately a single thing rather than a list of secrets to file
/// away separately -- server address, key and recovery code together are what
/// get a user back in after losing every device (`doc/recovery.md`).
///
/// The three parts do different jobs, and only two of them are the server's
/// business: the API key enrols a device and the server holds its hash, while
/// the **recovery code is never sent anywhere** -- it opens the account's keys
/// on the device that types it. They are unrelated by construction and must
/// stay that way, because an API key crosses the wire at every enrolment and
/// can therefore never be encryption key material (`doc/encryption.md`).
///
/// It is not a gate. Onboarding does not stop here, because a wall in front of
/// the first note is what the generated-key design exists to avoid; what keeps
/// it from being forgotten is the standing prompt, and that any signed-in
/// device can show the kit again.
enum RecoveryKitPurpose {
  /// Shown once, right after an account is created.
  newAccount,

  /// Shown when an existing account mints a key to connect another device.
  newDevice,

  /// Shown on demand, from the account screen or the standing prompt.
  reminder,
}

/// Returns true when the user said they have saved it, so a caller can stop
/// asking. Null means they dismissed the dialog without answering.
Future<bool?> showRecoveryKitDialog({
  required BuildContext context,
  required Uri serverUrl,
  required String apiKey,
  required String recoveryCode,
  RecoveryKitPurpose purpose = RecoveryKitPurpose.newAccount,
}) => showDialog<bool>(
  context: context,
  barrierDismissible: false,
  builder: (context) => _RecoveryKitDialog(
    serverUrl: serverUrl,
    apiKey: apiKey,
    recoveryCode: recoveryCode,
    purpose: purpose,
  ),
);

class _RecoveryKitDialog extends StatelessWidget {
  const _RecoveryKitDialog({
    required this.serverUrl,
    required this.apiKey,
    required this.recoveryCode,
    required this.purpose,
  });

  final Uri serverUrl;
  final String apiKey;
  final String recoveryCode;
  final RecoveryKitPurpose purpose;

  String get _kitText =>
      'KeepClone recovery kit\n'
      'Server: $serverUrl\n'
      'API key: $apiKey\n'
      'Recovery code: $recoveryCode\n';

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return AlertDialog(
      title: Text(switch (purpose) {
        RecoveryKitPurpose.newAccount => 'Save your recovery kit',
        RecoveryKitPurpose.newDevice => 'Key for your new device',
        RecoveryKitPurpose.reminder => 'Your recovery kit',
      }),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(switch (purpose) {
            RecoveryKitPurpose.newAccount =>
              'This is how you add another device, and how you get back in '
                  'if you lose this one. Keep it somewhere safe, like a '
                  'password manager.',
            RecoveryKitPurpose.newDevice =>
              'Enter both lines on the other device. You will not be able to '
                  'see this key again, but you can always create another.',
            RecoveryKitPurpose.reminder =>
              'Keep this somewhere safe, like a password manager. Without the '
                  'recovery code your notes cannot be read on a new device — '
                  'not by you, and not by whoever runs the server.',
          }, style: theme.textTheme.bodyMedium),
          const SizedBox(height: 16),
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: theme.colorScheme.surfaceContainerHighest,
              borderRadius: BorderRadius.circular(8),
            ),
            child: SelectableText(
              _kitText,
              style: theme.textTheme.bodySmall?.copyWith(
                fontFamily: 'monospace',
              ),
            ),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () async {
            await Clipboard.setData(ClipboardData(text: _kitText));
            if (context.mounted) Navigator.of(context).pop(true);
          },
          child: const Text('Copy and close'),
        ),
        // "Saved" rather than "Done": it records the user's answer, which is
        // all anything can know -- nothing here can verify that the kit
        // reached a safe place (`doc/recovery.md`).
        FilledButton(
          onPressed: () => Navigator.of(context).pop(true),
          child: const Text('I have saved this'),
        ),
      ],
    );
  }
}
