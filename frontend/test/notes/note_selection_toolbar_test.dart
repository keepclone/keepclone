import 'dart:async';

import 'package:appflowy_editor/appflowy_editor.dart';
import 'package:checks/checks.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/core/theme/app_theme.dart';
import 'package:keepclone/notes/presentation/note_editor/widgets/note_selection_toolbar.dart';

/// The popup a selection raises, driven with no note, no database and no sync
/// module: the widget takes an [EditorState] and nothing else of the note.
///
/// What is asserted is the list the framework was handed, not the buttons it
/// drew. `AdaptiveTextSelectionToolbar` folds anything that does not fit into
/// a `⋮` overflow, so reading painted labels would be reading the width of
/// the test's screen; the entry set, its order and its labels are the
/// framework's own business and are proven against the title in
/// `note_editor_screen_test.dart`.
void main() {
  /// A note whose body holds [lines], one paragraph each.
  EditorState aNoteSaying(List<String> lines) {
    final document = Document.blank();
    for (var line = 0; line < lines.length; line++) {
      document.insert([line], [paragraphNode(text: lines[line])]);
    }
    final editorState = EditorState(document: document);
    // `selectAllCommand` resolves the note's last line through the renderer,
    // which an editor would otherwise be the only thing to register.
    editorState.renderer = BlockComponentRenderer(
      builders: standardBlockComponentBuilderMap,
    );
    return editorState;
  }

  Selection wholeOf(EditorState editorState, int line) => Selection.single(
    path: [line],
    startOffset: 0,
    endOffset: editorState.getNodeAtPath([line])!.delta!.length,
  );

  var dismissed = 0;

  /// Pumps the popup over [editorState], with [status] standing in for the
  /// clipboard the way [NoteSelectionMenu] would have answered it.
  Future<void> pumpToolbar(
    WidgetTester tester,
    EditorState editorState, {
    bool readOnly = false,
    ClipboardStatus status = ClipboardStatus.notPasteable,
  }) async {
    dismissed = 0;
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: NoteSelectionToolbar(
          editorState: editorState,
          anchors: const TextSelectionToolbarAnchors(
            primaryAnchor: Offset(100, 100),
          ),
          clipboardStatus: status,
          readOnly: readOnly,
          onDismiss: () => dismissed++,
        ),
      ),
    );
    await tester.pump();
  }

  List<ContextMenuButtonItem> itemsIn(WidgetTester tester) =>
      tester
          .widget<AdaptiveTextSelectionToolbar>(
            find.byType(AdaptiveTextSelectionToolbar),
          )
          .buttonItems ??
      [];

  List<ContextMenuButtonType> entriesIn(WidgetTester tester) =>
      itemsIn(tester).map((item) => item.type).toList();

  void press(WidgetTester tester, ContextMenuButtonType type) =>
      itemsIn(tester).firstWhere((item) => item.type == type).onPressed!();

  group('what a selection is answered with', () {
    testWidgets('a run offers cut, copy, share and select all', (tester) async {
      final editorState = aNoteSaying(['milk', 'bread']);
      editorState.selection = wholeOf(editorState, 0);

      await pumpToolbar(tester, editorState);

      // The framework's own order on Android, share before select all. It is
      // built by `EditableText.getEditableButtonItems`, so this asserts what
      // the app asked for rather than what it arranged.
      check(entriesIn(tester)).deepEquals([
        ContextMenuButtonType.cut,
        ContextMenuButtonType.copy,
        ContextMenuButtonType.share,
        ContextMenuButtonType.selectAll,
      ]);
    });

    testWidgets('and paste as well once there is something to paste', (
      tester,
    ) async {
      final editorState = aNoteSaying(['milk']);
      editorState.selection = wholeOf(editorState, 0);

      await pumpToolbar(tester, editorState, status: ClipboardStatus.pasteable);

      check(entriesIn(tester)).contains(ContextMenuButtonType.paste);
    });

    testWidgets('a settled caret offers paste and select all, and no more', (
      tester,
    ) async {
      // What a `TextField` offers on a caret, and on a phone the only way to
      // paste into a note at all. Cut on a collapsed selection would take the
      // whole line, which is what `handleCut`'s collapsed branch does.
      final editorState = aNoteSaying(['milk', 'bread']);
      editorState.selection = Selection.collapsed(
        Position(path: [0], offset: 2),
      );

      await pumpToolbar(tester, editorState, status: ClipboardStatus.pasteable);

      check(entriesIn(tester)).deepEquals([
        ContextMenuButtonType.paste,
        ContextMenuButtonType.selectAll,
      ]);
    });

    testWidgets('a caret over an empty clipboard offers only select all', (
      tester,
    ) async {
      // Nothing to paste, and a caret is nothing to cut, copy or share --
      // which leaves the entry a `TextField` leaves in the same state.
      final editorState = aNoteSaying(['milk']);
      editorState.selection = Selection.collapsed(
        Position(path: [0], offset: 4),
      );

      await pumpToolbar(tester, editorState);

      check(entriesIn(tester)).deepEquals([ContextMenuButtonType.selectAll]);
    });

    testWidgets('a selection already covering the note offers no select all', (
      tester,
    ) async {
      final editorState = aNoteSaying(['milk', 'bread']);
      editorState.selection = Selection(
        start: Position(path: [0], offset: 0),
        end: Position(path: [1], offset: 5),
      );

      await pumpToolbar(tester, editorState);

      check(entriesIn(tester)).not((it) {
        it.contains(ContextMenuButtonType.selectAll);
      });
    });

    testWidgets('an empty note offers no select all either', (tester) async {
      final editorState = aNoteSaying(['']);
      editorState.selection = Selection.collapsed(
        Position(path: [0], offset: 0),
      );

      await pumpToolbar(tester, editorState, status: ClipboardStatus.pasteable);

      check(entriesIn(tester)).deepEquals([ContextMenuButtonType.paste]);
    });

    testWidgets('a run of spaces is not offered to another app', (
      tester,
    ) async {
      // Share's own rule on a field: the selected run has to say something.
      final editorState = aNoteSaying(['   ']);
      editorState.selection = wholeOf(editorState, 0);

      await pumpToolbar(tester, editorState);

      check(entriesIn(tester)).not((it) {
        it.contains(ContextMenuButtonType.share);
      });
    });
  });

  group('what a note that refuses edits is answered with', () {
    testWidgets('copy, share and select all, and neither cut nor paste', (
      tester,
    ) async {
      // The set a `readOnly: true` field carries. On Android this is the only
      // way a trashed note's text gets out: `B016` drops the keyboard service
      // there, and Ctrl+C with it.
      final editorState = aNoteSaying(['milk', 'bread']);
      editorState.selection = wholeOf(editorState, 0);

      await pumpToolbar(
        tester,
        editorState,
        readOnly: true,
        status: ClipboardStatus.pasteable,
      );

      check(entriesIn(tester)).deepEquals([
        ContextMenuButtonType.copy,
        ContextMenuButtonType.share,
        ContextMenuButtonType.selectAll,
      ]);
    });

    testWidgets('and a caret in one offers only select all', (tester) async {
      final editorState = aNoteSaying(['milk', 'bread']);
      editorState.selection = Selection.collapsed(
        Position(path: [0], offset: 2),
      );

      await pumpToolbar(
        tester,
        editorState,
        readOnly: true,
        status: ClipboardStatus.pasteable,
      );

      check(entriesIn(tester)).deepEquals([ContextMenuButtonType.selectAll]);
    });
  });

  group('what an entry actually does', () {
    testWidgets('copy puts the selected text on the clipboard', (tester) async {
      final editorState = aNoteSaying(['milk', 'bread']);
      editorState.selection = wholeOf(editorState, 1);
      String? copied;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.setData') {
            copied = (call.arguments as Map)['text'] as String?;
          }
          return null;
        },
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        ),
      );

      await pumpToolbar(tester, editorState);
      press(tester, ContextMenuButtonType.copy);
      await tester.pumpAndSettle();

      check(copied).equals('bread');
      check(dismissed).equals(1);
    });

    testWidgets('cut takes the run out of the note', (tester) async {
      final editorState = aNoteSaying(['milk', 'bread']);
      editorState.selection = wholeOf(editorState, 1);
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async => null,
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        ),
      );

      await pumpToolbar(tester, editorState);
      press(tester, ContextMenuButtonType.cut);
      await tester.pumpAndSettle();

      check(editorState.getNodeAtPath([1])!.delta!.toPlainText()).isEmpty();
    });

    testWidgets('paste makes a paragraph per line and no other block', (
      tester,
    ) async {
      // `pasteCommand`'s plain-text path, which is the one Ctrl+V already
      // runs. The package's `handlePaste` would run `markdownToDocument` and
      // make the quote `F062` removed.
      final editorState = aNoteSaying(['']);
      editorState.selection = Selection.collapsed(
        Position(path: [0], offset: 0),
      );
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async => switch (call.method) {
          'Clipboard.getData' => {'text': '> quoted\n- listed'},
          'Clipboard.hasStrings' => {'value': true},
          _ => null,
        },
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        ),
      );

      await pumpToolbar(tester, editorState, status: ClipboardStatus.pasteable);
      press(tester, ContextMenuButtonType.paste);
      await tester.pumpAndSettle();

      final types = editorState.document.root.children
          .map((node) => node.type)
          .toSet();
      check(types).deepEquals({ParagraphBlockKeys.type});
      check(
        editorState.document.root.children
            .map((node) => node.delta!.toPlainText())
            .toList(),
      ).deepEquals(['> quoted', '- listed']);
    });

    testWidgets('select all takes the whole note', (tester) async {
      final editorState = aNoteSaying(['milk', 'bread']);
      editorState.selection = Selection.collapsed(
        Position(path: [0], offset: 2),
      );

      await pumpToolbar(tester, editorState);
      press(tester, ContextMenuButtonType.selectAll);
      await tester.pumpAndSettle();

      check(editorState.selection).equals(
        Selection(
          start: Position(path: [0], offset: 0),
          end: Position(path: [1], offset: 5),
        ),
      );
    });

    testWidgets('share hands the run to the platform and nothing else', (
      tester,
    ) async {
      // `SystemChannels.platform`'s `Share.invoke`, which is the call
      // `EditableTextState.shareSelection` makes -- so it costs no
      // dependency, and it is the first route note text leaves this app by
      // other than the clipboard.
      final editorState = aNoteSaying(['milk', 'bread']);
      editorState.selection = wholeOf(editorState, 1);
      final shared = <Object?>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Share.invoke') shared.add(call.arguments);
          return null;
        },
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        ),
      );

      await pumpToolbar(tester, editorState);
      press(tester, ContextMenuButtonType.share);
      await tester.pumpAndSettle();

      check(shared).deepEquals(['bread']);
    });
  });

  group('the clipboard the popup asks about', () {
    /// The popup as both hosts actually build it, answering the clipboard
    /// itself. [answer] is completed by the test, so the frames before the
    /// clipboard has replied are frames a test can be in.
    Future<void> pumpMenu(
      WidgetTester tester,
      EditorState editorState, {
      required Future<bool> answer,
    }) async {
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async => call.method == 'Clipboard.hasStrings'
            ? {'value': await answer}
            : null,
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        ),
      );
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          home: NoteSelectionMenu(
            editorState: editorState,
            anchors: const TextSelectionToolbarAnchors(
              primaryAnchor: Offset(100, 100),
            ),
            readOnly: false,
            onDismiss: () {},
          ),
        ),
      );
    }

    testWidgets('holds the whole popup back until it has answered', (
      tester,
    ) async {
      // Paste is the entry that arrives late, and a row that appears without
      // it and then grows moves every button beside it. Nothing, then the
      // finished row.
      final editorState = aNoteSaying(['milk']);
      editorState.selection = wholeOf(editorState, 0);
      final answer = Completer<bool>();

      await pumpMenu(tester, editorState, answer: answer.future);
      await tester.pump();

      check(find.byType(AdaptiveTextSelectionToolbar).evaluate()).isEmpty();

      answer.complete(true);
      await tester.pumpAndSettle();

      check(entriesIn(tester)).contains(ContextMenuButtonType.paste);
    });

    testWidgets('and an empty clipboard leaves paste off the row', (
      tester,
    ) async {
      final editorState = aNoteSaying(['milk']);
      editorState.selection = wholeOf(editorState, 0);

      await pumpMenu(tester, editorState, answer: Future.value(false));
      await tester.pumpAndSettle();

      check(entriesIn(tester)).not((it) {
        it.contains(ContextMenuButtonType.paste);
      });
      check(entriesIn(tester)).contains(ContextMenuButtonType.copy);
    });
  });
}
