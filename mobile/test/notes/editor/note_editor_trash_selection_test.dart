import 'dart:async';

import 'package:checks/checks.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/core/core_bindings.dart' hide Card;
import 'package:keepclone/notes/editor/note_editor_screen.dart';

import '../../support/fake_core_client.dart';
import 'note_fixture.dart';

const _noteId = 'note-1';

/// A trashed note takes no edit, but its text stays selectable, so it
/// can be copied out of the app — a kept copy's above all (ADR-0027).
/// Google Keep does not let a trashed note's text be selected; this app
/// differs on purpose (`doc/differences-from-keep.md`).
///
/// Each field is driven by a person's long press and the toolbar's
/// Copy, never by setting a selection: a selection set by hand holds
/// with selection switched off.
///
/// "Nothing can be typed" is two checks: while the toolbar is open it
/// offers neither Cut nor Paste — the clipboard holds text, so a
/// writable field would offer Paste — and after the copy no keyboard is
/// attached to any field.
void main() {
  group("a trashed note's text can be selected and copied, and nothing "
      'can be typed', () {
    testWidgets('in the body', (tester) async {
      await _Trashed(
        noteSaying('oat milk', title: 'Shopping', trashedAt: 1),
      ).open(tester);
      final copied = _clipboardOf(tester);

      await _longPress(tester, 'oat milk', at: 5);
      _checkTheToolbarOffersNoCutOrPaste();
      await _tapCopy(tester);

      check(copied).deepEquals(['milk']);
      _checkNoKeyboardIsAttached(tester);
    });

    testWidgets('in the title', (tester) async {
      await _Trashed(
        noteSaying('oat milk', title: 'Weekly shop', trashedAt: 1),
      ).open(tester);
      final copied = _clipboardOf(tester);

      await _longPress(tester, 'Weekly shop', at: 8);
      _checkTheToolbarOffersNoCutOrPaste();
      await _tapCopy(tester);

      check(copied).deepEquals(['shop']);
      _checkNoKeyboardIsAttached(tester);
    });

    testWidgets('in a checklist row', (tester) async {
      await _Trashed(
        checklistOf(
          [lineSaying('oat milk'), lineSaying('brown eggs')],
          unchecked: [rowOf(0), rowOf(1)],
          title: 'Shopping',
          trashedAt: 1,
        ),
      ).open(tester);
      final copied = _clipboardOf(tester);

      await _longPress(tester, 'brown eggs', at: 7);
      _checkTheToolbarOffersNoCutOrPaste();
      await _tapCopy(tester);

      check(copied).deepEquals(['eggs']);
      _checkNoKeyboardIsAttached(tester);
    });
  });
}

/// Long-presses the field showing [text] on its character [at], as a
/// person picks a word, and lets the toolbar open.
Future<void> _longPress(
  WidgetTester tester,
  String text, {
  required int at,
}) async {
  await tester.longPressAt(_onCharacter(tester, text, at));
  await tester.pumpAndSettle();
}

/// Taps the open toolbar's Copy; fails when no toolbar offers it.
Future<void> _tapCopy(WidgetTester tester) async {
  await tester.tap(find.text('Copy'));
  await tester.pumpAndSettle();
}

/// Called while the toolbar is open: tapping Copy closes it.
void _checkTheToolbarOffersNoCutOrPaste() {
  expect(find.text('Cut'), findsNothing);
  expect(find.text('Paste'), findsNothing);
}

void _checkNoKeyboardIsAttached(WidgetTester tester) {
  check(tester.testTextInput.hasAnyClients).isFalse();
}

/// The screen point over character [offset] of the field showing [text].
Offset _onCharacter(WidgetTester tester, String text, int offset) {
  final editable = tester
      .state<EditableTextState>(
        find.ancestor(
          of: find.text(text),
          matching: find.byType(EditableText),
          matchRoot: true,
        ),
      )
      .renderEditable;
  final caret = editable.getLocalRectForCaret(TextPosition(offset: offset));
  return editable.localToGlobal(caret.center);
}

/// What the platform's clipboard was handed, in order. The channel has
/// no handler in a widget test, so one is installed here. It says the
/// clipboard holds text, which is what makes a writable field's toolbar
/// offer Paste.
List<String> _clipboardOf(WidgetTester tester) {
  final copied = <String>[];
  final messenger = tester.binding.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
    switch (call.method) {
      case 'Clipboard.setData':
        final arguments = call.arguments as Map<Object?, Object?>;
        copied.add(arguments['text']! as String);
      case 'Clipboard.hasStrings':
        return <String, Object?>{'value': true};
      case 'Clipboard.getData':
        return <String, Object?>{'text': 'held text'};
    }
    return null;
  });
  addTearDown(
    () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
  );
  return copied;
}

/// The core holding one note in the trash, and the commands it took.
final class _Trashed {
  _Trashed(this.note);

  final Note note;

  late final core = FakeCoreClient(
    answering: (command) => switch (command) {
      Command_Note() => Reply.noteRead(note: note),
      Command_HoldCaret() => const Reply.caretHeld(anchorId: 1),
      Command_ResolveCaret() => const Reply.refused(
        failure: Failure.noSuchAnchor(anchorId: 1),
      ),
      _ => const Reply.done(),
    },
  );

  /// The editor on the note, pushed over a page as the list pushes it.
  Future<void> open(WidgetTester tester) async {
    addTearDown(core.close);
    await tester.pumpWidget(const MaterialApp(home: Scaffold()));
    final navigator = tester.state<NavigatorState>(find.byType(Navigator));
    // The route completes only when it is popped.
    unawaited(
      navigator.push(
        MaterialPageRoute<void>(
          builder: (_) => NoteEditorScreen(core: core, noteId: _noteId),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }
}
