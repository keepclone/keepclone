import 'package:appflowy_editor/appflowy_editor.dart';
import 'package:checks/checks.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/notes/presentation/note_editor/widgets/read_only_selection.dart';

/// No harness here on purpose: the widget takes two objects and a flag, so
/// it is drivable with no note, no database and no editor screen.
///
/// The selections are assigned rather than gestured, which is the claim the
/// widget makes about itself — it refuses the *value* and never the gesture,
/// because a test host always builds AppFlowy's desktop selection service
/// and a rule built on a gesture would pass here while changing nothing on a
/// phone (`frontend/doc/architecture/testing.md`).
void main() {
  late EditorState body;
  late TextEditingController title;
  late FocusNode titleFocus;

  setUp(() {
    body = EditorState.blank();
    title = TextEditingController(text: 'Groceries');
    titleFocus = FocusNode();
  });

  tearDown(() {
    title.dispose();
    titleFocus.dispose();
  });

  /// The selection a long press over the body's first word makes.
  Selection aRunOfTheBody() =>
      Selection.single(path: [0], startOffset: 0, endOffset: 4);

  Selection aCaretInTheBody() => Selection.collapsed(Position(path: [0]));

  const aRunOfTheTitle = TextSelection(baseOffset: 0, extentOffset: 4);

  /// Mounts the widget with the title's node in a real focus tree, so that
  /// asking it for focus and losing it both mean what they mean on screen.
  Future<void> showIt(
    WidgetTester tester, {
    required bool enabled,
    EditorState? watching,
  }) async {
    await tester.pumpWidget(
      ReadOnlySelection(
        editorState: watching ?? body,
        titleController: title,
        titleFocus: titleFocus,
        enabled: enabled,
        child: Focus(focusNode: titleFocus, child: const SizedBox.shrink()),
      ),
    );
    await tester.pump();
  }

  /// Puts the note's one selection in the title, the way a long press does.
  Future<void> selectInTheTitle(WidgetTester tester) async {
    titleFocus.requestFocus();
    await tester.pump();
    title.selection = aRunOfTheTitle;
    await tester.pump();
  }

  testWidgets('a caret in the body of a note that refuses edits is refused', (
    tester,
  ) async {
    await showIt(tester, enabled: true);

    body.selection = aCaretInTheBody();
    await tester.pump();

    check(body.selection).isNull();
  });

  testWidgets('and a run of it is kept', (tester) async {
    // The whole reason this is done by hand rather than with
    // `disableSelectionService`: the range is how a trashed note's text
    // leaves an Android device.
    await showIt(tester, enabled: true);

    body.selection = aRunOfTheBody();
    await tester.pump();

    check(body.selection).equals(aRunOfTheBody());
  });

  testWidgets('a run of the body takes the title\'s selection', (tester) async {
    await showIt(tester, enabled: true);
    title.selection = aRunOfTheTitle;

    body.selection = aRunOfTheBody();
    await tester.pump();

    // Collapsed and not invalidated: a read-only field paints no cursor for
    // a collapsed selection, and the title stays selectable.
    check(title.selection.isCollapsed).isTrue();
    check(body.selection).equals(aRunOfTheBody());
  });

  testWidgets('and a run of the title takes the body\'s', (tester) async {
    await showIt(tester, enabled: true);
    body.selection = aRunOfTheBody();
    await tester.pump();

    title.selection = aRunOfTheTitle;
    await tester.pump();

    check(body.selection).isNull();
    check(title.selection).equals(aRunOfTheTitle);
  });

  testWidgets('a note frozen under a standing caret loses it', (tester) async {
    await showIt(tester, enabled: false);
    body.selection = aCaretInTheBody();
    await tester.pump();
    check(body.selection).isNotNull();

    await showIt(tester, enabled: true);

    check(body.selection).isNull();
  });

  testWidgets('and a standing run survives the same freeze', (tester) async {
    await showIt(tester, enabled: false);
    body.selection = aRunOfTheBody();
    await tester.pump();

    await showIt(tester, enabled: true);

    check(body.selection).equals(aRunOfTheBody());
  });

  testWidgets('a note the device may write is left alone', (tester) async {
    await showIt(tester, enabled: false);
    title.selection = aRunOfTheTitle;

    body.selection = aCaretInTheBody();
    await tester.pump();

    check(body.selection).equals(aCaretInTheBody());
    check(title.selection).equals(aRunOfTheTitle);
  });

  testWidgets('a version arriving from the account is followed', (
    tester,
  ) async {
    // The session swaps its whole `EditorState` when a version arrives
    // (`ADR-0030`). A listener left on the old one is a leak one way and a
    // silently dead rule the other.
    final arrived = EditorState.blank();
    await showIt(tester, enabled: true);

    await showIt(tester, enabled: true, watching: arrived);
    arrived.selection = aCaretInTheBody();
    await tester.pump();
    check(arrived.selection).isNull();

    // The old one is no longer anybody's business.
    body.selection = aCaretInTheBody();
    await tester.pump();
    check(body.selection).equals(aCaretInTheBody());
  });

  testWidgets('a run of the body takes the title\'s focus with it', (
    tester,
  ) async {
    // Collapsing the title's selection is not enough on a touch platform:
    // a focused field always holds a valid selection and a valid selection
    // always has a drag handle, so the handle stays until the overlay is
    // disposed — and losing focus is what disposes it.
    await showIt(tester, enabled: true);
    await selectInTheTitle(tester);
    check(titleFocus.hasFocus).isTrue();

    body.selection = aRunOfTheBody();
    await tester.pump();

    check(titleFocus.hasFocus).isFalse();
    check(title.selection.isCollapsed).isTrue();
  });

  testWidgets('and a caret in the body takes neither', (tester) async {
    // The caret is refused outright, so there is no selection in the note
    // for the title to lose anything to.
    await showIt(tester, enabled: true);
    await selectInTheTitle(tester);

    body.selection = aCaretInTheBody();
    await tester.pump();

    check(titleFocus.hasFocus).isTrue();
    check(title.selection).equals(aRunOfTheTitle);
  });

  testWidgets('and a note the device may write keeps its title focused', (
    tester,
  ) async {
    await showIt(tester, enabled: false);
    await selectInTheTitle(tester);

    body.selection = aRunOfTheBody();
    await tester.pump();

    check(titleFocus.hasFocus).isTrue();
    check(title.selection).equals(aRunOfTheTitle);
  });

  testWidgets('a note that stops refusing edits takes its caret back', (
    tester,
  ) async {
    await showIt(tester, enabled: true);

    await showIt(tester, enabled: false);
    body.selection = aCaretInTheBody();
    await tester.pump();

    check(body.selection).equals(aCaretInTheBody());
  });
}
