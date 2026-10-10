import 'dart:async';
import 'dart:io';

import 'package:checks/checks.dart';
import 'package:flutter/material.dart' hide Card;
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/auth/connect_screen.dart';
import 'package:keepclone/auth/devices_screen.dart';
import 'package:keepclone/auth/offer_recovery_kit.dart';
import 'package:keepclone/auth/passphrase_screen.dart';
import 'package:keepclone/auth/recovery_kit_dialog.dart';
import 'package:keepclone/auth/secret_crossing.dart';
import 'package:keepclone/core/core_bindings.dart' hide Card;

import '../support/core_harness.dart';
import '../support/fake_core_client.dart';

/// A docked Gboard on the emulator of the position tests, held
/// sideways: the keyboard a dialog has to fit beside, because Flutter
/// turns off Android's full-screen landscape editor.
const _keyboardSideways = 686.0;

/// The status bar of that emulator, which the connect screen's
/// `SafeArea` keeps clear of, upright and sideways.
const _statusBar = 63.0;

void main() {
  setUpAll(_loadRoboto);

  group('the recovery kit, sideways at the largest font', () {
    for (final purpose in RecoveryKitPurpose.values) {
      testWidgets('shown as ${purpose.name}, scrolls to its last line', (
        tester,
      ) async {
        _atTheLargestFont(tester);
        await _showTheKit(tester, purpose: purpose);

        await _scrollToTheEnd(tester);

        _checkInView(tester, find.byType(SelectableText));
        _checkOnScreen(tester, find.text('Copy and close'));
        _checkOnScreen(tester, find.text('I have saved this'));
      });
    }

    testWidgets('a drag that starts on the kit scrolls it', (tester) async {
      _atTheLargestFont(tester);
      await _showTheKit(tester, purpose: RecoveryKitPurpose.newDevice);
      final before = tester.getTopLeft(find.byType(SelectableText));

      await tester.dragFrom(
        before + const Offset(24, 8),
        const Offset(0, -100),
      );
      await tester.pumpAndSettle();

      check(
        tester.getTopLeft(find.byType(SelectableText)).dy,
      ).isLessThan(before.dy);
    });

    testWidgets('one that could not be opened is read to its last word', (
      tester,
    ) async {
      _atTheLargestFont(tester);
      await _showTheKit(tester, crossing: _Crossing(opens: false));

      await _scrollToTheEnd(tester);

      _checkInView(tester, find.textContaining('ask for it again'));
      _checkOnScreen(tester, find.text('Close'));
    });
  });

  group('the kit offer, sideways at the largest font', () {
    testWidgets('its question is read to its last word', (tester) async {
      _atTheLargestFont(tester);
      await _offerTheKit(tester, minting: true);

      await _scrollToTheEnd(tester);

      _checkInView(tester, find.textContaining('fresh key for this'));
      _checkOnScreen(tester, find.text('Not now'));
      _checkOnScreen(tester, find.text('Show the kit'));
    });

    testWidgets('"could not be made" is read to its last word', (tester) async {
      _atTheLargestFont(tester);
      await _offerTheKit(tester, minting: false);
      await tester.tap(find.text('Show the kit'));
      await tester.pumpAndSettle();

      await _scrollToTheEnd(tester);

      _checkInView(tester, find.textContaining('under Account.'));
      _checkOnScreen(tester, find.text('Close'));
    });
  });

  testWidgets('removing the passphrase is asked to its last word', (
    tester,
  ) async {
    _atTheLargestFont(tester);
    await _pumpPassphrase(tester);
    await tester.ensureVisible(find.text('Remove passphrase'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Remove passphrase'));
    await tester.pumpAndSettle();

    await _scrollToTheEnd(tester);

    _checkInView(tester, find.textContaining('re-encrypted.'));
    _checkOnScreen(tester, find.text('Cancel'));
    _checkOnScreen(tester, find.text('Remove'));
  });

  // The recovery field itself rises into the API key's place here, eye
  // and all; a stray tap on it only focuses or reveals it.
  testWidgets(
    'focusing Recovery code with the API key at the top, keyboard opening, '
    'brings no control that acts onto a field',
    (tester) async {
      _atTheLargestFont(tester);
      await _joinForm(tester);
      await _scrollBy(tester, tester.getTopLeft(_fieldLabelled('API key')).dy);
      await _scrollIntoView(tester, 'Recovery code');
      final fields = _visibleFields(tester);

      await tester.tap(_inputOf('Recovery code'));
      _openTheKeyboard(tester);
      await tester.pumpAndSettle();

      check(_hasFocus(tester, 'Recovery code')).isTrue();
      _checkNoActingControlOnAField(tester, fields);
    },
  );

  group('renaming a device, sideways at the largest font, keyboard up', () {
    testWidgets('shows its field, above the keyboard', (tester) async {
      await _renameWithTheKeyboardUp(tester);

      final visible = _aboveTheKeyboard(
        tester,
      ).intersect(tester.getRect(_dialogScroll));
      check(_contains(visible, tester.getRect(_dialogField))).isTrue();
    });

    testWidgets('reaches Save by scrolling', (tester) async {
      await _renameWithTheKeyboardUp(tester);

      await tester.dragFrom(
        tester.getCenter(_dialogField),
        const Offset(0, -1000),
      );
      await tester.pumpAndSettle();

      final visible = _aboveTheKeyboard(tester);
      check(_contains(visible, tester.getRect(find.text('Cancel')))).isTrue();
      check(_contains(visible, tester.getRect(find.text('Save')))).isTrue();
    });
  });

  group('the join form, sideways at the largest font', () {
    for (final (field, address) in [
      ('API key', _address),
      ('Recovery code', _address),
      ('API key', _plainHttp),
      ('Recovery code', _plainHttp),
    ]) {
      for (final fromTheEnd in [false, true]) {
        for (final keyboardFirst in [true, false]) {
          final where = fromTheEnd ? 'its end' : 'the top';
          final keyboard = keyboardFirst ? 'already up' : 'opening';
          testWidgets('focusing $field from $where, keyboard $keyboard, '
              'brings no control that acts onto a field, '
              'at $address', (tester) async {
            _atTheLargestFont(tester);
            await _joinForm(tester, address: address);
            if (keyboardFirst) {
              _openTheKeyboard(tester);
              await tester.pumpAndSettle();
            }
            await _scrollTo(tester, end: fromTheEnd);
            await _scrollIntoView(tester, field);
            final fields = _visibleFields(tester);

            await tester.tap(_inputOf(field));
            _openTheKeyboard(tester);
            await tester.pumpAndSettle();

            check(_hasFocus(tester, field), because: field).isTrue();
            _checkNoActingControlOnAField(tester, fields);
          });
        }
      }
    }
  });

  for (final sideways in [true, false]) {
    final held = sideways ? 'sideways' : 'upright';
    testWidgets('every label and helper of the join form is whole, $held', (
      tester,
    ) async {
      _atTheLargestFont(tester, sideways: sideways);
      await _joinForm(tester);

      _checkLabelsWhole(tester, count: 3);
    });

    testWidgets('the http:// warning, its box and the fields are whole, '
        '$held', (tester) async {
      _atTheLargestFont(tester, sideways: sideways);
      await _joinForm(tester, address: _plainHttp);

      for (final words in [
        'This address is not encrypted.',
        'I understand someone on the network',
      ]) {
        final finder = find.textContaining(words);
        check(_isWhole(tester, finder), because: '"$words" is cut').isTrue();
      }
      _checkLabelsWhole(tester, count: 3);
    });

    testWidgets('the http:// explanation is read to its last word, $held', (
      tester,
    ) async {
      _atTheLargestFont(tester, sideways: sideways);
      await _joinForm(tester, address: _plainHttp);
      final about = find.byTooltip('About unencrypted addresses');
      await tester.ensureVisible(about);
      await tester.pumpAndSettle();
      await tester.tap(about);
      await tester.pumpAndSettle();

      await _scrollToTheEnd(tester);

      _checkInView(tester, find.textContaining('reachable from the internet'));
      _checkOnScreen(tester, find.text('Close'));
    });

    testWidgets(
      'every label and helper of the passphrase screen is whole, $held',
      (tester) async {
        _atTheLargestFont(tester, sideways: sideways);
        await _pumpPassphrase(tester);

        _checkLabelsWhole(tester, count: 3);
      },
    );
  }
}

const _address = 'https://notes.example.com';

/// An address the fake core reads as `http://`, so the join form starts
/// with the warning, its (i) and its box.
const _plainHttp = 'http://notes.example.com';

/// The test phone of the connect screen's position tests, 1080 by 2400
/// pixels at 2.625, held [sideways] or upright, at the largest font.
///
/// Linear 2.0 is harsher on large text than Android's own scale, which
/// grows a headline less than body text.
void _atTheLargestFont(WidgetTester tester, {bool sideways = true}) {
  tester.view.physicalSize = sideways
      ? const Size(2400, 1080)
      : const Size(1080, 2400);
  tester.view.devicePixelRatio = 2.625;
  tester.view.padding = const FakeViewPadding(top: _statusBar);
  tester.platformDispatcher.textScaleFactorTestValue = 2.0;
  addTearDown(tester.view.reset);
  addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
}

/// Opens the keyboard as Android does, its inset growing over frames.
/// Each frame reveals the focused field in the room left at that frame;
/// one jump to the full inset leaves a field in a dialog unrevealed,
/// which no phone does.
Future<void> _openTheKeyboardFrameByFrame(WidgetTester tester) async {
  const frames = 40;
  for (var frame = 1; frame <= frames; frame++) {
    tester.view.viewInsets = FakeViewPadding(
      bottom: _keyboardSideways * frame / frames,
    );
    await tester.pump(const Duration(milliseconds: 16));
  }
}

void _openTheKeyboard(WidgetTester tester) {
  tester.view.viewInsets = const FakeViewPadding(bottom: _keyboardSideways);
}

/// Roboto, the face these screens are drawn in on Android, from the
/// pinned Flutter (`flutter test` sets `FLUTTER_ROOT`).
///
/// The test font draws every glyph a full em wide, about twice
/// Roboto's average, so at 2.0 it cuts labels no phone cuts and the
/// question "is this label whole" could not be asked of it.
Future<void> _loadRoboto() async {
  final root = Platform.environment['FLUTTER_ROOT'];
  final fonts = '$root/bin/cache/artifacts/material_fonts';
  final loader = FontLoader('Roboto');
  for (final file in ['Roboto-Regular.ttf', 'Roboto-Medium.ttf']) {
    final bytes = File('$fonts/$file').readAsBytesSync();
    loader.addFont(Future.value(ByteData.sublistView(bytes)));
  }
  await loader.load();
}

/// The part of the dialog that scrolls: its title and words.
final _dialogScroll = find.descendant(
  of: find.byType(AlertDialog),
  matching: find.byType(SingleChildScrollView),
);

final _dialogField = find.descendant(
  of: find.byType(AlertDialog),
  matching: find.byType(TextField),
);

/// Drags the dialog's words as far up as they go, from the top of the
/// dialog, where its title is.
Future<void> _scrollToTheEnd(WidgetTester tester) async {
  final dialog = tester.getRect(find.byType(AlertDialog));
  await tester.dragFrom(
    dialog.topCenter + const Offset(0, 24),
    const Offset(0, -2000),
  );
  await tester.pumpAndSettle();
}

/// [finder]'s text is laid out whole, and its last line lies inside
/// the part of the dialog that is drawn: every line above it has passed
/// through on the way there.
void _checkInView(WidgetTester tester, Finder finder) {
  check(_isWhole(tester, finder), because: '$finder is cut').isTrue();
  final visible = tester.getRect(_dialogScroll);
  final line = _lastLine(tester, finder);
  check(line.bottom).isLessOrEqual(visible.bottom + 0.5);
  check(line.top).isGreaterOrEqual(visible.top - 0.5);
}

void _checkOnScreen(WidgetTester tester, Finder finder) {
  final screen = Offset.zero & tester.view.physicalSize;
  final scaled = screen.size / tester.view.devicePixelRatio;
  final rect = tester.getRect(finder);
  check(_contains(Offset.zero & scaled, rect), because: '$finder').isTrue();
}

/// The screen between the status bar and the keyboard.
Rect _aboveTheKeyboard(WidgetTester tester) {
  final ratio = tester.view.devicePixelRatio;
  final size = tester.view.physicalSize / ratio;
  return Rect.fromLTRB(
    0,
    tester.view.padding.top / ratio,
    size.width,
    size.height - tester.view.viewInsets.bottom / ratio,
  );
}

Future<void> _renameWithTheKeyboardUp(WidgetTester tester) async {
  _atTheLargestFont(tester);
  await _pumpDevices(tester);
  await tester.tap(find.text('Pixel 8'));
  await tester.pumpAndSettle();
  await _openTheKeyboardFrameByFrame(tester);
  await tester.pumpAndSettle();
}

bool _contains(Rect outer, Rect inner) =>
    inner.left >= outer.left - 0.5 &&
    inner.top >= outer.top - 0.5 &&
    inner.right <= outer.right + 0.5 &&
    inner.bottom <= outer.bottom + 0.5;

/// Whether the text is laid out whole: no line cut short by an
/// ellipsis or a line limit, and no line below the box it was given.
bool _isWhole(WidgetTester tester, Finder finder) {
  final box = _textOf(tester, finder);
  final cut = box is RenderParagraph && box.didExceedMaxLines;
  final full = box.getMaxIntrinsicHeight(box.size.width);
  return !cut && full <= box.size.height + 0.5;
}

/// Where the last line of [finder]'s text is drawn, on screen.
Rect _lastLine(WidgetTester tester, Finder finder) {
  final box = _textOf(tester, finder);
  final height = switch (box) {
    RenderParagraph() => box.getFullHeightForCaret(
      const TextPosition(offset: 0),
    ),
    RenderEditable() => box.preferredLineHeight,
    _ => throw StateError('$box draws no text'),
  };
  final bottom = box.localToGlobal(box.size.bottomLeft(Offset.zero));
  return Rect.fromLTWH(bottom.dx, bottom.dy - height, box.size.width, height);
}

/// The render object that lays out [finder]'s text: a paragraph, or
/// the editable a `SelectableText` draws with.
RenderBox _textOf(WidgetTester tester, Finder finder) {
  RenderBox? found;
  void visit(RenderObject child) {
    if (found != null) return;
    if (child is RenderParagraph || child is RenderEditable) {
      found = child as RenderBox;
      return;
    }
    child.visitChildren(visit);
  }

  visit(tester.renderObject(finder));
  return found ?? (throw StateError('$finder draws no text'));
}

/// Checks the label and the helper of every field on screen, of which
/// there are [count].
void _checkLabelsWhole(WidgetTester tester, {required int count}) {
  final fields = tester.widgetList<TextField>(find.byType(TextField));
  check(fields.length).equals(count);
  for (final field in fields) {
    final decoration = field.decoration!;
    for (final words in [decoration.labelText, decoration.helperText]) {
      if (words == null) continue;
      final finder = find.descendant(
        of: find.byWidget(field),
        matching: find.text(words),
      );
      check(_isWhole(tester, finder), because: '"$words" is cut').isTrue();
    }
  }
}

/// No button that sends, saves or creates is drawn where a field was
/// in [fields]. A field's eye is left out: a field may move into
/// another's place, and a stray tap on it or its eye only focuses or
/// reveals it.
void _checkNoActingControlOnAField(
  WidgetTester tester,
  Map<String, Rect> fields,
) {
  for (final button in _visibleActingButtons(tester)) {
    for (final MapEntry(key: label, value: drawn) in fields.entries) {
      check(
        button.overlaps(drawn),
        because: 'a button at $button, $label was at $drawn',
      ).isFalse();
    }
  }
}

/// The connect screen with a server that answered, so the join form is
/// on screen.
Future<void> _joinForm(WidgetTester tester, {String address = _address}) async {
  await _pumpConnect(tester);
  await tester.enterText(_fieldLabelled('Server address'), address);
  await tester.tap(find.text('Test connection'));
  await tester.pumpAndSettle();
}

/// Scrolls the screen so that what is [down] below the status bar
/// comes up to it.
Future<void> _scrollBy(WidgetTester tester, double down) async {
  final position = _screenScroll(tester);
  final statusBar = tester.view.padding.top / tester.view.devicePixelRatio;
  position.jumpTo(position.pixels + down - statusBar);
  await tester.pumpAndSettle();
}

Future<void> _scrollTo(WidgetTester tester, {required bool end}) async {
  final position = _screenScroll(tester);
  position.jumpTo(end ? position.maxScrollExtent : 0);
  await tester.pumpAndSettle();
}

/// Scrolls the screen by as little as brings [label]'s input line
/// whole between the status bar and the keyboard, as a person scrolls
/// to a field before tapping it.
Future<void> _scrollIntoView(WidgetTester tester, String label) async {
  final input = tester.getRect(_inputOf(label));
  final room = _aboveTheKeyboard(tester);
  final down = input.bottom > room.bottom
      ? input.bottom - room.bottom
      : input.top < room.top
      ? input.top - room.top
      : 0.0;
  final position = _screenScroll(tester);
  position.jumpTo(position.pixels + down);
  await tester.pumpAndSettle();
  final drawn = tester.getRect(_inputOf(label));
  check(_contains(room, drawn), because: '$label at $drawn').isTrue();
}

ScrollPosition _screenScroll(WidgetTester tester) =>
    tester.state<ScrollableState>(find.byType(Scrollable).first).position;

/// Where each field is drawn above the keyboard, which is where a
/// finger aims, by the field's label.
Map<String, Rect> _visibleFields(WidgetTester tester) => {
  for (final field in tester.widgetList<TextField>(find.byType(TextField)))
    if (_visiblePart(tester, tester.getRect(find.byWidget(field)))
        case final Rect drawn)
      field.decoration!.labelText!: drawn,
};

/// Where each button outside a field can be tapped: the part of it
/// above the keyboard.
List<Rect> _visibleActingButtons(WidgetTester tester) {
  final buttons = find.byWidgetPredicate((w) => w is ButtonStyleButton);
  return [
    for (final button in tester.widgetList(buttons))
      if (!_isInAField(button))
        if (_visiblePart(tester, tester.getRect(find.byWidget(button)))
            case final Rect tappable)
          tappable,
  ];
}

bool _isInAField(Widget button) => find
    .ancestor(of: find.byWidget(button), matching: find.byType(TextField))
    .evaluate()
    .isNotEmpty;

Rect? _visiblePart(WidgetTester tester, Rect rect) {
  final part = rect.intersect(_aboveTheKeyboard(tester));
  return part.width > 0 && part.height > 0 ? part : null;
}

Finder _fieldLabelled(String label) =>
    find.ancestor(of: find.text(label), matching: find.byType(TextField));

/// The line [label]'s field is typed into, where a finger aims.
Finder _inputOf(String label) => find.descendant(
  of: _fieldLabelled(label),
  matching: find.byType(EditableText),
);

bool _hasFocus(WidgetTester tester, String label) =>
    tester.widget<EditableText>(_inputOf(label)).focusNode.hasFocus;

/// Opens the kit from a page, as the account and devices screens do.
Future<void> _showTheKit(
  WidgetTester tester, {
  RecoveryKitPurpose purpose = RecoveryKitPurpose.reminder,
  _Crossing? crossing,
}) async {
  await CoreHarness().pump(
    tester,
    (core) => Scaffold(
      body: Builder(
        builder: (context) => TextButton(
          onPressed: () => unawaited(
            showRecoveryKitDialog(
              context: context,
              core: core,
              crossing: crossing ?? _Crossing(),
              kit: _kit,
              purpose: purpose,
            ),
          ),
          child: const Text('open'),
        ),
      ),
    ),
  );
  await tester.tap(find.text('open'));
  await tester.pumpAndSettle();
}

/// A kit as long as a real one: a 43-character key and a six-group
/// code, which is what makes the kit's lines wrap.
final _kit = Reply_RecoveryKit(
  serverUrl: _address,
  apiKey: _Handle('kc_${'A1b2C3d4E5' * 4}xyz'),
  recoveryCode: _Handle('ABCD-EFGH-JKLM-NPQR-STUV-WXYZ'),
);

/// Makes the offer from a page, with an account that has not saved its
/// kit, and a core that mints one only when [minting].
Future<void> _offerTheKit(WidgetTester tester, {required bool minting}) async {
  final core = FakeCoreClient(
    answering: (command) => switch (command) {
      Command_Settings() => const Reply.settings(
        settings: Settings(
          account: AccountSettings(
            snapshotCadenceSeconds: 60,
            recoveryKitSaved: false,
          ),
          device: DeviceSettings(
            noteSort: ViewSort.manual(),
            noteLayout: NoteLayout.grid,
          ),
        ),
      ),
      Command_RecoveryKit() when !minting => const Reply.refused(
        failure: Failure.internal(message: 'no kit'),
      ),
      Command_RecoveryKit() => _kit,
      _ => const Reply.done(),
    },
  );
  await CoreHarness(core: core).pump(
    tester,
    (core) => Scaffold(
      body: Builder(
        builder: (context) => TextButton(
          onPressed: () => unawaited(
            offerRecoveryKit(
              context: context,
              core: core,
              stillOpen: () => true,
              crossing: _Crossing(),
            ),
          ),
          child: const Text('open'),
        ),
      ),
    ),
  );
  await tester.tap(find.text('open'));
  await tester.pumpAndSettle();
}

Future<void> _pumpPassphrase(WidgetTester tester) async {
  final core = FakeCoreClient(
    answering: (command) => switch (command) {
      Command_Passphrase() => const Reply.passphrase(set_: true),
      _ => const Reply.done(),
    },
  );
  await CoreHarness(
    core: core,
  ).pump(tester, (core) => PassphraseScreen(core: core, crossing: _Crossing()));
}

Future<void> _pumpDevices(WidgetTester tester) async {
  final core = FakeCoreClient(
    answering: (command) => switch (command) {
      Command_Devices() => const Reply.devices(
        devices: [
          Device(
            id: 'row-2',
            deviceId: 'device-2',
            name: 'Pixel 8',
            createdAt: '2026-09-02',
            lastSeenAt: '2026-09-20',
            current: false,
          ),
        ],
      ),
      Command_ApiKeys() => const Reply.apiKeys(keys: []),
      _ => const Reply.done(),
    },
  );
  await CoreHarness(
    core: core,
  ).pump(tester, (core) => DevicesScreen(core: core, crossing: _Crossing()));
}

Future<void> _pumpConnect(WidgetTester tester) async {
  final core = FakeCoreClient(
    answering: (command) => switch (command) {
      Command_ServerInfo() => const Reply.serverDescribed(
        server: ServerDescription(
          registrationOpen: true,
          apiVersion: 7,
          minApiVersion: 7,
          thisAppApiVersion: 3,
          tooOld: false,
        ),
      ),
      _ => FakeCoreClient.plainly(command),
    },
  );
  await CoreHarness(
    core: core,
  ).pump(tester, (core) => ConnectScreen(core: core, crossing: _Crossing()));
}

final class _Handle implements SecretString {
  _Handle(this.plaintext);

  final String plaintext;

  @override
  void dispose() {}

  @override
  bool get isDisposed => false;
}

/// The crossing, with nothing crossed: the way in needs the core
/// library. One that does not [opens] fails every reveal.
final class _Crossing implements SecretCrossing {
  _Crossing({this.opens = true});

  final bool opens;

  @override
  Future<SecretString> of(String text) async => _Handle(text);

  @override
  Future<String> revealed(SecretString secret) async {
    if (!opens) throw StateError('the kit cannot be opened');
    return (secret as _Handle).plaintext;
  }
}
