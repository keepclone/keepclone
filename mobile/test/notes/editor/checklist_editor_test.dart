import 'dart:async';

import 'package:checks/checks.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/core/core_bindings.dart';
import 'package:keepclone/core/core_client.dart';
import 'package:keepclone/notes/editor/checklist_fields.dart';
import 'package:keepclone/notes/editor/open_note_editor.dart';

import '../../support/fake_core_client.dart';
import 'answered_caret.dart';
import 'note_fixture.dart';

const _noteId = 'note-1';

/// The rows' half of the editor's view state, driven the way a field
/// drives it — a value reported on a row's controller — with no widget
/// and no core library.
void main() {
  group('a row sends the body\'s operations, its line start added', () {
    test('the start is counted in scalars, so an emoji above counts '
        'once', () async {
      final core = _Core(
        checklistOf(
          [lineSaying('🥛 milk'), lineSaying('bread')],
          unchecked: [rowOf(0), rowOf(1)],
        ),
      );
      final editor = await _opened(core);

      _types(editor.rows[1]!, 'breads');
      await _settle();

      check(
        core.edits,
      ).deepEquals([const Operation.insertText(at: 12, text: 's')]);
      await _leave(editor);
    });

    test('a line break a keyboard typed as text moves every row below '
        'down one', () async {
      final core = _Core(_three())..holdsTheRead = true;
      final editor = await _opened(core);

      _types(editor.rows[0]!, 'milk\n');
      // `bread`'s field is on line 2 now: the return typed into `milk`
      // is in the body before the core has answered with its row, so
      // `bread` starts one further on.
      check(editor.rows[1]).isNull();
      _types(editor.rows[2]!, 'breads');
      await _settle();

      check(core.edits).deepEquals([
        const Operation.splitLine(at: 4),
        const Operation.insertText(at: 11, text: 's'),
      ]);
      await _leave(editor);
    });
  });

  group('a refused checklist operation reconciles once', () {
    test('ViewOutOfDate reads the note again and sends nothing else', () async {
      final core = _Core(_three());
      final editor = await _opened(core);
      final reads = core.reads;
      core.refusesTheNextEdit(
        const Failure.viewOutOfDate(noteId: _noteId, view: 0, held: 1),
      );

      await editor.setChecked(1, checked: true);
      await _settle();

      check(core.reads - reads).equals(1);
      check(
        core.edits,
      ).deepEquals([const Operation.setChecked(line: 1, checked: true)]);
      await _leave(editor);
    });

    test('a second refusal is one more read, not a loop', () async {
      final core = _Core(_three());
      final editor = await _opened(core);
      final reads = core.reads;

      for (var tap = 0; tap < 2; tap++) {
        core.refusesTheNextEdit(
          const Failure.viewOutOfDate(noteId: _noteId, view: 0, held: 1),
        );
        await editor.setChecked(1, checked: true);
        await _settle();
      }

      check(core.reads - reads).equals(2);
      check(core.edits).length.equals(2);
      check(editor.pendingReconcile).isNull();
      await _leave(editor);
    });
  });

  group('another device\'s edit lands in the rows', () {
    test('the rows are drawn again and the note stays open', () async {
      final core = _Core(_three());
      final editor = await _opened(core);

      core.note = checklistOf(
        [lineSaying('oat milk'), lineSaying('bread'), lineSaying('eggs')],
        unchecked: [rowOf(0), rowOf(1), rowOf(2)],
      );
      core.raiseRemoteChange();
      await _settle();

      check(editor.rows[0]!.controller.text).equals('oat milk');
      check(core.closes).equals(0);
      await _leave(editor);
    });

    test('a row lands while another row composes, whose region stays '
        'as it was', () async {
      final core = _Core(_three());
      final editor = await _opened(core);
      _types(
        editor.rows[2]!,
        'eggsh',
        composing: const TextRange(start: 4, end: 5),
      );
      await _settle();

      core.note = checklistOf(
        [lineSaying('oat milk'), lineSaying('bread'), lineSaying('eggsh')],
        unchecked: [rowOf(0), rowOf(1), rowOf(2)],
      );
      core.raiseRemoteChange();
      await _settle();

      check(editor.rows[0]!.controller.text).equals('oat milk');
      check(editor.rows[2]!.controller.value.text).equals('eggsh');
      check(
        editor.rows[2]!.controller.value.composing,
      ).equals(const TextRange(start: 4, end: 5));
      check(editor.pendingReconcile).isNull();
      await _leave(editor);
    });

    test('a line added above a composing row leaves it its field and its '
        'region, and no other field takes the region', () async {
      final core = _Core(_named(_milkOatOat));
      final editor = await _opened(core);
      final composing = editor.rows.drawing('b')!;
      _types(composing, 'oat', composing: _oat);
      await _settle();

      core.note = _named([('tea', 'd'), ..._milkOatOat]);
      core.raiseRemoteChange();
      await _settle();

      check(editor.rows.drawing('b')).identicalTo(composing);
      check(composing.line).equals(3);
      check(composing.controller.value.composing).equals(_oat);
      check(
        editor.rows.all
            .where((row) => !identical(row, composing))
            .map((row) => row.controller.value.composing),
      ).every((region) => region.equals(TextRange.empty));
      await _leave(editor);
    });

    test('a line removed above a composing row leaves it its field and its '
        'region', () async {
      final core = _Core(_named(_milkOatOat));
      final editor = await _opened(core);
      final composing = editor.rows.drawing('b')!;
      _types(composing, 'oat', composing: _oat);
      await _settle();

      core.note = _named(_milkOatOat.sublist(1));
      core.raiseRemoteChange();
      await _settle();

      check(editor.rows.drawing('b')).identicalTo(composing);
      check(composing.line).equals(1);
      check(composing.controller.value.composing).equals(_oat);
      await _leave(editor);
    });

    test('an edit before the word in the composing row itself shifts its '
        'region', () async {
      final core = _Core(_named([('milk', 'm'), ('oat', 'a')]));
      final editor = await _opened(core);
      final composing = editor.rows.drawing('a')!;
      _types(composing, 'oat', composing: _oat);
      await _settle();

      core.note = _named([('milk', 'm'), ('soy oat', 'a')]);
      core.raiseRemoteChange();
      await _settle();

      check(composing.controller.text).equals('soy oat');
      check(
        composing.controller.value.composing,
      ).equals(const TextRange(start: 4, end: 7));
      await _leave(editor);
    });

    test('a trash landing while a row composes locks the rows and ends '
        'its word', () async {
      final core = _Core(_three());
      final editor = await _opened(core);
      _types(
        editor.rows[2]!,
        'eggsh',
        composing: const TextRange(start: 4, end: 5),
      );
      await _settle();

      core.note = checklistOf(
        [lineSaying('milk'), lineSaying('bread'), lineSaying('eggsh')],
        unchecked: [rowOf(0), rowOf(1), rowOf(2)],
        trashedAt: 1,
      );
      core.raiseRemoteChange();
      await _settle();

      check(editor.acceptsEdits).isFalse();
      check(editor.rows[2]!.controller.value.text).equals('eggsh');
      check(editor.rows[2]!.controller.value.composing).equals(TextRange.empty);
      await _leave(editor);
    });

    test(
      'a row written with no anchor keeps its caret on its character',
      () async {
        final core = _Core(_three());
        final editor = await _opened(core);
        _types(editor.rows[0]!, 'milks');
        await _settle();

        core.note = _oats(['oat milks', 'bread', 'eggs']);
        core.raiseRemoteChange();
        await _settle();

        check(editor.rows[0]!.controller.selection.baseOffset).equals(9);
        await _leave(editor);
      },
    );

    test('a row the answer no longer draws loses its field', () async {
      final core = _Core(_three());
      final editor = await _opened(core);

      core.note = checklistOf(
        [lineSaying('milk'), lineSaying('eggs')],
        unchecked: [rowOf(0), rowOf(1)],
      );
      core.raiseRemoteChange();
      await _settle();

      check(
        editor.rows.all.map((row) => row.controller.text).toList(),
      ).deepEquals(['milk', 'eggs']);
      check(editor.rows[2]).isNull();
      await _leave(editor);
    });
  });

  group('the caret an operation answers', () {
    test('an older answer does not move a caret typed since', () async {
      final core = _Core(_three())
        ..caretFor = ((operation) =>
            operation is Operation_AppendItem ? 15 : answeredCaret(operation));
      final editor = await _opened(core);

      // The append is on the bridge and unanswered when `milk` is typed
      // into, so the typing is the newest operation by the time the
      // append's answer arrives.
      final appended = editor.appendItem();
      _types(editor.rows[0]!, 'milks');
      core.note = checklistOf(
        [lineSaying('milks'), lineSaying('bread'), lineSaying('eggs')],
        unchecked: [rowOf(0), rowOf(1), rowOf(2)],
      );
      await appended;
      await _settle();

      // 15 is inside `eggs`; the caret stays where it was typed.
      check(editor.rows[2]!.controller.selection.baseOffset).equals(4);
      check(editor.rows[0]!.controller.selection.baseOffset).equals(5);
      await _leave(editor);
    });
  });

  group('a row\'s own keystrokes', () {
    test('a late answer does not rewind a row over newer keystrokes', () async {
      final core = _Core(_three())..automatic = true;
      final editor = await _opened(core);
      final milk = editor.rows[0]!;
      final seen = <String>[];
      milk.controller.addListener(() => seen.add(milk.controller.text));

      // The core says it rewrote the text, so a reconcile reads the
      // note — and that read, of `milk`, is held.
      core.holdsReads = true;
      _types(milk, 'milks');
      await _settle();
      core.automatic = false;
      _types(milk, 'milksy');
      core.note = checklistOf(
        [lineSaying('milksy'), lineSaying('bread'), lineSaying('eggs')],
        unchecked: [rowOf(0), rowOf(1), rowOf(2)],
      );
      core.release();
      await _settle();

      check(milk.controller.text).equals('milksy');
      check(
        seen.skipWhile((text) => text != 'milksy'),
      ).every((text) => text.equals('milksy'));
      await _leave(editor);
    });

    test('a return from the key moves every row below down one', () async {
      final core = _Core(_three())..holdsTheRead = true;
      final editor = await _opened(core);
      final milk = editor.rows[0]!;
      _types(milk, 'milk', caret: 4);

      check(
        _presses(milk, LogicalKeyboardKey.enter),
      ).equals(KeyEventResult.handled);
      check(editor.rows[1]).isNull();
      _types(editor.rows[2]!, 'breads');
      await _settle();

      // `bread` starts after `milk`, the new line and their two breaks.
      check(core.edits).deepEquals([
        const Operation.splitLine(at: 4),
        const Operation.insertText(at: 11, text: 's'),
      ]);
      await _leave(editor);
    });

    test('a return while the row composes is left to the input '
        'method', () async {
      final core = _Core(_three());
      final editor = await _opened(core);
      final milk = editor.rows[0]!;
      _types(milk, 'milk', composing: const TextRange(start: 0, end: 4));

      check(
        _presses(milk, LogicalKeyboardKey.enter),
      ).equals(KeyEventResult.ignored);
      await _settle();

      check(core.edits).isEmpty();
      await _leave(editor);
    });

    test('a field the answer dropped sends nothing, typed or keyed', () async {
      final core = _Core(_three());
      final editor = await _opened(core);
      final eggs = editor.rows[2]!;
      // Another device hid the boxes: every row's field is retired, and
      // line 2 is now a line of the one field's body.
      core.note = noteSaying('milk\nbread\neggs');
      core.raiseRemoteChange();
      await _settle();

      _types(eggs, 'eggsx');
      await _settle();
      check(core.edits).isEmpty();

      _types(eggs, 'eggsx', caret: 0);
      _presses(eggs, LogicalKeyboardKey.backspace);
      await _settle();
      check(core.edits).isEmpty();
      await _leave(editor);
    });
  });

  test('a new checklist whose rows are empty or spaces, one ticked, is '
      'discarded on the way out', () async {
    final core = _Core(
      checklistOf(
        [lineSaying(''), lineSaying('  '), lineSaying(' ', checked: true)],
        unchecked: [rowOf(0), rowOf(1)],
        checked: [rowOf(2)],
      ),
    );
    final editor = OpenNoteEditor(
      core: core.seam,
      noteId: _noteId,
      justCreated: true,
    );
    await editor.open();
    await _settle();

    check(await editor.leave()).isTrue();
    check(core.client.commands.whereType<Command_Trash>().length).equals(1);
    check(core.closes).equals(1);
    editor.dispose();
  });
}

// -------------------------------------------------------------------

Note _three() => checklistOf(
  [lineSaying('milk'), lineSaying('bread'), lineSaying('eggs')],
  unchecked: [rowOf(0), rowOf(1), rowOf(2)],
);

const _oat = TextRange(start: 0, end: 3);

/// Two oats under milk, whose rows keep the names `m`, `a` and `b`
/// wherever a line comes or goes above them, as the core's ids do.
const _milkOatOat = [('milk', 'm'), ('oat', 'a'), ('oat', 'b')];

/// Unticked rows reading each (text, id), in text order.
Note _named(List<(String, String)> rows) => checklistOf(
  [for (final (text, _) in rows) lineSaying(text)],
  unchecked: [for (final (line, (_, id)) in rows.indexed) rowOf(line, id: id)],
);

/// Unticked rows reading `texts`, in text order.
Note _oats(List<String> texts) => checklistOf(
  [for (final text in texts) lineSaying(text)],
  unchecked: [for (var line = 0; line < texts.length; line++) rowOf(line)],
);

Future<OpenNoteEditor> _opened(_Core core) async {
  final editor = OpenNoteEditor(core: core.seam, noteId: _noteId);
  await editor.open();
  await _settle();
  return editor;
}

Future<void> _leave(OpenNoteEditor editor) async {
  await editor.leave();
  await _settle();
  editor.dispose();
}

/// One value from the platform, as a row's field reports it.
void _types(
  RowField row,
  String text, {
  int? caret,
  TextRange composing = TextRange.empty,
}) {
  row.controller.value = TextEditingValue(
    text: text,
    selection: TextSelection.collapsed(offset: caret ?? text.length),
    composing: composing,
  );
}

Future<void> _settle() async {
  for (var turn = 0; turn < 12; turn++) {
    await Future<void>.delayed(Duration.zero);
  }
}

/// The core a checklist test writes: one note it answers, with every
/// reply the shared fake gives, and the edits it was sent.
final class _Core {
  _Core(this.note) {
    client = FakeCoreClient(answering: _answer);
  }

  late final FakeCoreClient client;

  /// What the editor is given: [client], with the note reads held back
  /// while [holdsReads] says so.
  late final seam = _Holding(client, holds: () => holdsReads);
  Note note;
  Failure? _refusal;

  /// Whether an edit answers that the core wrote beyond it, which is
  /// what starts a reconcile.
  var automatic = false;
  var holdsReads = false;

  void release() {
    holdsReads = false;
    seam.release();
  }

  /// Answers every note read with the note as it was when opened, so a
  /// test can type into rows the core has not redrawn.
  var holdsTheRead = false;
  Note? _opened;

  /// Where an edit says the caret went: the real core's answer
  /// ([answeredCaret]) unless a test says otherwise for the operations
  /// it is about.
  int? Function(Operation operation) caretFor = answeredCaret;

  var reads = 0;
  var closes = 0;

  List<Operation> get edits => client.commands
      .whereType<Command_Edit>()
      .map((edit) => edit.operation)
      .where((operation) => operation is! Operation_CaretMoved)
      .toList();

  void refusesTheNextEdit(Failure failure) => _refusal = failure;

  void raiseRemoteChange() => client.raise(
    const CoreEvent.noteChanged(noteId: _noteId, origin: Origin.remote()),
  );

  /// Whether a session holds the note. The core answers no read of a
  /// note no session holds, and neither does this.
  var _held = false;

  Reply _answer(Command command) {
    switch (command) {
      case Command_OpenNote():
        _held = true;
        return const Reply.done();
      case Command_Note() when !_held:
        return const Reply.refused(
          failure: Failure.noteNotOpen(noteId: _noteId),
        );
      case Command_Note():
        reads += 1;
        _opened ??= note;
        return Reply.noteRead(note: holdsTheRead ? _opened! : note);
      case Command_CloseNote():
        closes += 1;
        _held = false;
        return const Reply.done();
      case Command_Edit(:final operation):
        final refusal = _refusal;
        if (refusal != null) {
          _refusal = null;
          return Reply.refused(failure: refusal);
        }
        return Reply.edited(
          changed: true,
          automatic: automatic,
          caret: caretFor(operation),
          canUndo: true,
          canRedo: false,
        );
      case Command_HoldCaret():
        return const Reply.caretHeld(anchorId: 1);
      case Command_ResolveCaret():
        return const Reply.refused(failure: Failure.noSuchAnchor(anchorId: 1));
      default:
        return const Reply.done();
    }
  }
}

/// The shared fake with its note reads put on a gate: the reply is the
/// note as it stood when asked, handed over only on [release].
final class _Holding implements CoreClient {
  _Holding(this.inner, {required this.holds});

  final FakeCoreClient inner;
  final bool Function() holds;
  final _gates = <Completer<void>>[];

  void release() {
    for (final gate in _gates) {
      gate.complete();
    }
    _gates.clear();
  }

  @override
  Stream<CoreEvent> get events => inner.events;

  @override
  Sent send(Command command) {
    final sent = inner.send(command);
    if (command is! Command_Note || !holds()) {
      return sent;
    }
    final gate = Completer<void>();
    _gates.add(gate);
    return Sent(sent.commandId, gate.future.then((_) => sent.reply));
  }
}

/// A key pressed in a row, as its focus node hears it.
KeyEventResult _presses(RowField row, LogicalKeyboardKey key) =>
    row.focusNode.onKeyEvent!(
      row.focusNode,
      KeyDownEvent(
        physicalKey: key == LogicalKeyboardKey.enter
            ? PhysicalKeyboardKey.enter
            : PhysicalKeyboardKey.backspace,
        logicalKey: key,
        timeStamp: Duration.zero,
      ),
    );
