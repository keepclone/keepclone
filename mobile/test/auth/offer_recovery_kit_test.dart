import 'dart:async';

import 'package:checks/checks.dart';
import 'package:flutter/material.dart' hide Card;
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/auth/offer_recovery_kit.dart';
import 'package:keepclone/auth/secret_crossing.dart';
import 'package:keepclone/core/core_bindings.dart';
import 'package:keepclone/core/core_client.dart';

import '../support/core_harness.dart';
import '../support/fake_core_client.dart';
import '../support/withholding_core.dart';

void main() {
  testWidgets('an account that has not saved its kit is asked about it', (
    tester,
  ) async {
    final account = _Account(kitSaved: false);
    await _pump(tester, account);

    await _makeTheOffer(tester);

    expect(find.text('Save your recovery kit?'), findsOneWidget);
  });

  testWidgets('and nothing is minted before the person has said yes', (
    tester,
  ) async {
    final account = _Account(kitSaved: false);
    await _pump(tester, account);

    await _makeTheOffer(tester);

    expect(find.text('Save your recovery kit?'), findsOneWidget);
    check(
      because: 'RecoveryKit mints a live key on the server',
      account.core.commands.whereType<Command_RecoveryKit>(),
    ).isEmpty();
  });

  testWidgets('saying yes mints the kit once and shows it', (tester) async {
    final account = _Account(kitSaved: false);
    await _pump(tester, account);
    await _makeTheOffer(tester);

    await tester.tap(find.text('Show the kit'));
    await tester.pumpAndSettle();

    check(
      account.core.commands.whereType<Command_RecoveryKit>().length,
    ).equals(1);
    expect(find.text('Your recovery kit'), findsOneWidget);
    expect(find.text('I have saved this'), findsOneWidget);
  });

  testWidgets('saying not now mints nothing', (tester) async {
    final account = _Account(kitSaved: false);
    await _pump(tester, account);
    await _makeTheOffer(tester);

    await tester.tap(find.text('Not now'));
    await tester.pumpAndSettle();

    check(account.core.commands.whereType<Command_RecoveryKit>()).isEmpty();
    expect(find.text('Save your recovery kit?'), findsNothing);
  });

  testWidgets('a question dismissed without an answer mints nothing', (
    tester,
  ) async {
    final account = _Account(kitSaved: false);
    await _pump(tester, account);
    await _makeTheOffer(tester);

    await tester.tapAt(const Offset(10, 10));
    await tester.pumpAndSettle();

    expect(find.text('Save your recovery kit?'), findsNothing);
    check(account.core.commands.whereType<Command_RecoveryKit>()).isEmpty();
  });

  testWidgets('an account that has saved its kit is not asked at all', (
    tester,
  ) async {
    final account = _Account(kitSaved: true);
    await _pump(tester, account);

    await _makeTheOffer(tester);

    expect(find.text('Save your recovery kit?'), findsNothing);
    check(account.core.commands.whereType<Command_RecoveryKit>()).isEmpty();
  });

  testWidgets('a settings read that was refused asks nothing', (tester) async {
    final account = _Account(kitSaved: false, refusingSettings: true);
    await _pump(tester, account);

    await _makeTheOffer(tester);

    expect(find.text('Save your recovery kit?'), findsNothing);
    expect(find.byType(AlertDialog), findsNothing);
    check(account.core.commands.whereType<Command_RecoveryKit>()).isEmpty();
  });

  testWidgets('a kit the core would not mint says so', (tester) async {
    final account = _Account(kitSaved: false, refusingKit: true);
    await _pump(tester, account);
    await _makeTheOffer(tester);

    await tester.tap(find.text('Show the kit'));
    await tester.pumpAndSettle();

    expect(find.textContaining('could not be made'), findsOneWidget);
    expect(find.text('I have saved this'), findsNothing);
  });

  testWidgets('the kit asked for still shows once a screen is opened over '
      'the host', (tester) async {
    // Only the question waits for the host's own screen. By the time the
    // mint answers, a key exists and the person asked to see it.
    final account = _Account(kitSaved: false);
    final held = WithholdingCore(
      account.core,
      withholds: (command) => command is Command_RecoveryKit,
    );
    await _pump(tester, account, through: held);
    await _makeTheOffer(tester);
    await tester.tap(find.text('Show the kit'));
    await tester.pumpAndSettle();
    await _openAScreenOverTheHost(tester);

    held.letThrough();
    await tester.pumpAndSettle();

    expect(find.text('I have saved this'), findsOneWidget);
  });
}

/// A page pushed over the host, as Settings or a note is over the list.
Future<void> _openAScreenOverTheHost(WidgetTester tester) async {
  final host = tester.element(find.text('the account opens'));
  unawaited(
    Navigator.of(host).push(
      MaterialPageRoute<void>(
        builder: (_) => const Scaffold(body: Text('another screen')),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

/// One call of the offer, as the composition root makes it when the
/// account opens. When it is called is the route's, and tested there.
Future<void> _makeTheOffer(WidgetTester tester) async {
  await tester.tap(find.text('the account opens'));
  await tester.pumpAndSettle();
}

Future<void> _pump(
  WidgetTester tester,
  _Account account, {
  CoreClient? through,
}) async {
  await CoreHarness(
    core: account.core,
  ).pump(tester, (core) => _Host(core: through ?? core, crossing: _Crossing()));
}

/// A core that answers the two commands this offer sends, and refuses
/// either of them on demand.
final class _Account {
  _Account({
    required this.kitSaved,
    this.refusingSettings = false,
    this.refusingKit = false,
  });

  final bool kitSaved;
  final bool refusingSettings;
  final bool refusingKit;

  late final core = FakeCoreClient(
    answering: (command) => switch (command) {
      Command_Settings() when refusingSettings => const Reply.refused(
        failure: Failure.internal(message: 'no settings'),
      ),
      Command_Settings() => Reply.settings(
        settings: Settings(
          account: AccountSettings(
            snapshotCadenceSeconds: 60,
            recoveryKitSaved: kitSaved,
          ),
          device: const DeviceSettings(
            noteSort: ViewSort.manual(),
            noteLayout: NoteLayout.grid,
          ),
        ),
      ),
      Command_RecoveryKit() when refusingKit => const Reply.refused(
        failure: Failure.internal(message: 'no kit'),
      ),
      Command_RecoveryKit() => Reply.recoveryKit(
        serverUrl: 'https://notes.example.com',
        apiKey: _Handle('key'),
        recoveryCode: _Handle('code'),
      ),
      _ => const Reply.done(),
    },
  );
}

/// Stands in for the composition root: a widget with a context, and a
/// button that makes one call of the offer.
class _Host extends StatelessWidget {
  const _Host({required this.core, required this.crossing});

  final CoreClient core;
  final SecretCrossing crossing;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Builder(
        builder: (inner) => TextButton(
          onPressed: () => unawaited(
            offerRecoveryKit(
              context: inner,
              core: core,
              stillOpen: () => true,
              crossing: crossing,
            ),
          ),
          child: const Text('the account opens'),
        ),
      ),
    );
  }
}

final class _Handle implements SecretString {
  _Handle(this.plaintext);

  final String plaintext;

  @override
  void dispose() {}

  @override
  bool get isDisposed => false;
}

final class _Crossing implements SecretCrossing {
  @override
  Future<SecretString> of(String text) async => _Handle(text);

  @override
  Future<String> revealed(SecretString secret) async =>
      (secret as _Handle).plaintext;
}
