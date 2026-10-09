import 'dart:async';

import 'package:checks/checks.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/auth/passphrase_screen.dart';
import 'package:keepclone/auth/secret_crossing.dart';
import 'package:keepclone/auth/widgets/busy_button.dart';
import 'package:keepclone/core/core_bindings.dart' hide Card;

import '../support/core_harness.dart';
import '../support/fake_core_client.dart';

void main() {
  group('an account with no passphrase', () {
    testWidgets('offers to set one, and asks for no current secret', (
      tester,
    ) async {
      await _pump(tester);

      expect(find.text('Set passphrase'), findsOneWidget);
      expect(find.text('Current passphrase'), findsNothing);
      expect(find.text('Remove passphrase'), findsNothing);
    });

    testWidgets('sends the new passphrase as a handle, and nothing else', (
      tester,
    ) async {
      final screen = await _pump(tester);
      await _type(tester, 'New passphrase', 'correct horse');
      await _type(tester, 'Repeat passphrase', 'correct horse');
      await _tap(tester, 'Set passphrase');
      await tester.pumpAndSettle();

      final sent = screen.core.commands
          .whereType<Command_SetPassphrase>()
          .single;
      check(sent.current).isNull();
      check(sent.passphrase).isA<_Handle>();
      check(screen.crossing.crossed).deepEquals(['correct horse']);
    });

    testWidgets('a passphrase that is too short is not sent', (tester) async {
      final screen = await _pump(tester);
      await _type(tester, 'New passphrase', 'short');
      await _type(tester, 'Repeat passphrase', 'short');
      await _tap(tester, 'Set passphrase');
      await tester.pumpAndSettle();

      expect(find.text('Use at least 8 characters.'), findsOneWidget);
      check(screen.core.commands.whereType<Command_SetPassphrase>()).isEmpty();
    });

    testWidgets('two that do not match are not sent', (tester) async {
      final screen = await _pump(tester);
      await _type(tester, 'New passphrase', 'correct horse');
      await _type(tester, 'Repeat passphrase', 'correct mouse');
      await _tap(tester, 'Set passphrase');
      await tester.pumpAndSettle();

      expect(
        find.text('The two new passphrases do not match.'),
        findsOneWidget,
      );
      check(screen.core.commands.whereType<Command_SetPassphrase>()).isEmpty();
    });
  });

  group('an account that has one', () {
    testWidgets('asks for the current secret and offers to remove it', (
      tester,
    ) async {
      await _pump(tester, hasOne: true);

      expect(find.text('Current passphrase'), findsOneWidget);
      expect(find.text('Change passphrase'), findsOneWidget);
      expect(find.text('Remove passphrase'), findsOneWidget);
    });

    testWidgets('changes it with both secrets as handles', (tester) async {
      final screen = await _pump(tester, hasOne: true);
      await _type(tester, 'Current passphrase', 'old one');
      await _type(tester, 'New passphrase', 'a new phrase');
      await _type(tester, 'Repeat passphrase', 'a new phrase');
      await _tap(tester, 'Change passphrase');
      await tester.pumpAndSettle();

      final sent = screen.core.commands
          .whereType<Command_SetPassphrase>()
          .single;
      check(sent.current).isA<_Handle>();
      check(sent.passphrase).isA<_Handle>();
    });

    testWidgets('removing it is confirmed first', (tester) async {
      final screen = await _pump(tester, hasOne: true);
      await _type(tester, 'Current passphrase', 'old one');
      await _tap(tester, 'Remove passphrase');
      await tester.pumpAndSettle();

      expect(
        find.textContaining('becomes the only way to connect a new device'),
        findsOneWidget,
      );
      check(
        screen.core.commands.whereType<Command_RemovePassphrase>(),
      ).isEmpty();

      await tester.tap(find.text('Remove'));
      await tester.pumpAndSettle();

      check(
        screen.core.commands
            .whereType<Command_RemovePassphrase>()
            .single
            .current,
      ).isA<_Handle>();
    });

    testWidgets('Cancel on removing it leaves the keyboard shut', (
      tester,
    ) async {
      await _pump(tester, hasOne: true);
      await _type(tester, 'Current passphrase', 'old one');

      await _tap(tester, 'Remove passphrase');
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();

      check(_hasFocus(tester, 'Current passphrase')).isFalse();
      check(tester.testTextInput.isVisible).isFalse();
      check(_controller(tester, 'Current passphrase').text).equals('old one');
    });

    testWidgets('Enter moves from field to field and saves from the last', (
      tester,
    ) async {
      final screen = await _pump(tester, hasOne: true);
      await _type(tester, 'Current passphrase', 'old one');

      await _pressEnter(tester, 'Current passphrase');
      check(_hasFocus(tester, 'New passphrase')).isTrue();
      check(tester.testTextInput.isVisible).isTrue();

      await _type(tester, 'New passphrase', 'a new phrase');
      await _pressEnter(tester, 'New passphrase');
      check(_hasFocus(tester, 'Repeat passphrase')).isTrue();
      check(tester.testTextInput.isVisible).isTrue();
      check(screen.core.commands.whereType<Command_SetPassphrase>()).isEmpty();

      await _type(tester, 'Repeat passphrase', 'a new phrase');
      await _pressEnter(tester, 'Repeat passphrase');
      check(
        screen.core.commands.whereType<Command_SetPassphrase>(),
      ).length.equals(1);
    });
  });

  testWidgets('a change in flight cannot be sent twice', (tester) async {
    final screen = await _pump(tester, hasOne: true);
    await _type(tester, 'Current passphrase', 'old one');
    await _type(tester, 'New passphrase', 'a new phrase');
    await _type(tester, 'Repeat passphrase', 'a new phrase');
    screen.crossing.holdOpen = Completer<void>();

    await tester.ensureVisible(find.text('Change passphrase'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Change passphrase'));
    // One frame only: a held command spins, and a settle would wait for
    // an animation that is the point of the test.
    await tester.pump();
    // By its type, not its label: a busy button draws a spinner in
    // place of the words.
    await tester.tap(find.byType(BusyButton), warnIfMissed: false);
    await tester.pump();

    check(screen.crossing.crossed).deepEquals(['old one']);
    screen.crossing.holdOpen!.complete();
    await tester.pumpAndSettle();

    check(
      screen.core.commands.whereType<Command_SetPassphrase>().length,
    ).equals(1);
  });

  testWidgets('a change that lands after the screen was closed from '
      'outside leaves the screen beneath', (tester) async {
    final screen = await _pump(tester, overAPage: true);
    await _type(tester, 'New passphrase', 'correct horse');
    await _type(tester, 'Repeat passphrase', 'correct horse');
    screen.crossing.holdOpen = Completer<void>();
    await tester.ensureVisible(find.text('Set passphrase'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Set passphrase'));
    await tester.pump();

    // What the open phase ending does to every route over it.
    tester
        .state<NavigatorState>(find.byType(Navigator))
        .popUntil((route) => route.isFirst);
    await tester.pump();
    screen.crossing.holdOpen!.complete();
    await tester.pumpAndSettle();

    check(
      screen.core.commands.whereType<Command_SetPassphrase>(),
    ).length.equals(1);
    expect(find.text(_beneath), findsOneWidget);
  });

  group('what the account refuses', () {
    testWidgets('a wrong secret says so and changes nothing', (tester) async {
      await _pump(tester, hasOne: true, refusal: const Failure.wrongSecret());
      await _type(tester, 'Current passphrase', 'guess');
      await _type(tester, 'New passphrase', 'a new phrase');
      await _type(tester, 'Repeat passphrase', 'a new phrase');
      await _tap(tester, 'Change passphrase');
      await tester.pumpAndSettle();

      expect(
        find.text(
          'Nothing was changed. That passphrase or recovery code did not '
          'open this account.',
        ),
        findsOneWidget,
      );
      check(_controller(tester, 'New passphrase').text).equals('a new phrase');
    });

    testWidgets('a server with no key material sends the person to repair', (
      tester,
    ) async {
      await _pump(tester, reading: const Failure.noKeyMaterial());

      expect(
        find.textContaining("Your server has lost this account's keys"),
        findsOneWidget,
      );
      expect(find.text('Set passphrase'), findsNothing);
    });

    testWidgets('being offline replaces the form, and offers a retry', (
      tester,
    ) async {
      final screen = await _pump(tester, reading: const Failure.offline());

      expect(
        find.textContaining('belongs to the account rather than to this'),
        findsOneWidget,
      );
      await tester.tap(find.text('Try again'));
      await tester.pumpAndSettle();

      check(
        screen.core.commands.whereType<Command_Passphrase>().length,
      ).equals(2);
    });
  });

  group('the system bars', () {
    testWidgets('scrolled to its end, the form for a first passphrase '
        'ends above the navigation bar', (tester) async {
      _phone(tester);
      await _pump(tester);

      await _scrollToTheEnd(tester);

      _checkClearOfTheBars(tester);
    });

    testWidgets('scrolled to its end, the form that changes one ends above '
        'the navigation bar', (tester) async {
      _phone(tester);
      await _pump(tester, hasOne: true);

      await _scrollToTheEnd(tester);

      _checkClearOfTheBars(tester);
    });

    testWidgets('what the account refused ends above the navigation bar', (
      tester,
    ) async {
      _phone(tester);
      await _pump(tester, hasOne: true, refusal: const Failure.wrongSecret());
      await _type(tester, 'Current passphrase', 'guess');
      await _type(tester, 'New passphrase', 'a new phrase');
      await _type(tester, 'Repeat passphrase', 'a new phrase');
      await _tap(tester, 'Change passphrase');

      await _scrollToTheEnd(tester);

      expect(find.textContaining('Nothing was changed.'), findsOneWidget);
      _checkClearOfTheBars(tester);
    });

    testWidgets('sideways, the form keeps clear of a side bar', (tester) async {
      _phone(tester, sideways: true);
      await _pump(tester, hasOne: true);

      await _scrollToTheEnd(tester);

      _checkClearOfTheBars(tester);
    });
  });
}

/// A Galaxy S23 (1080 × 2340 px at 2.625) drawn edge to edge, as
/// Android 15 and later draw every app: the status bar is 24 dp and the
/// three-button navigation bar 48 dp, at the bottom upright and on the
/// right sideways. Flutter hands the bars to the page as padding.
void _phone(WidgetTester tester, {bool sideways = false}) {
  final bars = sideways
      ? const FakeViewPadding(top: 63, right: 126)
      : const FakeViewPadding(top: 63, bottom: 126);
  tester.view
    ..physicalSize = sideways ? const Size(2340, 1080) : const Size(1080, 2340)
    ..devicePixelRatio = 2.625
    ..padding = bars
    ..viewPadding = bars;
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

/// Every line, field and button the page has laid out lies wholly
/// beside and above the system bars. Its top is not checked: a line
/// scrolled past rests under the app bar, which is the page's own.
void _checkClearOfTheBars(WidgetTester tester) {
  final ratio = tester.view.devicePixelRatio;
  final bars = tester.view.padding;
  final screen = tester.view.physicalSize / ratio;
  final page = find.byType(Scrollable).first;
  for (final type in [RichText, TextField, ButtonStyleButton]) {
    for (final drawn
        in find.descendant(of: page, matching: find.byType(type)).evaluate()) {
      final box = drawn.renderObject! as RenderBox;
      final rect = MatrixUtils.transformRect(
        box.getTransformTo(null),
        Offset.zero & box.size,
      );
      final what = drawn.widget is RichText
          ? (drawn.widget as RichText).text.toPlainText()
          : drawn.widget.toStringShort();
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
  }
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

/// The crossing, counted rather than made: it needs the core library,
/// and this test runs with none.
final class _Crossing implements SecretCrossing {
  final List<String> crossed = [];

  /// What holds a command in flight, so a test can pump a frame and
  /// tap again while it is still on its way.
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

final class _Screen {
  _Screen(this.core, this.crossing);

  final FakeCoreClient core;
  final _Crossing crossing;
}

Future<_Screen> _pump(
  WidgetTester tester, {
  bool hasOne = false,
  Failure? reading,
  Failure? refusal,
  bool overAPage = false,
}) async {
  final crossing = _Crossing();
  final core = FakeCoreClient(
    answering: (command) => switch (command) {
      Command_Passphrase() when reading != null => Reply.refused(
        failure: reading,
      ),
      Command_Passphrase() => Reply.passphrase(set_: hasOne),
      Command_SetPassphrase() when refusal != null => Reply.refused(
        failure: refusal,
      ),
      Command_RemovePassphrase() when refusal != null => Reply.refused(
        failure: refusal,
      ),
      _ => const Reply.done(),
    },
  );
  final harness = CoreHarness(core: core);
  final passphrase = PassphraseScreen(core: core, crossing: crossing);
  if (!overAPage) {
    await harness.pump(tester, (_) => passphrase);
    return _Screen(core, crossing);
  }
  await harness.pump(tester, (_) => const Scaffold(body: Text(_beneath)));
  unawaited(
    tester
        .state<NavigatorState>(find.byType(Navigator))
        .push(MaterialPageRoute<void>(builder: (_) => passphrase)),
  );
  await tester.pumpAndSettle();
  return _Screen(core, crossing);
}

/// What the first route says, under the screen pushed over it as the
/// account screen pushes it, so a pop that goes one route too far has a
/// page to take.
const _beneath = 'the account';

/// Taps a control the form may have scrolled past: this screen says
/// what a passphrase is for above its fields, and the button is below
/// the fold on a small window.
Future<void> _tap(WidgetTester tester, String label) async {
  await tester.ensureVisible(find.text(label));
  await tester.pumpAndSettle();
  await tester.tap(find.text(label));
  await tester.pumpAndSettle();
}

Future<void> _type(WidgetTester tester, String label, String text) async {
  await tester.enterText(_field(label), text);
  await tester.pump();
}

Finder _field(String label) =>
    find.ancestor(of: find.text(label), matching: find.byType(TextField));

bool _hasFocus(WidgetTester tester, String label) => tester
    .widget<EditableText>(
      find.descendant(of: _field(label), matching: find.byType(EditableText)),
    )
    .focusNode
    .hasFocus;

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
