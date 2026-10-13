import 'dart:async';

import 'package:checks/checks.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/auth/connect_screen.dart';
import 'package:keepclone/auth/secret_crossing.dart';
import 'package:keepclone/auth/widgets/busy_button.dart';
import 'package:keepclone/core/core_bindings.dart';
import 'package:keepclone/core/core_client.dart';

import '../support/core_harness.dart';
import '../support/fake_core_client.dart';
import '../support/withholding_core.dart';

const _address = 'https://notes.example.com';
const _plainHttp = 'http://notes.example.com';

const _warning =
    'This address is not encrypted. Someone on the network could use what '
    'this device sends to delete every note on every device, for good.';
const _theBox =
    'I understand someone on the network could delete all my notes, for '
    'good.';
const _about = 'About unencrypted addresses';

const _typeAnAddress =
    "Enter your server's address, such as notes.example.com.";
const _bareName = 'notes.example.com';
const _offline =
    'Could not reach that server. Check the address, and that you are '
    'online.';
const _tryHttp =
    'If your server uses http://, put http:// in place of https://.';

final _dialog = find.byType(AlertDialog);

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
      check(screen.core.commands).deepEquals([
        const Command.addressVerdict(typed: _address),
        const Command.serverInfo(baseUrl: _address),
      ]);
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
      const unusable = 'ftp://notes.example.com';
      final screen = await _pump(tester);
      await tester.enterText(_field('Server address'), unusable);
      await tester.tap(find.text('Test connection'));
      await tester.pumpAndSettle();

      expect(find.text(_typeAnAddress), findsOneWidget);
      check(_controller(tester, 'Server address').text).equals(unusable);
      check(
        screen.core.commands,
      ).deepEquals([const Command.addressVerdict(typed: unusable)]);
    });

    testWidgets('nothing typed is refused before it is sent', (tester) async {
      final screen = await _pump(tester);
      await tester.tap(find.text('Test connection'));
      await tester.pumpAndSettle();

      expect(find.text(_typeAnAddress), findsOneWidget);
      check(
        screen.core.commands,
      ).deepEquals([const Command.addressVerdict(typed: '')]);
    });

    testWidgets('the address cannot be edited while the core is asked', (
      tester,
    ) async {
      late WithholdingCore<CoreClient> core;
      await CoreHarness().pump(tester, (inner) {
        core = WithholdingCore(
          inner,
          withholds: (command) => command is Command_AddressVerdict,
        );
        return ConnectScreen(core: core, crossing: _Crossing());
      });
      await tester.enterText(_field('Server address'), _address);
      await tester.tap(find.text('Test connection'));
      await tester.pump();

      check(core.holding).equals(1);
      check(
        tester.widget<TextField>(_field('Server address')).enabled,
      ).equals(false);
      core.release();
      await tester.pumpAndSettle();
      check(
        tester.widget<TextField>(_field('Server address')).enabled,
      ).equals(true);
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
      expect(find.textContaining(_tryHttp), findsNothing);
      expect(find.text('Test connection'), findsOneWidget);
    });

    testWidgets('editing the address takes away what the old one answered', (
      tester,
    ) async {
      await _pump(tester, serverInfo: const Failure.offline());
      await _testConnection(tester);

      await tester.enterText(_field('Server address'), '$_address/');
      await tester.pumpAndSettle();

      expect(find.textContaining('Could not reach that server'), findsNothing);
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

  group('a name typed without http:// or https://', () {
    testWidgets('is completed to https:// in the field, and asked there', (
      tester,
    ) async {
      final screen = await _pump(tester);
      await _testConnection(tester, address: _bareName);

      check(_controller(tester, 'Server address').text).equals(_address);
      check(screen.core.commands).deepEquals([
        const Command.addressVerdict(typed: _bareName),
        const Command.serverInfo(baseUrl: _address),
      ]);
      expect(find.text(_connect), findsOneWidget);
      expect(find.text(_warning), findsNothing);
    });

    testWidgets('shows the completed address before the server answers', (
      tester,
    ) async {
      late WithholdingCore<CoreClient> core;
      await CoreHarness().pump(tester, (inner) {
        core = WithholdingCore(
          inner,
          withholds: (command) => command is Command_ServerInfo,
        );
        return ConnectScreen(core: core, crossing: _Crossing());
      });
      await tester.enterText(_field('Server address'), _bareName);
      await tester.tap(find.text('Test connection'));
      await tester.pump();

      check(core.holding).equals(1);
      check(_controller(tester, 'Server address').text).equals(_address);
      check(
        tester.widget<TextField>(_field('Server address')).enabled,
      ).equals(false);
      core.release();
      await tester.pumpAndSettle();
    });

    testWidgets('joins and makes an account at the completed address', (
      tester,
    ) async {
      final screen = await _pump(tester, enrol: const Failure.offline());
      await _testConnection(tester, address: _bareName);
      await tester.enterText(_field('API key'), 'kc_1');
      await _press(tester, _connect);
      await _createANewAccount(tester);

      final joins = screen.core.commands.whereType<Command_Enrol>();
      check(joins.map((join) => join.baseUrl)).deepEquals([_address, _address]);
      check(
        joins.map((join) => join.plainHttpConfirmed),
      ).deepEquals([false, false]);
      final create = screen.core.commands.whereType<Command_CreateAccount>();
      check(create.single.baseUrl).equals(_address);
    });

    testWidgets('that cannot be reached suggests http://', (tester) async {
      await _pump(tester, serverInfo: const Failure.offline());
      await _testConnection(tester, address: _bareName);

      expect(find.text('$_offline $_tryHttp'), findsOneWidget);
      check(_controller(tester, 'Server address').text).equals(_address);
    });

    testWidgets('that answers as something else suggests nothing', (
      tester,
    ) async {
      await _pump(tester, serverInfo: const Failure.notAKeepcloneServer());
      await _testConnection(tester, address: _bareName);

      expect(
        find.text(
          'Something answered at that address, but it is not a keepclone '
          'server.',
        ),
        findsOneWidget,
      );
      expect(find.textContaining(_tryHttp), findsNothing);
    });

    testWidgets('typed again as http:// gets the warning, and waits for it', (
      tester,
    ) async {
      final screen = await _pump(tester, httpsUnreachable: true);
      await _testConnection(tester, address: _bareName);
      expect(find.textContaining(_tryHttp), findsOneWidget);

      await _testConnection(tester, address: _plainHttp);

      expect(find.textContaining(_tryHttp), findsNothing);
      expect(find.text(_warning), findsOneWidget);
      check(_ticked(tester)).isFalse();
      check(_enabled(tester, _connect)).isFalse();
      await _tickTheBox(tester);
      await tester.enterText(_field('API key'), 'kc_1');
      await _press(tester, _connect);
      final enrol = screen.core.commands.whereType<Command_Enrol>().single;
      check(enrol.baseUrl).equals(_plainHttp);
      check(enrol.plainHttpConfirmed).isTrue();
    });
  });

  group('an http:// address joins only once the box is ticked', () {
    for (final address in [_plainHttp, 'http://192.168.1.10:8080']) {
      testWidgets('$address warns, and Connect and Create wait for the box', (
        tester,
      ) async {
        await _pump(tester);
        await tester.enterText(_field('Server address'), address);
        await tester.pumpAndSettle();
        expect(find.text(_warning), findsNothing);

        await _testConnection(tester, address: address);

        expect(find.text(_warning), findsOneWidget);
        check(_ticked(tester)).isFalse();
        check(_enabled(tester, _connect)).isFalse();
        check(_enabled(tester, _create)).isFalse();

        await _tickTheBox(tester);

        check(_ticked(tester)).isTrue();
        check(_enabled(tester, _connect)).isTrue();
        check(_enabled(tester, _create)).isTrue();
      });
    }

    testWidgets('ticked, Connect sends the confirmation with the key', (
      tester,
    ) async {
      final screen = await _pump(tester);
      await _testConnection(tester, address: _plainHttp);
      await _tickTheBox(tester);
      await tester.enterText(_field('API key'), 'kc_1');
      await _press(tester, _connect);

      final enrol = screen.core.commands.whereType<Command_Enrol>().single;
      check(enrol.plainHttpConfirmed).isTrue();
    });

    testWidgets('ticked, a new account is made and joined with it', (
      tester,
    ) async {
      final screen = await _pump(tester, enrol: const Failure.offline());
      await _testConnection(tester, address: _plainHttp);
      await _tickTheBox(tester);

      await _createANewAccount(tester);

      final create = screen.core.commands.whereType<Command_CreateAccount>();
      check(create.single.plainHttpConfirmed).isTrue();
      final enrol = screen.core.commands.whereType<Command_Enrol>();
      check(enrol.single.plainHttpConfirmed).isTrue();
    });

    testWidgets('joining the account just created waits for the box', (
      tester,
    ) async {
      final screen = await _pump(tester, enrol: const Failure.offline());
      await _testConnection(tester, address: _plainHttp);
      await _tickTheBox(tester);
      await _createANewAccount(tester);

      await _tickTheBox(tester);
      check(_enabled(tester, _joinTheNew)).isFalse();
      check(_enabled(tester, _connect)).isFalse();
      await _tickTheBox(tester);
      check(_enabled(tester, _joinTheNew)).isTrue();
      await _press(tester, _joinTheNew);

      final joins = screen.core.commands.whereType<Command_Enrol>();
      check(joins.length).equals(2);
      check(joins.last.plainHttpConfirmed).isTrue();
    });

    testWidgets('the keys-back repair waits for the box', (tester) async {
      final screen = await _pump(
        tester,
        enrol: const Failure.accountHasRecords(),
      );
      await _testConnection(tester, address: _plainHttp);
      await _tickTheBox(tester);
      await tester.enterText(_field('API key'), 'kc_1');
      await _press(tester, _connect);

      await _tickTheBox(tester);
      check(_enabled(tester, _putTheKeysBack)).isFalse();
      await _tickTheBox(tester);
      check(_enabled(tester, _putTheKeysBack)).isTrue();
      await _press(tester, _putTheKeysBack);

      final restore = screen.core.commands
          .whereType<Command_RestoreKeysAndEnrol>()
          .single;
      check(restore.plainHttpConfirmed).isTrue();
    });

    testWidgets('an edit of the address unticks the box', (tester) async {
      final screen = await _pump(tester);
      await _testConnection(tester, address: _plainHttp);
      await _tickTheBox(tester);

      await _testConnection(tester, address: '$_plainHttp/');

      check(_ticked(tester)).isFalse();
      check(_enabled(tester, _connect)).isFalse();
      await tester.enterText(_field('API key'), 'kc_1');
      await tester.showKeyboard(_field('Recovery code'));
      await _pressEnter(tester, 'Recovery code');
      final enrol = screen.core.commands.whereType<Command_Enrol>().single;
      check(enrol.baseUrl).equals('$_plainHttp/');
      check(enrol.plainHttpConfirmed).isFalse();
    });

    testWidgets('Enter in the recovery code, unticked, says to tick it', (
      tester,
    ) async {
      final screen = await _pump(
        tester,
        enrol: const Failure.plainHttpNotConfirmed(),
      );
      await _testConnection(tester, address: _plainHttp);
      await tester.enterText(_field('API key'), 'kc_1');
      await tester.showKeyboard(_field('Recovery code'));

      await _pressEnter(tester, 'Recovery code');

      expect(
        find.text('To connect over http://, tick the box above first.'),
        findsOneWidget,
      );
      final enrol = screen.core.commands.whereType<Command_Enrol>().single;
      check(enrol.plainHttpConfirmed).isFalse();
    });

    testWidgets('the warning follows the core, not the text: http', (
      tester,
    ) async {
      await _pump(tester, verdict: AddressVerdict.http);
      await _testConnection(tester);

      expect(find.text(_warning), findsOneWidget);
      check(_enabled(tester, _connect)).isFalse();
    });

    testWidgets('the warning follows the core, not the text: https', (
      tester,
    ) async {
      await _pump(tester, verdict: AddressVerdict.https);
      await _testConnection(tester, address: _plainHttp);

      expect(find.text(_warning), findsNothing);
      check(_enabled(tester, _connect)).isTrue();
    });

    testWidgets('the warning wears a struck padlock in the error colour', (
      tester,
    ) async {
      await _pump(tester);
      await _testConnection(tester, address: _plainHttp);

      final icon = tester.widget<Icon>(
        find.byIcon(Icons.no_encryption_outlined),
      );
      final scheme = Theme.of(tester.element(find.byWidget(icon))).colorScheme;
      check(icon.color).equals(scheme.error);
    });

    testWidgets('ticking the box moves no control', (tester) async {
      _aPhone(tester);
      await _pump(tester);
      await _testConnection(tester, address: _plainHttp);
      final drawn = _positions(tester);

      await _tickTheBox(tester);

      check(_positions(tester)).deepEquals(drawn);
    });
  });

  group('the (i) beside the warning', () {
    testWidgets('explains, and closes with the keyboard shut', (tester) async {
      await _pump(tester);
      await _testConnection(tester, address: _plainHttp);
      await tester.showKeyboard(_field('API key'));

      await tester.tap(find.byTooltip(_about));
      await tester.pumpAndSettle();

      expect(
        find.descendant(of: _dialog, matching: find.text(_about)),
        findsOne,
      );
      for (final words in [
        'your notes stay sealed',
        'sign every device out',
        'unless they guess your passphrase',
        'WireGuard or Tailscale',
        'with a DNS challenge',
      ]) {
        expect(find.textContaining(words), findsOneWidget, reason: words);
      }
      await tester.tap(find.text('Close'));
      await tester.pumpAndSettle();

      expect(_dialog, findsNothing);
      check(_hasFocus(tester, 'API key')).isFalse();
      check(tester.testTextInput.isVisible).isFalse();
    });

    testWidgets('has a name a screen reader reads', (tester) async {
      final semantics = tester.ensureSemantics();
      await _pump(tester);
      await _testConnection(tester, address: _plainHttp);

      expect(find.bySemanticsLabel(_about), findsOneWidget);
      semantics.dispose();
    });
  });

  group('an https:// address joins with nothing in the way', () {
    testWidgets('no warning, no box, and Connect and the repair carry no', (
      tester,
    ) async {
      final screen = await _pump(
        tester,
        enrol: const Failure.accountHasRecords(),
      );
      await _testConnection(tester);

      expect(find.text(_warning), findsNothing);
      expect(find.byType(CheckboxListTile), findsNothing);
      expect(find.byTooltip(_about), findsNothing);
      check(_enabled(tester, _connect)).isTrue();
      check(_enabled(tester, _create)).isTrue();
      await tester.enterText(_field('API key'), 'kc_1');
      await _press(tester, _connect);
      check(_enabled(tester, _putTheKeysBack)).isTrue();
      await _press(tester, _putTheKeysBack);

      final enrol = screen.core.commands.whereType<Command_Enrol>().single;
      check(enrol.plainHttpConfirmed).isFalse();
      final restore = screen.core.commands
          .whereType<Command_RestoreKeysAndEnrol>()
          .single;
      check(restore.plainHttpConfirmed).isFalse();
    });

    testWidgets('a new account and both its joins carry no confirmation', (
      tester,
    ) async {
      final screen = await _pump(tester, enrol: const Failure.offline());
      await _testConnection(tester);
      await _createANewAccount(tester);
      check(_enabled(tester, _joinTheNew)).isTrue();
      await _press(tester, _joinTheNew);

      final create = screen.core.commands.whereType<Command_CreateAccount>();
      check(create.single.plainHttpConfirmed).isFalse();
      final joins = screen.core.commands.whereType<Command_Enrol>();
      check(
        joins.map((join) => join.plainHttpConfirmed),
      ).deepEquals([false, false]);
    });
  });

  group('joining an account', () {
    testWidgets('a typed secret crosses once, and the fields are emptied', (
      tester,
    ) async {
      final screen = await _pump(tester);
      await _testConnection(tester);
      await tester.enterText(_field('API key'), 'kc_1');
      await tester.enterText(_field('Recovery code'), 'sec');
      await tester.enterText(_field('Recovery code'), 'secret');
      await tester.pump();

      check(screen.crossing.crossed).isEmpty();

      await tester.tap(find.text('Connect this device'));
      await tester.pumpAndSettle();

      check(screen.crossing.crossed).deepEquals(['kc_1', 'secret']);
      check(_controller(tester, 'API key').text).isEmpty();
      check(_controller(tester, 'Recovery code').text).isEmpty();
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

    testWidgets('Enter in the API key moves on to the recovery code', (
      tester,
    ) async {
      final screen = await _pump(tester);
      await _testConnection(tester);
      await tester.showKeyboard(_field('API key'));
      await tester.enterText(_field('API key'), 'kc_1');

      await _pressEnter(tester, 'API key');

      check(_hasFocus(tester, 'Recovery code')).isTrue();
      check(tester.testTextInput.isVisible).isTrue();
      check(screen.core.commands.whereType<Command_Enrol>()).isEmpty();

      await tester.enterText(_field('Recovery code'), 'secret');
      await _pressEnter(tester, 'Recovery code');

      check(screen.core.commands.whereType<Command_Enrol>()).length.equals(1);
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
      await _createANewAccount(tester);

      check(
        screen.core.commands.map((command) => command.runtimeType),
      ).deepEquals([
        Command_AddressVerdict,
        Command_ServerInfo,
        Command_CreateAccount,
        Command_Enrol,
      ]);
      check(
        screen.core.commands.whereType<Command_Enrol>().single.apiKey,
      ).isA<_Handle>();
    });
  });

  group('a new account is asked for before it is made', () {
    testWidgets('one tap asks, and sends nothing while the question is up', (
      tester,
    ) async {
      final screen = await _pump(tester);
      await _testConnection(tester);

      await tester.tap(find.text('Create a new account instead'));
      await tester.pumpAndSettle();

      expect(find.text('Create a new account?'), findsOneWidget);
      expect(
        find.textContaining('a new, empty account on this server'),
        findsOneWidget,
      );
      check(screen.core.commands.whereType<Command_CreateAccount>()).isEmpty();
    });

    testWidgets('answering yes sends exactly one CreateAccount', (
      tester,
    ) async {
      final screen = await _pump(tester);
      await _testConnection(tester);

      await _createANewAccount(tester);

      check(
        screen.core.commands.whereType<Command_CreateAccount>().single.baseUrl,
      ).equals(_address);
      expect(find.text('Create a new account?'), findsNothing);
    });

    testWidgets('Cancel sends nothing, keeps every field, and asks again', (
      tester,
    ) async {
      final screen = await _pump(tester);
      await _testConnection(tester);
      await tester.enterText(_field('API key'), 'kc_1');
      await tester.enterText(_field('Recovery code'), 'secret');

      await tester.tap(find.text('Create a new account instead'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();

      check(
        screen.core.commands.map((command) => command.runtimeType),
      ).deepEquals([Command_AddressVerdict, Command_ServerInfo]);
      check(screen.crossing.crossed).isEmpty();
      check(_controller(tester, 'Server address').text).equals(_address);
      check(_controller(tester, 'API key').text).equals('kc_1');
      check(_controller(tester, 'Recovery code').text).equals('secret');

      await tester.tap(find.text('Create a new account instead'));
      await tester.pumpAndSettle();

      expect(find.text('Create a new account?'), findsOneWidget);
    });

    testWidgets('Cancel leaves the keyboard shut and every control in place', (
      tester,
    ) async {
      _aPhone(tester);
      await _pump(tester);
      await _testConnection(tester);
      final drawn = _positions(tester);
      await tester.showKeyboard(_field('Recovery code'));

      await tester.tap(find.text('Create a new account instead'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();

      check(_hasFocus(tester, 'Recovery code')).isFalse();
      check(_hasFocus(tester, 'API key')).isFalse();
      check(tester.testTextInput.isVisible).isFalse();
      check(_positions(tester)).deepEquals(drawn);
    });

    testWidgets('a create the server refuses says so, and asks again', (
      tester,
    ) async {
      // The server answered that it was open, then closed registration
      // before the create reached it.
      final screen = await _pump(
        tester,
        createAccount: const Failure.registrationClosed(),
      );
      await _testConnection(tester);
      await tester.enterText(_field('API key'), 'kc_1');
      await tester.enterText(_field('Recovery code'), 'secret');

      await _createANewAccount(tester);

      expect(
        find.textContaining('This server does not create accounts.'),
        findsOneWidget,
      );
      check(screen.core.commands.whereType<Command_Enrol>()).isEmpty();
      check(_controller(tester, 'Server address').text).equals(_address);
      check(_controller(tester, 'API key').text).equals('kc_1');
      check(_controller(tester, 'Recovery code').text).equals('secret');

      await tester.tap(find.text('Create a new account instead'));
      await tester.pumpAndSettle();

      expect(find.text('Create a new account?'), findsOneWidget);
    });

    testWidgets('tapping outside the question sends nothing', (tester) async {
      final screen = await _pump(tester);
      await _testConnection(tester);

      await tester.tap(find.text('Create a new account instead'));
      await tester.pumpAndSettle();
      await tester.tapAt(const Offset(4, 4));
      await tester.pumpAndSettle();

      expect(find.text('Create a new account?'), findsNothing);
      check(screen.core.commands.whereType<Command_CreateAccount>()).isEmpty();
    });

    testWidgets('going back from the question sends nothing', (tester) async {
      final screen = await _pump(tester);
      await _testConnection(tester);

      await tester.tap(find.text('Create a new account instead'));
      await tester.pumpAndSettle();
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();

      expect(find.text('Create a new account?'), findsNothing);
      expect(find.text('Create a new account instead'), findsOneWidget);
      check(screen.core.commands.whereType<Command_CreateAccount>()).isEmpty();
    });

    testWidgets('two taps before a frame ask once, and yes makes one account', (
      tester,
    ) async {
      final screen = await _pump(tester);
      await _testConnection(tester);

      // Pressed twice with no frame between, which is what two quick
      // taps are before the question's barrier has been drawn.
      final create = tester.widget<TextButton>(
        find.widgetWithText(TextButton, 'Create a new account instead'),
      );
      create.onPressed!();
      create.onPressed!();
      await tester.pumpAndSettle();

      expect(find.text('Create a new account?'), findsOneWidget);
      await tester.tap(find.text('Create account'));
      await tester.pumpAndSettle();

      expect(find.text('Create a new account?'), findsNothing);
      check(
        screen.core.commands.whereType<Command_CreateAccount>().length,
      ).equals(1);
    });

    testWidgets('a yes that lands after the screen has gone sends nothing', (
      tester,
    ) async {
      final screen = await _pump(tester);
      await _testConnection(tester);
      await tester.tap(find.text('Create a new account instead'));
      await tester.pumpAndSettle();
      final navigator = tester.state<NavigatorState>(find.byType(Navigator));
      final screenRoute = ModalRoute.of(
        tester.element(find.byType(ConnectScreen)),
      )!;

      // The phase moved under the question: the screen's route is
      // replaced, and the question, pushed above it, is still up.
      navigator.replace(
        oldRoute: screenRoute,
        newRoute: MaterialPageRoute<void>(builder: (_) => const Placeholder()),
      );
      await tester.pumpAndSettle();
      expect(find.byType(ConnectScreen), findsNothing);
      await tester.tap(find.text('Create account'));
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      check(screen.core.commands.whereType<Command_CreateAccount>()).isEmpty();
    });
  });

  group('the join form stays where it was drawn', () {
    testWidgets('opening the keyboard moves no control', (tester) async {
      _aPhone(tester);
      await _pump(tester);
      await _testConnection(tester);
      final closed = _positions(tester);

      _openTheKeyboard(tester);
      await tester.pumpAndSettle();

      check(_positions(tester)).deepEquals(closed);
    });

    testWidgets('a tap where the recovery field was drawn focuses it', (
      tester,
    ) async {
      _aPhone(tester);
      final screen = await _pump(tester);
      await _testConnection(tester);
      final recoveryField = tester.getCenter(_field('Recovery code'));
      await tester.tap(_field('API key'));
      _openTheKeyboard(tester);
      await tester.pumpAndSettle();

      await tester.tapAt(recoveryField);
      await tester.pumpAndSettle();

      check(_hasFocus(tester, 'Recovery code')).isTrue();
      expect(find.text('Create a new account?'), findsNothing);
      check(
        screen.core.commands.map((command) => command.runtimeType),
      ).deepEquals([Command_AddressVerdict, Command_ServerInfo]);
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
      check(_controller(tester, 'Recovery code').text).equals('wrong');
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
      await _createANewAccount(tester);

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
      await _createANewAccount(tester);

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

    testWidgets('keeps its key through an edit of the address', (tester) async {
      final screen = await _pump(tester, enrol: const Failure.offline());
      await _testConnection(tester);
      await _createANewAccount(tester);

      await tester.enterText(_field('Server address'), '$_address/');
      await tester.pumpAndSettle();
      expect(find.text('Join the account just created'), findsNothing);
      await _testConnection(tester);
      await tester.tap(find.text('Join the account just created'));
      await tester.pumpAndSettle();

      check(
        screen.core.commands.whereType<Command_CreateAccount>().length,
      ).equals(1);
      check(screen.core.commands.whereType<Command_Enrol>().length).equals(2);
    });

    testWidgets('offers no second account once one has been made', (
      tester,
    ) async {
      await _pump(tester, enrol: const Failure.offline());
      await _testConnection(tester);
      await _createANewAccount(tester);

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
  Failure? createAccount,
  AddressVerdict? verdict,
  bool httpsUnreachable = false,
}) async {
  final crossing = _Crossing();
  final core = FakeCoreClient(
    answering: (command) => switch (command) {
      Command_AddressVerdict() when verdict != null => Reply.addressVerdict(
        verdict: verdict,
      ),
      Command_ServerInfo() when serverInfo != null => Reply.refused(
        failure: serverInfo,
      ),
      // A server on plain http://, as the stack comes: https:// to it
      // fails its handshake.
      Command_ServerInfo(:final baseUrl)
          when httpsUnreachable && baseUrl.startsWith('https://') =>
        const Reply.refused(failure: Failure.offline()),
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
      Command_CreateAccount() when createAccount != null => Reply.refused(
        failure: createAccount,
      ),
      Command_CreateAccount() => Reply.accountCreated(
        accountId: 'account-1',
        apiKey: _Handle('kc_minted'),
      ),
      _ => FakeCoreClient.plainly(command),
    },
  );
  await CoreHarness(
    core: core,
  ).pump(tester, (core) => ConnectScreen(core: core, crossing: crossing));
  return _Screen(core, crossing);
}

Future<void> _testConnection(
  WidgetTester tester, {
  String address = _address,
}) async {
  await tester.enterText(_field('Server address'), address);
  // An edit takes the join form away and brings Test connection back,
  // a frame later.
  await tester.pump();
  await tester.tap(find.text('Test connection'));
  await tester.pumpAndSettle();
}

/// Ticks or unticks the box beside the http:// warning.
Future<void> _tickTheBox(WidgetTester tester) => _press(tester, _theBox);

/// Taps what holds [words], scrolled into view first when it is not:
/// the warning and its box push the lower controls below the test's
/// screen.
Future<void> _press(WidgetTester tester, String words) async {
  final exactly = find.text(words);
  final finder = exactly.evaluate().isEmpty
      ? find.textContaining(words)
      : exactly;
  final view = Offset.zero & tester.view.physicalSize;
  final centre = tester.getCenter(finder) * tester.view.devicePixelRatio;
  if (!view.contains(centre)) {
    await tester.ensureVisible(finder);
    await tester.pumpAndSettle();
  }
  await tester.tap(finder);
  await tester.pumpAndSettle();
}

bool _ticked(WidgetTester tester) =>
    tester.widget<CheckboxListTile>(find.byType(CheckboxListTile)).value!;

/// Whether the control whose words contain [words] can be pressed.
bool _enabled(WidgetTester tester, String words) => tester
    .widget<ButtonStyleButton>(
      find.ancestor(
        of: find.textContaining(words),
        matching: find.bySubtype<ButtonStyleButton>(),
      ),
    )
    .enabled;

/// Each control that sends a credential, by words its label holds.
const _connect = 'Connect this device';
const _create = 'Create a new account instead';
const _joinTheNew = 'Join the account just created';
const _putTheKeysBack = 'put them back and join';

Future<void> _enrol(WidgetTester tester, {required String secret}) async {
  await _testConnection(tester);
  await tester.enterText(_field('API key'), 'kc_1');
  if (secret.isNotEmpty) {
    await tester.enterText(_field('Recovery code'), secret);
  }
  await tester.tap(find.text('Connect this device'));
  await tester.pumpAndSettle();
}

/// Taps the create control and answers its question yes.
Future<void> _createANewAccount(WidgetTester tester) async {
  await _press(tester, _create);
  await tester.tap(find.text('Create account'));
  await tester.pumpAndSettle();
}

Finder _field(String label) =>
    find.ancestor(of: find.text(label), matching: find.byType(TextField));

/// Presses the keyboard's action key in the focused field: the key
/// sends the action the field asked the keyboard for.
Future<void> _pressEnter(WidgetTester tester, String label) async {
  final field = tester.widget<TextField>(_field(label));
  await tester.testTextInput.receiveAction(
    field.textInputAction ?? TextInputAction.done,
  );
  await tester.pumpAndSettle();
}

TextEditingController _controller(WidgetTester tester, String label) =>
    tester.widget<TextField>(_field(label)).controller!;

bool _hasFocus(WidgetTester tester, String label) => tester
    .widget<EditableText>(
      find.descendant(of: _field(label), matching: find.byType(EditableText)),
    )
    .focusNode
    .hasFocus;

/// The emulator the device checks run on: 1080 by 2400 pixels at 2.625,
/// so a keyboard's height means what it means on a phone.
void _aPhone(WidgetTester tester) {
  tester.view.physicalSize = const Size(1080, 2400);
  tester.view.devicePixelRatio = 2.625;
  addTearDown(tester.view.reset);
}

/// A docked keyboard as tall as Gboard's on that emulator, which covers
/// the lower part of the join form.
void _openTheKeyboard(WidgetTester tester) {
  tester.view.viewInsets = const FakeViewPadding(bottom: 882);
}

/// Where every control of the connect screen is drawn, by its name.
Map<String, Offset> _positions(WidgetTester tester) => {
  for (final (name, finder) in [
    ('heading', find.text('keepclone')),
    ('address', _field('Server address')),
    ('banner', find.textContaining('Connected.')),
    ('API key', _field('API key')),
    ('secret', _field('Recovery code')),
    ('connect', find.text('Connect this device')),
    ('create', find.text('Create a new account instead')),
  ])
    name: tester.getTopLeft(finder),
};
