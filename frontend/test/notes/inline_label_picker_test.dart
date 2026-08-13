import 'package:appflowy_editor/appflowy_editor.dart';
import 'package:checks/checks.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/core/theme/app_theme.dart';
import 'package:keepclone/notes/domain/label_entry.dart';
import 'package:keepclone/notes/domain/label_hashtag.dart';
import 'package:keepclone/notes/domain/label_index.dart';
import 'package:keepclone/notes/presentation/note_editor/widgets/hashtag_label_picker.dart';
import 'package:keepclone/notes/presentation/note_editor/widgets/inline_label_picker.dart';

/// The `#` picker, over a real editor and no note.
///
/// No harness: the host takes an [EditorState] and a [LabelIndex], so the
/// whole of "typing opens it, typing on narrows it, something closes it" is
/// drivable with no database and no sync module behind it. What a choice
/// then does to the note is [EditorSession]'s, and is checked there.
void main() {
  final time = DateTime.utc(2026, 8, 1);

  LabelIndex indexOf(List<String> names) => LabelIndex({
    for (final (index, name) in names.indexed)
      'l$index': ActiveLabel(id: 'l$index', updatedAt: time, name: name),
  });

  /// What the user picked, in the order they picked it.
  late List<String> chosen;

  Future<EditorState> openEditor(
    WidgetTester tester, {
    required LabelIndex labels,
    bool enabled = true,
  }) async {
    chosen = [];
    final editorState = EditorState(
      document: Document.blank(withInitialText: true),
    );
    addTearDown(editorState.dispose);
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
          body: HashtagLabelPicker(
            editorState: editorState,
            labels: labels,
            enabled: enabled,
            onChosen: (located, name) async => chosen.add(name),
            child: AppFlowyEditor(editorState: editorState),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return editorState;
  }

  /// Types [text] at the end of the note's one paragraph.
  ///
  /// Goes through `insertTextAtCurrentSelection` rather than an IME delta so
  /// the test drives what the picker actually watches -- the transaction and
  /// the selection assignment that ends it.
  Future<void> type(
    WidgetTester tester,
    EditorState editorState,
    String text,
  ) async {
    final existing = editorState.getNodeAtPath([0])!.delta!.toPlainText();
    editorState.selection = Selection.collapsed(
      Position(path: [0], offset: existing.length),
    );
    await editorState.insertTextAtCurrentSelection(text);
    await tester.pumpAndSettle();
  }

  Finder rowSaying(String text) => find.widgetWithText(ListTile, text);

  testWidgets('typing # offers the labels there are', (tester) async {
    final editorState = await openEditor(
      tester,
      labels: indexOf(['Work', 'Zoo']),
    );

    await type(tester, editorState, '#');

    check(rowSaying('Work').evaluate()).isNotEmpty();
    check(rowSaying('Zoo').evaluate()).isNotEmpty();

    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('typing on narrows the list, folding case and accents', (
    tester,
  ) async {
    final editorState = await openEditor(
      tester,
      labels: indexOf(['Ärzte', 'Zoo']),
    );

    await type(tester, editorState, '#arz');

    check(rowSaying('Ärzte').evaluate()).isNotEmpty();
    check(rowSaying('Zoo').evaluate()).isEmpty();

    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a name nothing answers to is offered for creation, first', (
    tester,
  ) async {
    final editorState = await openEditor(tester, labels: indexOf(['Workout']));

    await type(tester, editorState, '#work');

    // The row the user typed themselves comes first, so it does not move
    // down the list as matches appear and disappear under it.
    final rows = find.byType(ListTile);
    check(
      tester.getTopLeft(rows.first).dy,
    ).isLessThan(tester.getTopLeft(rows.last).dy);
    check(rowSaying('Create "work"').evaluate()).isNotEmpty();
    check(
      tester.widgetList<ListTile>(rows).first.key,
    ).equals(const ValueKey('create-label'));

    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('with nothing on file at all, creating is the only row', (
    tester,
  ) async {
    final editorState = await openEditor(tester, labels: indexOf([]));

    await type(tester, editorState, '#brandnew');

    check(find.byType(ListTile).evaluate()).length.equals(1);
    check(rowSaying('Create "brandnew"').evaluate()).isNotEmpty();

    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('the bare # with no labels yet offers nothing at all', (
    tester,
  ) async {
    // An empty query has nothing to create and nothing to match, and an
    // empty card over the note would be worse than no card.
    final editorState = await openEditor(tester, labels: indexOf([]));

    await type(tester, editorState, '#');

    check(find.byType(ListTile).evaluate()).isEmpty();

    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('tapping a label reports it and closes the card', (tester) async {
    final editorState = await openEditor(tester, labels: indexOf(['Work']));

    await type(tester, editorState, '#wo');
    await tester.tap(rowSaying('Work'));
    await tester.pumpAndSettle();

    check(chosen).deepEquals(['Work']);
    check(find.byType(ListTile).evaluate()).isEmpty();

    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('tapping create reports the text exactly as typed', (
    tester,
  ) async {
    final editorState = await openEditor(tester, labels: indexOf([]));

    await type(tester, editorState, '#WoRk');
    await tester.tap(rowSaying('Create "WoRk"'));
    await tester.pumpAndSettle();

    check(chosen).deepEquals(['WoRk']);

    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('the card does not come straight back after a completion', (
    tester,
  ) async {
    // Completing leaves `#Work` behind with the caret at its end, which is a
    // perfectly good hashtag the recomputation would reopen on.
    final editorState = await openEditor(tester, labels: indexOf(['Work']));

    await type(tester, editorState, '#Work');
    await tester.tap(rowSaying('Work'));
    await tester.pumpAndSettle();
    // Nothing completed the text here -- `onChosen` is the test's -- so the
    // hashtag under the caret is unchanged, which is the hard case.
    await tester.pumpAndSettle();

    check(find.byType(ListTile).evaluate()).isEmpty();

    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('the card is placed at the caret, and stays on screen', (
    tester,
  ) async {
    final editorState = await openEditor(tester, labels: indexOf(['Work']));

    await type(tester, editorState, '#wo');

    final card = tester.getRect(find.byType(InlineLabelPicker));
    final caret = editorState.selectionRects().first;
    final screen = tester.view.physicalSize / tester.view.devicePixelRatio;

    // Beside the text it belongs to rather than parked at a screen edge:
    // it is a completion of what is being typed, and has to read as one.
    check(card.left).isCloseTo(caret.left, 1);
    check(card.top).isGreaterOrEqual(caret.bottom);
    check(card.right).isLessOrEqual(screen.width);
    check(card.bottom).isLessOrEqual(screen.height);

    await tester.pumpWidget(const SizedBox());
  });

  group('what does not open it', () {
    testWidgets('a # in the middle of a word', (tester) async {
      final editorState = await openEditor(tester, labels: indexOf(['Work']));

      await type(tester, editorState, 'C#');

      check(find.byType(ListTile).evaluate()).isEmpty();

      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('a note this device may not write', (tester) async {
      // Labels are one of the writing paths a frozen record freezes, so a
      // picker offering one it could not attach would make read-only a lie.
      final editorState = await openEditor(
        tester,
        labels: indexOf(['Work']),
        enabled: false,
      );

      await type(tester, editorState, '#wo');

      check(find.byType(ListTile).evaluate()).isEmpty();

      await tester.pumpWidget(const SizedBox());
    });
  });

  group('what closes it', () {
    testWidgets('a space after the hashtag', (tester) async {
      final editorState = await openEditor(tester, labels: indexOf(['Work']));

      await type(tester, editorState, '#wo');
      check(find.byType(ListTile).evaluate()).isNotEmpty();

      await type(tester, editorState, ' ');

      check(find.byType(ListTile).evaluate()).isEmpty();

      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('the caret leaving the hashtag', (tester) async {
      final editorState = await openEditor(tester, labels: indexOf(['Work']));

      await type(tester, editorState, '#wo');
      check(find.byType(ListTile).evaluate()).isNotEmpty();

      editorState.selection = Selection.collapsed(
        Position(path: [0], offset: 0),
      );
      await tester.pumpAndSettle();

      check(find.byType(ListTile).evaluate()).isEmpty();

      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('escape, which clears the selection', (tester) async {
      // AppFlowy's own escape binding sets `selection = null`, and this
      // asks the selection -- so dismissal is not a second mechanism.
      final editorState = await openEditor(tester, labels: indexOf(['Work']));

      await type(tester, editorState, '#wo');
      check(find.byType(ListTile).evaluate()).isNotEmpty();

      editorState.selection = null;
      await tester.pumpAndSettle();

      check(find.byType(ListTile).evaluate()).isEmpty();

      await tester.pumpWidget(const SizedBox());
    });
  });

  testWidgets('a hashtag typed after a dismissed one asks again', (
    tester,
  ) async {
    final editorState = await openEditor(tester, labels: indexOf(['Work']));

    await type(tester, editorState, '#wo');
    await tester.tap(rowSaying('Work'));
    await tester.pumpAndSettle();
    check(find.byType(ListTile).evaluate()).isEmpty();

    await type(tester, editorState, ' #wo');

    check(rowSaying('Work').evaluate()).isNotEmpty();

    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('the hashtag reported is the one the card describes', (
    tester,
  ) async {
    LocatedHashtag? reported;
    final editorState = EditorState(
      document: Document.blank(withInitialText: true),
    );
    addTearDown(editorState.dispose);
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
          body: HashtagLabelPicker(
            editorState: editorState,
            labels: indexOf(['Work']),
            enabled: true,
            onChosen: (located, name) async => reported = located,
            child: AppFlowyEditor(editorState: editorState),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await type(tester, editorState, 'buy milk #wo');
    await tester.tap(rowSaying('Work'));
    await tester.pumpAndSettle();

    check(reported).isNotNull()
      ..has((located) => located.path, 'path').deepEquals([0])
      ..has((located) => located.hashtag.start, 'start').equals(9)
      ..has((located) => located.hashtag.query, 'query').equals('wo');

    await tester.pumpWidget(const SizedBox());
  });
}
