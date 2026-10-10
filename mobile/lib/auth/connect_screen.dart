import 'package:flutter/material.dart';

import '../core/core_account.dart';
// The core's verdict on a typed address shares its name with the one in
// server_address.dart, which this screen still reads; B227 moves the
// screen to the core's and deletes the Dart one.
import '../core/core_bindings.dart' hide AddressVerdict;
import '../core/core_client.dart';
import '../shared/confirm_step.dart';
import 'secret_crossing.dart';
import 'server_address.dart';
import 'widgets/busy_button.dart';
import 'widgets/refusal_text.dart';
import 'widgets/secret_field.dart';

/// What a device with no account is shown: where the server is, and
/// either a key that joins this device to an account or the offer to
/// make one.
///
/// Three steps, in the order they can actually be completed — point at
/// a server, ask what it is, then join it — and no rule of its own.
/// Which secret opens the keyring, what a rejoin does to the database
/// and whether this build can speak to that server are the core's; this
/// screen sends a command and draws the answer.
///
/// The column hangs from the top of the screen and never re-centres: a
/// centred one moves every control when the keyboard opens or the join
/// form appears, and a finger already on its way lands on whatever took
/// the old place: here, the control that makes an account.
class ConnectScreen extends StatefulWidget {
  const ConnectScreen({
    required this.core,
    this.cause,
    this.crossing = const SecretCrossing(),
    super.key,
  });

  final CoreClient core;

  /// Why the device has no account, as the phase carries it; `null` for
  /// a device that never joined one or signed itself out, which have
  /// nothing to be told.
  final NoAccountCause? cause;

  /// The one way a typed secret reaches the core. Injected so a widget
  /// test can run with no core library present.
  final SecretCrossing crossing;

  @override
  State<ConnectScreen> createState() => _ConnectScreenState();
}

class _ConnectScreenState extends State<ConnectScreen> {
  final _address = TextEditingController();
  final _apiKey = TextEditingController();
  final _secret = TextEditingController();
  final _secretField = FocusNode();

  /// What the server said about itself, once it has answered.
  ServerDescription? _server;
  String? _said;
  var _busy = false;

  /// The account has records and no keys, so a device still holding the
  /// keyring is offered the one command that repairs it.
  var _keysAreMissing = false;

  /// The key of an account this screen has just made, kept only while
  /// the device has not finished joining it.
  ///
  /// It is a handle and is never rendered. Holding it is what keeps a
  /// refused second leg from costing a second account: the refusal
  /// wrote nothing, so the same key joins on the next try.
  SecretString? _keyOfTheNewAccount;

  /// The question before a new account is up. Set before the dialog's
  /// route is built, so a second tap in the same frame asks nothing:
  /// two questions answered yes would be two accounts.
  var _asking = false;

  @override
  void dispose() {
    for (final controller in [_address, _apiKey, _secret]) {
      controller.clear();
      controller.dispose();
    }
    _secretField.dispose();
    super.dispose();
  }

  /// A changed address invalidates everything the old one answered.
  void _addressChanged(String _) {
    setState(() {
      _server = null;
      _keysAreMissing = false;
      _said = null;
    });
  }

  Future<void> _testConnection() async {
    final address = _address.text.trim();
    if (verdictOn(address)
        case AddressVerdict.empty || AddressVerdict.unusable) {
      setState(() => _said = _typeAnAddress);
      return;
    }
    setState(() {
      _busy = true;
      _said = null;
      _server = null;
    });
    try {
      final server = await widget.core.serverInfo(address);
      if (!mounted) {
        return;
      }
      setState(() {
        _busy = false;
        _server = server;
      });
    } on CoreRefused catch (refused) {
      _stopWith(refusalSentence(refused.failure));
    } on Object {
      _stopWith(_wentWrong);
    }
  }

  Future<void> _connect() async {
    if (_apiKey.text.trim().isEmpty) {
      setState(() => _said = 'Enter the API key for your account.');
      return;
    }
    // Every field is read before the first await: what the controllers
    // hold is gone the moment this State is.
    final address = _address.text.trim();
    final key = _apiKey.text.trim();
    final typed = _secret.text;
    await _joining(() async {
      final apiKey = await widget.crossing.of(key);
      final secret = typed.isEmpty ? null : await widget.crossing.of(typed);
      // The screen does not ask yet whether a key may go to an http://
      // address; every join and create here says yes. B227 puts the
      // question on the screen and its answer in these arguments.
      await widget.core.enrol(
        baseUrl: address,
        apiKey: apiKey,
        secret: secret,
        plainHttpConfirmed: true,
      );
    });
  }

  /// The way back for a device whose enrolment failed after the keyring
  /// was written: the keys it still holds go back, and it joins.
  Future<void> _restoreKeysAndJoin() async {
    final address = _address.text.trim();
    final key = _apiKey.text.trim();
    await _joining(() async {
      final apiKey = await widget.crossing.of(key);
      await widget.core.restoreKeysAndEnrol(
        baseUrl: address,
        apiKey: apiKey,
        plainHttpConfirmed: true,
      );
    });
  }

  /// Makes an account and joins this device to it — two commands, and
  /// the second can refuse on its own.
  ///
  /// It asks first, and a no sends nothing and keeps every field: an
  /// account cannot be removed from the app, and the control sits right
  /// under the join form, where a tap meant for joining can land.
  Future<void> _createAccount() async {
    if (_asking || !await _askForANewAccount() || !mounted) {
      return;
    }
    final address = _address.text.trim();
    await _joining(() async {
      final created = await widget.core.createAccount(
        address,
        plainHttpConfirmed: true,
      );
      _keyOfTheNewAccount = created.apiKey;
      await widget.core.enrol(
        baseUrl: address,
        apiKey: created.apiKey,
        plainHttpConfirmed: true,
      );
      _keyOfTheNewAccount = null;
    });
  }

  /// The field being typed in lets go first: the question's route hands
  /// focus back on Cancel, and the keyboard would rise over the create
  /// control.
  Future<bool> _askForANewAccount() async {
    _asking = true;
    FocusManager.instance.primaryFocus?.unfocus();
    try {
      return await confirmStep(
        context,
        title: 'Create a new account?',
        message:
            'This makes a new, empty account on this server and joins this '
            'device to it. An account cannot be removed from the app. To '
            'sync the notes you already have, cancel and enter your '
            "account's API key.",
        action: 'Create account',
      );
    } finally {
      _asking = false;
    }
  }

  /// Joins the account the last tap made, with the key it answered.
  Future<void> _joinTheNewAccount() async {
    final key = _keyOfTheNewAccount;
    final address = _address.text.trim();
    if (key == null) {
      return;
    }
    await _joining(() async {
      await widget.core.enrol(
        baseUrl: address,
        apiKey: key,
        plainHttpConfirmed: true,
      );
      _keyOfTheNewAccount = null;
    });
  }

  /// Runs one step of the ladder and draws what it answered.
  ///
  /// Nothing navigates on success: the core raises `PhaseChanged`, and
  /// the route above this screen is what follows it.
  Future<void> _joining(Future<void> Function() step) async {
    setState(() {
      _busy = true;
      _said = null;
      _keysAreMissing = false;
    });
    try {
      await step();
    } on CoreRefused catch (refused) {
      _refused(refused.failure);
      return;
    } on Object {
      _stopWith(_wentWrong);
      return;
    }
    _joined();
  }

  /// The secrets leave the controllers the moment the command carrying
  /// them has answered.
  void _joined() {
    if (!mounted) {
      return;
    }
    _apiKey.clear();
    _secret.clear();
    setState(() => _busy = false);
  }

  /// A refused step keeps every field: nothing was written and nothing
  /// was sent, so what was typed is still what the person meant.
  ///
  /// The exception is a refusal on the second leg of "create a new
  /// account": the account is on the server and only the joining
  /// failed, so the sentence says that rather than "nothing was
  /// changed", which would be untrue.
  void _refused(Failure failure) {
    if (!mounted) {
      return;
    }
    setState(() {
      _busy = false;
      _said = _keyOfTheNewAccount == null
          ? refusalSentence(failure)
          : '$_theAccountWasMade ${refusalSentence(failure)}';
      _keysAreMissing = failure is Failure_AccountHasRecords;
    });
  }

  void _stopWith(String sentence) {
    if (!mounted) {
      return;
    }
    setState(() {
      _busy = false;
      _said = sentence;
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final server = _server;
    return Scaffold(
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: Align(
            alignment: Alignment.topCenter,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 420),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text('keepclone', style: theme.textTheme.headlineMedium),
                  if (widget.cause == NoAccountCause.signedOut) ...[
                    const SizedBox(height: 16),
                    const _SignedOutNotice(),
                  ],
                  const SizedBox(height: 8),
                  const Text(
                    'Connect this device to your server to sync your notes.',
                  ),
                  const SizedBox(height: 24),
                  TextField(
                    controller: _address,
                    enabled: !_busy,
                    keyboardType: TextInputType.url,
                    autocorrect: false,
                    decoration: const InputDecoration(
                      labelText: 'Server address',
                      hintText: 'http://192.168.1.10:8080',
                    ),
                    onChanged: _addressChanged,
                    onSubmitted: (_) => _testConnection(),
                  ),
                  if (verdictOn(_address.text) ==
                      AddressVerdict.cleartextElsewhere) ...[
                    const SizedBox(height: 12),
                    const _CleartextCaution(),
                  ],
                  const SizedBox(height: 16),
                  if (server == null)
                    BusyButton(
                      label: 'Test connection',
                      busy: _busy,
                      onPressed: _testConnection,
                    )
                  else if (server.tooOld)
                    _TooOldNotice(server: server)
                  else
                    ..._joinForm(server),
                  if (_said case final String said) ...[
                    const SizedBox(height: 16),
                    Text(
                      said,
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

  /// The form there is something to type into: a server that answered
  /// and that this build can speak to.
  List<Widget> _joinForm(ServerDescription server) => [
    _ConnectedBanner(server: server),
    const SizedBox(height: 16),
    SecretField(
      controller: _apiKey,
      label: 'API key',
      hint: 'kc_…',
      enabled: !_busy,
      nextField: _secretField,
    ),
    const SizedBox(height: 16),
    SecretField(
      controller: _secret,
      label: 'Recovery code',
      hint: 'XXXX-XXXX-XXXX-XXXX-XXXX-XXXX',
      helper:
          'Your passphrase works here too. Leave empty when creating a '
          'new account.',
      enabled: !_busy,
      focusNode: _secretField,
      onSubmitted: _connect,
    ),
    const SizedBox(height: 16),
    BusyButton(label: 'Connect this device', busy: _busy, onPressed: _connect),
    if (_keyOfTheNewAccount != null) ...[
      const SizedBox(height: 8),
      FilledButton.tonal(
        onPressed: _busy ? null : _joinTheNewAccount,
        child: const Text('Join the account just created'),
      ),
    ],
    if (_keysAreMissing) ...[
      const SizedBox(height: 8),
      FilledButton.tonal(
        onPressed: _busy ? null : _restoreKeysAndJoin,
        child: const Text(
          "This device still has this account's keys — put them back "
          'and join',
        ),
      ),
    ],
    // Offered only while this screen has not made one: a second tap
    // after a refused join would make a second, empty account.
    if (server.registrationOpen && _keyOfTheNewAccount == null) ...[
      const SizedBox(height: 8),
      TextButton(
        onPressed: _busy ? null : _createAccount,
        child: const Text('Create a new account instead'),
      ),
    ],
  ];
}

const _typeAnAddress = 'Enter a full address, including http:// or https://.';

const _wentWrong = nothingChanged;

/// What is true after `CreateAccount` answered and `Enrol` did not: the
/// account exists on the server and this device is not on it. Nothing
/// else was made, and the key that joins it is still in hand.
const _theAccountWasMade =
    'Your account was made on that server, and this device did not '
    'finish joining it. Nothing else was made — joining again uses the '
    'same key.';

/// What a device the server stopped accepting is told on arrival.
///
/// Keep says only that the device was signed out. This says what the
/// person needs next as well: the notes this device kept are here, and
/// joining the same account is what brings them back into sync. The
/// server cannot say whether it was a revocation or ninety idle days,
/// so neither does this.
class _SignedOutNotice extends StatelessWidget {
  const _SignedOutNotice();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(Icons.info_outline, color: theme.colorScheme.primary),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            'This device was signed out. Its notes are still here — join '
            'the same account again to sync them.',
            style: theme.textTheme.bodyLarge,
          ),
        ),
      ],
    );
  }
}

/// What a plain `http://` address to somewhere that is not local costs,
/// and what it does not cost.
///
/// It explains and does not block: ADR-0042 forbids an in-app waiver
/// for a certificate the core does not trust, and says nothing against
/// cleartext on a network the person owns.
class _CleartextCaution extends StatelessWidget {
  const _CleartextCaution();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(Icons.no_encryption_outlined, color: theme.colorScheme.error),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            'This address is not encrypted. Someone on the same network '
            'can see that this device is syncing, and could use what they '
            'capture to act as it. They cannot read your notes — those are '
            'encrypted before they leave. For a server of your own, '
            'https:// with your own certificate authority is the fix.',
            style: theme.textTheme.bodySmall,
          ),
        ),
      ],
    );
  }
}

/// The dead end, in place of the form.
///
/// It names both numbers and offers no retry: nothing on this device
/// changes the answer, and the people who run these servers are often
/// the people reading this.
class _TooOldNotice extends StatelessWidget {
  const _TooOldNotice({required this.server});

  final ServerDescription server;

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
                'This app is too old for this server. Update keepclone to '
                'connect this device.',
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: theme.colorScheme.error,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                'It needs version ${server.minApiVersion} or newer; this '
                'build speaks ${server.thisAppApiVersion}.',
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
  const _ConnectedBanner({required this.server});

  final ServerDescription server;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Row(
      children: [
        Icon(Icons.check_circle_outline, color: theme.colorScheme.primary),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            server.registrationOpen
                ? 'Connected. This server can create new accounts.'
                : 'Connected. This server needs a key you already have.',
          ),
        ),
      ],
    );
  }
}
