import 'package:checks/checks.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/auth/domain/keyring_vault.dart';
import 'package:keepclone/auth/domain/passphrase_service.dart';
import 'package:keepclone/auth/presentation/passphrase_screen.dart';
import 'package:keepclone/core/network/api_client.dart';
import 'package:provider/provider.dart';

/// A [PassphraseService] that answers without a server or a key derivation.
///
/// A fake rather than the real service over a fake transport, and for a
/// reason worth knowing: **Argon2id never completes inside `testWidgets`**.
/// It yields through real timers, and a widget test's clock is fake, so the
/// await never returns and the test hangs rather than failing. The real
/// service is exercised against the real crypto in
/// `passphrase_service_test.dart`; what is under test here is the screen.
class _FakePassphrases implements PassphraseService {
  _FakePassphrases({this.hasOne = false});

  bool hasOne;

  /// What a change throws instead of succeeding, or null when it works.
  Object? failure;

  /// What reading the account's state throws instead of answering.
  Object? loadFailure;

  final List<({String passphrase, String? current})> setCalls = [];
  final List<String> removeCalls = [];

  @override
  Future<bool> hasPassphrase() async {
    final thrown = loadFailure;
    if (thrown != null) throw thrown;
    return hasOne;
  }

  @override
  Future<void> setPassphrase({
    required String passphrase,
    String? current,
  }) async {
    setCalls.add((passphrase: passphrase, current: current));
    final thrown = failure;
    if (thrown != null) throw thrown;
    hasOne = true;
  }

  @override
  Future<void> removePassphrase({required String current}) async {
    removeCalls.add(current);
    final thrown = failure;
    if (thrown != null) throw thrown;
    hasOne = false;
  }
}

void main() {
  /// The screen as it is actually reached: pushed from somewhere, so that
  /// leaving it on success has somewhere to leave to.
  Widget hostFor(PassphraseService passphrases) =>
      Provider<PassphraseService>.value(
        value: passphrases,
        child: MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => const PassphraseScreen(),
                  ),
                ),
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      );

  Future<void> openScreen(
    WidgetTester tester,
    PassphraseService service,
  ) async {
    await tester.pumpWidget(hostFor(service));
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
  }

  Future<void> typeInto(WidgetTester tester, String label, String text) =>
      tester.enterText(find.widgetWithText(TextField, label), text);

  /// Presses a button by its label, scrolling to it first.
  ///
  /// The explainer above the fields makes this screen taller than the test
  /// window, so a plain `tap` on the button below them lands on nothing.
  Future<void> press(WidgetTester tester, String label) async {
    final button = find.text(label);
    await tester.ensureVisible(button);
    await tester.pumpAndSettle();
    await tester.tap(button);
    await tester.pumpAndSettle();
  }

  testWidgets('says what a passphrase does and does not protect', (
    tester,
  ) async {
    await openScreen(tester, _FakePassphrases());

    // The four claims `doc/recovery.md` and ADR-0020 make, in the order a
    // user meets them.
    check(
      find.textContaining('only when you connect a new device').evaluate(),
    ).isNotEmpty();
    check(
      find
          .textContaining('does not protect the notes already on this device')
          .evaluate(),
    ).isNotEmpty();
    check(
      find.textContaining('recovery code keeps working').evaluate(),
    ).isNotEmpty();
    check(
      find.textContaining('convenience rather than protection').evaluate(),
    ).isNotEmpty();
  });

  testWidgets('an account with none is offered one, and nothing to remove', (
    tester,
  ) async {
    await openScreen(tester, _FakePassphrases());

    check(find.text('Set passphrase').evaluate()).isNotEmpty();
    check(find.text('Remove passphrase').evaluate()).isEmpty();
    check(
      find.text('Current passphrase or recovery code').evaluate(),
    ).isEmpty();
  });

  testWidgets('an account with one is offered to change or remove it', (
    tester,
  ) async {
    await openScreen(tester, _FakePassphrases(hasOne: true));

    check(find.text('Change passphrase').evaluate()).isNotEmpty();
    check(find.text('Remove passphrase').evaluate()).isNotEmpty();
    check(
      find.text('Current passphrase or recovery code').evaluate(),
    ).isNotEmpty();
  });

  testWidgets('setting one reports it and returns where the user was', (
    tester,
  ) async {
    final passphrases = _FakePassphrases();
    await openScreen(tester, passphrases);

    await typeInto(tester, 'New passphrase', 'correct horse battery');
    await typeInto(
      tester,
      'Repeat the new passphrase',
      'correct horse battery',
    );
    await press(tester, 'Set passphrase');

    check(passphrases.setCalls).length.equals(1);
    check(
      passphrases.setCalls.single.passphrase,
    ).equals('correct horse battery');
    // No account has one yet, so there is nothing to prove and nothing asked.
    check(passphrases.setCalls.single.current).isNull();
    check(find.text('Passphrase set.').evaluate()).isNotEmpty();
    check(find.byType(PassphraseScreen).evaluate()).isEmpty();
  });

  testWidgets('changing one sends the secret typed into the current field', (
    tester,
  ) async {
    final passphrases = _FakePassphrases(hasOne: true);
    await openScreen(tester, passphrases);

    await typeInto(
      tester,
      'Current passphrase or recovery code',
      'the old one',
    );
    await typeInto(tester, 'New passphrase', 'the new one');
    await typeInto(tester, 'Repeat the new passphrase', 'the new one');
    await press(tester, 'Change passphrase');

    check(passphrases.setCalls.single.current).equals('the old one');
    check(find.text('Passphrase changed.').evaluate()).isNotEmpty();
  });

  testWidgets('a short passphrase is refused before anything is sent', (
    tester,
  ) async {
    final passphrases = _FakePassphrases();
    await openScreen(tester, passphrases);

    await typeInto(tester, 'New passphrase', 'short');
    await typeInto(tester, 'Repeat the new passphrase', 'short');
    await press(tester, 'Set passphrase');

    check(passphrases.setCalls).isEmpty();
    check(find.text('Use at least 8 characters.').evaluate()).isNotEmpty();
  });

  testWidgets('a mistyped repeat is refused before anything is sent', (
    tester,
  ) async {
    final passphrases = _FakePassphrases();
    await openScreen(tester, passphrases);

    await typeInto(tester, 'New passphrase', 'a good passphrase');
    await typeInto(tester, 'Repeat the new passphrase', 'a good passphrsae');
    await press(tester, 'Set passphrase');

    check(passphrases.setCalls).isEmpty();
    check(
      find.text('The two new passphrases do not match.').evaluate(),
    ).isNotEmpty();
  });

  testWidgets('a wrong secret keeps the user here and says nothing changed', (
    tester,
  ) async {
    final passphrases = _FakePassphrases(hasOne: true);
    passphrases.failure = const UnlockFailure(
      'that passphrase or recovery code does not open this account',
    );
    await openScreen(tester, passphrases);

    await typeInto(tester, 'Current passphrase or recovery code', 'a guess');
    await typeInto(tester, 'New passphrase', 'the new one');
    await typeInto(tester, 'Repeat the new passphrase', 'the new one');
    await press(tester, 'Change passphrase');

    check(find.byType(PassphraseScreen).evaluate()).isNotEmpty();
    check(find.textContaining('Nothing was changed').evaluate()).isNotEmpty();
  });

  testWidgets('removing asks first, and a cancelled question changes nothing', (
    tester,
  ) async {
    final passphrases = _FakePassphrases(hasOne: true);
    await openScreen(tester, passphrases);

    await press(tester, 'Remove passphrase');
    check(find.text('Remove the passphrase?').evaluate()).isNotEmpty();
    await press(tester, 'Cancel');

    check(passphrases.removeCalls).isEmpty();
  });

  testWidgets('and goes ahead once it is answered', (tester) async {
    final passphrases = _FakePassphrases(hasOne: true);
    await openScreen(tester, passphrases);

    await typeInto(
      tester,
      'Current passphrase or recovery code',
      'the real one',
    );
    await press(tester, 'Remove passphrase');
    await press(tester, 'Remove');

    check(passphrases.removeCalls).deepEquals(['the real one']);
    check(find.text('Passphrase removed.').evaluate()).isNotEmpty();
  });

  testWidgets('a server it cannot reach says so, and offers to try again', (
    tester,
  ) async {
    final passphrases = _FakePassphrases();
    passphrases.loadFailure = const ApiException(
      message: 'could not reach the server: nothing is listening',
    );
    await openScreen(tester, passphrases);

    check(
      find.textContaining('changing it needs the server').evaluate(),
    ).isNotEmpty();
    check(find.text('Set passphrase').evaluate()).isEmpty();

    passphrases.loadFailure = null;
    await press(tester, 'Try again');

    check(find.text('Set passphrase').evaluate()).isNotEmpty();
  });
}
