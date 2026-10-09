import 'dart:async';

import 'package:checks/checks.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/auth/account_screen.dart';
import 'package:keepclone/auth/secret_crossing.dart';
import 'package:keepclone/core/core_bindings.dart' hide Card;
import 'package:keepclone/core/core_client.dart';

import '../support/core_harness.dart';
import '../support/fake_core_client.dart';

const _code = 'XXXX-XXXX-XXXX-XXXX-XXXX-XXXX';

void main() {
  testWidgets('the account offers its devices, its passphrase and its kit', (
    tester,
  ) async {
    await _pump(tester);

    expect(find.text('Devices and keys'), findsOneWidget);
    expect(find.text('Passphrase'), findsOneWidget);
    expect(find.text('Recovery kit'), findsOneWidget);
    expect(find.text('Sign out'), findsOneWidget);
    expect(find.text("Put this account's keys back"), findsNothing);
  });

  group('a server that has lost the account keys', () {
    testWidgets('raises the row that puts them back', (tester) async {
      await _pump(tester, passphrase: const Failure.noKeyMaterial());

      expect(find.text("Put this account's keys back"), findsOneWidget);
    });

    testWidgets('and the repair is confirmed before it is sent', (
      tester,
    ) async {
      final core = await _pump(
        tester,
        passphrase: const Failure.noKeyMaterial(),
      );
      await tester.tap(find.text("Put this account's keys back"));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Put them back'));
      await tester.pumpAndSettle();

      check(core.commands).contains(const Command.restoreKeys());
      expect(
        find.textContaining("keys are back on your server"),
        findsOneWidget,
      );
    });

    testWidgets('a repair another device made first is not a failure', (
      tester,
    ) async {
      await _pump(
        tester,
        passphrase: const Failure.noKeyMaterial(),
        alreadyRestored: true,
      );
      await tester.tap(find.text("Put this account's keys back"));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Put them back'));
      await tester.pumpAndSettle();

      expect(
        find.textContaining('had already put the keys back'),
        findsOneWidget,
      );
    });

    testWidgets('a core that is not there says so, and the row works again', (
      tester,
    ) async {
      final core = await _pump(
        tester,
        passphrase: const Failure.noKeyMaterial(),
        unavailable: true,
      );
      await tester.tap(find.text("Put this account's keys back"));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Put them back'));
      await tester.pumpAndSettle();

      expect(
        find.text('That did not work, and nothing was changed.'),
        findsOneWidget,
      );

      await tester.tap(find.text("Put this account's keys back"));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Put them back'));
      await tester.pumpAndSettle();

      check(core.commands.whereType<Command_RestoreKeys>().length).equals(2);
    });

    testWidgets('cancelling the repair sends nothing', (tester) async {
      final core = await _pump(
        tester,
        passphrase: const Failure.noKeyMaterial(),
      );
      await tester.tap(find.text("Put this account's keys back"));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();

      check(
        core.commands,
      ).not((it) => it.contains(const Command.restoreKeys()));
    });
  });

  testWidgets('an account that cannot be read offline says so, and retries', (
    tester,
  ) async {
    final core = await _pump(tester, passphrase: const Failure.offline());

    expect(find.text('Not available offline.'), findsOneWidget);
    expect(find.text('Devices and keys'), findsOneWidget);

    await tester.tap(find.text('Try again'));
    await tester.pumpAndSettle();

    check(core.commands.whereType<Command_Passphrase>().length).equals(2);
  });

  group('the recovery kit', () {
    testWidgets('says whether any device has saved it', (tester) async {
      await _pump(tester);
      expect(find.text('Not saved yet'), findsOneWidget);
    });

    testWidgets('says so once one has', (tester) async {
      await _pump(tester, kitSaved: true);
      expect(find.text('Saved'), findsOneWidget);
    });

    testWidgets('is revealed only inside its dialog', (tester) async {
      final core = await _pump(tester);

      expect(find.textContaining(_code), findsNothing);
      await tester.tap(find.text('Recovery kit'));
      await tester.pumpAndSettle();

      check(core.commands).contains(const Command.recoveryKit());
      expect(find.textContaining(_code), findsOneWidget);
      expect(find.textContaining('kc_minted'), findsOneWidget);
    });

    testWidgets('does not outlive the dialog that showed it', (tester) async {
      await _pump(tester);
      await tester.tap(find.text('Recovery kit'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('I have saved this'));
      await tester.pumpAndSettle();

      expect(find.textContaining(_code), findsNothing);
    });

    testWidgets('is recorded as saved when the person says they saved it', (
      tester,
    ) async {
      final core = await _pump(tester);
      await tester.tap(find.text('Recovery kit'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('I have saved this'));
      await tester.pumpAndSettle();

      check(core.commands).contains(const Command.markRecoveryKitSaved());
    });

    testWidgets('is recorded as saved when it is copied out', (tester) async {
      final copied = _clipboardOf(tester);
      final core = await _pump(tester);
      await tester.tap(find.text('Recovery kit'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Copy and close'));
      await tester.pumpAndSettle();

      check(core.commands).contains(const Command.markRecoveryKitSaved());
      check(copied.single).contains(_code);
    });

    testWidgets('says a key was made for it, and what that means', (
      tester,
    ) async {
      await _pump(tester);
      await tester.tap(find.text('Recovery kit'));
      await tester.pumpAndSettle();

      expect(
        find.textContaining('A fresh key was made for this kit'),
        findsOneWidget,
      );
      expect(find.textContaining('until you revoke them'), findsOneWidget);
    });

    testWidgets('a second tap while it is saving does not pop the screen', (
      tester,
    ) async {
      // The clipboard is held open, so the first tap is still on its
      // way when the second lands — which is what a double tap, or a
      // back gesture inside the round trip, does.
      final held = Completer<void>();
      _clipboardOf(tester, until: held.future);
      final core = await _pump(tester);
      await tester.tap(find.text('Recovery kit'));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Copy and close'));
      await tester.pump();
      await tester.tap(find.text('I have saved this'), warnIfMissed: false);
      await tester.pump();
      held.complete();
      await tester.pumpAndSettle();

      expect(find.text('Devices and keys'), findsOneWidget);
      check(
        core.commands.whereType<Command_MarkRecoveryKitSaved>().length,
      ).equals(1);
    });

    testWidgets('a save that lands after its dialog was closed from '
        'outside leaves the screen beneath', (tester) async {
      final held = Completer<void>();
      _clipboardOf(tester, until: held.future);
      await _pump(tester, overAPage: true);
      await tester.tap(find.text('Recovery kit'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Copy and close'));
      await tester.pump();

      // What the open phase ending does to every route over it.
      tester
          .state<NavigatorState>(find.byType(Navigator))
          .popUntil((route) => route.isFirst);
      await tester.pump();
      held.complete();
      await tester.pumpAndSettle();

      expect(find.text(_beneath), findsOneWidget);
    });

    testWidgets('a kit minted as the account is closed from outside is not '
        'shown over the screen beneath', (tester) async {
      final minted = Completer<void>();
      await _pump(tester, overAPage: true, mintAfter: minted.future);
      await tester.tap(find.text('Recovery kit'));
      await tester.pump();

      // What the open phase ending does to every route over it.
      tester
          .state<NavigatorState>(find.byType(Navigator))
          .popUntil((route) => route.isFirst);
      await tester.pump();
      minted.complete();
      await tester.pumpAndSettle();

      expect(find.textContaining(_code), findsNothing);
      expect(find.text(_beneath), findsOneWidget);
    });

    testWidgets('a kit that will not open says so, and closes', (tester) async {
      await _pump(tester, crossing: _ThrowingCrossing());
      await tester.tap(find.text('Recovery kit'));
      await tester.pumpAndSettle();

      expect(find.textContaining('could not be opened'), findsOneWidget);
      expect(find.textContaining('the crossing is shut'), findsNothing);
      expect(find.text('Opening the kit…'), findsNothing);

      await tester.tap(find.text('Close'));
      await tester.pumpAndSettle();

      expect(find.text('Devices and keys'), findsOneWidget);
    });

    testWidgets('a core that is not there says so, and the row works again', (
      tester,
    ) async {
      final core = await _pump(tester, unavailable: true);
      await tester.tap(find.text('Recovery kit'));
      await tester.pumpAndSettle();

      expect(
        find.text('That did not work, and nothing was changed.'),
        findsOneWidget,
      );

      await tester.tap(find.text('Recovery kit'));
      await tester.pumpAndSettle();

      check(core.commands.whereType<Command_RecoveryKit>().length).equals(2);
    });

    testWidgets('is not recorded as saved by being shown', (tester) async {
      final core = await _pump(tester);
      await tester.tap(find.text('Recovery kit'));
      await tester.pumpAndSettle();

      check(
        core.commands,
      ).not((it) => it.contains(const Command.markRecoveryKitSaved()));
    });
  });

  group('signing out', () {
    testWidgets('names what it costs before it happens', (tester) async {
      final core = await _pump(tester);
      await tester.tap(find.text('Sign out'));
      await tester.pumpAndSettle();

      expect(
        find.textContaining('Changes that have not reached the server'),
        findsOneWidget,
      );
      check(core.commands).not((it) => it.contains(const Command.signOut()));
    });

    testWidgets('two taps ask once', (tester) async {
      await _pump(tester);
      await tester.tap(find.text('Sign out'));
      await tester.tap(find.text('Sign out'), warnIfMissed: false);
      await tester.pumpAndSettle();

      expect(find.text('Sign out and delete'), findsOneWidget);
    });

    testWidgets('succeeds with no server, and says so', (tester) async {
      final core = await _pump(tester);
      await tester.tap(find.text('Sign out'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Sign out and delete'));
      await tester.pumpAndSettle();

      check(core.commands).contains(const Command.signOut());
      expect(find.textContaining('This device is signed out'), findsOneWidget);
    });
  });
}

/// What the platform's clipboard was handed, in the order it was.
///
/// The channel has no handler in a widget test, so one is installed
/// here: without it the copy never answers, and the write that follows
/// it never runs.
List<String> _clipboardOf(WidgetTester tester, {Future<void>? until}) {
  final copied = <String>[];
  final messenger = tester.binding.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
    if (call.method == 'Clipboard.setData') {
      copied.add((call.arguments as Map<Object?, Object?>)['text']! as String);
      // A copy that does not answer at once is what makes the write
      // behind it observable while it is in flight.
      await until;
    }
    return null;
  });
  addTearDown(
    () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
  );
  return copied;
}

/// A secret as it crosses, with the plaintext kept so an assertion that
/// reached it could see it.
final class _Handle implements SecretString {
  _Handle(this.plaintext);

  final String plaintext;

  @override
  void dispose() {}

  @override
  bool get isDisposed => false;
}

/// The crossing, with the real one's two calls answered instead of
/// made: they need the core library, and this test runs with none.
final class _Crossing implements SecretCrossing {
  const _Crossing();

  @override
  Future<SecretString> of(String text) async => _Handle(text);

  @override
  Future<String> revealed(SecretString secret) async =>
      (secret as _Handle).plaintext;
}

/// A crossing that will not open a handle — what a freed or disposed
/// one does. The message is checked for *not* being rendered.
final class _ThrowingCrossing implements SecretCrossing {
  @override
  Future<SecretString> of(String text) async => _Handle(text);

  @override
  Future<String> revealed(SecretString secret) async =>
      throw StateError('the crossing is shut');
}

Future<FakeCoreClient> _pump(
  WidgetTester tester, {
  Failure? passphrase,
  bool kitSaved = false,
  bool alreadyRestored = false,
  bool unavailable = false,
  SecretCrossing crossing = const _Crossing(),
  bool overAPage = false,
  Future<void>? mintAfter,
}) async {
  final core = FakeCoreClient(
    answering: (command) => switch (command) {
      // Not a refusal: the actor is not there, so the typed call throws
      // instead of answering (`core_bindings.dart`).
      Command_RecoveryKit() ||
      Command_RestoreKeys() when unavailable => throw const CoreUnavailable(
        kind: CoreUnavailableKind.stopped,
        message: 'the thread that owned the session is gone',
      ),
      Command_Passphrase() when passphrase != null => Reply.refused(
        failure: passphrase,
      ),
      Command_Passphrase() => const Reply.passphrase(set_: false),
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
      Command_RestoreKeys() => Reply.keysRestored(
        alreadyRestored: alreadyRestored,
      ),
      Command_RecoveryKit() => Reply.recoveryKit(
        serverUrl: 'https://notes.example.com',
        apiKey: _Handle('kc_minted'),
        recoveryCode: _Handle(_code),
      ),
      _ => const Reply.done(),
    },
  );
  final harness = CoreHarness(core: core);
  if (!overAPage) {
    await harness.pump(
      tester,
      (core) => AccountScreen(core: core, crossing: crossing),
    );
    return core;
  }
  await harness.pump(tester, (_) => const Scaffold(body: Text(_beneath)));
  await _push(
    tester,
    AccountScreen(
      core: mintAfter == null ? core : _MintAfter(core, mintAfter),
      crossing: crossing,
    ),
  );
  return core;
}

/// [FakeCoreClient] whose `RecoveryKit` is answered only once [_after]
/// completes, so a test can close the screen while the mint is out.
final class _MintAfter implements CoreClient {
  _MintAfter(this._core, this._after);

  final FakeCoreClient _core;
  final Future<void> _after;

  @override
  Stream<CoreEvent> get events => _core.events;

  @override
  Sent send(Command command) {
    final sent = _core.send(command);
    if (command is! Command_RecoveryKit) return sent;
    return Sent(sent.commandId, _after.then((_) => sent.reply));
  }
}

/// What the first route says, under the account screen pushed over it.
const _beneath = 'the notes';

/// [screen] pushed over the first route, as the list's drawer pushes the
/// account, so a pop that goes one route too far has a page to take.
Future<void> _push(WidgetTester tester, Widget screen) async {
  unawaited(
    tester
        .state<NavigatorState>(find.byType(Navigator))
        .push(MaterialPageRoute<void>(builder: (_) => screen)),
  );
  await tester.pumpAndSettle();
}
