import 'package:checks/checks.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/core/core_bindings.dart' hide Card;
import 'package:keepclone/notes/editor/note_editor_screen.dart';
import 'package:keepclone/notes/editor/open_note_editor.dart';
import 'package:logging/logging.dart';

import '../../support/core_harness.dart';
import '../../support/fake_core_client.dart';
import '../../support/withholding_core.dart';
import 'note_fixture.dart';

const _noteId = 'note-1';

void main() {
  group('the strip asks the core which marks are on', () {
    test('nothing is asked while the strip is closed, and opening it asks '
        'once', () async {
      final core = _Core(body: 'oat milk');
      final editor = await _opened(core);
      _movesTheCaret(editor, 2);
      _types(editor, 'oat milks');
      await _settle();
      final whileClosed = core.asks.length;

      editor.markupShown(shown: true);
      await _settle();

      check(whileClosed).equals(0);
      check(core.asks).length.equals(1);
      await _leave(editor);
    });

    test('the ask carries the selection whole, in scalars, start first, '
        'and the view the field shows', () async {
      final core = _Core(body: 'a😀b milk', view: 3);
      final editor = await _opened(core);
      editor.markupShown(shown: true);

      editor.body.selection = const TextSelection(
        baseOffset: 4,
        extentOffset: 1,
      );
      await _settle();

      check<Command>(
        core.asks.last,
      ).equals(const Command.marksOn(noteId: _noteId, at: 1, end: 3, view: 3));
      await _leave(editor);
    });

    test('every caret move and every keystroke asks again', () async {
      final core = _Core(body: 'oat milk');
      final editor = await _opened(core);
      editor.markupShown(shown: true);
      await _settle();

      _movesTheCaret(editor, 2);
      await _settle();
      _types(editor, 'oxat milk', caret: 2);
      await _settle();

      check(core.asks.map((ask) => ask.at)).deepEquals([8, 2, 2]);
      await _leave(editor);
    });

    test('closing the strip stops the asks and draws every mark off', () async {
      final core = _Core(body: 'oat milk')..answers = _bold;
      final editor = await _opened(core);
      editor.markupShown(shown: true);
      await _settle();
      check(editor.markIsOn(Mark.bold)).isTrue();

      editor.markupShown(shown: false);
      _movesTheCaret(editor, 2);
      await _settle();

      check(core.asks).length.equals(1);
      check(editor.markIsOn(Mark.bold)).isFalse();
      await _leave(editor);
    });
  });

  group('the newest answer is the one drawn', () {
    test(
      "an older ask's answer landing after a newer one's is not drawn",
      () async {
        final core = _Core(body: 'oat milk');
        final editor = await _opened(core);
        core.withholds((command) => command is Command_MarksOn);
        core.answers = _bold;
        editor.markupShown(shown: true);
        core.answers = _none;
        _movesTheCaret(editor, 2);
        await _settle();

        core.client.letThrough(
          (command) => command is Command_MarksOn && command.at == 2,
        );
        await _settle();
        core.client.letThrough();
        await _settle();

        check(editor.markIsOn(Mark.bold)).isFalse();
        await _leave(editor);
      },
    );

    test(
      'a keystroke goes to the core while every ask is unanswered',
      () async {
        final core = _Core(body: 'oat milk');
        final editor = await _opened(core);
        core.withholds((command) => command is Command_MarksOn);
        editor.markupShown(shown: true);

        _types(editor, 'oat milks');
        _types(editor, 'oat milkst');
        await _settle();

        check(core.client.holding).equals(3);
        check(core.typed).deepEquals(['s', 't']);
        core.releaseWhatIsHeld();
        await _leave(editor);
      },
    );

    test('a press with nothing selected is followed by an ask whose answer '
        'is drawn', () async {
      final core = _Core(body: 'oat');
      final editor = await _opened(core);
      editor.markupShown(shown: true);
      await _settle();
      check(editor.markIsOn(Mark.bold)).isFalse();

      await editor.toggleMark(Mark.bold);
      await _settle();

      check(
        _kinds(core).skipWhile((kind) => kind != 'Edit').toList(),
      ).deepEquals(['Edit', 'Note', 'MarksOn']);
      check(core.asks.last.at).equals(3);
      check(editor.markIsOn(Mark.bold)).isTrue();
      await _leave(editor);
    });

    test('another device\'s edit landing asks again', () async {
      final core = _Core(body: 'oat milk');
      final editor = await _opened(core);
      editor.markupShown(shown: true);
      await _settle();
      core.answers = _bold;

      core.raiseRemoteChange();
      await _settle();

      check(core.asks).length.equals(2);
      check(editor.markIsOn(Mark.bold)).isTrue();
      await _leave(editor);
    });

    test('an undo and a redo each ask again', () async {
      final core = _Core(body: 'oat milk');
      final editor = await _opened(core);
      editor.markupShown(shown: true);
      await _settle();
      core.answers = _bold;

      await editor.undo();
      await _settle();
      final afterUndo = editor.markIsOn(Mark.bold);
      core.answers = _none;
      await editor.redo();
      await _settle();

      check(core.asks).length.equals(3);
      check(afterUndo).isTrue();
      check(editor.markIsOn(Mark.bold)).isFalse();
      await _leave(editor);
    });
  });

  group('an ask the core does not answer draws every mark off', () {
    test('a refused ask draws them off, keeps the note editable and asks '
        'for no read', () async {
      final core = _Core(body: 'oat milk')..answers = _all;
      final editor = await _opened(core);
      editor.markupShown(shown: true);
      await _settle();
      check(editor.markIsOn(Mark.italic)).isTrue();
      final before = core.client.inner.commands.length;

      core.refusesMarks = const Failure.offsetOutOfRange(
        at: 9,
        end: 9,
        length: 8,
      );
      _movesTheCaret(editor, 2);
      await _settle();

      check(Mark.values.where(editor.markIsOn)).isEmpty();
      check(editor.acceptsEdits).isTrue();
      check(core.readsSince(before)).equals(0);
      await _leave(editor);
    });

    test('an answer of the wrong kind draws them off and keeps the note '
        'editable', () async {
      final core = _Core(body: 'oat milk')..answers = _all;
      final editor = await _opened(core);
      editor.markupShown(shown: true);
      await _settle();

      core.answers = const Reply.done();
      _movesTheCaret(editor, 2);
      await _settle();

      check(Mark.values.where(editor.markIsOn)).isEmpty();
      check(editor.acceptsEdits).isTrue();
      await _leave(editor);
    });

    test('two failed asks are logged once, by the failure\'s case', () async {
      final warnings = _logged(Level.WARNING);
      final core = _Core(body: 'oat milk')
        ..refusesMarks = const Failure.internal(message: 'a secret');
      final editor = await _opened(core);
      editor.markupShown(shown: true);
      await _settle();

      _movesTheCaret(editor, 2);
      await _settle();

      check(core.asks).length.equals(2);
      check(warnings).length.equals(1);
      check(warnings.single.message)
        ..contains('Internal')
        ..not((it) => it.contains('a secret'));
      await _leave(editor);
    });

    test('a core that stopped locks the editor, as every ask does', () async {
      final core = _Core(body: 'oat milk');
      final editor = await _opened(core);
      core.stops = true;

      editor.markupShown(shown: true);
      await _settle();

      check(editor.unreadable).isTrue();
      check(editor.acceptsEdits).isFalse();
      editor.dispose();
    });
  });

  group('the strip draws what the core answered', () {
    testWidgets('a caret in a bold run fills Bold and leaves the others', (
      tester,
    ) async {
      final core = _Core(body: 'oat milk')..answers = _bold;
      await _pumpWithTheStrip(tester, core);

      check(_button(tester, 'Bold').isSelected).equals(true);
      check(_fill(tester, 'Bold')).equals(_scheme(tester).secondaryContainer);
      check(_button(tester, 'Italic').isSelected).equals(false);
      check(_fill(tester, 'Italic')).isNull();
      check(_button(tester, 'Underline').isSelected).equals(false);
    });

    testWidgets('a caret outside it fills none', (tester) async {
      final core = _Core(body: 'oat milk')..answers = _bold;
      await _pumpWithTheStrip(tester, core);

      core.answers = _none;
      _bodyField(tester).controller!.selection = const TextSelection.collapsed(
        offset: 2,
      );
      await tester.pumpAndSettle();

      for (final name in ['Bold', 'Italic', 'Underline']) {
        check(_button(tester, name).isSelected).equals(false);
      }
    });

    testWidgets('Clear formatting is never drawn on', (tester) async {
      final core = _Core(body: 'oat milk')..answers = _all;
      await _pumpWithTheStrip(tester, core);

      check(_button(tester, 'Underline').isSelected).equals(true);
      check(_button(tester, 'Clear formatting').isSelected).equals(false);
      check(_fill(tester, 'Clear formatting')).isNull();
    });
  });
}

const _none = Reply.marksOn(bold: false, italic: false, underline: false);
const _bold = Reply.marksOn(bold: true, italic: false, underline: false);
const _all = Reply.marksOn(bold: true, italic: true, underline: true);

const _stopped = CoreUnavailable(
  kind: CoreUnavailableKind.stopped,
  message: 'the thread that owned the session is gone',
);

Future<OpenNoteEditor> _opened(_Core core) async {
  final editor = OpenNoteEditor(core: core.client, noteId: _noteId);
  await editor.open();
  await _settle();
  return editor;
}

Future<void> _leave(OpenNoteEditor editor) async {
  await editor.leave();
  await _settle();
  editor.dispose();
}

/// The caret put at [offset] with nothing typed, as a tap does.
void _movesTheCaret(OpenNoteEditor editor, int offset) {
  editor.body.selection = TextSelection.collapsed(offset: offset);
}

void _types(OpenNoteEditor editor, String text, {int? caret}) {
  editor.body.value = TextEditingValue(
    text: text,
    selection: TextSelection.collapsed(offset: caret ?? text.length),
  );
}

List<String> _kinds(_Core core) => [
  for (final command in core.client.inner.commands)
    switch (command) {
      Command_Edit() => 'Edit',
      Command_Note() => 'Note',
      Command_MarksOn() => 'MarksOn',
      Command_HoldCaret() => 'HoldCaret',
      _ => command.runtimeType.toString(),
    },
];

List<LogRecord> _logged(Level level) {
  final records = <LogRecord>[];
  final listening = Logger.root.onRecord.listen((record) {
    if (record.loggerName == 'OpenNoteEditor' && record.level == level) {
      records.add(record);
    }
  });
  addTearDown(listening.cancel);
  return records;
}

/// Lets every microtask and zero-delay timer the editor started run.
Future<void> _settle() async {
  for (var turn = 0; turn < 12; turn++) {
    await Future<void>.delayed(Duration.zero);
  }
}

/// The screen with the caret at the body's end and the strip open.
Future<void> _pumpWithTheStrip(WidgetTester tester, _Core core) async {
  await CoreHarness(core: core.client.inner).pump(
    tester,
    (client) =>
        NoteEditorScreen(core: client, noteId: _noteId, justCreated: true),
  );
  await tester.tap(find.byType(TextField).last);
  await tester.pump();
  await tester.tap(find.bySemanticsLabel('Formatting'));
  await tester.pumpAndSettle();
}

TextField _bodyField(WidgetTester tester) =>
    tester.widgetList<TextField>(find.byType(TextField)).last;

IconButton _button(WidgetTester tester, String name) =>
    tester.widget<IconButton>(
      find.ancestor(
        of: find.bySemanticsLabel(name),
        matching: find.byType(IconButton),
      ),
    );

/// The fill a strip control is painted with, or null for none.
Color? _fill(WidgetTester tester, String name) =>
    _button(tester, name).style?.backgroundColor?.resolve({});

ColorScheme _scheme(WidgetTester tester) =>
    Theme.of(tester.element(find.byType(NoteEditorScreen))).colorScheme;

/// The core a test writes, over the one shared fake: a note that reads
/// as [body], and [answers] to every ask of the marks.
final class _Core {
  _Core({required this.body, this.view = 0}) {
    client = WithholdingCore(FakeCoreClient(answering: _answer));
  }

  late final WithholdingCore<FakeCoreClient> client;

  final String body;
  final int view;

  /// What every `MarksOn` is answered with, a refusal aside; a press
  /// under the caret turns bold on, as the core's pending toggle does.
  Reply answers = _none;

  /// What every `MarksOn` is refused with, from when it is set.
  Failure? refusesMarks;

  /// Whether every command meets a core whose actor has stopped.
  var stops = false;

  var _held = false;

  /// Every `MarksOn` sent, in order.
  List<Command_MarksOn> get asks =>
      client.inner.commands.whereType<Command_MarksOn>().toList();

  int readsSince(int before) =>
      client.inner.commands.skip(before).whereType<Command_Note>().length;

  /// The text every insert sent carried, in order.
  List<String> get typed => [
    for (final edit in client.inner.commands.whereType<Command_Edit>())
      if (edit.operation case Operation_InsertText(:final text)) text,
  ];

  void withholds(bool Function(Command command) which) =>
      client.withholds = which;

  void releaseWhatIsHeld() => client.release();

  void raiseRemoteChange() => client.inner.raise(
    const CoreEvent.noteChanged(noteId: _noteId, origin: Origin.remote()),
  );

  Reply _answer(Command command) {
    if (stops) {
      throw _stopped;
    }
    return switch (command) {
      Command_OpenNote() => _holding(true),
      Command_CloseNote() => _holding(false),
      Command_Note() when !_held => const Reply.refused(
        failure: Failure.noteNotOpen(noteId: _noteId),
      ),
      Command_Note() => Reply.noteRead(note: noteSaying(body, view: view)),
      Command_Edit(:final operation) => _edited(operation),
      Command_Undo() || Command_Redo() => _edited(const Operation.caretMoved()),
      Command_HoldCaret() => const Reply.caretHeld(anchorId: 1),
      // The field keeps the caret it draws, as for a spent token.
      Command_ResolveCaret() => const Reply.refused(
        failure: Failure.noSuchAnchor(anchorId: 1),
      ),
      Command_MarksOn() => switch (refusesMarks) {
        final refusal? => Reply.refused(failure: refusal),
        null => answers,
      },
      _ => const Reply.done(),
    };
  }

  Reply _holding(bool held) {
    _held = held;
    return const Reply.done();
  }

  Reply _edited(Operation operation) {
    if (operation case Operation_ToggleMark(
      :final at,
      :final end,
    ) when at == end) {
      answers = _bold;
    }
    return const Reply.edited(
      changed: true,
      automatic: false,
      canUndo: true,
      canRedo: false,
    );
  }
}
