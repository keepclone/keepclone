import 'package:checks/checks.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/core/core_bindings.dart' hide Card;
import 'package:keepclone/notes/editor/note_editor_screen.dart';

import '../../support/fake_core_client.dart';
import '../../support/withholding_core.dart';
import 'note_fixture.dart';

const _noteId = 'note-1';
const _tooLong = 'Title is too long';

/// Keep stops a title at 999 characters: a longer paste is cut to fit,
/// a character typed past it is not added, and a toast says the title
/// is too long (RFC018). The core holds the rule; the field asks it
/// before it draws, so no frame shows text the note will not hold.
///
/// The fake knows no limit and no fold: what the core writes for an
/// insert is data each test sets ([FakeCoreClient.titleInsertions]).
/// Every title here is one unit per scalar.
void main() {
  testWidgets('a paste past the limit is drawn cut on its first frame, '
      'sent cut, and the toast says so', (tester) async {
    final title = 'a' * 990;
    final core = _Core(title);
    core.client.titleInsertions[(990, '0123456789abc')] = const TitleInsertion(
      text: '012345678',
      cut: true,
    );
    final gate = await _pump(tester, core);
    gate.withholds = WithholdingCore.everything;

    _report(tester, '${title}0123456789abc', caret: 1003);
    await tester.pump();
    final drawnAtOnce = _drawn(tester);
    gate.release();
    await tester.pumpAndSettle();

    check(drawnAtOnce).equals('${title}012345678');
    check(_caret(tester)).equals(999);
    check(core.inserts).deepEquals(['012345678']);
    check(core.title).equals('${title}012345678');
    expect(find.text(_tooLong), findsOneWidget);
  });

  testWidgets('a character typed into a full title is not drawn, not '
      'sent, and the toast says so', (tester) async {
    final title = 'a' * 999;
    final core = _Core(title);
    core.client.titleInsertions[(999, 'x')] = const TitleInsertion(
      text: '',
      cut: true,
    );
    await _pump(tester, core);

    _report(tester, '${title}x', caret: 1000);
    await tester.pump();

    check(_drawn(tester)).equals(title);
    check(core.client.titleInsertionsAsked).deepEquals([(999, 'x')]);
    check(core.inserts).isEmpty();
    await tester.pumpAndSettle();
    expect(find.text(_tooLong), findsOneWidget);
  });

  testWidgets('a character typed into a full title while a word is '
      'composing keeps a composing region inside the text drawn', (
    tester,
  ) async {
    final title = 'a' * 999;
    final core = _Core(title);
    core.client.titleInsertions[(999, 'x')] = const TitleInsertion(
      text: '',
      cut: true,
    );
    await _pump(tester, core);

    _report(
      tester,
      '${title}x',
      caret: 1000,
      composing: const TextRange(start: 996, end: 1000),
    );
    await tester.pumpAndSettle();

    final value = _controller(tester).value;
    check(value.text).equals(title);
    check(value.composing).equals(const TextRange(start: 996, end: 999));
    check(value.selection).equals(const TextSelection.collapsed(offset: 999));
    check(core.inserts).isEmpty();
    expect(find.text(_tooLong), findsOneWidget);
  });

  testWidgets('a word selected in a full title and pasted over with a '
      'longer one is asked about without the word, and cut to fit', (
    tester,
  ) async {
    final title = '${'a' * 994}hello';
    final core = _Core(title);
    core.client.titleInsertions[(994, 'goodbye')] = const TitleInsertion(
      text: 'goodb',
      cut: true,
    );
    await _pump(tester, core);

    _report(tester, '${'a' * 994}goodbye', caret: 1001);
    await tester.pump();
    final drawnAtOnce = _drawn(tester);
    await tester.pumpAndSettle();

    check(core.client.titleInsertionsAsked).deepEquals([(994, 'goodbye')]);
    check(drawnAtOnce).equals('${'a' * 994}goodb');
    check(_caret(tester)).equals(999);
    check(core.title).equals('${'a' * 994}goodb');
    expect(find.text(_tooLong), findsOneWidget);
  });

  testWidgets('a delete in a full title and then a character typed takes '
      'the character, with no toast', (tester) async {
    final title = 'a' * 999;
    final core = _Core(title);
    await _pump(tester, core);

    _report(tester, 'a' * 998, caret: 998);
    await tester.pumpAndSettle();
    _report(tester, '${'a' * 998}y', caret: 999);
    await tester.pumpAndSettle();

    check(core.title).equals('${'a' * 998}y');
    check(_drawn(tester)).equals('${'a' * 998}y');
    check(core.client.titleInsertionsAsked).deepEquals([(998, 'y')]);
    expect(find.text(_tooLong), findsNothing);
  });

  testWidgets('a pasted line break is drawn folded on its first frame and '
      'no read is asked for it', (tester) async {
    final core = _Core('');
    core.client.titleInsertions[(0, 'one\ntwo')] = const TitleInsertion(
      text: 'one two',
      cut: false,
    );
    await _pump(tester, core);
    final readsBefore = core.reads;

    _report(tester, 'one\ntwo', caret: 7);
    await tester.pump();
    final drawnAtOnce = _drawn(tester);
    await tester.pumpAndSettle();

    check(drawnAtOnce).equals('one two');
    check(core.inserts).deepEquals(['one two']);
    check(core.reads).equals(readsBefore);
    expect(find.text(_tooLong), findsNothing);
  });

  testWidgets('a paste that fits is drawn as pasted, with no toast', (
    tester,
  ) async {
    final core = _Core('Shop');
    await _pump(tester, core);

    _report(tester, 'Shopping list', caret: 13);
    await tester.pumpAndSettle();

    check(core.client.titleInsertionsAsked).deepEquals([(4, 'ping list')]);
    check(core.title).equals('Shopping list');
    expect(find.text(_tooLong), findsNothing);
  });

  testWidgets('a screen reader hears the toast: it is in a live region', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    final title = 'a' * 999;
    final core = _Core(title);
    core.client.titleInsertions[(999, 'x')] = const TitleInsertion(
      text: '',
      cut: true,
    );
    await _pump(tester, core);

    _report(tester, '${title}x', caret: 1000);
    await tester.pumpAndSettle();

    check(_inLiveRegion(tester.getSemantics(find.text(_tooLong)))).isTrue();
    semantics.dispose();
  });
}

/// Pumps the editor over [core] behind a gate that holds nothing yet,
/// with the title field focused and the caret at the title's end.
Future<WithholdingCore<FakeCoreClient>> _pump(
  WidgetTester tester,
  _Core core,
) async {
  final gate = WithholdingCore(core.client);
  await tester.pumpWidget(
    MaterialApp(
      home: NoteEditorScreen(core: gate, noteId: _noteId),
    ),
  );
  await tester.pumpAndSettle();
  // A title of 999 characters runs past the screen's bottom, where a
  // tap at its centre would land on nothing.
  await tester.showKeyboard(find.byType(EditableText).first);
  await tester.pumpAndSettle();
  addTearDown(core.client.close);
  return gate;
}

/// The keyboard reporting [text] for the title, as a paste, a keystroke
/// or a delete does.
void _report(
  WidgetTester tester,
  String text, {
  required int caret,
  TextRange composing = TextRange.empty,
}) => tester.testTextInput.updateEditingValue(
  TextEditingValue(
    text: text,
    selection: TextSelection.collapsed(offset: caret),
    composing: composing,
  ),
);

TextEditingController _controller(WidgetTester tester) =>
    tester.widgetList<TextField>(find.byType(TextField)).first.controller!;

/// The title's text as the last frame drew it.
String _drawn(WidgetTester tester) => tester
    .state<EditableTextState>(find.byType(EditableText).first)
    .renderEditable
    .text!
    .toPlainText();

int _caret(WidgetTester tester) => _controller(tester).selection.baseOffset;

bool _inLiveRegion(SemanticsNode node) {
  for (SemanticsNode? at = node; at != null; at = at.parent) {
    if (at.getSemanticsData().flagsCollection.isLiveRegion) {
      return true;
    }
  }
  return false;
}

/// The core as these tests need it: one note's title, the title
/// inserts it was sent, and how often the note was read.
final class _Core {
  _Core(this.title) {
    client = FakeCoreClient(answering: _answer);
  }

  late final FakeCoreClient client;

  String title;
  var reads = 0;
  final inserts = <String>[];

  Reply _answer(Command command) => switch (command) {
    Command_Note() => _read(),
    Command_Edit(:final operation) => _edit(operation),
    _ => FakeCoreClient.plainly(command),
  };

  Reply _read() {
    reads += 1;
    return Reply.noteRead(note: noteSaying('', title: title));
  }

  Reply _edit(Operation operation) {
    switch (operation) {
      case Operation_TitleInsert(:final at, :final text):
        inserts.add(text);
        title = title.replaceRange(at, at, text);
      case Operation_TitleDelete(:final at, :final end):
        title = title.replaceRange(at, end, '');
      default:
    }
    return const Reply.edited(
      changed: true,
      automatic: false,
      canUndo: true,
      canRedo: false,
    );
  }
}
