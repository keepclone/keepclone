import 'dart:async';

import 'package:checks/checks.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/auth/connect_screen.dart';
import 'package:keepclone/auth/secret_crossing.dart';
import 'package:keepclone/auth/widgets/busy_button.dart';
import 'package:keepclone/core/core_bindings.dart';

import '../support/core_harness.dart';
import '../support/fake_core_client.dart';

const _address = 'https://notes.example.com';

void main() {
  group('the server is asked what it is before a secret is typed', () {
    testWidgets('a server that answers puts the join form on screen', (
      tester,
    ) async {
      final screen = await _pump(tester);
      await _testConnection(tester);

      expect(
        find.text('Connected. This server can create new accounts.'),
        findsOneWidget,
      );
      expect(find.text('Connect this device'), findsOneWidget);
      check(
        screen.core.commands.single,
      ).equals(const Command.serverInfo(baseUrl: _address));
    });

    testWidgets('a server that creates no accounts offers no way to', (
      tester,
    ) async {
      await _pump(tester, registrationOpen: false);
      await _testConnection(tester);

      expect(
        find.text('Connected. This server needs a key you already have.'),
        findsOneWidget,
      );
      expect(find.text('Create a new account instead'), findsNothing);
    });

    testWidgets('text that is not an address is refused before it is sent', (
      tester,
    ) async {
      final screen = await _pump(tester);
      await tester.enterText(_field('Server address'), 'notes.example.com');
      await tester.tap(find.text('Test connection'));
      await tester.pumpAndSettle();

      expect(
        find.text('Enter a full address, including http:// or https://.'),
        findsOneWidget,
      );
      check(screen.core.commands).isEmpty();
    });

    testWidgets('a server that cannot be reached says so and keeps the form', (
      tester,
    ) async {
      await _pump(tester, serverInfo: const Failure.offline());
      await _testConnection(tester);

      expect(
        find.text(
          'Could not reach that server. Check the address, and that you '
          'are online.',
        ),
        findsOneWidget,
      );
      expect(find.text('Test connection'), findsOneWidget);
    });

    testWidgets('a build below the server floor is a dead end naming both', (
      tester,
    ) async {
      await _pump(tester, tooOld: true);
      await _testConnection(tester);

      expect(
        find.text('It needs version 7 or newer; this build speaks 3.'),
        findsOneWidget,
      );
      expect(find.text('Connect this device'), findsNothing);
      expect(find.text('Test connection'), findsNothing);
    });
  });

  group('the cleartext caution is about the address and nothing else', () {
    testWidgets('a non-local http address raises it', (tester) async {
      await _pump(tester);
      await tester.enterText(
        _field('Server address'),
        'http://notes.example.com',
      );
      await tester.pumpAndSettle();

      expect(find.textContaining('This address is not encrypted'), findsOne);
    });

    testWidgets('an address on this network does not', (tester) async {
      await _pump(tester);
      await tester.enterText(_field('Server address'), 'http://10.0.2.2:8080');
      await tester.pumpAndSettle();

      expect(
        find.textContaining('This address is not encrypted'),
        findsNothing,
      );
    });
  });

  group('joining an account', () {
    testWidgets('a typed secret crosses once, and the fields are emptied', (
      tester,
    ) async {
      final screen = await _pump(tester);
      await _testConnection(tester);
      await tester.enterText(_field('API key'), 'kc_1');
      await tester.enterText(_field('Recovery code or passphrase'), 'sec');
      await tester.enterText(_field('Recovery code or passphrase'), 'secret');
      await tester.pump();

      check(screen.crossing.crossed).isEmpty();

      await tester.tap(find.text('Connect this device'));
      await tester.pumpAndSettle();

      check(screen.crossing.crossed).deepEquals(['kc_1', 'secret']);
      check(_controller(tester, 'API key').text).isEmpty();
      check(_controller(tester, 'Recovery code or passphrase').text).isEmpty();
    });

    testWidgets('the key and the secret reach the core as handles', (
      tester,
    ) async {
      final screen = await _pump(tester);
      await _enrol(tester, secret: 'secret');

      final enrol = screen.core.commands.whereType<Command_Enrol>().single;
      check(enrol.baseUrl).equals(_address);
      check(enrol.apiKey).isA<_Handle>();
      check(enrol.secret).isA<_Handle>();
    });

    testWidgets('an empty secret field sends no secret at all', (tester) async {
      final screen = await _pump(tester);
      await _enrol(tester, secret: '');

      check(
        screen.core.commands.whereType<Command_Enrol>().single.secret,
      ).isNull();
    });

    testWidgets('no key typed asks for one and sends nothing', (tester) async {
      final screen = await _pump(tester);
      await _testConnection(tester);
      await tester.tap(find.text('Connect this device'));
      await tester.pumpAndSettle();

      expect(find.text('Enter the API key for your account.'), findsOneWidget);
      check(screen.core.commands.whereType<Command_Enrol>()).isEmpty();
    });

    testWidgets('a new account is created and then joined with its key', (
      tester,
    ) async {
      final screen = await _pump(tester);
      await _testConnection(tester);
      await tester.tap(find.text('Create a new account instead'));
      await tester.pumpAndSettle();

      check(
        screen.core.commands.map((command) => command.runtimeType),
      ).any((command) => command.equals(Command_CreateAccount));
      check(
        screen.core.commands.whereType<Command_Enrol>().single.apiKey,
      ).isA<_Handle>();
    });
  });

  group('what the ladder refuses is what the screen says', () {
    testWidgets('a wrong secret says so and keeps what was typed', (
      tester,
    ) async {
      await _pump(tester, enrol: const Failure.wrongSecret());
      await _enrol(tester, secret: 'wrong');

      expect(
        find.text(
          'That passphrase or recovery code did not open this account.',
        ),
        findsOneWidget,
      );
      check(_controller(tester, 'API key').text).equals('kc_1');
      check(
        _controller(tester, 'Recovery code or passphrase').text,
      ).equals('wrong');
    });

    testWidgets('a key the server does not know says which key is meant', (
      tester,
    ) async {
      await _pump(tester, enrol: const Failure.invalidApiKey());
      await _enrol(tester, secret: '');

      expect(find.textContaining('That key was not recognised'), findsOne);
    });

    testWidgets('an account with keys and nothing typed asks for a secret', (
      tester,
    ) async {
      await _pump(tester, enrol: const Failure.secretRequired());
      await _enrol(tester, secret: '');

      expect(find.textContaining('This account has keys already'), findsOne);
    });

    testWidgets('an account that will take no more devices says so', (
      tester,
    ) async {
      await _pump(tester, enrol: const Failure.accountFull());
      await _enrol(tester, secret: '');

      expect(find.textContaining('will take no more devices'), findsOne);
    });

    testWidgets('a keystore that refuses says nothing was written', (
      tester,
    ) async {
      await _pump(
        tester,
        enrol: const Failure.secureStoreRefused(message: 'user not present'),
      );
      await _enrol(tester, secret: '');

      expect(find.textContaining('nothing was written'), findsOne);
      expect(find.textContaining('user not present'), findsOne);
      expect(find.text('Connect this device'), findsOneWidget);
    });

    testWidgets('a keystore that is not there says to unlock the device', (
      tester,
    ) async {
      await _pump(
        tester,
        enrol: const Failure.secureStoreUnavailable(message: 'locked'),
      );
      await _enrol(tester, secret: '');

      expect(find.textContaining('Unlock the device and try again'), findsOne);
      expect(find.text('Connect this device'), findsOneWidget);
    });
  });

  group('an account whose keys the server lost', () {
    testWidgets('offers the device still holding them a way back', (
      tester,
    ) async {
      final screen = await _pump(
        tester,
        enrol: const Failure.accountHasRecords(),
      );
      await _enrol(tester, secret: '');

      expect(find.textContaining('keys are missing from the server'), findsOne);
      await tester.tap(find.textContaining('put them back and join'));
      await tester.pumpAndSettle();

      check(
        screen.core.commands
            .whereType<Command_RestoreKeysAndEnrol>()
            .single
            .baseUrl,
      ).equals(_address);
    });

    testWidgets('a device holding no keyring is told plainly', (tester) async {
      await _pump(
        tester,
        enrol: const Failure.accountHasRecords(),
        restoreKeysAndEnrol: const Failure.keyringNotHeld(),
      );
      await _enrol(tester, secret: '');
      await tester.tap(find.textContaining('put them back and join'));
      await tester.pumpAndSettle();

      expect(
        find.textContaining("This device does not hold this account's keys"),
        findsOne,
      );
    });
  });

  group('an account made but not joined', () {
    testWidgets('says what is true: the account exists, the join did not', (
      tester,
    ) async {
      final screen = await _pump(tester, enrol: const Failure.offline());
      await _testConnection(tester);
      await tester.tap(find.text('Create a new account instead'));
      await tester.pumpAndSettle();

      expect(
        find.textContaining('Your account was made on that server'),
        findsOne,
      );
      expect(find.textContaining('Nothing else was made'), findsOne);
      check(
        screen.core.commands.whereType<Command_CreateAccount>().length,
      ).equals(1);
    });

    testWidgets('is joined again with the key it already holds', (
      tester,
    ) async {
      final screen = await _pump(tester, enrol: const Failure.offline());
      await _testConnection(tester);
      await tester.tap(find.text('Create a new account instead'));
      await tester.pumpAndSettle();

      expect(find.text('Create a new account instead'), findsNothing);
      await tester.tap(find.text('Join the account just created'));
      await tester.pumpAndSettle();

      check(
        screen.core.commands.whereType<Command_CreateAccount>().length,
      ).equals(1);
      final joins = screen.core.commands.whereType<Command_Enrol>();
      check(joins.length).equals(2);
      check(joins.last.apiKey).isA<_Handle>();
      expect(find.textContaining('kc_minted'), findsNothing);
    });

    testWidgets('offers no second account once one has been made', (
      tester,
    ) async {
      await _pump(tester, enrol: const Failure.offline());
      await _testConnection(tester);
      await tester.tap(find.text('Create a new account instead'));
      await tester.pumpAndSettle();

      expect(find.text('Create a new account instead'), findsNothing);
      expect(find.text('Join the account just created'), findsOneWidget);
    });
  });

  group('a command in flight', () {
    testWidgets('cannot be sent twice by tapping twice', (tester) async {
      final screen = await _pump(tester);
      await _testConnection(tester);
      await tester.enterText(_field('API key'), 'kc_1');
      screen.crossing.holdOpen = Completer<void>();

      // By its type, not its label: a busy button draws a spinner in
      // place of the words.
      await tester.tap(find.byType(BusyButton));
      await tester.pump();
      await tester.tap(find.byType(BusyButton), warnIfMissed: false);
      await tester.pump();

      check(screen.crossing.crossed).deepEquals(['kc_1']);
      screen.crossing.holdOpen!.complete();
      await tester.pumpAndSettle();

      check(screen.core.commands.whereType<Command_Enrol>().length).equals(1);
    });

    testWidgets('writes nothing into a screen that has gone', (tester) async {
      final screen = await _pump(tester);
      await _testConnection(tester);
      await tester.enterText(_field('API key'), 'kc_1');
      screen.crossing.holdOpen = Completer<void>();
      await tester.tap(find.byType(BusyButton));
      await tester.pump();

      // The phase moved under it, which is how this screen ordinarily
      // leaves: the route is replaced while the command is in flight.
      await tester.pumpWidget(const MaterialApp(home: Placeholder()));
      screen.crossing.holdOpen!.complete();
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
    });
  });

  testWidgets('a field is emptied when the screen goes', (tester) async {
    await _pump(tester);
    await _testConnection(tester);
    await tester.enterText(_field('API key'), 'kc_1');
    await tester.pump();
    final apiKey = _controller(tester, 'API key');

    await tester.pumpWidget(const MaterialApp(home: Placeholder()));
    await tester.pumpAndSettle();

    check(apiKey.text).isEmpty();
  });
}

/// A secret as it crosses, with the plaintext kept so an assertion
/// that reached it could see it.
final class _Handle implements SecretString {
  _Handle(this.plaintext);

  final String plaintext;

  @override
  void dispose() {}

  @override
  bool get isDisposed => false;
}

/// The crossing, with the real one's two calls counted instead of made:
/// the way in needs the core library, and this test runs with none.
///
/// [holdOpen] is what makes an in-flight command observable: the
/// command waits on it, so a test can pump a frame and tap again while
/// it is still on its way.
final class _Crossing implements SecretCrossing {
  final List<String> crossed = [];
  Completer<void>? holdOpen;

  @override
  Future<SecretString> of(String text) async {
    crossed.add(text);
    await holdOpen?.future;
    return _Handle(text);
  }

  @override
  Future<String> revealed(SecretString secret) async =>
      (secret as _Handle).plaintext;
}

/// The screen, its fake core and its fake crossing, as one thing.
final class _Screen {
  _Screen(this.core, this.crossing);

  final FakeCoreClient core;
  final _Crossing crossing;
}

Future<_Screen> _pump(
  WidgetTester tester, {
  bool registrationOpen = true,
  bool tooOld = false,
  Failure? serverInfo,
  Failure? enrol,
  Failure? restoreKeysAndEnrol,
}) async {
  final crossing = _Crossing();
  final core = FakeCoreClient(
    answering: (command) => switch (command) {
      Command_ServerInfo() when serverInfo != null => Reply.refused(
        failure: serverInfo,
      ),
      Command_ServerInfo() => Reply.serverDescribed(
        server: ServerDescription(
          registrationOpen: registrationOpen,
          apiVersion: 7,
          minApiVersion: 7,
          thisAppApiVersion: 3,
          tooOld: tooOld,
        ),
      ),
      Command_Enrol() when enrol != null => Reply.refused(failure: enrol),
      Command_Enrol() => const Reply.enrolled(
        accountId: 'account-1',
        deviceId: 'device-1',
      ),
      Command_RestoreKeysAndEnrol() when restoreKeysAndEnrol != null =>
        Reply.refused(failure: restoreKeysAndEnrol),
      Command_RestoreKeysAndEnrol() => const Reply.enrolled(
        accountId: 'account-1',
        deviceId: 'device-1',
      ),
      Command_CreateAccount() => Reply.accountCreated(
        accountId: 'account-1',
        apiKey: _Handle('kc_minted'),
      ),
      _ => const Reply.done(),
    },
  );
  await CoreHarness(
    core: core,
  ).pump(tester, (core) => ConnectScreen(core: core, crossing: crossing));
  return _Screen(core, crossing);
}

Future<void> _testConnection(WidgetTester tester) async {
  await tester.enterText(_field('Server address'), _address);
  await tester.tap(find.text('Test connection'));
  await tester.pumpAndSettle();
}

Future<void> _enrol(WidgetTester tester, {required String secret}) async {
  await _testConnection(tester);
  await tester.enterText(_field('API key'), 'kc_1');
  if (secret.isNotEmpty) {
    await tester.enterText(_field('Recovery code or passphrase'), secret);
  }
  await tester.tap(find.text('Connect this device'));
  await tester.pumpAndSettle();
}

Finder _field(String label) =>
    find.ancestor(of: find.text(label), matching: find.byType(TextField));

TextEditingController _controller(WidgetTester tester, String label) =>
    tester.widget<TextField>(_field(label)).controller!;
