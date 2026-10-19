import 'package:flutter/material.dart';

import '../core/core_account.dart';
import '../core/core_bindings.dart';
import '../core/core_client.dart';
import '../shared/confirm_step.dart';
import 'secret_crossing.dart';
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
/// An address the core reads as `http://` gets a warning and a box to
/// tick (ADR-0044). Every control that sends a credential waits for the
/// tick, and the tick crosses with the command, which the core refuses
/// without it. The tick lives in this screen's state and nowhere else.
///
/// A server name typed with no scheme is completed by the core to
/// `https://`, and the completed address is written into the field
/// before the server is asked, so every command goes to the address on
/// screen. When it cannot be reached, the sentence suggests `http://`;
/// the person types it, and the warning and the box follow as for any
/// `http://` address.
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

  /// How the core read the address Test connection sent; kept with
  /// [_server] and cleared with it.
  AddressVerdict? _verdict;

  /// The person ticked the box beside the warning, for the address on
  /// screen. An edit of the address unticks it.
  var _plainHttpConfirmed = false;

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
      _verdict = null;
      _plainHttpConfirmed = false;
      _keysAreMissing = false;
      _said = null;
    });
  }

  /// Asks the core how it reads the address, then the server what it
  /// is. The field is disabled from the first question on, so both
  /// answers are about the text it still holds — the completed address,
  /// when the core completed a bare name, written in before the server
  /// is asked.
  Future<void> _testConnection() async {
    final typed = _address.text.trim();
    var completed = false;
    setState(() {
      _busy = true;
      _said = null;
      _server = null;
      _verdict = null;
      _plainHttpConfirmed = false;
    });
    try {
      final (:verdict, :completedAddress) = await widget.core.addressVerdict(
        typed,
      );
      if (verdict case AddressVerdict.empty || AddressVerdict.unusable) {
        _stopWith(_typeAnAddress);
        return;
      }
      if (completedAddress != null && !_show(completedAddress)) {
        return;
      }
      completed = completedAddress != null;
      final server = await widget.core.serverInfo(completedAddress ?? typed);
      _described(server, verdict);
    } on CoreRefused catch (refused) {
      _stopWith(_testRefused(refused.failure, completed: completed));
    } on Object {
      _stopWith(_wentWrong);
    }
  }

  /// Puts [address] in the field, the cursor at its end. Setting the
  /// controller calls no `onChanged`, so the test in flight is not
  /// taken for an edit. False when the screen has gone.
  bool _show(String address) {
    if (!mounted) {
      return false;
    }
    _address.value = TextEditingValue(
      text: address,
      selection: TextSelection.collapsed(offset: address.length),
    );
    return true;
  }

  /// A completed `https://` address that cannot be reached is most often
  /// a server on plain `http://`, as the stack comes. Any other refusal
  /// means something answered over `https://`, so it gets no suggestion.
  String _testRefused(Failure failure, {required bool completed}) =>
      completed && failure is Failure_Offline
      ? '${refusalSentence(failure)} $_tryHttp'
      : refusalSentence(failure);

  void _described(ServerDescription server, AddressVerdict verdict) {
    if (!mounted) {
      return;
    }
    setState(() {
      _busy = false;
      _server = server;
      _verdict = verdict;
    });
  }

  /// Whether a command carrying a credential may be sent: not while the
  /// core reads the address as `http://` and the box is unticked. The
  /// core refuses such a command anyway; this draws the controls that
  /// send one disabled.
  bool get _mayCarryACredential =>
      _verdict != AddressVerdict.http || _plainHttpConfirmed;

  /// What the (i) beside the warning opens. The field being typed in
  /// lets go first, or the dialog's route gives the focus back on Close
  /// and the keyboard rises over the form.
  Future<void> _explainPlainHttp() async {
    FocusManager.instance.primaryFocus?.unfocus();
    await showDialog<void>(
      context: context,
      builder: (_) => const _PlainHttpExplanation(),
    );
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
    final confirmed = _plainHttpConfirmed;
    await _joining(() async {
      final apiKey = await widget.crossing.of(key);
      final secret = typed.isEmpty ? null : await widget.crossing.of(typed);
      await widget.core.enrol(
        baseUrl: address,
        apiKey: apiKey,
        secret: secret,
        plainHttpConfirmed: confirmed,
      );
    });
  }

  /// The way back for a device whose enrolment failed after the keyring
  /// was written: the keys it still holds go back, and it joins.
  Future<void> _restoreKeysAndJoin() async {
    final address = _address.text.trim();
    final key = _apiKey.text.trim();
    final confirmed = _plainHttpConfirmed;
    await _joining(() async {
      final apiKey = await widget.crossing.of(key);
      await widget.core.restoreKeysAndEnrol(
        baseUrl: address,
        apiKey: apiKey,
        plainHttpConfirmed: confirmed,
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
    final confirmed = _plainHttpConfirmed;
    await _joining(() async {
      final created = await widget.core.createAccount(
        address,
        plainHttpConfirmed: confirmed,
      );
      _keyOfTheNewAccount = created.apiKey;
      await widget.core.enrol(
        baseUrl: address,
        apiKey: created.apiKey,
        plainHttpConfirmed: confirmed,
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
    final confirmed = _plainHttpConfirmed;
    if (key == null) {
      return;
    }
    await _joining(() async {
      await widget.core.enrol(
        baseUrl: address,
        apiKey: key,
        plainHttpConfirmed: confirmed,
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
                      hintText: 'https://notes.example.com',
                    ),
                    onChanged: _addressChanged,
                    onSubmitted: (_) => _testConnection(),
                  ),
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
    if (_verdict == AddressVerdict.http) ...[
      const SizedBox(height: 16),
      _PlainHttpWarning(
        confirmed: _plainHttpConfirmed,
        onConfirmed: _busy
            ? null
            : (ticked) => setState(() => _plainHttpConfirmed = ticked),
        onExplain: _explainPlainHttp,
      ),
    ],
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
    BusyButton(
      label: 'Connect this device',
      busy: _busy,
      onPressed: _mayCarryACredential ? _connect : null,
    ),
    if (_keyOfTheNewAccount != null) ...[
      const SizedBox(height: 8),
      FilledButton.tonal(
        onPressed: _whenACredentialMayGo(_joinTheNewAccount),
        child: const Text('Join the account just created'),
      ),
    ],
    if (_keysAreMissing) ...[
      const SizedBox(height: 8),
      FilledButton.tonal(
        onPressed: _whenACredentialMayGo(_restoreKeysAndJoin),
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
        onPressed: _whenACredentialMayGo(_createAccount),
        child: const Text('Create a new account instead'),
      ),
    ],
  ];

  /// [send] while nothing is in flight and a credential may go, and
  /// `null`, which draws the control disabled, otherwise.
  VoidCallback? _whenACredentialMayGo(VoidCallback send) =>
      _busy || !_mayCarryACredential ? null : send;
}

const _typeAnAddress =
    "Enter your server's address, such as notes.example.com.";

/// Added to "Could not reach that server" after a bare name was
/// completed. It names the edit and leaves it to the person: the
/// `http://` they type gets the warning and the box (ADR-0044).
const _tryHttp =
    'If your server uses http://, put http:// in place of https://.';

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

/// What an `http://` address costs, always in view, and the box that
/// says the person read it (ADR-0044).
///
/// Both halves are in the words that are always shown, never only
/// behind the (i): the link is not encrypted, and the loss is of every
/// note, for good. The box names that loss; "I accept the risk" would
/// let it be ticked without reading.
class _PlainHttpWarning extends StatelessWidget {
  const _PlainHttpWarning({
    required this.confirmed,
    required this.onConfirmed,
    required this.onExplain,
  });

  final bool confirmed;

  /// `null` while a command is in flight, which draws the box disabled.
  final ValueChanged<bool>? onConfirmed;

  final VoidCallback onExplain;

  @override
  Widget build(BuildContext context) {
    final onConfirmed = this.onConfirmed;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _PlainHttpWords(onExplain: onExplain),
        CheckboxListTile(
          value: confirmed,
          onChanged: onConfirmed == null
              ? null
              : (ticked) => onConfirmed(ticked ?? false),
          controlAffinity: ListTileControlAffinity.leading,
          contentPadding: EdgeInsets.zero,
          title: const Text(
            'I understand someone on the network could delete all my '
            'notes, for good.',
          ),
        ),
      ],
    );
  }
}

/// The warning's words, with the struck padlock before them and the
/// (i) after.
///
/// The padlock is in the scheme's `error` colour: the scheme has no
/// warning role, and its `tertiary`, the core's fixed amber-scheme
/// value, is a green that reads as safe.
class _PlainHttpWords extends StatelessWidget {
  const _PlainHttpWords({required this.onExplain});

  final VoidCallback onExplain;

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
            'This address is not encrypted. Someone on the network could '
            'use what this device sends to delete every note on every '
            'device, for good.',
            style: theme.textTheme.bodyLarge,
          ),
        ),
        IconButton(
          tooltip: _aboutUnencrypted,
          onPressed: onExplain,
          icon: const Icon(
            Icons.info_outline,
            semanticLabel: _aboutUnencrypted,
          ),
        ),
      ],
    );
  }
}

const _aboutUnencrypted = 'About unencrypted addresses';

/// What the (i) opens: what a listener reads, what they can and cannot
/// do with it, when `http://` is still reasonable, and how to get
/// `https://` at home. One paragraph per point, in ADR-0044's order,
/// each claim no more than `doc/security.md`'s table.
///
/// Scrollable, so at a large font the words scroll and Close stays.
class _PlainHttpExplanation extends StatelessWidget {
  const _PlainHttpExplanation();

  static const _paragraphs = [
    'Over http://, your notes stay sealed: they are encrypted on this '
        'phone before they leave. What is not sealed is how this device '
        'proves it belongs to your account. Anyone on the network can read '
        "the API key when a device joins, and this device's sign-in token "
        'every time it syncs.',
    'With either one, they can delete every note on every device, for '
        'good, sign every device out, and stop your recovery code from '
        'joining a new device.',
    'They cannot read your notes, unless they guess your passphrase. A '
        'long passphrase keeps them out, and so does having none: your '
        'recovery code cannot be guessed.',
    'http:// is reasonable when the network itself is private: inside '
        'WireGuard or Tailscale, or on a home network only you control. It '
        'is not safe over the internet, or on café, office or hotel Wi-Fi.',
    'To use https:// at home, make your own certificate and install its '
        "certificate authority on this phone once. Or get a free Let's "
        'Encrypt certificate with a DNS challenge, for a name under a '
        'domain you own. The server itself does not need to be reachable '
        'from the internet.',
  ];

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      scrollable: true,
      title: const Text(_aboutUnencrypted),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (final (index, paragraph) in _paragraphs.indexed) ...[
            if (index > 0) const SizedBox(height: 12),
            Text(paragraph),
          ],
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Close'),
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
