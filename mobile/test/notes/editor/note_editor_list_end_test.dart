import 'package:checks/checks.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/core/core_bindings.dart' hide Card;
import 'package:keepclone/notes/editor/note_editor_screen.dart';

import '../../support/fake_core_client.dart';
import '../../support/withholding_core.dart';
import 'note_fixture.dart';

const _noteId = 'note-1';

/// A return on a list item holding only its marker ends the list: the
/// core removes the marker and inserts no line. The field draws that in
/// the frame the keyboard's line would have been drawn in, and the
/// typing after it lands where the person sees the caret.
///
/// The fake knows no marker: what a return removes, and what the core
/// writes for it, are data each test sets ([_Core]).
void main() {
  testWidgets('no frame after the return shows the added line, and once '
      'the answers are in the field holds the note', (tester) async {
    final core = _Core('• milk\n• ')..endsTheList(line: '• ', at: 9);
    final gate = await _pump(tester, core);
    final readsBefore = core.reads;
    gate.withholds = WithholdingCore.everything;

    await _return(tester);
    await tester.pump();
    final drawnAtOnce = _drawn(tester);
    gate.withholds = (command) => command is Command_Note;
    gate.letThrough((command) => command is! Command_Note);
    await tester.pump();
    final drawnWithTheReadHeld = _drawn(tester);
    gate.release();
    await tester.pumpAndSettle();

    check(drawnAtOnce).equals('• milk\n');
    check(drawnWithTheReadHeld).equals('• milk\n');
    check(_drawn(tester)).equals(core.body);
    check(core.body).equals('• milk\n');
    check(_caret(tester)).equals(7);
    check(
      because: 'only a read hands over the view',
      core.reads,
    ).isGreaterThan(readsBefore);
  });

  testWidgets('a letter typed once the answers are in lands on the emptied '
      'line', (tester) async {
    final core = _Core('• milk\n• ')..endsTheList(line: '• ', at: 9);
    await _pump(tester, core);
    await _return(tester);
    await tester.pumpAndSettle();

    await _type(tester, 'x');
    await tester.pumpAndSettle();

    check(core.body).equals('• milk\nx');
    check(_drawn(tester)).equals('• milk\nx');
    check(core.refusals).isEmpty();
  });

  testWidgets('with a line below the item, a letter typed once the answers '
      'are in lands on the emptied line, not on the line below', (
    tester,
  ) async {
    final core = _Core('• \nmilk')..endsTheList(line: '• ', at: 2);
    await _pump(tester, core, caret: 2);
    await _return(tester);
    await tester.pumpAndSettle();

    await _type(tester, 'x');
    await tester.pumpAndSettle();

    check(core.body).equals('x\nmilk');
    check(_drawn(tester)).equals('x\nmilk');
  });

  testWidgets('a letter typed right after the return, before any answer, '
      'lands on the emptied line and nothing is left unplaced', (tester) async {
    final core = _Core('• milk\n• ')..endsTheList(line: '• ', at: 9);
    final gate = await _pump(tester, core);
    gate.withholds = WithholdingCore.everything;

    await _return(tester);
    await tester.pump();
    await _type(tester, 'x');
    await tester.pump();
    gate.release();
    await tester.pumpAndSettle();

    check(core.body).equals('• milk\nx');
    check(_drawn(tester)).equals('• milk\nx');
    check(core.refusals).isEmpty();
    expect(find.byType(SnackBar), findsNothing);
  });

  testWidgets('a return on an item with text after its marker draws the '
      'new line at once', (tester) async {
    final core = _Core('• milk');
    final gate = await _pump(tester, core);
    gate.withholds = WithholdingCore.everything;

    await _return(tester);
    await tester.pump();
    final drawnAtOnce = _drawn(tester);
    gate.release();
    await tester.pumpAndSettle();

    check(core.client.returnsAsked).deepEquals(['• milk']);
    check(drawnAtOnce).equals('• milk\n');
    check(_caret(tester)).equals(7);
  });
}

/// Pumps the editor over [core] behind a gate that holds nothing yet,
/// and puts the caret at [caret], the body's end by default.
Future<WithholdingCore<FakeCoreClient>> _pump(
  WidgetTester tester,
  _Core core, {
  int? caret,
}) async {
  final gate = WithholdingCore(core.client);
  await tester.pumpWidget(
    MaterialApp(
      home: NoteEditorScreen(core: gate, noteId: _noteId),
    ),
  );
  await tester.pumpAndSettle();
  await tester.tap(find.byType(TextField).last);
  await tester.pump();
  tester.testTextInput.updateEditingValue(
    TextEditingValue(
      text: core.body,
      selection: TextSelection.collapsed(offset: caret ?? core.body.length),
    ),
  );
  await tester.pumpAndSettle();
  addTearDown(core.client.close);
  return gate;
}

/// The keyboard's return at the caret: the value it reports.
Future<void> _return(WidgetTester tester) => _type(tester, '\n');

/// [typed] put in at the caret the field shows, as a keyboard reports it.
Future<void> _type(WidgetTester tester, String typed) async {
  final value = _controller(tester).value;
  final at = value.selection.baseOffset;
  tester.testTextInput.updateEditingValue(
    TextEditingValue(
      text: value.text.replaceRange(at, at, typed),
      selection: TextSelection.collapsed(offset: at + typed.length),
    ),
  );
}

TextEditingController _controller(WidgetTester tester) =>
    tester.widgetList<TextField>(find.byType(TextField)).last.controller!;

/// The body's text as the last frame drew it.
String _drawn(WidgetTester tester) => tester
    .state<EditableTextState>(find.byType(EditableText).last)
    .renderEditable
    .text!
    .toPlainText();

int _caret(WidgetTester tester) => _controller(tester).selection.baseOffset;

/// The core as these tests need it: one note's body, the view it is
/// at, and the changes it wrote that the shell did not make.
///
/// An offset named against an older view is read through those changes
/// as the core reads it (`core/doc/architecture/application-api.md`,
/// "An offset is counted in the view the operation names"), and one
/// past the body's end is refused `offsetOutOfRange`. Every body here
/// is one unit per scalar, so units and scalars are not told apart.
final class _Core {
  _Core(this.body) {
    client = FakeCoreClient(answering: _answer);
  }

  late final FakeCoreClient client;

  String body;
  var _view = 0;

  /// Each change the core wrote on its own: the view it made, and the
  /// range it deleted.
  final _unseen = <({int view, int start, int end})>[];

  /// What a return at a body position writes instead of a line break:
  /// the range it deletes.
  final _endsTheList = <int, ({int start, int end})>{};

  final _anchors = <int>[];
  var reads = 0;
  final refusals = <Failure>[];

  /// A return at [at] on [line] ends the list, as the core answers it:
  /// the whole line goes and no line is inserted.
  void endsTheList({required String line, required int at}) {
    client.returnRemoves[line] = line.length;
    _endsTheList[at] = (start: at - line.length, end: at);
  }

  Reply _answer(Command command) => switch (command) {
    Command_Note() => _read(),
    Command_Edit(:final operation, :final view) => _edit(operation, view),
    Command_HoldCaret(:final at, :final view) => _hold(at, view),
    Command_ResolveCaret(:final anchorId) => Reply.caretAt(
      at: _anchors[anchorId],
    ),
    _ => FakeCoreClient.plainly(command),
  };

  Reply _read() {
    reads += 1;
    return Reply.noteRead(note: noteSaying(body, view: _view));
  }

  Reply _hold(int at, int view) {
    _anchors.add(_rebased(at, view));
    return Reply.caretHeld(anchorId: _anchors.length - 1);
  }

  Reply _edit(Operation operation, int view) => switch (operation) {
    Operation_InsertText(:final at, :final text) => _insert(
      _rebased(at, view),
      text,
    ),
    Operation_SplitLine(:final at) => _split(_rebased(at, view)),
    _ => const Reply.edited(
      changed: false,
      automatic: false,
      canUndo: true,
      canRedo: false,
    ),
  };

  Reply _insert(int at, String text) {
    if (at > body.length) {
      final refusal = Failure.offsetOutOfRange(
        at: at,
        end: at,
        length: body.length,
      );
      refusals.add(refusal);
      return Reply.refused(failure: refusal);
    }
    body = body.replaceRange(at, at, text);
    return _edited(at + text.length);
  }

  Reply _split(int at) {
    final ends = _endsTheList[at];
    if (ends == null) {
      return _insert(at, '\n');
    }
    body = body.replaceRange(ends.start, ends.end, '');
    _view += 1;
    _unseen.add((view: _view, start: ends.start, end: ends.end));
    return _edited(ends.start);
  }

  Reply _edited(int caret) => Reply.edited(
    changed: true,
    automatic: false,
    caret: caret,
    canUndo: true,
    canRedo: false,
  );

  int _rebased(int at, int view) {
    var rebased = at;
    for (final change in _unseen.where((change) => change.view > view)) {
      if (rebased >= change.end) {
        rebased -= change.end - change.start;
      } else if (rebased > change.start) {
        rebased = change.start;
      }
    }
    return rebased;
  }
}
