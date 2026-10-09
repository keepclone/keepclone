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

void main() {
  setUp(resetRecoveryKitOffer);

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

  testWidgets('saying not now mints nothing, and is not asked again', (
    tester,
  ) async {
    final account = _Account(kitSaved: false);
    await _pump(tester, account);
    await _makeTheOffer(tester);

    await tester.tap(find.text('Not now'));
    await tester.pumpAndSettle();
    await _makeTheOffer(tester);

    check(account.core.commands.whereType<Command_RecoveryKit>()).isEmpty();
    expect(find.text('Save your recovery kit?'), findsNothing);
  });

  testWidgets('two draws while the settings read is in flight ask once', (
    tester,
  ) async {
    // Every draw of the open phase schedules an offer, so a rotation
    // while the first read is outstanding is the second call. Two asks
    // would be two minted keys on the account.
    final account = _Account(kitSaved: false);
    final held = _HeldSettings(account.core);
    await _pump(tester, account, through: held);

    await _makeTheOffer(tester);
    await _makeTheOffer(tester);
    held.release();
    await tester.pumpAndSettle();

    expect(find.text('Save your recovery kit?'), findsOneWidget);
    await tester.tap(find.text('Show the kit'));
    await tester.pumpAndSettle();
    check(
      because: 'each RecoveryKit mints a live key on the server',
      account.core.commands.whereType<Command_RecoveryKit>().length,
    ).equals(1);
  });

  testWidgets('a question dismissed without an answer is asked again', (
    tester,
  ) async {
    // An outside tap or the back gesture takes no decision, and it is
    // the only offer this launch has.
    final account = _Account(kitSaved: false);
    await _pump(tester, account);
    await _makeTheOffer(tester);

    await tester.tapAt(const Offset(10, 10));
    await tester.pumpAndSettle();
    expect(find.text('Save your recovery kit?'), findsNothing);

    await _makeTheOffer(tester);

    expect(find.text('Save your recovery kit?'), findsOneWidget);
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

  testWidgets('a settings read that was refused spends no offer', (
    tester,
  ) async {
    // The offer is the only host there is, so losing it to a read that
    // did not answer would mean the kit is never mentioned again.
    final account = _Account(kitSaved: false, refusingSettings: true);
    await _pump(tester, account);
    await _makeTheOffer(tester);
    expect(find.text('Save your recovery kit?'), findsNothing);

    account.refusingSettings = false;
    await _makeTheOffer(tester);

    expect(find.text('Save your recovery kit?'), findsOneWidget);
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
}

/// One draw of the open phase, which is where the composition root makes
/// the offer.
Future<void> _makeTheOffer(WidgetTester tester) async {
  await tester.tap(find.text('the open phase'));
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

/// The account's core with the settings reply held open, so a test can
/// have a second offer start while the first is still reading.
final class _HeldSettings implements CoreClient {
  _HeldSettings(this._core);

  final CoreClient _core;
  final _gate = Completer<void>();

  void release() => _gate.complete();

  @override
  Stream<CoreEvent> get events => _core.events;

  @override
  Sent send(Command command) {
    final sent = _core.send(command);
    if (command is! Command_Settings) return sent;
    return Sent(sent.commandId, _gate.future.then((_) => sent.reply));
  }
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
  bool refusingSettings;
  bool refusingKit;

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
/// way to draw the open phase again in the same process.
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
            offerRecoveryKitOnce(
              context: inner,
              core: core,
              stillOpen: () => true,
              crossing: crossing,
            ),
          ),
          child: const Text('the open phase'),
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
