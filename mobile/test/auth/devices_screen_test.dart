import 'dart:async';

import 'package:checks/checks.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/auth/devices_screen.dart';
import 'package:keepclone/auth/secret_crossing.dart';
import 'package:keepclone/core/core_bindings.dart' hide Card;

import '../support/core_harness.dart';
import '../support/fake_core_client.dart';
import '../support/withholding_core.dart';

/// Noon, local, where every test's clock stands: a date said of an
/// instant set in local time is the same day on a host in any zone.
final _now = DateTime(2026, 10, 9, 12);

/// [when] as the server writes it: UTC, to the microsecond, with a `Z`.
String _wire(DateTime when) => when.toUtc().toIso8601String();

final _thisDevice = Device(
  id: 'row-1',
  deviceId: 'device-1',
  createdAt: _wire(DateTime(2026, 9, 1, 12)),
  lastSeenAt: _wire(
    _now.subtract(const Duration(minutes: 3, microseconds: 482913)),
  ),
  current: true,
);

final _otherDevice = Device(
  id: 'row-2',
  deviceId: 'device-2',
  name: 'Pixel 8',
  createdAt: _wire(DateTime(2026, 9, 2, 12)),
  lastSeenAt: _wire(
    _now.subtract(const Duration(hours: 1, microseconds: 120004)),
  ),
  current: false,
);

final _key = ApiKey(
  id: 'key-1',
  createdAt: _wire(DateTime(2026, 5, 2, 9, 12, 40, 120, 4)),
);

final _usedKey = ApiKey(
  id: 'key-2',
  createdAt: _wire(DateTime(2025, 9, 12, 12)),
  lastUsedAt: _wire(_now.subtract(const Duration(hours: 2))),
);

void main() {
  testWidgets('the account lists its devices and its keys', (tester) async {
    await _pump(tester);

    expect(find.text('This device'), findsOneWidget);
    expect(find.text('Pixel 8'), findsOneWidget);
    expect(find.text('Created May 2'), findsOneWidget);
    expect(find.text('Not used yet'), findsOneWidget);
  });

  group('the times on the rows', () {
    testWidgets('a stamp as the server writes it says how long ago', (
      tester,
    ) async {
      final seen = Device(
        id: 'row-3',
        deviceId: 'device-3',
        name: 'Old tablet',
        createdAt: '2026-01-04T08:00:00.000001Z',
        lastSeenAt: '2026-10-08T14:03:11.482913Z',
        current: false,
      );

      await _pump(
        tester,
        listed: [seen],
        now: DateTime.utc(2026, 10, 9, 15, 3, 11),
      );

      expect(find.text('Last seen 1 day ago'), findsOneWidget);
    });

    testWidgets('a device seen an hour ago, and this one minutes ago', (
      tester,
    ) async {
      await _pump(tester);

      expect(find.text('Last seen 1 hour ago'), findsOneWidget);
      expect(
        find.text('This device · last seen 3 minutes ago'),
        findsOneWidget,
      );
    });

    testWidgets('a key from another year says its date with the year, and '
        'when it was last used', (tester) async {
      await _pump(tester);

      expect(find.text('Created Sep 12, 2025'), findsOneWidget);
      expect(find.text('Last used 2 hours ago'), findsOneWidget);
    });

    testWidgets('the revoke button says the date the key was created', (
      tester,
    ) async {
      await _pump(tester);

      expect(
        find.bySemanticsLabel('Revoke the key created May 2'),
        findsOneWidget,
      );
      expect(
        find.bySemanticsLabel('Revoke the key created Sep 12, 2025'),
        findsOneWidget,
      );
    });

    testWidgets('a stamp that does not parse is shown as it came', (
      tester,
    ) async {
      const unread = Device(
        id: 'row-3',
        deviceId: 'device-3',
        name: 'Old tablet',
        createdAt: 'sometime',
        lastSeenAt: 'a while back',
        current: false,
      );

      await _pump(tester, listed: [unread]);

      expect(find.text('Last seen a while back'), findsOneWidget);
    });
  });

  testWidgets('a device is named by the installation it is', (tester) async {
    final core = await _pump(tester);
    await tester.tap(find.text('Pixel 8'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'Work phone');
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();

    check(core.commands).contains(
      const Command.renameDevice(deviceId: 'device-2', name: 'Work phone'),
    );
  });

  group('the rename hint names no particular phone', () {
    for (final row in ['This device', 'Pixel 8']) {
      testWidgets('an emptied name on $row asks for one in plain words', (
        tester,
      ) async {
        await _pump(tester);
        await tester.tap(find.text(row));
        await tester.pumpAndSettle();

        await tester.enterText(find.byType(TextField), '');
        await tester.pump();

        expect(find.text('Enter device name'), findsOneWidget);
      });
    }
  });

  group('revoking', () {
    testWidgets('another device is confirmed, then revoked by its row', (
      tester,
    ) async {
      final core = await _pump(tester);
      await tester.tap(find.bySemanticsLabel('Remove Pixel 8'));
      await tester.pumpAndSettle();

      check(core.commands.whereType<Command_RevokeDevice>()).isEmpty();
      await tester.tap(find.text('Remove'));
      await tester.pumpAndSettle();

      check(
        core.commands,
      ).contains(const Command.revokeDevice(deviceRowId: 'row-2'));
    });

    testWidgets('a device already gone says so and the list reloads', (
      tester,
    ) async {
      final core = await _pump(
        tester,
        revokeDevice: const Failure.noSuchDevice(deviceRowId: 'row-2'),
      );
      await tester.tap(find.bySemanticsLabel('Remove Pixel 8'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Remove'));
      await tester.pumpAndSettle();

      expect(find.text('That device was already removed.'), findsOneWidget);
      check(core.commands.whereType<Command_Devices>().length).equals(2);
    });

    testWidgets('this device is never revoked, it is signed out', (
      tester,
    ) async {
      final core = await _pump(tester);
      await tester.tap(find.bySemanticsLabel('Sign out This device'));
      await tester.pumpAndSettle();

      check(core.commands.whereType<Command_RevokeDevice>()).isEmpty();
    });
  });

  group('the keys that add a device', () {
    testWidgets('one is minted with the code the other device needs', (
      tester,
    ) async {
      final core = await _pump(tester);
      await tester.tap(find.text('Create a key for a new device'));
      await tester.pumpAndSettle();

      check(core.commands).contains(const Command.recoveryKit());
      expect(find.text('Key for your new device'), findsOneWidget);
      expect(find.textContaining('kc_minted'), findsOneWidget);
    });

    testWidgets('one minted as the screen is closed from outside is not '
        'shown over the screen beneath', (tester) async {
      final minted = Completer<void>();
      await _pump(tester, overAPage: true, mintAfter: minted.future);
      await tester.tap(find.text('Create a key for a new device'));
      await tester.pump();

      // What the open phase ending does to every route over it.
      tester
          .state<NavigatorState>(find.byType(Navigator))
          .popUntil((route) => route.isFirst);
      await tester.pump();
      minted.complete();
      await tester.pumpAndSettle();

      expect(find.text('Key for your new device'), findsNothing);
      expect(find.text(_beneath), findsOneWidget);
    });

    testWidgets('a key for another device does not talk about fresh keys', (
      tester,
    ) async {
      await _pump(tester);
      await tester.tap(find.text('Create a key for a new device'));
      await tester.pumpAndSettle();

      expect(find.textContaining('A fresh key was made'), findsNothing);
      expect(find.textContaining('Enter both lines'), findsOneWidget);
    });

    testWidgets('a core that is not there says so, and the button works', (
      tester,
    ) async {
      final core = await _pump(tester, unavailable: true);
      await tester.tap(find.text('Create a key for a new device'));
      await tester.pumpAndSettle();

      expect(
        find.text('That did not work, and nothing was changed.'),
        findsOneWidget,
      );

      await tester.tap(find.text('Create a key for a new device'));
      await tester.pumpAndSettle();

      check(core.commands.whereType<Command_RecoveryKit>().length).equals(2);
    });

    testWidgets('an account that is full says so and mints nothing', (
      tester,
    ) async {
      await _pump(tester, recoveryKit: const Failure.accountFull());
      await tester.tap(find.text('Create a key for a new device'));
      await tester.pumpAndSettle();

      expect(find.textContaining('will take no more devices'), findsOneWidget);
      expect(find.text('Key for your new device'), findsNothing);
    });

    testWidgets('a key already revoked says so and the list reloads', (
      tester,
    ) async {
      final core = await _pump(
        tester,
        revokeApiKey: const Failure.noSuchApiKey(keyId: 'key-1'),
      );
      await tester.tap(find.bySemanticsLabel('Revoke the key created May 2'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Revoke'));
      await tester.pumpAndSettle();

      expect(find.text('That key was already revoked.'), findsOneWidget);
      check(core.commands.whereType<Command_ApiKeys>().length).equals(2);
    });
  });

  testWidgets('a list that needs the server says so offline, with a retry', (
    tester,
  ) async {
    final core = await _pump(tester, devices: const Failure.offline());

    expect(find.textContaining('Not available offline'), findsOneWidget);
    await tester.tap(find.text('Try again'));
    await tester.pumpAndSettle();

    check(core.commands.whereType<Command_Devices>().length).equals(2);
  });

  group('the system bars', () {
    testWidgets('sideways, every row, the API keys heading and the button '
        'keep clear of a side bar', (tester) async {
      _phone(tester, sideways: true);
      await _pump(tester);

      await _scrollToTheEnd(tester);

      _checkClearOfTheBars(tester);
    });

    testWidgets('scrolled to its end, the list ends above the navigation '
        'bar', (tester) async {
      _phone(tester);
      await _pump(tester);

      await _scrollToTheEnd(tester);

      _checkClearOfTheBars(tester);
    });

    testWidgets('sideways, a row keeps its own margin beside a side bar, '
        'and gains no second one', (tester) async {
      _phone(tester, sideways: true, bars: FakeViewPadding.zero);
      await _pump(tester);
      final withoutBar = _rowEnds(tester);

      _phone(tester, sideways: true);
      await tester.pumpAndSettle();

      check(_rowEnds(tester)).deepEquals([
        for (final (leading, trailing) in withoutBar)
          (leading, trailing - _barWidth),
      ]);
    });
  });
}

/// The three-button navigation bar's width, in logical pixels.
const _barWidth = 48.0;

/// A Galaxy S23 (1080 × 2340 px at 2.625) drawn edge to edge, as
/// Android 15 and later draw every app: the status bar is 24 dp and the
/// three-button navigation bar 48 dp, at the bottom upright and on the
/// right sideways. Flutter hands the bars to the page as padding.
void _phone(
  WidgetTester tester, {
  bool sideways = false,
  FakeViewPadding? bars,
}) {
  final drawn =
      bars ??
      (sideways
          ? const FakeViewPadding(top: 63, right: 126)
          : const FakeViewPadding(top: 63, bottom: 126));
  tester.view
    ..physicalSize = sideways ? const Size(2340, 1080) : const Size(1080, 2340)
    ..devicePixelRatio = 2.625
    ..padding = drawn
    ..viewPadding = drawn;
  addTearDown(tester.view.reset);
}

/// Scrolls the page to its end, where its last line comes to rest. A
/// lazy list knows its end only once it has laid it out, so the jump is
/// repeated until the end stops moving.
Future<void> _scrollToTheEnd(WidgetTester tester) async {
  final page = tester.state<ScrollableState>(find.byType(Scrollable).first);
  do {
    page.position.jumpTo(page.position.maxScrollExtent);
    await tester.pumpAndSettle();
  } while (page.position.pixels < page.position.maxScrollExtent);
}

/// Where each row's icon starts and its action ends, across the screen.
List<(double, double)> _rowEnds(WidgetTester tester) => [
  for (final row in find.byType(ListTile).evaluate())
    (
      tester
          .getRect(
            find
                .descendant(
                  of: find.byWidget(row.widget),
                  matching: find.byType(Icon),
                )
                .first,
          )
          .left,
      tester
          .getRect(
            find.descendant(
              of: find.byWidget(row.widget),
              matching: find.byType(IconButton),
            ),
          )
          .right,
    ),
];

/// Every line and button the page has laid out, and the space the API
/// keys heading may write in, lie wholly beside and above the system
/// bars. Its top is not checked: a line scrolled past rests under the
/// app bar, which is the page's own.
void _checkClearOfTheBars(WidgetTester tester) {
  final page = find.byType(Scrollable).first;
  final heading = find.ancestor(
    of: find.text('API keys'),
    matching: find.byType(Column),
  );
  _checkBeside(tester, 'the API keys heading', tester.getRect(heading.first));
  for (final type in [RichText, IconButton, ButtonStyleButton]) {
    for (final drawn
        in find.descendant(of: page, matching: find.byType(type)).evaluate()) {
      final box = drawn.renderObject! as RenderBox;
      _checkBeside(
        tester,
        drawn.widget is RichText
            ? (drawn.widget as RichText).text.toPlainText()
            : drawn.widget.toStringShort(),
        MatrixUtils.transformRect(
          box.getTransformTo(null),
          Offset.zero & box.size,
        ),
      );
    }
  }
}

void _checkBeside(WidgetTester tester, String what, Rect rect) {
  final ratio = tester.view.devicePixelRatio;
  final bars = tester.view.padding;
  final screen = tester.view.physicalSize / ratio;
  check(rect.left, because: what).isGreaterOrEqual(bars.left / ratio);
  check(
    rect.right,
    because: what,
  ).isLessOrEqual(screen.width - bars.right / ratio);
  check(
    rect.bottom,
    because: what,
  ).isLessOrEqual(screen.height - bars.bottom / ratio);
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

/// The crossing, answered rather than made: it needs the core library,
/// and this test runs with none.
final class _Crossing implements SecretCrossing {
  @override
  Future<SecretString> of(String text) async => _Handle(text);

  @override
  Future<String> revealed(SecretString secret) async =>
      (secret as _Handle).plaintext;
}

Future<FakeCoreClient> _pump(
  WidgetTester tester, {
  Failure? devices,
  List<Device>? listed,
  DateTime? now,
  Failure? revokeDevice,
  Failure? revokeApiKey,
  Failure? recoveryKit,
  bool unavailable = false,
  bool overAPage = false,
  Future<void>? mintAfter,
}) async {
  final core = FakeCoreClient(
    answering: (command) => switch (command) {
      // Not a refusal: the actor is not there, so the typed call throws
      // instead of answering (`core_bindings.dart`).
      Command_RecoveryKit() when unavailable => throw const CoreUnavailable(
        kind: CoreUnavailableKind.stopped,
        message: 'the thread that owned the session is gone',
      ),
      Command_Devices() when devices != null => Reply.refused(failure: devices),
      Command_Devices() => Reply.devices(
        devices: listed ?? [_thisDevice, _otherDevice],
      ),
      Command_ApiKeys() => Reply.apiKeys(keys: [_key, _usedKey]),
      Command_RevokeDevice() when revokeDevice != null => Reply.refused(
        failure: revokeDevice,
      ),
      Command_RevokeApiKey() when revokeApiKey != null => Reply.refused(
        failure: revokeApiKey,
      ),
      Command_RecoveryKit() when recoveryKit != null => Reply.refused(
        failure: recoveryKit,
      ),
      Command_RecoveryKit() => Reply.recoveryKit(
        serverUrl: 'https://notes.example.com',
        apiKey: _Handle('kc_minted'),
        recoveryCode: _Handle('XXXX-XXXX'),
      ),
      _ => const Reply.done(),
    },
  );
  // The kit is answered only once [mintAfter] completes, so a test can
  // close the screen while the mint is out.
  final mint = WithholdingCore(
    core,
    withholds: (command) => command is Command_RecoveryKit,
  );
  unawaited(mintAfter?.then((_) => mint.release()));
  final screen = DevicesScreen(
    core: mintAfter == null ? core : mint,
    crossing: _Crossing(),
    now: () => now ?? _now,
  );
  final harness = CoreHarness(core: core);
  if (!overAPage) {
    await harness.pump(tester, (_) => screen);
    return core;
  }
  await harness.pump(tester, (_) => const Scaffold(body: Text(_beneath)));
  unawaited(
    tester
        .state<NavigatorState>(find.byType(Navigator))
        .push(MaterialPageRoute<void>(builder: (_) => screen)),
  );
  await tester.pumpAndSettle();
  return core;
}

/// What the first route says, under the screen pushed over it as the
/// account screen pushes it, so a dialog opened one route too late has
/// a page to land on.
const _beneath = 'the account';
