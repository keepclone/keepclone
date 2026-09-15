import 'package:flutter/material.dart';

import '../../core/network/api_client.dart';
import '../../core/network/api_version.dart';
import '../data/dto/auth_dtos.dart';
import '../domain/auth_service.dart';
import '../domain/keyring_vault.dart';
import 'default_server_url_native.dart'
    if (dart.library.js_interop) 'default_server_url_web.dart';
import 'recovery_kit_dialog.dart';

/// The enrolment gate shown when this device has no session.
///
/// Three steps, in the order a user can actually complete them: point at a
/// server, confirm it is one, then either paste a recovery kit or ask the
/// server for a new account. There is no password to invent and no email to
/// give (`doc/adr/0019-api-keys-not-passwords.md`).
///
/// Joining an existing account takes both halves of the kit: the API key gets
/// this device a token, and the recovery code opens the account's keys. They
/// are unrelated by construction and the server only ever sees the first
/// (`doc/encryption.md`). A passphrase, where one is set, stands in for the
/// recovery code in the same field, because the vault tries the secret
/// against both wraps. Creating an account needs neither — both are
/// generated and shown afterwards.
class LoginScreen extends StatefulWidget {
  const LoginScreen({
    super.key,
    required this.authService,
    this.readDefaultServerUrl = defaultServerUrlForThisBuild,
  });

  final AuthService authService;

  /// Where the server field starts, defaulting to whichever half this build
  /// compiled: a browser is offered the origin that served it, and every
  /// other build the emulator alias. A test supplies its own, since what
  /// belongs to this screen is that it offers the address rather than which
  /// address a platform has.
  final String Function() readDefaultServerUrl;

  @override
  State<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends State<LoginScreen> {
  final _formKey = GlobalKey<FormState>();
  late final _serverUrlController = TextEditingController(
    text: widget.readDefaultServerUrl(),
  );
  final _apiKeyController = TextEditingController();
  final _secretController = TextEditingController();

  /// What the server said about itself, once it has answered.
  ServerInfoDto? _serverInfo;
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _serverUrlController.dispose();
    _apiKeyController.dispose();
    _secretController.dispose();
    super.dispose();
  }

  Uri? get _serverUrl {
    final text = _serverUrlController.text.trim();
    return text.isEmpty ? null : Uri.tryParse(text);
  }

  /// Whether this build is below the floor the server just named.
  ///
  /// Checked here rather than left to the first refused call, which is the
  /// whole point of the preflight: enrolling would fail with 426 anyway, and
  /// "your key was refused" is the wrong thing to tell someone whose key is
  /// fine (`doc/adr/0029-api-version-negotiation.md` §3).
  bool get _tooOldForServer {
    final info = _serverInfo;
    return info != null && apiVersion < info.minApiVersion;
  }

  /// Checks the address before any secret is typed into it.
  Future<void> _testConnection() async {
    if (!(_formKey.currentState?.validate() ?? false)) return;

    setState(() {
      _busy = true;
      _error = null;
      _serverInfo = null;
    });

    try {
      final info = await widget.authService.serverInfo(_serverUrl!);
      if (!mounted) return;
      setState(() {
        _busy = false;
        _serverInfo = info;
      });
    } on ApiException catch (error) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = _messageFor(error);
      });
    }
  }

  Future<void> _enrol() async {
    if (!(_formKey.currentState?.validate() ?? false)) return;
    final apiKey = _apiKeyController.text.trim();
    if (apiKey.isEmpty) {
      setState(() => _error = 'Enter the API key for your account.');
      return;
    }

    await _run(
      () => widget.authService.enrol(
        serverUrl: _serverUrl!,
        apiKey: apiKey,
        secret: _secretController.text,
      ),
    );
  }

  Future<void> _createAccount() async {
    if (!(_formKey.currentState?.validate() ?? false)) return;

    await _run(() async {
      final apiKey = await widget.authService.createAccount(_serverUrl!);
      if (!mounted) return;
      // Shown before the notes list appears, because this is the only moment
      // the key exists anywhere the user can copy it from.
      await showRecoveryKitDialog(
        context: context,
        serverUrl: _serverUrl!,
        apiKey: apiKey,
        recoveryCode: widget.authService.keyring!.recoveryCode,
      );
    });
  }

  /// Runs an enrolment step, surfacing failures instead of leaving the button
  /// spinning.
  Future<void> _run(Future<void> Function() step) async {
    setState(() {
      _busy = true;
      _error = null;
    });

    try {
      await step();
    } on ApiException catch (error) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = _messageFor(error);
      });
      return;
    } on UnlockFailure catch (error) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = _unlockMessage(error);
      });
      return;
    }
    // On success the session listenable swaps this screen out, so there is
    // nothing to do here -- and no setState on a widget about to be disposed.
  }

  /// The upgrade case is tested before the error code, because it is the one
  /// answer that is about the *build* rather than about what was typed: a
  /// refused call here would otherwise read as a bad key.
  String _messageFor(ApiException exception) {
    if (exception.isUpgradeRequired) return _tooOldForServerMessage;
    return switch (exception.error) {
      'invalid_api_key' =>
        'That key was not recognised. Check it, or generate a new one from a '
            'device that is already signed in.',
      'registration_closed' =>
        'This server does not create accounts. Ask whoever runs it for a key.',
      // Not a bad key and not a lost race: the account's notes are on the
      // server and its keys are not, so nothing this device could generate
      // would open them (`doc/recovery.md`).
      accountHasRecords =>
        "This account's keys are missing from the server, so this device "
            'cannot join it yet. Open KeepClone on a device that is already '
            "signed in to this account and put the account's keys back, then "
            'try again.',
      _ => exception.message,
    };
  }

  /// Says which of the two secrets is missing or wrong, without hinting at
  /// how close a wrong one was -- there is nothing useful to say about that.
  String _unlockMessage(UnlockFailure failure) =>
      'This device is connected, but could not open your notes. '
      '${failure.message}. Use your passphrase if you set one, or the '
      'recovery code from the recovery kit you saved when the account was '
      'created.';

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final info = _serverInfo;

    return Scaffold(
      body: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 420),
            child: Form(
              key: _formKey,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text('KeepClone', style: theme.textTheme.headlineMedium),
                  const SizedBox(height: 8),
                  Text(
                    'Connect this device to your server to sync your notes.',
                    style: theme.textTheme.bodyMedium,
                  ),
                  const SizedBox(height: 24),
                  TextFormField(
                    controller: _serverUrlController,
                    decoration: const InputDecoration(
                      labelText: 'Server address',
                      hintText: 'http://192.168.1.10:8080',
                    ),
                    keyboardType: TextInputType.url,
                    autocorrect: false,
                    validator: _validateServerUrl,
                    onChanged: (_) {
                      // A changed address invalidates what the old one said.
                      if (_serverInfo != null) {
                        setState(() => _serverInfo = null);
                      }
                    },
                  ),
                  const SizedBox(height: 16),
                  if (info == null)
                    FilledButton(
                      onPressed: _busy ? null : _testConnection,
                      child: _busy
                          ? const _ButtonSpinner()
                          : const Text('Test connection'),
                    )
                  // Instead of the form, not beside it: there is nothing
                  // useful to type into a form whose every call is refused.
                  else if (_tooOldForServer)
                    _TooOldForServerNotice(info: info)
                  else ...[
                    _ConnectedBanner(info: info),
                    const SizedBox(height: 16),
                    TextFormField(
                      controller: _apiKeyController,
                      decoration: const InputDecoration(
                        labelText: 'API key',
                        hintText: 'kc_…',
                      ),
                      autocorrect: false,
                      textCapitalization: TextCapitalization.none,
                    ),
                    const SizedBox(height: 16),
                    _SecretField(
                      controller: _secretController,
                      onSubmitted: () => _busy ? null : _enrol(),
                    ),
                    const SizedBox(height: 16),
                    FilledButton(
                      onPressed: _busy ? null : _enrol,
                      child: _busy
                          ? const _ButtonSpinner()
                          : const Text('Connect this device'),
                    ),
                    if (info.registrationOpen) ...[
                      const SizedBox(height: 8),
                      TextButton(
                        onPressed: _busy ? null : _createAccount,
                        child: const Text('Create a new account instead'),
                      ),
                    ],
                  ],
                  if (_error != null) ...[
                    const SizedBox(height: 16),
                    Text(
                      _error!,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: theme.colorScheme.error,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  String? _validateServerUrl(String? value) {
    final text = value?.trim() ?? '';
    if (text.isEmpty) return 'Enter your server address';

    final uri = Uri.tryParse(text);
    if (uri == null || !uri.hasScheme || uri.host.isEmpty) {
      return 'Enter a full address, including http:// or https://';
    }
    return null;
  }
}

/// What a user below the floor is told, wherever they meet it.
///
/// One sentence for the fact and one for the remedy, and no "try again":
/// nothing on this device can change the answer, so offering an action would
/// only invite the same refusal (`doc/adr/0029-api-version-negotiation.md`
/// §4).
const String _tooOldForServerMessage =
    'This app is too old for this server. Update KeepClone to connect this '
    'device.';

/// The floor, in place of the enrolment form.
///
/// It names both numbers under the sentence. This is a self-hosted app whose
/// users report their own problems and often run the server themselves, and
/// "which version does it want" is the first thing either of them needs —
/// the same reason a quarantined record carries the build it failed in
/// (`doc/adr/0024-unapplicable-records-are-quarantined.md`).
class _TooOldForServerNotice extends StatelessWidget {
  const _TooOldForServerNotice({required this.info});

  final ServerInfoDto info;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(Icons.system_update_alt, color: theme.colorScheme.error),
        const SizedBox(width: 8),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                _tooOldForServerMessage,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: theme.colorScheme.error,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                'It needs version ${info.minApiVersion} or newer; this build '
                'speaks $apiVersion.',
                style: theme.textTheme.bodySmall,
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _ConnectedBanner extends StatelessWidget {
  const _ConnectedBanner({required this.info});

  final ServerInfoDto info;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Row(
      children: [
        Icon(Icons.check_circle_outline, color: theme.colorScheme.primary),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            info.registrationOpen
                ? 'Connected. This server can create new accounts.'
                : 'Connected. This server needs a key you already have.',
            style: theme.textTheme.bodyMedium,
          ),
        ),
      ],
    );
  }
}

/// The recovery code or passphrase, hidden by default and revealable.
///
/// Revealable because a recovery code is copied off paper character by
/// character, and checking what was typed is cheaper than a failed unlock.
class _SecretField extends StatefulWidget {
  const _SecretField({required this.controller, required this.onSubmitted});

  static const String label = 'Recovery code or passphrase';

  final TextEditingController controller;
  final VoidCallback onSubmitted;

  @override
  State<_SecretField> createState() => _SecretFieldState();
}

class _SecretFieldState extends State<_SecretField> {
  bool _hidden = true;

  @override
  Widget build(BuildContext context) {
    return TextFormField(
      controller: widget.controller,
      obscureText: _hidden,
      decoration: InputDecoration(
        labelText: _SecretField.label,
        hintText: 'XXXX-XXXX-XXXX-XXXX-XXXX-XXXX',
        helperText: 'Leave empty when creating a new account',
        suffixIcon: IconButton(
          icon: Icon(
            _hidden ? Icons.visibility : Icons.visibility_off,
            semanticLabel: '${_hidden ? 'Show' : 'Hide'} ${_SecretField.label}',
          ),
          tooltip: _hidden ? 'Show' : 'Hide',
          onPressed: () => setState(() => _hidden = !_hidden),
        ),
      ),
      autocorrect: false,
      // A secret has no business in the keyboard's learned words.
      enableSuggestions: false,
      // No forced capitals: a recovery code is normalised on the way in, so
      // its case never mattered, but a passphrase is stretched exactly as
      // typed and an all-caps keyboard turns it into one that opens nothing.
      textCapitalization: TextCapitalization.none,
      onFieldSubmitted: (_) => widget.onSubmitted(),
    );
  }
}

class _ButtonSpinner extends StatelessWidget {
  const _ButtonSpinner();

  @override
  Widget build(BuildContext context) => const SizedBox.square(
    dimension: 20,
    child: CircularProgressIndicator(strokeWidth: 2),
  );
}
