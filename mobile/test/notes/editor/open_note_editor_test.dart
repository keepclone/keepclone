import 'dart:async';

import 'package:checks/checks.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/core/core_bindings.dart';
import 'package:keepclone/core/core_client.dart';
import 'package:keepclone/notes/editor/checklist_fields.dart';
import 'package:keepclone/notes/editor/open_note_editor.dart';
import 'package:keepclone/notes/pictures/attach_pictures.dart';
import 'package:logging/logging.dart';

import '../../support/fake_core_client.dart';
import '../../support/withholding_core.dart';
import 'answered_caret.dart';
import 'note_fixture.dart';

const _noteId = 'note-1';

void main() {
  group('the field and the core reconverge after a refusal', () {
    test('the field ends up showing what Command.note answers', () async {
      final core = _Core()
        ..refusesTheNextEdit(const Failure.noSuchLine(line: 9, lines: 1));
      final editor = await _opened(core);

      _types(editor, 'x');
      await _settle();

      check(editor.body.text).equals('');
      check(editor.shownBody).equals('');
      await _leave(editor);
    });

    test('the refused character is taken off the field', () async {
      final core = _Core(body: 'milk');
      final editor = await _opened(core);

      core.refusesTheNextEdit(
        const Failure.offsetOutOfRange(at: 9, end: 9, length: 4),
      );
      _types(editor, 'milk!', caret: 5);
      check(editor.body.text).equals('milk!');

      await _settle();
      check(editor.body.text).equals('milk');
      await _leave(editor);
    });
  });

  test(
    'a late answer does not rewind the field over newer keystrokes',
    () async {
      final core = _Core()..automaticEdits = true;
      final editor = await _opened(core);
      final seen = <String>[];
      editor.body.addListener(() => seen.add(editor.body.text));

      // The first character makes the core say it rewrote the text, so a
      // reconcile starts reading the note. The read is withheld.
      core.withholds((command) => command is Command_Note);
      _types(editor, 'a');
      await _settle();

      // Two more characters land while that read is in flight, so the
      // answer on its way names a text older than the field.
      core.automaticEdits = false;
      _types(editor, 'ab', caret: 2);
      _types(editor, 'abc', caret: 3);
      core.body = 'abc';
      await _settle();

      core.releaseWhatIsHeld();
      await _settle();

      check(editor.body.text).equals('abc');
      check(
        seen.skipWhile((text) => text != 'abc'),
      ).every((text) => text.equals('abc'));
      await _leave(editor);
    },
  );

  test('a session that is not open is reopened rather than wedging', () async {
    final core = _Core(body: 'milk');
    final editor = await _opened(core);
    check(core.opens).equals(1);

    // What a hot restart's Command.start leaves behind: the screen is
    // still holding a note the core no longer has open.
    core.refusesTheNextEdit(const Failure.noteNotOpen(noteId: _noteId));
    core.body = 'milk';
    _types(editor, 'milk!', caret: 5);
    await _settle();

    check(core.opens).equals(2);
    check(editor.body.text).equals('milk');

    // And it carries on: the next keystroke is an edit like any other.
    core.body = 'milky';
    _types(editor, 'milky', caret: 5);
    await _settle();
    check(editor.body.text).equals('milky');
    await _leave(editor);
  });

  group('a write carries the composition where its characters stand', () {
    test('a remote edit before the composed word shifts it', () async {
      final core = _Core(body: 'ab');
      final editor = await _opened(core);
      _types(editor, 'abc', composing: const TextRange(start: 0, end: 3));
      await _settle();

      core
        ..body = 'xyz abc'
        ..resolvesTo = 7;
      core.raiseRemoteChange();
      await _settle();

      check(editor.body.value).equals(
        const TextEditingValue(
          text: 'xyz abc',
          selection: TextSelection.collapsed(offset: 7),
          composing: TextRange(start: 4, end: 7),
        ),
      );
      check(editor.pendingReconcile).isNull();
      await _leave(editor);
    });

    test('a remote edit after the composed word leaves it', () async {
      final core = _Core(body: 'ab');
      final editor = await _opened(core);
      _types(editor, 'abc', composing: const TextRange(start: 0, end: 3));
      await _settle();

      core
        ..body = 'abc def'
        ..resolvesTo = 3;
      core.raiseRemoteChange();
      await _settle();

      check(editor.body.text).equals('abc def');
      check(
        editor.body.value.composing,
      ).equals(const TextRange(start: 0, end: 3));
      await _leave(editor);
    });

    test('a remote edit to the composed word draws the core\'s text and '
        'clears the region', () async {
      final core = _Core(body: 'ab');
      final editor = await _opened(core);
      _types(editor, 'abc', composing: const TextRange(start: 0, end: 3));
      await _settle();

      core
        ..body = 'aXbc'
        ..resolvesTo = 4;
      core.raiseRemoteChange();
      await _settle();

      check(editor.body.text).equals('aXbc');
      check(editor.body.value.composing).equals(TextRange.empty);
      check(editor.pendingReconcile).isNull();
      await _leave(editor);
    });

    test('a line added above the composed word keeps the caret at its '
        'end, whatever caret the core answered to the keystroke', () async {
      final core = _Core(body: 'L1\nL2\nWon');
      final editor = await _opened(core);
      _types(
        editor,
        'L1\nL2\nWond',
        composing: const TextRange(start: 6, end: 10),
      );
      await _settle();

      core
        ..body = 'L1\nasd\nL2\nWond'
        ..resolvesTo = 14;
      core.raiseRemoteChange();
      await _settle();

      check(
        editor.body.selection,
      ).equals(const TextSelection.collapsed(offset: 14));
      check(
        editor.body.value.composing,
      ).equals(const TextRange(start: 10, end: 14));
      await _leave(editor);
    });

    test('a line removed above the composed word keeps the caret at its '
        'end, whatever caret the core answered to the keystroke', () async {
      final core = _Core(body: 'L1\nL2\nWon\nL4xx');
      final editor = await _opened(core);
      _types(
        editor,
        'L1\nL2\nWond\nL4xx',
        caret: 10,
        composing: const TextRange(start: 6, end: 10),
      );
      await _settle();

      core
        ..body = 'L1\nWond\nL4xx'
        ..resolvesTo = 7;
      core.raiseRemoteChange();
      await _settle();

      check(
        editor.body.selection,
      ).equals(const TextSelection.collapsed(offset: 7));
      check(
        editor.body.value.composing,
      ).equals(const TextRange(start: 3, end: 7));
      await _leave(editor);
    });
  });

  group('the title carries its composition and its caret', () {
    test('a remote edit before the composed word shifts both', () async {
      final core = _Core();
      final editor = await _opened(core);
      _titles(editor, 'Shop', composing: const TextRange(start: 0, end: 4));
      await _settle();

      core.title = 'My Shop';
      core.raiseRemoteChange();
      await _settle();

      check(editor.title.value).equals(
        const TextEditingValue(
          text: 'My Shop',
          selection: TextSelection.collapsed(offset: 7),
          composing: TextRange(start: 3, end: 7),
        ),
      );
      await _leave(editor);
    });

    test('a remote edit after the composed word leaves both', () async {
      final core = _Core();
      final editor = await _opened(core);
      _titles(editor, 'Shop', composing: const TextRange(start: 0, end: 4));
      await _settle();

      core.title = 'Shop list';
      core.raiseRemoteChange();
      await _settle();

      check(editor.title.value).equals(
        const TextEditingValue(
          text: 'Shop list',
          selection: TextSelection.collapsed(offset: 4),
          composing: TextRange(start: 0, end: 4),
        ),
      );
      await _leave(editor);
    });

    test('a remote edit inside the composed word clears the region', () async {
      final core = _Core();
      final editor = await _opened(core);
      _titles(editor, 'Shop', composing: const TextRange(start: 0, end: 4));
      await _settle();

      core.title = 'Shxp';
      core.raiseRemoteChange();
      await _settle();

      check(editor.title.text).equals('Shxp');
      check(editor.title.value.composing).equals(TextRange.empty);
      await _leave(editor);
    });
  });

  test('the caret lands where ResolveCaret says, not where it was', () async {
    final core = _Core(body: 'Oat milk');
    final editor = await _opened(core);

    _types(editor, 'Oat milk', caret: 8);
    await _settle();
    check(core.holds).isGreaterThan(0);

    core.body = 'oat Oat milk';
    core.resolvesTo = 12;
    core.raiseRemoteChange();
    await _settle();

    check(editor.body.text).equals('oat Oat milk');
    check(editor.body.selection.baseOffset).equals(12);
    await _leave(editor);
  });

  test('leaving the screen closes the session', () async {
    final core = _Core(body: 'milk');
    final editor = await _opened(core);

    await editor.leave();

    check(core.client.commands.whereType<Command_CloseNote>().length).equals(1);
    editor.dispose();
  });

  group('no keystroke waits for the core', () {
    test('every character is on the field with every reply withheld', () async {
      final core = _Core();
      final editor = await _opened(core);
      core.withholds((command) => true);

      _types(editor, 'o');
      _types(editor, 'oa', caret: 2);
      _types(editor, 'oat', caret: 3);

      check(editor.body.text).equals('oat');
      final edits = core.client.commands.whereType<Command_Edit>().toList();
      check(edits.map((edit) => edit.operation)).deepEquals([
        const Operation.insertText(at: 0, text: 'o'),
        const Operation.insertText(at: 1, text: 'a'),
        const Operation.insertText(at: 2, text: 't'),
      ]);
      core.releaseWhatIsHeld();
      await _settle();
      await _leave(editor);
    });

    test('an anchor is held after every one of them', () async {
      final core = _Core();
      final editor = await _opened(core);
      final before = core.holds;

      _types(editor, 'o');
      _types(editor, 'oa', caret: 2);

      check(core.holds - before).equals(2);
      await _settle();
      await _leave(editor);
    });
  });

  group('a reconcile that could not run is run when it can', () {
    test(
      'a remote edit lands after ONE keystroke, and nothing is owed',
      () async {
        final core = _Core(body: 'abc');
        final editor = await _opened(core);

        // The read is withheld, so the reconcile is still in flight when
        // the next character lands and the answer it is holding names a
        // text older than the field.
        core.withholds((command) => command is Command_Note);
        core.body = 'xyzabc';
        core.resolvesTo = 6;
        core.raiseRemoteChange();
        await _settle();

        _types(editor, 'abcd', caret: 4);
        core.body = 'xyzabcd';
        core.resolvesTo = 7;
        await _settle();

        core.releaseWhatIsHeld();
        await _settle();

        check(editor.body.text).equals('xyzabcd');
        check(editor.pendingReconcile).isNull();
        await _leave(editor);
      },
    );

    test(
      'a discarded answer is asked for again without another keystroke',
      () async {
        final core = _Core()..automaticEdits = true;
        final editor = await _opened(core);

        core.withholds((command) => command is Command_Note);
        _types(editor, 'a');
        await _settle();

        core.automaticEdits = false;
        _types(editor, 'ab', caret: 2);
        core.body = 'ab';
        await _settle();

        core.releaseWhatIsHeld();
        await _settle();

        check(editor.body.text).equals('ab');
        check(editor.pendingReconcile).isNull();
        await _leave(editor);
      },
    );
  });

  group('the session is closed exactly once, whatever ends the screen', () {
    test(
      'trashing the note closes it, and the pop does not close it again',
      () async {
        final core = _Core(body: 'milk');
        final editor = await _opened(core);

        await editor.trashIt();
        await editor.leave();
        await _settle();

        check(_closes(core)).equals(1);
        editor.dispose();
      },
    );

    test('deleting it forever closes it once', () async {
      final core = _Core(body: 'milk');
      final editor = await _opened(core);

      await editor.deleteForever();
      await editor.leave();
      await _settle();

      check(_closes(core)).equals(1);
      editor.dispose();
    });

    test('restoring and leaving closes it once', () async {
      final core = _Core(body: 'milk');
      final editor = await _opened(core);

      await editor.restore();
      await editor.leave();
      await _settle();

      check(_closes(core)).equals(1);
      editor.dispose();
    });

    test('leaving twice closes it once and discards once', () async {
      final core = _Core();
      final editor = OpenNoteEditor(
        core: core.client,
        noteId: _noteId,
        justCreated: true,
      );
      await editor.open();

      check(await editor.leave()).isTrue();
      check(await editor.leave()).isFalse();
      await _settle();

      check(_closes(core)).equals(1);
      check(core.client.commands.whereType<Command_Trash>().length).equals(1);
      editor.dispose();
    });

    // The core keeps no count of sessions: a second CloseNote would close
    // one another screen has opened on the note since.
    test('trashing after leaving does not close it again', () async {
      final core = _Core(body: 'milk');
      final editor = await _opened(core);

      await editor.leave();
      await editor.trashIt();
      await _settle();

      check(_closes(core)).equals(1);
      editor.dispose();
    });

    test('trashing twice before either answers closes it once', () async {
      final core = _Core(body: 'milk');
      final editor = await _opened(core);

      final first = editor.trashIt();
      final second = editor.trashIt();
      await Future.wait([first, second]);
      await _settle();

      check(_closes(core)).equals(1);
      editor.dispose();
    });
  });

  test('a region opening while the note is being read is carried into '
      'the write', () async {
    final core = _Core(body: 'ab');
    final editor = await _opened(core);

    core.withholds((command) => command is Command_Note);
    core
      ..body = 'xyz ab'
      ..resolvesTo = 6;
    core.raiseRemoteChange();
    await _settle();

    // The same text with a region over it: no delta, so no generation
    // moves and the answer on its way is still the newest.
    _types(editor, 'ab', composing: const TextRange(start: 0, end: 2));
    await _settle();

    core.releaseWhatIsHeld();
    await _settle();

    check(editor.body.text).equals('xyz ab');
    check(
      editor.body.value.composing,
    ).equals(const TextRange(start: 4, end: 6));
    check(editor.pendingReconcile).isNull();
    await _leave(editor);
  });

  group('what one value becomes reaches the core whole and in order', () {
    test('a correction is the delete and then the insert', () async {
      final core = _Core(body: 'teh ');
      final editor = await _opened(core);

      _types(editor, 'the ', caret: 3);
      await _settle();

      check(_edits(core)).deepEquals([
        const Operation.deleteText(at: 1, end: 3),
        const Operation.insertText(at: 1, text: 'he'),
      ]);
      await _leave(editor);
    });

    test(
      'a pasted block keeps its pieces in the order they were pasted',
      () async {
        final core = _Core();
        final editor = await _opened(core);

        _types(editor, 'one\ntwo', caret: 7);
        await _settle();

        check(_edits(core)).deepEquals([
          const Operation.insertText(at: 0, text: 'one'),
          const Operation.splitLine(at: 3),
          const Operation.insertText(at: 4, text: 'two'),
        ]);
        await _leave(editor);
      },
    );
  });

  group('which removal it was is read off where the caret was', () {
    test('a caret left where the deletion began is a forward delete', () async {
      final core = _Core(body: 'abc');
      final editor = await _opened(core);
      _types(editor, 'abc', caret: 1);
      await _settle();

      _types(editor, 'ac', caret: 1);
      await _settle();

      check(_edits(core).last).equals(const Operation.deleteForward(caret: 1));
      await _leave(editor);
    });

    test('a caret brought back over the character is a backspace', () async {
      final core = _Core(body: 'abc');
      final editor = await _opened(core);
      _types(editor, 'abc', caret: 2);
      await _settle();

      _types(editor, 'ac', caret: 1);
      await _settle();

      check(_edits(core).last).equals(const Operation.backspace(caret: 2));
      await _leave(editor);
    });

    test('a caret nowhere near the change is a range delete', () async {
      final core = _Core(body: 'milk');
      final editor = await _opened(core);

      _types(editor, 'mil', caret: 0);
      await _settle();

      check(
        _edits(core).last,
      ).equals(const Operation.deleteText(at: 3, end: 4));
      await _leave(editor);
    });
  });

  test('the caret held is counted in scalars, not in units', () async {
    final core = _Core(body: '🥛🥛ab');
    final editor = await _opened(core);

    _types(editor, '🥛🥛ab', caret: 5);
    await _settle();

    check(
      core.client.commands.whereType<Command_HoldCaret>().last.at,
    ).equals(3);
    await _leave(editor);
  });

  test('a repeated character is inserted where the caret says', () async {
    final core = _Core(body: 'aaa');
    final editor = await _opened(core);

    _types(editor, 'aaaa', caret: 2);
    await _settle();

    check(
      _edits(core).last,
    ).equals(const Operation.insertText(at: 1, text: 'a'));
    await _leave(editor);
  });

  test('a mark leaves the selection where it was', () async {
    final core = _Core(body: 'oat milk');
    final editor = await _opened(core);
    editor.body.selection = const TextSelection(baseOffset: 4, extentOffset: 8);
    await _settle();

    await editor.toggleMark(Mark.bold);

    check(editor.body.selection.start).equals(4);
    check(editor.body.selection.end).equals(8);
    check(
      core.client.commands.whereType<Command_Edit>().last.operation,
    ).equals(const Operation.toggleMark(at: 4, end: 8, mark: Mark.bold));
    await _leave(editor);
  });

  group('an operation a button sent does not leave a reconcile waiting', () {
    test('a heading refused on a view the core moved draws the note '
        'without a keystroke', () async {
      final core = _Core(body: 'Oat milk');
      final editor = await _opened(core);
      core.refusesTheNextEdit(
        const Failure.viewOutOfDate(noteId: _noteId, view: 0, held: 1),
      );
      core.body = 'oat Oat milk';
      core.view = 1;

      await editor.setHeading(Heading.one);
      await _settle();

      check(editor.body.text).equals('oat Oat milk');
      check(editor.pendingReconcile).isNull();
      await _leave(editor);
    });

    test("another device's edit landing while a mark is sent is drawn "
        "once the mark is answered", () async {
      final core = _Core(body: 'Oat milk');
      final editor = await _opened(core);
      core.withholds((command) => command is Command_Edit);
      final marking = editor.toggleMark(Mark.bold);
      await _settle();

      core.body = 'oat Oat milk';
      core.raiseRemoteChange();
      await _settle();
      core.releaseWhatIsHeld();
      await marking;
      await _settle();

      check(editor.body.text).equals('oat Oat milk');
      check(editor.pendingReconcile).isNull();
      await _leave(editor);
    });
    test("another device's edit landing while a picture is attached is "
        'drawn once the picture is on', () async {
      final core = _Core(body: 'Oat milk');
      final editor = await _opened(core);
      core.withholds((command) => command is Command_Edit);
      final attaching = editor.attachPicture(
        bytes: Uint8List(1),
        width: 4,
        height: 3,
        mime: 'image/jpeg',
      );
      await _settle();

      core.body = 'oat Oat milk';
      core.raiseRemoteChange();
      await _settle();
      core.releaseWhatIsHeld();
      await attaching;
      await _settle();

      check(editor.body.text).equals('oat Oat milk');
      check(editor.pendingReconcile).isNull();
      await _leave(editor);
    });
  });

  group('an operation names the view its offsets were counted in', () {
    test('every send carries the view the field is showing', () async {
      final core = _Core(body: 'Oat milk')..view = 3;
      final editor = await _opened(core);

      _types(editor, 'Oat milk!', caret: 9);
      await _settle();

      check(
        core.client.commands.whereType<Command_Edit>(),
      ).every((edit) => edit.has((it) => it.view, 'view').equals(3));
      check(
        core.client.commands.whereType<Command_HoldCaret>(),
      ).every((held) => held.has((it) => it.view, 'view').equals(3));
      await _leave(editor);
    });

    test('a note read while another device typed moves the view', () async {
      final core = _Core(body: 'Oat milk');
      final editor = await _opened(core);
      _types(editor, 'Oat milk', caret: 8);
      await _settle();

      core.body = 'oat Oat milk';
      core.view = 1;
      core.resolvesTo = 12;
      core.raiseRemoteChange();
      await _settle();
      _types(editor, 'oat Oat milk!', caret: 13);
      await _settle();

      check(_editViews(core).last).equals(1);
      await _leave(editor);
    });

    test('a refused view is read, the keystroke kept, and does not '
        'loop', () async {
      final core = _Core(body: 'Oat milk')
        ..writes = true
        ..view = 2;
      final editor = await _opened(core);
      core.retiresTheViews();

      _types(editor, 'Oat milk!', caret: 9);
      await _settle();

      // One read of the note answers it: the keystroke is sent once
      // more against the view that read handed over, the field keeps
      // it, nothing is waiting, and the next keystroke names that view.
      check(editor.body.text).equals('Oat milk!');
      check(core.body).equals('Oat milk!');
      check(editor.pendingReconcile).isNull();
      _types(editor, 'Oat milk!Z', caret: 10);
      await _settle();
      check(_editViews(core).last).equals(3);
      check(core.body).equals('Oat milk!Z');
      check(core.operationsSent).length.equals(3);
      await _leave(editor);
    });

    test('a repaint alone does not move the view', () async {
      final core = _Core(body: 'Oat milk');
      final editor = await _opened(core);

      // `refresh` re-reads the note and writes no text, so it may not
      // take a view the field is not showing.
      core.view = 5;
      await editor.refresh();
      _types(editor, 'Oat milk!', caret: 9);
      await _settle();

      check(_editViews(core).last).equals(0);
      await _leave(editor);
    });
  });

  group('a keystroke refused for a view the core no longer holds is '
      'kept', () {
    test('a burst refused ViewOutOfDate ends in the note and the field, '
        'and no frame drew the field without it', () async {
      final core = _Core(body: 'Oat milk')..writes = true;
      final editor = await _opened(core);
      final seen = _textsOf(editor.body);
      core.retiresTheViews();

      _types(editor, 'Oat milk!');
      _types(editor, 'Oat milk!?');
      await _settle();

      check(core.body).equals('Oat milk!?');
      check(editor.body.text).equals('Oat milk!?');
      check(seen.where((text) => text == 'Oat milk')).isEmpty();
      check(core.operationsSent).deepEquals([
        const Operation.insertText(at: 8, text: '!'),
        const Operation.insertText(at: 9, text: '?'),
        const Operation.insertText(at: 8, text: '!'),
        const Operation.insertText(at: 9, text: '?'),
      ]);
      check(editor.takeUnplacedTyping()).isNull();
      await _leave(editor);
    });

    test('the keystroke after it names the view the read handed '
        'over', () async {
      final core = _Core(body: 'Oat milk')..writes = true;
      final editor = await _opened(core);
      core.retiresTheViews();
      _types(editor, 'Oat milk!');
      await _settle();

      _types(editor, 'Oat milk!Z');
      await _settle();

      check(_editViews(core)).deepEquals([0, 1, 1]);
      check(core.body).equals('Oat milk!Z');
      await _leave(editor);
    });

    test('a burst begun by NoteNotOpen and refused ViewOutOfDate after '
        'the reopen is kept', () async {
      final core = _Core(body: 'Oat milk')..writes = true;
      final editor = await _opened(core);
      final seen = _textsOf(editor.body);
      core.closesTheSession();
      // The reopen's read is held, so the second keystroke reaches the
      // reopened session naming the view drawn before it.
      core.withholds((command) => command is Command_Note);

      _types(editor, 'Oat milk!');
      await _settle();
      _types(editor, 'Oat milk!?');
      await _settle();
      core.releaseWhatIsHeld();
      await _settle();

      check(core.opens).equals(3);
      check(core.body).equals('Oat milk!?');
      check(editor.body.text).equals('Oat milk!?');
      check(seen.where((text) => text == 'Oat milk')).isEmpty();
      check(_editViews(core)).deepEquals([0, 0, 1, 1]);
      await _leave(editor);
    });

    test('a burst in the title is kept', () async {
      final core = _Core(body: 'Oat milk')
        ..writes = true
        ..title = 'Shopping';
      final editor = await _opened(core);
      final seen = _textsOf(editor.title);
      core.retiresTheViews();

      _titles(editor, 'Shopping!');
      _titles(editor, 'Shopping!?');
      await _settle();

      check(core.title).equals('Shopping!?');
      check(editor.title.text).equals('Shopping!?');
      check(seen.where((text) => text == 'Shopping')).isEmpty();
      await _leave(editor);
    });

    test('a burst in a checklist row lands in its row, and no frame drew '
        'the row without it', () async {
      final core = _Core(body: 'milk\nbread')
        ..writes = true
        ..checklist = true;
      final editor = await _opened(core);
      final seen = _textsOf(editor.rows[1]!.controller);
      core.retiresTheViews();

      _typesInRow(editor.rows[1]!, 'breads');
      _typesInRow(editor.rows[1]!, 'breads!');
      await _settle();

      check(core.body).equals('milk\nbreads!');
      check(editor.rows[1]!.controller.text).equals('breads!');
      check(editor.rows[0]!.controller.text).equals('milk');
      check(seen.where((text) => text == 'bread')).isEmpty();
      await _leave(editor);
    });

    test("a return drawn ahead in a row is sent again with the row's "
        'text', () async {
      final core = _Core(body: 'milk\nbread')
        ..writes = true
        ..checklist = true;
      final editor = await _opened(core);
      editor.rows[1]!.controller.selection = const TextSelection.collapsed(
        offset: 5,
      );
      await _settle();
      core.retiresTheViews();

      _presses(editor.rows[1]!, LogicalKeyboardKey.enter);
      await _settle();

      check(core.body).equals('milk\nbread\n');
      check(core.operationsSent).deepEquals([
        const Operation.splitLine(at: 10),
        const Operation.splitLine(at: 10),
      ]);
      await _leave(editor);
    });

    test('a burst refused part-way sends nothing the core took a second '
        'time', () async {
      final core = _Core(body: 'Oat milk')..writes = true;
      final editor = await _opened(core);

      _types(editor, 'Oat milk!');
      core.retiresTheViews();
      _types(editor, 'Oat milk!?');
      await _settle();

      check(core.body).equals('Oat milk!?');
      check(core.operationsSent).deepEquals([
        const Operation.insertText(at: 8, text: '!'),
        const Operation.insertText(at: 9, text: '?'),
        const Operation.insertText(at: 9, text: '?'),
      ]);
      await _leave(editor);
    });

    test('a value split by the refusal reads as moved: nothing is sent '
        'again, and the value is handed over', () async {
      final core = _Core(body: 'teh milk')..writes = true;
      final editor = await _opened(core);

      // Autocorrect's replacement is a delete and an insert: the delete
      // is taken, and the view retires before the insert reaches the
      // core. The note then holds text the shell never drew, so it reads
      // as moved.
      core.retiresAfterTheNextEdit();
      _types(editor, 'the milk', caret: 3);
      await _settle();

      check(core.body).equals('t milk');
      check(editor.body.text).equals('t milk');
      check(core.operationsSent).length.equals(2);
      check(editor.takeUnplacedTyping()).equals(_moved('he'));
      await _leave(editor);
    });

    test('a burst whose note moved under it is not sent into it, and '
        'what was typed is handed over once', () async {
      final core = _Core(body: 'Buy milk')..writes = true;
      final editor = await _opened(core);
      // A fork reset: the note is the other device's now.
      core
        ..retiresTheViews()
        ..body = 'Call the plumber';

      _types(editor, 'Buy milk a');
      _types(editor, 'Buy milk an');
      await _settle();

      check(core.body).equals('Call the plumber');
      check(editor.body.text).equals('Call the plumber');
      check(core.operationsSent).length.equals(2);
      check(editor.takeUnplacedTyping()).equals(_moved(' an'));
      check(editor.takeUnplacedTyping()).isNull();
      await _leave(editor);
    });

    test('a moved burst that only deleted hands over nothing to '
        'copy', () async {
      final core = _Core(body: 'Buy milk')..writes = true;
      final editor = await _opened(core);
      core
        ..retiresTheViews()
        ..body = 'Call the plumber';

      _types(editor, 'Buy mil');
      await _settle();

      check(editor.takeUnplacedTyping()).equals(_moved(''));
      await _leave(editor);
    });

    test('a moved burst of a note now in the trash is the trash\'s to '
        'say', () async {
      final core = _Core(body: 'Buy milk')..writes = true;
      final editor = await _opened(core);
      core
        ..retiresTheViews()
        ..body = 'Call the plumber'
        ..trashedAt = 1;

      _types(editor, 'Buy milk!');
      await _settle();

      check(editor.trashed).isTrue();
      check(editor.takeUnplacedTyping()).isNull();
      check(core.operationsSent).length.equals(1);
      await _leave(editor);
    });

    test('a burst of a note gone from the account is the gone note\'s to '
        'say', () async {
      final core = _Core(body: 'Buy milk')..writes = true;
      final editor = await _opened(core);
      core.purge();

      _types(editor, 'Buy milk!');
      await _settle();

      check(editor.gone).isTrue();
      check(editor.takeUnplacedTyping()).isNull();
      await _leave(editor);
    });

    test('a resend refused again for the view the read handed over is not '
        'sent a third time, and what was typed is handed over as typing '
        'over a note that did not move', () async {
      final core = _Core(body: 'Oat milk')..writes = true;
      final editor = await _opened(core);
      core.retiresTheViews();

      _types(editor, 'Oat milk!');
      // A core that refuses the view it has just handed over: a defect,
      // as the real core gives no view out twice (ADR-0043 r4).
      core.refusesTheNextEdit(
        const Failure.viewOutOfDate(noteId: _noteId, view: 1, held: 1),
      );
      await _settle();

      check(core.operationsSent).length.equals(2);
      check(editor.body.text).equals('Oat milk');
      check(editor.pendingReconcile).isNull();
      check(editor.takeUnplacedTyping()).equals(_unmoved('!'));
      check(editor.takeUnplacedTyping()).isNull();
      await _leave(editor);
    });

    test('a resend refused again for the view the read handed over, the '
        'text moved meanwhile, hands what was typed over as moved', () async {
      final core = _Core(body: 'Oat milk')..writes = true;
      final editor = await _opened(core);
      core.retiresTheViews();

      _types(editor, 'Oat milk!');
      // The same defect, and the text moved while the resend was out.
      core.refusesTheNextEdit(
        const Failure.viewOutOfDate(noteId: _noteId, view: 1, held: 1),
        movingTheBodyTo: 'Call the plumber',
      );
      await _settle();

      check(core.operationsSent).length.equals(2);
      check(editor.body.text).equals('Call the plumber');
      check(editor.takeUnplacedTyping()).equals(_moved('!'));
      await _leave(editor);
    });

    test('a burst whose read lands on a locked editor is not sent past '
        'the lock, and the field keeps it', () async {
      final core = _Core(body: 'Oat milk')..writes = true;
      final editor = await _opened(core);
      // The keystroke's own caret hold goes out before the read its
      // refused edit asks for, and meets a core that has stopped, which
      // locks the editor while the read is still out.
      core
        ..retiresTheViews()
        ..stopsAnswering((command) => command is Command_HoldCaret)
        ..withholds((command) => command is Command_Note);
      _types(editor, 'Oat milk!');
      await _settle();
      check(core.client.holding).equals(1);
      check(editor.unreadable).isTrue();

      core.releaseWhatIsHeld();
      await _settle();

      check(core.operationsSent).length.equals(1);
      check(editor.unreadable).isTrue();
      check(editor.body.text).equals('Oat milk!');
      check(editor.shownBody).equals('Oat milk!');
      check(editor.refusedAnAct).isTrue();
      await _leave(editor);
    });

    test('a title burst whose title moved is not sent into it, and is '
        'handed over', () async {
      final core = _Core(body: 'Oat milk')
        ..writes = true
        ..title = 'Shopping';
      final editor = await _opened(core);
      core
        ..retiresTheViews()
        ..title = 'Groceries';

      _titles(editor, 'Shopping!');
      await _settle();

      check(core.title).equals('Groceries');
      check(editor.title.text).equals('Groceries');
      check(core.operationsSent).length.equals(1);
      check(editor.takeUnplacedTyping()).equals(_moved('!'));
      await _leave(editor);
    });

    test('a burst in both fields, only the title moved, is sent into '
        'neither, and both are handed over', () async {
      final core = _Core(body: 'Oat milk')
        ..writes = true
        ..title = 'Shopping';
      final editor = await _opened(core);
      core
        ..retiresTheViews()
        ..title = 'Groceries';

      _titles(editor, 'Shopping!');
      _types(editor, 'Oat milk?');
      await _settle();

      check(core.title).equals('Groceries');
      check(core.body).equals('Oat milk');
      check(editor.title.text).equals('Groceries');
      check(editor.body.text).equals('Oat milk');
      check(core.operationsSent).length.equals(2);
      check(editor.takeUnplacedTyping()).equals(_moved('!\n?'));
      await _leave(editor);
    });

    test('a moved burst in two checklist rows hands over one line per '
        'row', () async {
      final core = _Core(body: 'milk\nbread\neggs')
        ..writes = true
        ..checklist = true;
      final editor = await _opened(core);
      core
        ..retiresTheViews()
        ..body = 'tea';

      _typesInRow(editor.rows[0]!, 'milk!');
      _typesInRow(editor.rows[2]!, 'eggs!');
      await _settle();

      check(editor.takeUnplacedTyping()).equals(_moved('!\n!'));
      await _leave(editor);
    });

    test('a moved burst at two places hands over one line each, in the '
        'order typed', () async {
      final core = _Core(body: 'Oat milk')..writes = true;
      final editor = await _opened(core);
      core
        ..retiresTheViews()
        ..body = 'Call the plumber';

      _types(editor, 'Oat milk!');
      _types(editor, 'XOat milk!', caret: 1);
      await _settle();

      check(editor.takeUnplacedTyping()).equals(_moved('!\nX'));
      await _leave(editor);
    });

    test('a moved run holding an emoji is handed over as one line', () async {
      final core = _Core(body: 'Oat milk')..writes = true;
      final editor = await _opened(core);
      core
        ..retiresTheViews()
        ..body = 'Call the plumber';

      _types(editor, 'Oat milk 😀');
      _types(editor, 'Oat milk 😀!');
      await _settle();

      check(editor.takeUnplacedTyping()).equals(_moved(' 😀!'));
      await _leave(editor);
    });

    test('a moved run with a return in it is handed over as typed', () async {
      final core = _Core(body: 'Oat milk')..writes = true;
      final editor = await _opened(core);
      core
        ..retiresTheViews()
        ..body = 'Call the plumber';

      _types(editor, 'Oat milk!');
      _types(editor, 'Oat milk!\n');
      _types(editor, 'Oat milk!\nx');
      await _settle();

      check(editor.takeUnplacedTyping()).equals(_moved('!\nx'));
      await _leave(editor);
    });

    test('a burst at two places is sent again as typed, and nothing '
        'between them is written', () async {
      final core = _Core(body: 'Oat milk')..writes = true;
      final editor = await _opened(core);
      core.retiresTheViews();

      _types(editor, 'Oat milk!');
      _types(editor, 'XOat milk!', caret: 1);
      await _settle();

      check(core.body).equals('XOat milk!');
      check(core.operationsSent.skip(2)).deepEquals([
        const Operation.insertText(at: 8, text: '!'),
        const Operation.insertText(at: 0, text: 'X'),
      ]);
      await _leave(editor);
    });

    test('a burst in two checklist rows leaves the row between them '
        'untouched', () async {
      final core = _Core(body: 'milk\nbread\neggs')
        ..writes = true
        ..checklist = true;
      final editor = await _opened(core);
      core.retiresTheViews();

      _typesInRow(editor.rows[0]!, 'milk!');
      _typesInRow(editor.rows[2]!, 'eggs!');
      await _settle();

      // The row `bread` is neither deleted nor made again, so its tick,
      // its id and its line's attributes stay the core's.
      check(core.body).equals('milk!\nbread\neggs!');
      check(core.operationsSent.skip(2)).deepEquals([
        const Operation.insertText(at: 4, text: '!'),
        const Operation.insertText(at: 16, text: '!'),
      ]);
      await _leave(editor);
    });

    test('a refused backspace is sent again as a backspace', () async {
      final core = _Core(body: 'Oat milk!')..writes = true;
      final editor = await _opened(core);
      core.retiresTheViews();

      _types(editor, 'Oat milk');
      await _settle();

      check(core.body).equals('Oat milk');
      check(core.operationsSent).deepEquals([
        const Operation.backspace(caret: 9),
        const Operation.backspace(caret: 9),
      ]);
      await _leave(editor);
    });

    test('a keystroke refused OffsetOutOfRange is repainted and not sent '
        'again', () async {
      final core = _Core(body: 'Oat milk')..writes = true;
      final editor = await _opened(core);
      core.refusesTheNextEdit(
        const Failure.offsetOutOfRange(at: 9, end: 9, length: 8),
      );

      _types(editor, 'Oat milk!');
      await _settle();

      check(editor.body.text).equals('Oat milk');
      check(core.operationsSent).length.equals(1);
      check(editor.takeUnplacedTyping()).isNull();
      await _leave(editor);
    });

    test('a burst holding a keystroke refused OffsetOutOfRange is '
        'repainted, and nothing is sent again', () async {
      final core = _Core(body: 'Oat milk')..writes = true;
      final editor = await _opened(core);
      core.refusesTheNextEdit(
        const Failure.offsetOutOfRange(at: 9, end: 9, length: 8),
      );

      _types(editor, 'Oat milk!');
      core.retiresTheViews();
      _types(editor, 'Oat milk!?');
      await _settle();

      check(editor.body.text).equals('Oat milk');
      check(core.operationsSent).length.equals(2);
      check(editor.takeUnplacedTyping()).isNull();
      await _leave(editor);
    });

    test('a backspace at a row\'s start refused ViewOutOfDate is read, '
        'and not sent again', () async {
      final core = _Core(body: 'milk\nbread')
        ..writes = true
        ..checklist = true;
      final editor = await _opened(core);
      editor.rows[1]!.controller.selection = const TextSelection.collapsed(
        offset: 0,
      );
      await _settle();
      core.retiresTheViews();

      _presses(editor.rows[1]!, LogicalKeyboardKey.backspace);
      await _settle();

      check(
        core.operationsSent,
      ).deepEquals([const Operation.joinWithPrevious(line: 1)]);
      check(editor.rows[1]!.controller.text).equals('bread');
      check(editor.pendingReconcile).isNull();
      await _leave(editor);
    });

    test('the composing region and the caret stay where the person left '
        'them across the resend', () async {
      final core = _Core(body: 'Oat milk')..writes = true;
      final editor = await _opened(core);
      core.retiresTheViews();

      _types(
        editor,
        'Oat oa milk',
        caret: 6,
        composing: const TextRange(start: 4, end: 6),
      );
      _types(
        editor,
        'Oat oat milk',
        caret: 7,
        composing: const TextRange(start: 4, end: 7),
      );
      await _settle();

      check(core.body).equals('Oat oat milk');
      check(
        editor.body.value.composing,
      ).equals(const TextRange(start: 4, end: 7));
      check(
        editor.body.selection,
      ).equals(const TextSelection.collapsed(offset: 7));
      await _leave(editor);
    });
  });

  group('a note in the trash takes no edit', () {
    test('a keystroke before the first read is neither sent nor kept', () {
      final core = _Core(body: 'milk');
      final editor = OpenNoteEditor(core: core.client, noteId: _noteId);

      _types(editor, 'x');

      check(editor.acceptsEdits).isFalse();
      check(core.client.commands.whereType<Command_Edit>()).isEmpty();
      check(editor.body.text).equals('');
      editor.dispose();
    });

    test('a note read as trashed sends nothing and keeps its text', () async {
      final core = _Core(body: 'milk')..trashedAt = 1;
      final editor = await _opened(core);

      _types(editor, 'milk!', caret: 5);
      await _settle();

      check(editor.trashed).isTrue();
      check(core.client.commands.whereType<Command_Edit>()).isEmpty();
      check(editor.body.text).equals('milk');
      await _leave(editor);
    });

    test('a trash another device made is drawn as the lock', () async {
      final core = _Core(body: 'milk');
      final editor = await _opened(core);

      core.trashedAt = 1;
      core.raiseRemoteChange();
      await _settle();

      check(editor.trashed).isTrue();
      check(editor.acceptsEdits).isFalse();
      await _leave(editor);
    });

    test('a restore another device made takes the lock away', () async {
      final core = _Core(body: 'milk')..trashedAt = 1;
      final editor = await _opened(core);

      core.trashedAt = null;
      core.raiseRemoteChange();
      await _settle();
      _types(editor, 'milk!', caret: 5);
      await _settle();

      check(editor.acceptsEdits).isTrue();
      check(
        _edits(core),
      ).deepEquals([const Operation.insertText(at: 4, text: '!')]);
      await _leave(editor);
    });

    test(
      'the lock waits for the keystrokes in flight to be answered',
      () async {
        final core = _Core(body: 'milk');
        final editor = await _opened(core);
        core.withholds((command) => command is Command_Edit);
        _types(editor, 'milk!', caret: 5);
        core.body = 'milk!';

        core.trashedAt = 1;
        core.raiseRemoteChange();
        await _settle();
        check(editor.acceptsEdits).isTrue();

        core.releaseWhatIsHeld();
        await _settle();
        check(editor.acceptsEdits).isFalse();
        check(editor.body.text).equals('milk!');
        await _leave(editor);
      },
    );

    test('a repaint that reads the trash does not lock ahead of the '
        'keystrokes in flight', () async {
      final core = _Core(body: 'milk');
      final editor = await _opened(core);
      core.withholds((command) => command is Command_Edit);
      _types(editor, 'milk!', caret: 5);
      core
        ..body = 'milk!'
        ..trashedAt = 1;
      core.raiseRemoteChange();

      // The pin answers behind the held keystroke, as over the bridge.
      final pinned = editor.setPinned(pinned: true);
      await _settle();
      check(editor.acceptsEdits).isTrue();

      core.releaseWhatIsHeld();
      await pinned;
      await _settle();
      check(editor.acceptsEdits).isFalse();
      await _leave(editor);
    });

    test('a keystroke the core refuses because the note is already trashed '
        "is dropped, and the field returns to the note's text", () async {
      final core = _Core(body: 'milk');
      final editor = await _opened(core);
      core.trashedAt = 1;
      core.refusesTheNextEdit(const Failure.noteInTrash(noteId: _noteId));

      _types(editor, 'milk!', caret: 5);
      await _settle();

      check(editor.body.text).equals('milk');
      check(editor.acceptsEdits).isFalse();
      await _leave(editor);
    });

    test('a value reported after the lock is not sent, and the fields show '
        'the note', () async {
      final core = _Core(body: 'milk')..title = 'Shop';
      final editor = await _opened(core);
      core.trashedAt = 1;
      core.raiseRemoteChange();
      await _settle();
      final sent = core.client.commands.whereType<Command_Edit>().length;

      _types(editor, 'milk!', caret: 5);
      editor.title.value = const TextEditingValue(text: 'Shops');
      await _settle();

      check(core.client.commands.whereType<Command_Edit>()).length.equals(sent);
      check(editor.body.text).equals('milk');
      check(editor.title.text).equals('Shop');
      await _leave(editor);
    });

    test(
      'restoring here takes the lock away and keeps the note open',
      () async {
        final core = _Core(body: 'milk')..trashedAt = 1;
        final editor = await _opened(core);

        await editor.restore();
        await _settle();

        check(editor.acceptsEdits).isTrue();
        check(_closes(core)).equals(0);
        await _leave(editor);
      },
    );

    group('a word the keyboard holds open', () {
      test('does not hold the lock back, and ends at it', () async {
        final core = _Core(body: 'milk');
        final editor = await _opened(core);
        _types(
          editor,
          'milk oat',
          composing: const TextRange(start: 5, end: 8),
        );
        await _settle();

        core
          ..body = 'milk oat'
          ..trashedAt = 1;
        core.raiseRemoteChange();
        await _settle();

        check(editor.acceptsEdits).isFalse();
        check(editor.body.value.text).equals('milk oat');
        check(editor.body.value.composing).equals(TextRange.empty);
        await _leave(editor);
      });

      test('in the title ends at the lock too', () async {
        final core = _Core(body: 'milk');
        final editor = await _opened(core);
        _titles(editor, 'Shop', composing: const TextRange(start: 0, end: 4));
        await _settle();

        core
          ..title = 'Shop'
          ..trashedAt = 1;
        core.raiseRemoteChange();
        await _settle();

        check(editor.title.value.text).equals('Shop');
        check(editor.title.value.composing).equals(TextRange.empty);
        await _leave(editor);
      });

      test('a letter added to it that the core refuses as trashed is '
          "dropped, and the field shows the note's text", () async {
        final core = _Core(body: 'milk');
        final editor = await _opened(core);
        _types(
          editor,
          'milk oat',
          composing: const TextRange(start: 5, end: 8),
        );
        await _settle();
        core
          ..body = 'milk oat'
          ..trashedAt = 1
          ..refusesTheNextEdit(const Failure.noteInTrash(noteId: _noteId));

        _types(
          editor,
          'milk oats',
          composing: const TextRange(start: 5, end: 9),
        );
        await _settle();

        check(editor.acceptsEdits).isFalse();
        check(editor.body.value.text).equals('milk oat');
        check(editor.body.value.composing).equals(TextRange.empty);
        await _leave(editor);
      });

      test('reported after the lock is put back without its region', () async {
        final core = _Core(body: 'milk')..title = 'Shop';
        final editor = await _opened(core);
        core.trashedAt = 1;
        core.raiseRemoteChange();
        await _settle();

        _types(editor, 'milk', composing: const TextRange(start: 0, end: 4));
        _titles(editor, 'Shop', composing: const TextRange(start: 0, end: 4));
        await _settle();

        check(editor.body.value.composing).equals(TextRange.empty);
        check(editor.title.value.composing).equals(TextRange.empty);
        await _leave(editor);
      });
    });
  });

  test('an empty note this screen made is discarded on the way out', () async {
    final core = _Core();
    final editor = OpenNoteEditor(
      core: core.client,
      noteId: _noteId,
      justCreated: true,
    );
    await editor.open();

    check(await editor.leave()).isTrue();
    check(core.client.commands.whereType<Command_Trash>().length).equals(1);
    editor.dispose();
  });

  test('a note that was written to is kept on the way out', () async {
    final core = _Core(body: 'milk');
    final editor = OpenNoteEditor(
      core: core.client,
      noteId: _noteId,
      justCreated: true,
    );
    await editor.open();

    check(await editor.leave()).isFalse();
    check(core.client.commands.whereType<Command_Trash>()).isEmpty();
    editor.dispose();
  });

  group('whitespace is no word on the way out', () {
    test('a new note whose body is only whitespace is discarded', () async {
      final core = _Core(body: ' \n\n\t\u00a0 ');
      final editor = await _made(core);

      check(await editor.leave()).isTrue();
      check(core.client.commands.whereType<Command_Trash>().length).equals(1);
      editor.dispose();
    });

    test('a new note whose title is only spaces is discarded', () async {
      final core = _Core()..title = '   ';
      final editor = await _made(core);

      check(await editor.leave()).isTrue();
      check(core.client.commands.whereType<Command_Trash>().length).equals(1);
      editor.dispose();
    });

    for (final (title, body) in [('', ' \n a \n'), ('  a ', '\n ')]) {
      test('one visible character among whitespace keeps a new note, '
          'with only CloseNote sent (title "$title")', () async {
        final core = _Core(body: body)..title = title;
        final editor = await _made(core);
        final before = core.client.commands.length;

        check(await editor.leave()).isFalse();
        check(_leavingSent(core, before).map(_kind)).deepEquals(['CloseNote']);
        editor.dispose();
      });
    }

    test('a list marker alone is a character, and keeps a new note', () async {
      final core = _Core(body: '• ');
      final editor = await _made(core);
      final before = core.client.commands.length;

      check(await editor.leave()).isFalse();
      check(_leavingSent(core, before).map(_kind)).deepEquals(['CloseNote']);
      editor.dispose();
    });

    test('a note this screen did not make, holding only whitespace, is '
        'closed and kept', () async {
      final core = _Core(body: ' \n ')..title = ' ';
      final editor = await _opened(core);
      final before = core.client.commands.length;

      check(await editor.leave()).isFalse();
      check(_leavingSent(core, before).map(_kind)).deepEquals(['CloseNote']);
      editor.dispose();
    });

    for (final (title, body) in [(' ', ' \na '), (' a', ' \n ')]) {
      test('a new note whose fields show whitespace while the core holds a '
          'character is kept (title "$title")', () async {
        final core = _Core(body: ' \n ')..title = ' ';
        final editor = await _made(core);
        core
          ..title = title
          ..body = body;

        check(await editor.leave()).isFalse();
        check(core.client.commands.whereType<Command_Trash>()).isEmpty();
        check(_closes(core)).equals(1);
        editor.dispose();
      });
    }

    test('a new note of whitespace holding a picture is kept', () async {
      final core = _Core(body: ' \n ');
      final editor = await _made(core);
      await _attaches(editor);

      check(await editor.leave()).isFalse();
      check(core.client.commands.whereType<Command_Trash>()).isEmpty();
      check(_closes(core)).equals(1);
      editor.dispose();
    });
  });

  group('a picture keeps a new note on the way out', () {
    for (final delivery in [Delivery.owed, Delivery.tooLarge]) {
      test('a picture not delivered (${delivery.name}) keeps it', () async {
        final core = _Core()..attachedDelivery = delivery;
        final editor = await _made(core);
        await _attaches(editor);

        check(await editor.leave()).isFalse();
        check(core.client.commands.whereType<Command_Trash>()).isEmpty();
        editor.dispose();
      });
    }

    test('back while the attach is unanswered keeps it once the answer '
        'lands', () async {
      final core = _Core();
      final editor = await _made(core);
      core.withholds((command) => command is Command_Edit);
      final attaching = _attaches(editor);
      await _settle();

      final leaving = editor.leave();
      await _settle();
      core.releaseWhatIsHeld();
      await attaching;

      check(await leaving).isFalse();
      check(core.client.commands.whereType<Command_Trash>()).isEmpty();
      editor.dispose();
    });

    test('while an attach is unanswered nothing is read and nothing '
        'closed; then the note is read, and closed after', () async {
      final core = _Core();
      final editor = await _made(core);
      core.withholds((command) => command is Command_Edit);
      final attaching = _attaches(editor);
      await _settle();
      final before = core.client.commands.length;

      final leaving = editor.leave();
      await _settle();
      check(_leavingSent(core, before)).isEmpty();

      core.releaseWhatIsHeld();
      await attaching;
      await leaving;
      final sent = _leavingSent(core, before).map(_kind).toList();
      check(sent).last.equals('CloseNote');
      check(sent).contains('Note');
      check(_closes(core)).equals(1);
      editor.dispose();
    });

    test('leaving a new note with words sends only CloseNote', () async {
      final core = _Core(body: 'milk');
      final editor = await _made(core);
      final before = core.client.commands.length;

      await editor.leave();

      check(_leavingSent(core, before).map(_kind)).deepEquals(['CloseNote']);
      editor.dispose();
    });

    test('leaving an empty note this screen did not make sends only '
        'CloseNote', () async {
      final core = _Core();
      final editor = await _opened(core);
      final before = core.client.commands.length;

      await editor.leave();

      check(_leavingSent(core, before).map(_kind)).deepEquals(['CloseNote']);
      editor.dispose();
    });

    test('a read the core refuses on the way out trashes nothing', () async {
      final core = _Core();
      final editor = await _made(core);
      core.refusesReads = const Failure.noSuchNote(noteId: _noteId);

      check(await editor.leave()).isFalse();
      check(core.client.commands.whereType<Command_Trash>()).isEmpty();
      editor.dispose();
    });

    test('a read answered otherwise on the way out trashes nothing, and '
        'is logged by its case rather than thrown', () async {
      final records = <LogRecord>[];
      final listening = Logger.root.onRecord.listen(records.add);
      addTearDown(listening.cancel);
      final core = _Core();
      final editor = await _made(core);
      core.answersReadsOtherwise = true;

      check(await editor.leave()).isFalse();

      check(core.client.commands.whereType<Command_Trash>()).isEmpty();
      check(_closes(core)).equals(1);
      final record = records.single;
      check(record.loggerName).equals('OpenNoteEditor');
      check(record.level).equals(Level.SEVERE);
      check(record.error).isA<CoreAnsweredOtherwise>();
      editor.dispose();
    });

    test('CloseNote is sent by leave exactly once, whatever dispose sets '
        'while it reads', () async {
      final core = _Core();
      final editor = await _made(core);
      core.withholds((command) => command is Command_Edit);
      final attaching = _attaches(editor);
      await _settle();

      unawaited(editor.leave());
      editor.dispose();
      await _settle();
      core.releaseWhatIsHeld();
      await attaching;
      await _settle();

      check(_closes(core)).equals(1);
    });
  });

  group('a new note that never opened is discarded unread', () {
    test('a first read refused as a fault, then back: closed and trashed, '
        'with no read, and said to be discarded', () async {
      final core = _Core()..refusesEveryRead(_fault);
      final editor = await _made(core);
      check(editor.isOpen).isFalse();
      final before = core.client.commands.length;

      check(await editor.leave()).isTrue();

      check(
        _leavingSent(core, before).map(_kind),
      ).deepEquals(['CloseNote', 'Trash']);
      editor.dispose();
    });

    test('a trash refused as well, as the core refuses every command once '
        'the account has closed, is not said to be a discard', () async {
      final core = _Core()..refusesEveryRead(const Failure.noAccount());
      final editor = await _made(core);
      core
        ..refusesTheNextOf(_isClose, const Failure.noAccount())
        ..refusesTheNextOf(_isTrash, const Failure.noAccount());
      final before = core.client.commands.length;

      check(await editor.leave()).isFalse();

      check(
        _leavingSent(core, before).map(_kind),
      ).deepEquals(['CloseNote', 'Trash']);
      editor.dispose();
    });

    test('while the first read is out, no pick is held and no picture is '
        'taken, so nothing can have put content into it', () async {
      final core = _Core();
      core.withholds((command) => command is Command_Note);
      final editor = OpenNoteEditor(
        core: core.client,
        noteId: _noteId,
        justCreated: true,
      );
      final opening = editor.open();
      await _settle();

      check(editor.holdLeaveFor(Completer<void>().future)).isFalse();
      await check(_attaches(editor)).throws<NoteTakesNoPictures>();
      check(core.client.commands.whereType<Command_Edit>()).isEmpty();

      core.releaseWhatIsHeld();
      await opening;
      await _leave(editor);
    });

    test('a note this screen did not make, never drawn, is closed and '
        'nothing more', () async {
      final core = _Core()..refusesEveryRead(_fault);
      final editor = await _opened(core);
      check(editor.isOpen).isFalse();
      final before = core.client.commands.length;

      check(await editor.leave()).isFalse();

      check(_leavingSent(core, before).map(_kind)).deepEquals(['CloseNote']);
      editor.dispose();
    });
  });

  test('a drawn empty new note whose trash is refused is not said to be '
      'discarded', () async {
    final core = _Core();
    final editor = await _made(core);
    core.refusesTheNextOf(_isTrash, _fault);
    final before = core.client.commands.length;

    check(await editor.leave()).isFalse();

    check(
      _leavingSent(core, before).map(_kind),
    ).deepEquals(['Note', 'CloseNote', 'Trash']);
    editor.dispose();
  });

  group('leaving waits for a pick the screen holds', () {
    test('no CloseNote is sent until the pick has answered, and its '
        'pictures sent meanwhile reach the core, with no read', () async {
      final core = _Core(body: 'milk');
      final editor = await _opened(core);
      final pick = Completer<void>();
      check(editor.holdLeaveFor(pick.future)).isTrue();
      final before = core.client.commands.length;

      final leaving = editor.leave();
      await _settle();
      check(_leavingSent(core, before)).isEmpty();
      check(await _attaches(editor)).isNull();
      check(await _attaches(editor)).isNull();
      pick.complete();

      check(await leaving).isFalse();
      check(
        _leavingSent(core, before).map(_kind),
      ).deepEquals(['Edit', 'Edit', 'CloseNote']);
      check(core.attachments).length.equals(2);
      editor.dispose();
    });

    test('a new note with no words is read after the pick, and kept with '
        'what it brought', () async {
      final core = _Core();
      final editor = await _made(core);
      final pick = Completer<void>();
      editor.holdLeaveFor(pick.future);

      final leaving = editor.leave();
      await _settle();
      await _attaches(editor);
      pick.complete();

      check(await leaving).isFalse();
      check(core.client.commands.whereType<Command_Trash>()).isEmpty();
      check(_closes(core)).equals(1);
      editor.dispose();
    });

    test('a pick is held while it is out, and said to be', () async {
      final core = _Core(body: 'milk');
      final editor = await _opened(core);
      var told = 0;
      editor.addListener(() => told += 1);
      final pick = Completer<void>();

      editor.holdLeaveFor(pick.future);
      check(editor.bringingPicturesIn).isTrue();
      pick.complete();
      await _settle();

      check(editor.bringingPicturesIn).isFalse();
      check(told).isGreaterOrEqual(2);
      await _leave(editor);
    });

    test('no pick is held once the way out has begun', () async {
      final core = _Core(body: 'milk');
      final editor = await _opened(core);

      await editor.leave();

      check(editor.holdLeaveFor(Completer<void>().future)).isFalse();
      check(editor.bringingPicturesIn).isFalse();
      editor.dispose();
    });

    test('a picture after CloseNote is one the note does not take, never '
        'a StateError', () async {
      final core = _Core(body: 'milk');
      final editor = await _opened(core);
      await editor.leave();

      await check(_attaches(editor)).throws<NoteTakesNoPictures>();
      check(core.client.commands.whereType<Command_Edit>()).isEmpty();
      editor.dispose();
    });

    test('a picture asked for while a new note is read on the way out, '
        'with no pick held, is not taken', () async {
      final core = _Core();
      final editor = await _made(core);
      core.withholds((command) => command is Command_Note);
      final leaving = editor.leave();
      await _settle();

      await check(_attaches(editor)).throws<NoteTakesNoPictures>();
      core.releaseWhatIsHeld();

      check(await leaving).isTrue();
      check(core.client.commands.whereType<Command_Edit>()).isEmpty();
      editor.dispose();
    });

    test('the way out is said the moment it begins', () async {
      final core = _Core(body: 'milk');
      final editor = await _opened(core);
      final pick = Completer<void>();
      editor.holdLeaveFor(pick.future);
      var toldFinishing = false;
      editor.addListener(() => toldFinishing = editor.finishing);

      final leaving = editor.leave();

      check(toldFinishing).isTrue();
      pick.complete();
      await leaving;
      editor.dispose();
    });

    test('a note gone from the account is closed at once, whatever pick '
        'is held', () async {
      final core = _Core(body: 'milk');
      final editor = await _opened(core);
      editor.holdLeaveFor(Completer<void>().future);
      core.purge();
      core.raiseRemoteChange();
      await _settle();

      check(await editor.leave()).isFalse();

      check(_closes(core)).equals(1);
      editor.dispose();
    });
  });

  group('a note gone from the account ends the asking', () {
    test('a pass that purged it is asked about once, and then only '
        'closed', () async {
      final core = _Core(body: 'milk');
      final editor = await _opened(core);
      final before = core.client.commands.length;

      core.purge();
      core.raiseRemoteChange();
      await _settle();

      check(core.goneAnswersLeft).equals(19);
      check(
        _leavingSent(core, before).map(_kind),
      ).deepEquals(['Note', 'OpenNote']);
      check(editor.gone).isTrue();
      check(editor.acceptsEdits).isFalse();
      check(await editor.leave()).isFalse();
      await _settle();
      check(
        _leavingSent(core, before).map(_kind),
      ).deepEquals(['Note', 'OpenNote', 'CloseNote']);
      editor.dispose();
    });

    test('a keystroke queued behind the pass is refused, and the asking '
        'still ends', () async {
      final core = _Core(body: 'milk');
      final editor = await _opened(core);
      // The fake answers as it stands when a command is sent, and the
      // keystroke reaches the core after the pass: so the purge first,
      // and the answer held until the pass has raised what it raises.
      core.withholds((command) => command is Command_Edit);
      core.purge();
      _types(editor, 'milk!', caret: 5);

      core.raiseRemoteChange();
      core.releaseWhatIsHeld();
      await _settle();

      check(core.goneAnswersLeft).equals(19);
      final sent = core.client.commands.map(_kind).toList();
      check(sent.last).equals('OpenNote');
      check(editor.gone).isTrue();
      check(editor.refusedAnAct).isTrue();
      await _leave(editor);
      check(_closes(core)).equals(1);
    });

    test(
      'a caret move refused behind the pass is not something lost',
      () async {
        final core = _Core(body: 'milk');
        final editor = await _opened(core);
        core.withholds((command) => command is Command_Edit);
        core.purge();
        _types(editor, 'milk', caret: 2);

        core.raiseRemoteChange();
        core.releaseWhatIsHeld();
        await _settle();

        check(editor.gone).isTrue();
        check(editor.refusedAnAct).isFalse();
        await _leave(editor);
      },
    );

    test('a first read refused for good ends at once', () async {
      final core = _Core(body: 'milk')..purge();
      final editor = OpenNoteEditor(core: core.client, noteId: _noteId);

      await editor.open();
      await _settle();

      check(core.goneAnswersLeft).equals(19);
      check(core.client.commands.map(_kind)).deepEquals(['OpenNote']);
      check(editor.gone).isTrue();
      check(editor.isOpen).isFalse();
      await _leave(editor);
      check(
        core.client.commands.map(_kind),
      ).deepEquals(['OpenNote', 'CloseNote']);
    });

    test('a repaint that finds it gone ends the same way', () async {
      final core = _Core(body: 'milk');
      final editor = await _opened(core);
      final before = core.client.commands.length;

      core.purge();
      await editor.refresh();
      await _settle();

      check(core.goneAnswersLeft).equals(19);
      check(
        _leavingSent(core, before).map(_kind),
      ).deepEquals(['Note', 'OpenNote']);
      check(editor.gone).isTrue();
      await _leave(editor);
    });

    test('a note this screen made that is gone is closed, not '
        'discarded', () async {
      final core = _Core();
      final editor = await _made(core);
      final before = core.client.commands.length;
      core.purge();
      core.raiseRemoteChange();
      await _settle();

      check(await editor.leave()).isFalse();
      await _settle();

      check(
        _leavingSent(core, before).map(_kind),
      ).deepEquals(['Note', 'OpenNote', 'CloseNote']);
      editor.dispose();
    });

    test('an edit refused and then drawn over is not something lost', () async {
      final core = _Core(body: 'milk');
      final editor = await _opened(core);
      core.refusesTheNextEdit(
        const Failure.viewOutOfDate(noteId: _noteId, view: 0, held: 1),
      );
      _types(editor, 'milk!', caret: 5);
      await _settle();
      check(editor.body.text).equals('milk');

      core.purge();
      core.raiseRemoteChange();
      await _settle();

      check(editor.gone).isTrue();
      check(editor.refusedAnAct).isFalse();
      await _leave(editor);
    });

    test('a repaint or a read for the more sheet asks nothing once '
        'gone', () async {
      final core = _Core(body: 'milk');
      final editor = await _opened(core);
      core.purge();
      core.raiseRemoteChange();
      await _settle();
      check(editor.gone).isTrue();
      final before = core.client.commands.length;

      await editor.refresh();
      check(await editor.readAgain()).isNull();
      await _settle();

      check(core.client.commands.length).equals(before);
      await _leave(editor);
    });

    test('NoSuchNote naming another note leaves this one open', () async {
      final core = _Core(body: 'milk');
      final editor = await _opened(core);
      core.refusesTheNextEdit(const Failure.noSuchNote(noteId: 'note-2'));

      _types(editor, 'milk!', caret: 5);
      await _settle();

      check(editor.gone).isFalse();
      check(editor.acceptsEdits).isTrue();
      check(editor.body.text).equals('milk');
      await _leave(editor);
    });

    test("a pin that finds it gone while the reconcile's read is out "
        'leaves that read undrawn', () async {
      final core = _Core(body: 'milk');
      final editor = await _opened(core);
      core.withholds((command) => command is Command_Note);
      core.body = 'milk and eggs';
      core.raiseRemoteChange();
      await _settle();
      _purgedUnderAPin(core);
      final pinned = editor.setPinned(pinned: true);
      await _settle();
      final before = core.client.commands.length;

      core.releaseWhatIsHeld();
      await pinned;
      await _settle();

      _checkResolvedAfter<Command_SetPinned>(core);
      check(editor.gone).isTrue();
      check(editor.body.text).equals('milk');
      check(editor.shownBody).equals('milk');
      check(editor.pendingReconcile).isNull();
      check(_askedSince(core, before)).isEmpty();
      await _leave(editor);
    });

    test("a burst whose note is found gone while the reconcile's read is "
        'out is not sent again, and the field keeps it', () async {
      final core = _Core(body: 'milk');
      final editor = await _opened(core);
      core
        ..withholds((command) => command is Command_Note)
        ..refusesTheNextEdit(
          const Failure.viewOutOfDate(noteId: _noteId, view: 0, held: 1),
        );
      _types(editor, 'milk!');
      await _settle();
      core.body = 'milk and eggs';
      _purgedUnderAPin(core);
      final pinned = editor.setPinned(pinned: true);
      await _settle();
      final before = core.client.commands.length;

      core.releaseWhatIsHeld();
      await pinned;
      await _settle();

      _checkResolvedAfter<Command_SetPinned>(core);
      check(editor.gone).isTrue();
      check(core.operationsSent).length.equals(1);
      check(editor.body.text).equals('milk!');
      check(editor.shownBody).equals('milk!');
      check(editor.pendingReconcile).isNull();
      check(_askedSince(core, before)).isEmpty();
      await _leave(editor);
    });
  });

  group('a read no second read cures ends the asking', () {
    test('a remote change whose read is refused as a fault is read once, '
        'and the editor takes no edit', () async {
      final core = _Core(body: 'milk');
      final editor = await _opened(core);
      final before = core.client.commands.length;

      core.refusesEveryRead(_fault);
      core.raiseRemoteChange();
      await _settle();

      check(core.readsSince(before)).equals(1);
      check(editor.unreadable).isTrue();
      check(editor.acceptsEdits).isFalse();
      check(editor.pendingReconcile).isNull();
      final edits = core.client.commands.whereType<Command_Edit>().length;
      _types(editor, 'milk!', caret: 5);
      await _settle();
      check(
        core.client.commands.whereType<Command_Edit>(),
      ).length.equals(edits);
      check(editor.body.text).equals('milk');
      check(core.readsSince(before)).equals(1);
      await _leave(editor);
    });

    test('a keystroke refused because the account closed is read once, '
        'and what it carried is said to be lost', () async {
      final core = _Core(body: 'milk');
      final editor = await _opened(core);
      final before = core.client.commands.length;

      core
        ..refusesTheNextEdit(const Failure.noAccount())
        ..refusesEveryRead(const Failure.noAccount());
      _types(editor, 'milk!', caret: 5);
      await _settle();

      check(core.readsSince(before)).equals(1);
      check(editor.readRefusal).isA<Failure_NoAccount>();
      check(editor.refusedAnAct).isTrue();
      check(editor.acceptsEdits).isFalse();
      await _leave(editor);
    });

    test('a first read refused as a fault is sent once, and the note '
        'stays unopened', () async {
      final core = _Core(body: 'milk')..refusesEveryRead(_fault);
      final editor = OpenNoteEditor(core: core.client, noteId: _noteId);

      await editor.open();
      await _settle();

      check(core.client.commands.map(_kind)).deepEquals(['OpenNote', 'Note']);
      check(editor.isOpen).isFalse();
      check(editor.readRefusal).isA<Failure_Internal>();
      await _leave(editor);
    });

    test('a word the keyboard holds open ends at the lock', () async {
      final core = _Core(body: 'milk');
      final editor = await _opened(core);
      _types(editor, 'milk oat', composing: const TextRange(start: 5, end: 8));
      await _settle();

      core.refusesEveryRead(_fault);
      core.raiseRemoteChange();
      await _settle();

      check(editor.unreadable).isTrue();
      check(editor.body.value.text).equals('milk oat');
      check(editor.body.value.composing).equals(TextRange.empty);
      await _leave(editor);
    });

    test('a repaint whose read is refused as a fault asks no other', () async {
      final core = _Core(body: 'milk');
      final editor = await _opened(core);
      final before = core.client.commands.length;

      core.refusesEveryRead(_fault);
      await editor.refresh();
      await _settle();

      check(core.readsSince(before)).equals(1);
      check(editor.unreadable).isTrue();
      await _leave(editor);
    });

    test('a session a reopen did not open is reopened once', () async {
      final core = _Core(body: 'milk');
      final editor = await _opened(core);
      final before = core.client.commands.length;

      core
        ..refusesTheNextEdit(const Failure.noteNotOpen(noteId: _noteId))
        ..refusesEveryRead(const Failure.noteNotOpen(noteId: _noteId));
      _types(editor, 'milk!', caret: 5);
      await _settle();

      check(core.opensSince(before)).equals(1);
      check(core.readsSince(before)).equals(1);
      check(editor.unreadable).isTrue();
      await _leave(editor);
    });

    test('a caret hold refused as a fault asks no read, and the editor '
        'edits on', () async {
      final core = _Core(body: 'milk');
      final editor = await _opened(core);
      final before = core.client.commands.length;

      core.refusesEveryHold(_fault);
      core.raiseRemoteChange();
      await _settle();

      check(core.readsSince(before)).equals(1);
      check(editor.acceptsEdits).isTrue();
      _types(editor, 'milk!', caret: 5);
      await _settle();
      check(
        _edits(core),
      ).deepEquals([const Operation.insertText(at: 4, text: '!')]);
      await _leave(editor);
    });

    test('a caret hold refused on a view the core moved asks the read that '
        'hands the view over', () async {
      final core = _Core(body: 'milk');
      final editor = await _opened(core);
      final before = core.client.commands.length;

      core.refusesEveryHold(
        const Failure.viewOutOfDate(noteId: _noteId, view: 0, held: 1),
        times: 1,
      );
      _types(editor, 'milk', caret: 2);
      await _settle();

      check(core.readsSince(before)).equals(1);
      await _leave(editor);
    });

    test('a caret hold refused at the view the read handed over asks one '
        'read and no more, and the editor takes typing', () async {
      final core = _Core(body: 'milk')..writes = true;
      final editor = await _opened(core);
      final before = core.client.commands.length;

      // A core defect: every hold is refused for the view it names, the
      // one the read has just handed over included.
      core.refusesEveryHold(_heldViewRefused);
      _types(editor, 'milk', caret: 2);
      await _settle();

      check(core.readsSince(before)).equals(1);
      check(editor.acceptsEdits).isTrue();
      _types(editor, 'mi!lk', caret: 3);
      await _settle();
      check(
        _edits(core),
      ).deepEquals([const Operation.insertText(at: 2, text: '!')]);
      check(core.body).equals('mi!lk');
      check(editor.body.text).equals('mi!lk');
      check(core.readsSince(before)).equals(1);
      await _leave(editor);
    });

    test('a caret hold refused as not open while the session stays open '
        'reopens and reads once, and no more', () async {
      final core = _Core(body: 'milk')..writes = true;
      final editor = await _opened(core);
      final before = core.client.commands.length;

      // A core defect: every hold is refused as not open, while the
      // session stays open and its reopen hands the same view back.
      core.refusesEveryHold(const Failure.noteNotOpen(noteId: _noteId));
      _types(editor, 'milk', caret: 2);
      await _settle();

      check(core.opensSince(before)).equals(1);
      check(core.readsSince(before)).equals(1);
      check(editor.acceptsEdits).isTrue();
      _types(editor, 'mi!lk', caret: 3);
      await _settle();
      check(core.body).equals('mi!lk');
      check(core.opensSince(before)).equals(1);
      check(core.readsSince(before)).equals(1);
      await _leave(editor);
    });

    test('a caret hold refused on each of two views the core moved past '
        'asks one read for each', () async {
      final core = _Core(body: 'milk')..writes = true;
      final editor = await _opened(core);
      final before = core.client.commands.length;

      core.retiresAfterTheNextEdit();
      _types(editor, 'milk!');
      await _settle();
      check(core.readsSince(before)).equals(1);
      core.retiresAfterTheNextEdit();
      _types(editor, 'milk!?');
      await _settle();

      check(core.readsSince(before)).equals(2);
      check(core.body).equals('milk!?');
      check(editor.acceptsEdits).isTrue();
      await _leave(editor);
    });

    test('a caret hold refused after a read moved the editor past its '
        'view leaves the next view its own read', () async {
      // The first hold refused as a fault: no caret is held, so a read
      // draws as soon as it is answered, with no ResolveCaret after it.
      final core = _Core(body: 'milk')
        ..writes = true
        ..refusesEveryHold(_fault, times: 1);
      final editor = await _opened(core);
      core
        ..retiresTheViews()
        ..withholds(WithholdingCore.everything);
      core.raiseRemoteChange();
      await _settle();
      // A hold naming view 0, sent while the read is out.
      _types(editor, 'milk', caret: 2);
      await _settle();
      core.client.releaseOldest();
      await _settle();
      // The read drew view 1 before the hold's refusal is handed over.
      check(
        core.client.commands.whereType<Command_HoldCaret>().last.view,
      ).equals(1);
      core.releaseWhatIsHeld();
      await _settle();
      final before = core.client.commands.length;

      core.retiresAfterTheNextEdit();
      _types(editor, 'mi!lk', caret: 3);
      await _settle();

      check(core.readsSince(before)).equals(1);
      check(editor.acceptsEdits).isTrue();
      await _leave(editor);
    });

    test('the first stop is logged once at warning, by its case and '
        'nothing of the note', () async {
      final warnings = _logged(Level.WARNING);
      final core = _Core(body: 'milk')..writes = true;
      final editor = await _opened(core);

      // A core defect, as above.
      core.refusesEveryHold(_heldViewRefused);
      _types(editor, 'milk', caret: 2);
      await _settle();
      _types(editor, 'mi!lk', caret: 3);
      await _settle();

      check(warnings).length.equals(1);
      check(warnings.single.message)
        ..contains('ViewOutOfDate')
        ..not((it) => it.contains('milk'))
        ..not((it) => it.contains('mi!lk'));
      await _leave(editor);
    });

    test('a read that answers after the lock takes it away', () async {
      final core = _Core(body: 'milk')..refusesEveryRead(_fault);
      final editor = OpenNoteEditor(core: core.client, noteId: _noteId);
      await editor.open();
      await _settle();
      check(editor.unreadable).isTrue();

      core.readRefusalsLeft = 0;
      await editor.open();
      await _settle();
      _types(editor, 'milk!', caret: 5);
      await _settle();

      check(editor.unreadable).isFalse();
      check(
        _edits(core),
      ).deepEquals([const Operation.insertText(at: 4, text: '!')]);
      await _leave(editor);
    });

    test("a repaint refused as a fault while the reconcile's read is out "
        'locks, and that read draws nothing', () async {
      final core = _Core(body: 'milk');
      final editor = await _opened(core);
      core.withholds((command) => command is Command_Note);
      core.body = 'milk and eggs';
      core.raiseRemoteChange();
      await _settle();
      // A mark's or a label's repaint, asked after the reconcile's read
      // was answered and before its caret was asked.
      core.refusesEveryRead(_fault);
      final repainted = editor.refresh();
      await _settle();
      final before = core.client.commands.length;

      core.releaseWhatIsHeld();
      await repainted;
      await _settle();

      _checkResolvedAfter<Command_Note>(core);
      check(editor.readRefusal).isA<Failure_Internal>();
      check(editor.refusedAnAct).isFalse();
      _checkKeptAsLocked(editor, 'milk');
      check(core.readsSince(before)).equals(0);
      await _leave(editor);
    });
  });

  group('a core that stops answering after the draw locks the editor', () {
    test('a keystroke whose edit meets it locks the editor, the keystroke '
        'lost, and the next keystroke sends nothing', () async {
      final core = _Core(body: 'milk');
      final editor = await _opened(core);
      core.stopsAnswering(_everyCommand);

      _types(editor, 'milk!', composing: const TextRange(start: 0, end: 5));
      await _settle();

      check(editor.acceptsEdits).isFalse();
      check(editor.trouble).isA<CoreUnavailable>();
      check(editor.refusedAnAct).isTrue();
      check(editor.body.value.composing).equals(TextRange.empty);
      final edits = core.client.commands.whereType<Command_Edit>().length;
      _types(editor, 'milk!?');
      await _settle();
      check(
        core.client.commands.whereType<Command_Edit>(),
      ).length.equals(edits);
      await _leave(editor);
    });

    test('a caret move whose edit meets it locks the editor, and nothing '
        'the person wrote is said lost', () async {
      final core = _Core(body: 'milk');
      final editor = await _opened(core);
      core.stopsAnswering((command) => command is Command_Edit);

      _types(editor, 'milk', caret: 2);
      await _settle();

      check(editor.acceptsEdits).isFalse();
      check(editor.refusedAnAct).isFalse();
      await _leave(editor);
    });

    test("a reconcile whose read meets it locks the editor, and another "
        "device's next edit asks no read", () async {
      final core = _Core(body: 'milk');
      final editor = await _opened(core);
      final before = core.client.commands.length;
      core.stopsAnswering((command) => command is Command_Note);

      core.raiseRemoteChange();
      await _settle();
      core.raiseRemoteChange();
      await _settle();

      check(core.readsSince(before)).equals(1);
      check(editor.acceptsEdits).isFalse();
      check(editor.trouble).isA<CoreUnavailable>();
      check(editor.refusedAnAct).isFalse();
      await _leave(editor);
    });

    test('a reconcile whose read is answered otherwise locks the editor '
        'the same', () async {
      final core = _Core(body: 'milk');
      final editor = await _opened(core);
      core.answersReadsOtherwise = true;

      core.raiseRemoteChange();
      await _settle();

      check(editor.acceptsEdits).isFalse();
      check(editor.trouble).isA<CoreAnsweredOtherwise>();
      await _leave(editor);
    });

    test('a mark that meets it answers, locks the editor and is said '
        'lost', () async {
      final core = _Core(body: 'milk');
      final editor = await _opened(core);
      core.stopsAnswering((command) => command is Command_Edit);

      await editor.toggleMark(Mark.bold);

      check(editor.acceptsEdits).isFalse();
      check(editor.refusedAnAct).isTrue();
      await _leave(editor);
    });

    test('a checklist operation that meets it answers, locks the editor '
        'and is said lost', () async {
      final core = _Core(body: 'milk');
      final editor = await _opened(core);
      core.stopsAnswering((command) => command is Command_Edit);

      await editor.appendItem();

      check(editor.acceptsEdits).isFalse();
      check(editor.refusedAnAct).isTrue();
      await _leave(editor);
    });

    test('an undo that meets it answers, locks the editor and is said '
        'lost', () async {
      final core = _Core(body: 'milk');
      final editor = await _opened(core);
      core.stopsAnswering((command) => command is Command_Undo);

      await editor.undo();

      check(editor.acceptsEdits).isFalse();
      check(editor.refusedAnAct).isTrue();
      await _leave(editor);
    });

    test('a pin that meets it answers, locks the editor and is said '
        'lost', () async {
      final core = _Core(body: 'milk');
      final editor = await _opened(core);
      core.stopsAnswering((command) => command is Command_SetPinned);

      await editor.setPinned(pinned: true);

      check(editor.acceptsEdits).isFalse();
      check(editor.refusedAnAct).isTrue();
      await _leave(editor);
    });

    test('a repaint whose read meets it answers and locks the '
        'editor', () async {
      final core = _Core(body: 'milk');
      final editor = await _opened(core);
      core.stopsAnswering((command) => command is Command_Note);

      await editor.refresh();

      check(editor.acceptsEdits).isFalse();
      await _leave(editor);
    });

    test("the more sheet's read that meets it answers no note and locks "
        'the editor', () async {
      final core = _Core(body: 'milk');
      final editor = await _opened(core);
      core.stopsAnswering((command) => command is Command_Note);

      check(await editor.readAgain()).isNull();

      check(editor.acceptsEdits).isFalse();
      await _leave(editor);
    });

    test("the # picker's read that meets it answers no label and locks "
        'the editor', () async {
      final core = _Core(body: 'milk');
      final editor = await _opened(core);
      core.stopsAnswering((command) => command is Command_LabelsMatching);

      check(await editor.labelsMatching('zur')).isEmpty();

      check(editor.acceptsEdits).isFalse();
      await _leave(editor);
    });

    test('a picture that went on is answered as on, though the read after '
        'it met the stopped core', () async {
      final core = _Core(body: 'milk');
      final editor = await _opened(core);
      core.stopsAnswering((command) => command is Command_Note);

      check(await _attaches(editor)).isNull();

      check(editor.acceptsEdits).isFalse();
      await _leave(editor);
    });

    test('a caret hold that meets it first locks the editor, and the next '
        'keystroke sends nothing', () async {
      final core = _Core(body: 'milk');
      final editor = await _opened(core);
      core.stopsAnswering((command) => command is Command_HoldCaret);

      _types(editor, 'milk', caret: 2);
      await _settle();
      final edits = core.client.commands.whereType<Command_Edit>().length;
      _types(editor, 'mi!lk', caret: 3);
      await _settle();

      check(editor.acceptsEdits).isFalse();
      check(editor.trouble).isA<CoreUnavailable>();
      check(editor.refusedAnAct).isFalse();
      check(
        core.client.commands.whereType<Command_Edit>(),
      ).length.equals(edits);
      await _leave(editor);
    });

    test('a picture whose attach meets it locks the editor, and the pick '
        'is still told', () async {
      final core = _Core(body: 'milk');
      final editor = await _opened(core);
      core.stopsAnswering(
        (command) =>
            command is Command_Edit &&
            command.operation is Operation_AttachPicture,
      );

      await check(_attaches(editor)).throws<CoreUnavailable>();

      check(editor.acceptsEdits).isFalse();
      check(editor.trouble).isA<CoreUnavailable>();
      await _leave(editor);
    });

    test('a caret hold answered otherwise while edits answer locks '
        'nothing, and is logged once at warning', () async {
      final warnings = _logged(Level.WARNING);
      final core = _Core(body: 'milk');
      final editor = await _opened(core);
      core.answersHoldsOtherwise = true;

      _types(editor, 'milk!');
      await _settle();
      _types(editor, 'milk!?');
      await _settle();

      check(editor.acceptsEdits).isTrue();
      check(editor.trouble).isNull();
      check(warnings).length.equals(1);
      check(_edits(core)).length.equals(2);
      await _leave(editor);
    });

    test('the lock is logged once at severe, however many asks meet the '
        'stopped core after it, the way out included', () async {
      final severe = _logged(Level.SEVERE);
      final core = _Core(body: 'milk');
      final editor = await _opened(core);
      core.stopsAnswering(_everyCommand);

      _types(editor, 'milk!');
      await _settle();
      await editor.refresh();
      await editor.readAgain();
      await editor.labelsMatching('zur');
      await _leave(editor);

      check(severe).length.equals(1);
      check(severe.single.error).isA<CoreUnavailable>();
    });

    test("the lock sends nothing more: another device's edit reads "
        'nothing, and a colour writes nothing', () async {
      final core = _Core(body: 'milk');
      final editor = await _opened(core);
      core.stopsAnswering(_everyCommand);
      _types(editor, 'milk!');
      await _settle();
      final before = core.client.commands.length;

      core.raiseRemoteChange();
      await _settle();
      await editor.setColour('#FFF8B8');

      check(core.client.commands.skip(before)).isEmpty();
      await _leave(editor);
    });

    test('a first read that met it and a second that answers leave an '
        'editor that takes edits', () async {
      final core = _Core(body: 'milk');
      core.stopsAnswering((command) => command is Command_Note);
      final editor = OpenNoteEditor(core: core.client, noteId: _noteId);
      await editor.open();
      await _settle();
      check(editor.isOpen).isFalse();

      core.stops = null;
      await editor.open();
      await _settle();

      check(editor.trouble).isNull();
      check(editor.acceptsEdits).isTrue();
      await _leave(editor);
    });

    test("a reconcile's read out when a pin meets it answers on a locked "
        'editor, and draws nothing', () async {
      final core = _Core(body: 'milk');
      final editor = await _opened(core);
      core.withholds((command) => command is Command_Note);
      core.body = 'milk and eggs';
      core.raiseRemoteChange();
      await _settle();
      // Stands for a pin the core answers with what a pin cannot have
      // (CoreAnsweredOtherwise), after which the reconcile's caret still
      // answers: one command kind stops, and the rest answer.
      core.stopsAnswering((command) => command is Command_SetPinned);
      final pinned = editor.setPinned(pinned: true);
      await _settle();
      final before = core.client.commands.length;

      core.releaseWhatIsHeld();
      await pinned;
      await _settle();

      _checkResolvedAfter<Command_SetPinned>(core);
      check(editor.trouble).isA<CoreUnavailable>();
      check(editor.refusedAnAct).isTrue();
      _checkKeptAsLocked(editor, 'milk');
      check(core.readsSince(before)).equals(0);
      await _leave(editor);
    });

    test("a character typed while the reconcile's read is out, its edit "
        'meeting it, leaves no read owed on the locked editor', () async {
      final core = _Core(body: 'milk');
      final editor = await _opened(core);
      core.withholds((command) => command is Command_Note);
      core.body = 'milk and eggs';
      core.raiseRemoteChange();
      await _settle();
      // The typing moves the count the reconcile compares, so the lock
      // is checked before it: a read asked again would be owed for
      // ever, on an editor that never reads again.
      core.stopsAnswering((command) => command is Command_Edit);
      _types(editor, 'milk!');
      await _settle();
      final before = core.client.commands.length;

      core.releaseWhatIsHeld();
      await _settle();

      _checkResolvedAfter<Command_Edit>(core);
      check(editor.trouble).isA<CoreUnavailable>();
      check(editor.refusedAnAct).isTrue();
      _checkKeptAsLocked(editor, 'milk!');
      check(core.readsSince(before)).equals(0);
      await _leave(editor);
    });
  });

  group('a way out the core does not answer throws nothing and locks '
      'nothing', () {
    test('leaving sends one CloseNote, answers no discard, and is logged '
        'once at severe', () async {
      final severe = _logged(Level.SEVERE);
      final core = _Core(body: 'milk');
      final editor = await _opened(core);
      core.stopsAnswering(_everyCommand);

      check(await editor.leave()).isFalse();

      check(_closes(core)).equals(1);
      check(editor.trouble).isNull();
      check(severe).length.equals(1);
      check(severe.single.error).isA<CoreUnavailable>();
      editor.dispose();
    });

    test('a drawn wordless new note left on a stopped core is logged once '
        'at severe, its read and its close together', () async {
      final severe = _logged(Level.SEVERE);
      final core = _Core();
      final editor = await _made(core);
      core.stopsAnswering(_everyCommand);
      final before = core.client.commands.length;

      check(await editor.leave()).isFalse();

      check(
        _leavingSent(core, before).map(_kind),
      ).deepEquals(['Note', 'CloseNote']);
      check(severe).length.equals(1);
      check(severe.single.error).isA<CoreUnavailable>();
      editor.dispose();
    });

    test('a drawn wordless new note whose core stops at the close sends '
        'its trash, and answers no discard', () async {
      final core = _Core();
      final editor = await _made(core);
      core.stopsAnswering(_stopsAt(_isClose));
      final before = core.client.commands.length;

      check(await editor.leave()).isFalse();

      check(
        _leavingSent(core, before).map(_kind),
      ).deepEquals(['Note', 'CloseNote', 'Trash']);
      editor.dispose();
    });

    test('the trash answers not answered, after one CloseNote, and is '
        'logged once', () async {
      final severe = _logged(Level.SEVERE);
      final core = _Core(body: 'milk');
      final editor = await _opened(core);
      core.stopsAnswering(_everyCommand);
      final before = core.client.commands.length;

      check(await editor.trashIt()).equals(WayOutAnswer.notAnswered);
      await editor.leave();

      check(
        _leavingSent(core, before).map(_kind),
      ).deepEquals(['CloseNote', 'Trash']);
      check(editor.unreadable).isFalse();
      check(severe).length.equals(1);
      editor.dispose();
    });

    test('a delete forever answers not answered, after one '
        'CloseNote', () async {
      final core = _Core(body: 'milk')..trashedAt = 1;
      final editor = await _opened(core);
      core.stopsAnswering(_everyCommand);
      final before = core.client.commands.length;

      check(await editor.deleteForever()).equals(WayOutAnswer.notAnswered);
      await editor.leave();

      final sent = _leavingSent(core, before);
      check(sent).length.equals(2);
      check(sent.first).isA<Command_CloseNote>();
      check(sent.last).isA<Command_DeleteForever>();
      check(editor.unreadable).isFalse();
      editor.dispose();
    });

    test('a restore answers not answered, and locks as a button '
        'does', () async {
      final core = _Core(body: 'milk')..trashedAt = 1;
      final editor = await _opened(core);
      core.stopsAnswering(_everyCommand);

      check(await editor.restore()).equals(WayOutAnswer.notAnswered);

      check(editor.trouble).isA<CoreUnavailable>();
      await _leave(editor);
    });

    test('a restore on an editor the core stopped under before answers '
        'not answered, and sends no Restore', () async {
      final core = _Core(body: 'milk')..trashedAt = 1;
      final editor = await _opened(core);
      core.stopsAnswering(_everyCommand);
      core.raiseRemoteChange();
      await _settle();
      check(editor.trouble).isA<CoreUnavailable>();

      check(await editor.restore()).equals(WayOutAnswer.notAnswered);

      check(core.client.commands.whereType<Command_Restore>()).isEmpty();
      await _leave(editor);
    });

    test('a restore the core took answers taken, though the read after it '
        'met a core that had stopped', () async {
      final core = _Core(body: 'milk')..trashedAt = 1;
      final editor = await _opened(core);
      core.stopsAnswering(_stopsAt((command) => command is Command_Note));

      check(await editor.restore()).equals(WayOutAnswer.taken);

      check(editor.trouble).isA<CoreUnavailable>();
      await _leave(editor);
    });

    test('a trash the core refuses answers refused', () async {
      final core = _Core(body: 'milk');
      final editor = await _opened(core);
      core.refusesTheNextOf(_isTrash, _fault);

      check(await editor.trashIt()).equals(WayOutAnswer.refused);

      editor.dispose();
    });

    test('a delete forever the core refuses answers refused', () async {
      final core = _Core(body: 'milk')..trashedAt = 1;
      final editor = await _opened(core);
      core.refusesTheNextOf(
        (command) => command is Command_DeleteForever,
        _fault,
      );

      check(await editor.deleteForever()).equals(WayOutAnswer.refused);

      editor.dispose();
    });

    test('a restore the core refuses answers refused', () async {
      final core = _Core(body: 'milk')..trashedAt = 1;
      final editor = await _opened(core);
      core.refusesTheNextOf((command) => command is Command_Restore, _fault);

      check(await editor.restore()).equals(WayOutAnswer.refused);

      await _leave(editor);
    });
  });

  group('a write the core will not store locks the editor', () {
    test('a keystroke refused as a fault locks the editor, keeps what was '
        'typed, and sends nothing more', () async {
      final core = _Core(body: 'milk');
      final editor = await _opened(core);
      final before = core.client.commands.length;

      core.refusesTheNextEdit(_fault);
      _types(editor, 'milk!', composing: const TextRange(start: 0, end: 5));
      await _settle();

      check(editor.acceptsEdits).isFalse();
      check(editor.writeRefusal).isA<Failure_Internal>();
      check(editor.refusedAnAct).isTrue();
      check(editor.body.text).equals('milk!');
      check(editor.body.value.composing).equals(TextRange.empty);
      check(core.readsSince(before)).equals(0);
      final edits = _edits(core).length;
      _types(editor, 'milk!?');
      await _settle();
      check(_edits(core)).length.equals(edits);
      check(editor.body.text).equals('milk!');
      check(core.readsSince(before)).equals(0);
      await _leave(editor);
    });

    test('a title character refused as a fault locks the editor, and the '
        'title keeps it', () async {
      final core = _Core(body: 'milk')..title = 'Shopping';
      final editor = await _opened(core);
      final before = core.client.commands.length;

      core.refusesTheNextEdit(_fault);
      _titles(editor, 'Shopping!');
      await _settle();

      check(editor.acceptsEdits).isFalse();
      check(editor.refusedAnAct).isTrue();
      check(editor.title.text).equals('Shopping!');
      check(core.readsSince(before)).equals(0);
      await _leave(editor);
    });

    test('a checklist row refused as a fault locks the editor, and the row '
        'keeps it', () async {
      final core = _Core(body: 'milk\nbread')..checklist = true;
      final editor = await _opened(core);
      final before = core.client.commands.length;

      core.refusesTheNextEdit(_fault);
      _typesInRow(editor.rows[0]!, 'milk!');
      await _settle();

      check(editor.acceptsEdits).isFalse();
      check(editor.refusedAnAct).isTrue();
      check(editor.rows[0]!.controller.text).equals('milk!');
      check(core.readsSince(before)).equals(0);
      await _leave(editor);
    });

    test('a mark refused as a fault answers, locks the editor and is said '
        'lost', () async {
      final core = _Core(body: 'milk');
      final editor = await _opened(core);

      core.refusesTheNextEdit(_fault);
      await editor.toggleMark(Mark.bold);

      check(editor.acceptsEdits).isFalse();
      check(editor.writeRefusal).isA<Failure_Internal>();
      check(editor.refusedAnAct).isTrue();
      await _leave(editor);
    });

    test('a checklist operation refused as a fault answers, locks the '
        'editor and is said lost', () async {
      final core = _Core(body: 'milk');
      final editor = await _opened(core);
      final before = core.client.commands.length;

      core.refusesTheNextEdit(_fault);
      await editor.appendItem();
      await _settle();

      check(editor.acceptsEdits).isFalse();
      check(editor.refusedAnAct).isTrue();
      check(core.readsSince(before)).equals(0);
      await _leave(editor);
    });

    test('an undo refused as a fault answers, locks the editor, reads '
        'nothing and is said lost', () async {
      final core = _Core(body: 'milk');
      final editor = await _opened(core);
      final before = core.client.commands.length;

      core.refusesTheNextOf((command) => command is Command_Undo, _fault);
      await editor.undo();
      await _settle();

      check(editor.acceptsEdits).isFalse();
      check(editor.refusedAnAct).isTrue();
      check(core.readsSince(before)).equals(0);
      await _leave(editor);
    });

    test('a pin refused as a fault answers, locks the editor, reads '
        'nothing and is said lost', () async {
      final core = _Core(body: 'milk');
      final editor = await _opened(core);
      final before = core.client.commands.length;

      core.refusesTheNextOf((command) => command is Command_SetPinned, _fault);
      await editor.setPinned(pinned: true);
      await _settle();

      check(editor.acceptsEdits).isFalse();
      check(editor.refusedAnAct).isTrue();
      check(core.readsSince(before)).equals(0);
      await _leave(editor);
    });

    test("a picture's attach refused as a fault is answered to the pick, "
        'and locks the editor', () async {
      final core = _Core(body: 'milk');
      final editor = await _opened(core);
      final before = core.client.commands.length;

      core.refusesTheNextEdit(_fault);
      check(await _attaches(editor)).isA<Failure_Internal>();
      await _settle();

      check(editor.acceptsEdits).isFalse();
      check(editor.refusedAnAct).isTrue();
      check(core.readsSince(before)).equals(0);
      await _leave(editor);
    });

    test('a caret move refused as a fault locks the editor with nothing '
        'said lost', () async {
      final core = _Core(body: 'milk');
      final editor = await _opened(core);

      core.refusesTheNextEdit(_fault);
      _types(editor, 'milk', caret: 2);
      await _settle();

      check(editor.acceptsEdits).isFalse();
      check(editor.refusedAnAct).isFalse();
      await _leave(editor);
    });

    test('a keystroke in flight behind the refused one, taken or refused '
        'too, leaves the lock as it is and sends nothing more', () async {
      for (final second in [null, _fault]) {
        final core = _Core(body: 'milk');
        final editor = await _opened(core);
        final before = core.client.commands.length;
        core.refusesTheNextOf((command) => command is Command_Edit, _fault);
        if (second != null) {
          core.refusesTheNextOf((command) => command is Command_Edit, second);
        }
        core.withholds((command) => command is Command_Edit);

        _types(editor, 'milk!');
        _types(editor, 'milk!?');
        await _settle();
        core.releaseWhatIsHeld();
        await _settle();

        check(editor.acceptsEdits).isFalse();
        check(editor.body.text).equals('milk!?');
        check(_edits(core)).length.equals(2);
        check(core.readsSince(before)).equals(0);
        await _leave(editor);
      }
    });

    test('a read in flight when a button act locks the editor neither '
        'takes the lock away nor draws its answer', () async {
      final core = _Core(body: 'milk');
      final editor = await _opened(core);
      core
        ..refusesTheNextOf((command) => command is Command_SetPinned, _fault)
        ..withholds((command) => command is Command_SetPinned);
      final pinned = editor.setPinned(pinned: true);
      await _settle();
      // Another device's edit while the pin is out: its read goes out
      // behind the pin, so it is in flight when the pin's refusal locks
      // the editor.
      core.body = 'milk and eggs';
      core.raiseRemoteChange();
      await _settle();

      core.releaseWhatIsHeld();
      await pinned;
      await _settle();

      check(editor.unreadable).isTrue();
      check(editor.refusedAnAct).isTrue();
      check(editor.body.text).equals('milk');
      check(editor.shownBody).equals('milk');
      await _leave(editor);
    });

    test('a refusal no case here names locks the same', () async {
      final core = _Core(body: 'milk');
      final editor = await _opened(core);
      final before = core.client.commands.length;

      core.refusesTheNextEdit(const Failure.offline());
      _types(editor, 'milk!');
      await _settle();

      check(editor.acceptsEdits).isFalse();
      check(editor.writeRefusal).isA<Failure_Offline>();
      check(editor.body.text).equals('milk!');
      check(core.readsSince(before)).equals(0);
      await _leave(editor);
    });

    test('a keystroke refused for what a read cures is read, and the '
        'editor takes the note the read draws', () async {
      for (final failure in const [
        Failure.viewOutOfDate(noteId: _noteId, view: 0, held: 1),
        Failure.noteNotOpen(noteId: _noteId),
        Failure.offsetOutOfRange(at: 9, end: 9, length: 4),
        Failure.noteInTrash(noteId: _noteId),
      ]) {
        final inTrash = failure is Failure_NoteInTrash;
        final core = _Core(body: 'milk');
        final editor = await _opened(core);
        final before = core.client.commands.length;

        // The core refuses NoteInTrash because the note is in the
        // trash, so the read that follows says so.
        core
          ..refusesTheNextEdit(failure)
          ..trashedAt = inTrash ? 1 : null;
        _types(editor, 'milk!');
        await _settle();

        check(core.readsSince(before)).isGreaterThan(0);
        check(editor.unreadable).isFalse();
        check(editor.writeRefusal).isNull();
        check(editor.trashed).equals(inTrash);
        check(editor.acceptsEdits).equals(!inTrash);
        await _leave(editor);
      }
    });

    test('a resend refused as a fault locks the editor, and nothing is '
        'sent again', () async {
      final core = _Core(body: 'Oat milk')..writes = true;
      final editor = await _opened(core);
      core.retiresTheViews();

      _types(editor, 'Oat milk!');
      core.refusesTheNextEdit(_fault);
      await _settle();

      check(core.operationsSent).length.equals(2);
      check(editor.acceptsEdits).isFalse();
      check(editor.body.text).equals('Oat milk!');
      check(editor.takeUnplacedTyping()).isNull();
      await _leave(editor);
    });

    test('a burst in which one keystroke is refused as a fault and the '
        'rest for their view locks, and the field keeps all of it', () async {
      const retired = Failure.viewOutOfDate(noteId: _noteId, view: 0, held: 1);
      for (final (first, then) in const [
        (_fault, retired),
        (retired, _fault),
      ]) {
        final core = _Core(body: 'Oat milk');
        final editor = await _opened(core);
        final before = core.client.commands.length;
        bool isEdit(Command command) => command is Command_Edit;
        core
          ..refusesTheNextOf(isEdit, first)
          ..refusesTheNextOf(isEdit, then)
          ..refusesTheNextOf(isEdit, retired);

        _types(editor, 'Oat milk!');
        _types(editor, 'Oat milk!?');
        _types(editor, 'Oat milk!?.');
        await _settle();

        check(editor.acceptsEdits).isFalse();
        check(editor.body.text).equals('Oat milk!?.');
        check(editor.shownBody).equals('Oat milk!?.');
        check(core.readsSince(before)).equals(0);
        check(_edits(core)).length.equals(3);
        check(editor.takeUnplacedTyping()).isNull();
        await _leave(editor);
      }
    });

    test('the lock is logged once at severe, by its case and without the '
        "core's message", () async {
      final severe = _logged(Level.SEVERE);
      final core = _Core(body: 'milk');
      final editor = await _opened(core);
      bool isEdit(Command command) => command is Command_Edit;
      core
        ..refusesTheNextOf(isEdit, _fault)
        ..refusesTheNextOf(isEdit, _fault)
        ..withholds(isEdit);

      _types(editor, 'milk!');
      _types(editor, 'milk!?');
      core.releaseWhatIsHeld();
      await _settle();

      check(severe).length.equals(1);
      check(severe.single.message)
        ..contains('Internal')
        ..not((it) => it.contains('a record would not read'));
      check(severe.single.error).isNull();
      await _leave(editor);
    });
  });

  test('the fake refuses a Trash, Restore or DeleteForever naming another '
      'note, as the core does', () async {
    final core = _Core()..trashedAt = 1;
    const other = 'note-2';

    final answers = [
      for (final command in const [
        Command.trash(noteId: other),
        Command.restore(noteId: other),
        Command.deleteForever(noteId: other),
      ])
        await core.client.send(command).reply,
    ];

    check(answers).deepEquals([
      for (var i = 0; i < 3; i++)
        const Reply.refused(failure: Failure.noSuchNote(noteId: other)),
    ]);
  });
}

/// A refusal no read cures: a record that would not read.
const _fault = Failure.internal(message: 'a record would not read');

/// What a core with a defect answers a hold naming view 0, the view
/// every read of [_Core] hands over until a test moves it: refused, as
/// no correct core refuses the view it holds.
const _heldViewRefused = Failure.viewOutOfDate(
  noteId: _noteId,
  view: 0,
  held: 0,
);

/// What every command answers once the actor's thread is gone.
const _stopped = CoreUnavailable(
  kind: CoreUnavailableKind.stopped,
  message: 'the thread that owned the session is gone',
);

/// Every command: a stopped core answers none, `CloseNote` included.
bool _everyCommand(Command command) => true;

/// The core stops at the first command [first] matches and answers
/// nothing from then on, as a stopped actor answers no later command.
bool Function(Command) _stopsAt(bool Function(Command) first) {
  var stopped = false;
  return (command) => stopped = stopped || first(command);
}

bool _isClose(Command command) => command is Command_CloseNote;

bool _isTrash(Command command) => command is Command_Trash;

/// The editor's own log records at [level], from now until the test
/// ends.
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

// -------------------------------------------------------------------
// What a test drives the editor with
// -------------------------------------------------------------------

List<Operation> _edits(_Core core) => core.client.commands
    .whereType<Command_Edit>()
    .map((edit) => edit.operation)
    .where((operation) => operation is! Operation_CaretMoved)
    .toList();

List<int> _editViews(_Core core) => core.client.commands
    .whereType<Command_Edit>()
    .map((edit) => edit.view)
    .toList();

int _closes(_Core core) =>
    core.client.commands.whereType<Command_CloseNote>().length;

/// The order a late read rests on: the reconcile's last `ResolveCaret`
/// was sent after the last command of kind [T], so the answer to that
/// command, which locks, lands before the read's last answer.
void _checkResolvedAfter<T extends Command>(_Core core) {
  final sent = core.client.commands;
  check(
    sent.lastIndexWhere((command) => command is Command_ResolveCaret),
  ).isGreaterThan(sent.lastIndexWhere((command) => command is T));
}

/// A pass purges the note after the reconcile's read was answered, and
/// the pin that follows is refused as the core refuses an act on a note
/// it no longer holds.
void _purgedUnderAPin(_Core core) {
  core
    ..purge()
    ..refusesTheNextOf(
      (command) => command is Command_SetPinned,
      const Failure.noSuchNote(noteId: _noteId),
    );
}

/// What the editor asked since the first [before] commands, the
/// reconcile's own caret aside: what a draw or a resend would send.
List<Command> _askedSince(_Core core, int before) => [
  for (final command in core.client.commands.skip(before))
    if (command is! Command_ResolveCaret) command,
];

/// The editor as the lock left it: locked, owing no read, the body
/// showing [body] and the title empty.
void _checkKeptAsLocked(OpenNoteEditor editor, String body) {
  check(editor.unreadable).isTrue();
  check(editor.acceptsEdits).isFalse();
  check(editor.body.text).equals(body);
  check(editor.shownBody).equals(body);
  check(editor.title.text).equals('');
  check(editor.pendingReconcile).isNull();
}

Future<OpenNoteEditor> _opened(_Core core) async {
  final editor = OpenNoteEditor(core: core.client, noteId: _noteId);
  await editor.open();
  await _settle();
  return editor;
}

/// An editor over a note its screen has just made.
Future<OpenNoteEditor> _made(_Core core) async {
  final editor = OpenNoteEditor(
    core: core.client,
    noteId: _noteId,
    justCreated: true,
  );
  await editor.open();
  await _settle();
  return editor;
}

Future<Failure?> _attaches(OpenNoteEditor editor) => editor.attachPicture(
  bytes: Uint8List(1),
  width: 4,
  height: 3,
  mime: 'image/jpeg',
);

/// The commands sent since the first [before] of them.
List<Command> _leavingSent(_Core core, int before) =>
    core.client.commands.skip(before).toList();

/// A command by its case, as a test compares a sequence of them.
String _kind(Command command) => switch (command) {
  Command_Note() => 'Note',
  Command_OpenNote() => 'OpenNote',
  Command_CloseNote() => 'CloseNote',
  Command_Edit() => 'Edit',
  Command_HoldCaret() => 'HoldCaret',
  Command_Trash() => 'Trash',
  _ => command.runtimeType.toString(),
};

Future<void> _leave(OpenNoteEditor editor) async {
  await editor.leave();
  await _settle();
  editor.dispose();
}

/// One value from the platform, as a text field reports it.
void _types(
  OpenNoteEditor editor,
  String text, {
  int? caret,
  TextRange composing = TextRange.empty,
}) {
  editor.body.value = TextEditingValue(
    text: text,
    selection: TextSelection.collapsed(offset: caret ?? text.length),
    composing: composing,
  );
}

/// One value from the platform, as a row's field reports it.
void _typesInRow(RowField row, String text) {
  row.controller.value = TextEditingValue(
    text: text,
    selection: TextSelection.collapsed(offset: text.length),
  );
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

/// Every text [field] holds from now on, one entry per change, so a
/// test can say what no frame drew.
List<String> _textsOf(TextEditingController field) {
  final seen = <String>[];
  field.addListener(() => seen.add(field.text));
  return seen;
}

/// One value from the platform, as the title field reports it.
void _titles(
  OpenNoteEditor editor,
  String text, {
  TextRange composing = TextRange.empty,
}) {
  editor.title.value = TextEditingValue(
    text: text,
    selection: TextSelection.collapsed(offset: text.length),
    composing: composing,
  );
}

/// Lets every microtask and every zero-delay timer the editor started
/// run. Nothing here awaits the core, so there is no future to await.
Future<void> _settle() async {
  for (var turn = 0; turn < 12; turn++) {
    await Future<void>.delayed(Duration.zero);
  }
}

/// What [OpenNoteEditor.takeUnplacedTyping] hands over for [typed]
/// over a note that moved under it.
UnplacedTyping _moved(String typed) => (typed: typed, noteMoved: true);

/// As [_moved], over a note that did not move: the resend's bound.
UnplacedTyping _unmoved(String typed) => (typed: typed, noteMoved: false);

/// The core a test writes, over the one shared fake.
///
/// The shared [FakeCoreClient] answers what this closure says, and the
/// shared [WithholdingCore] over it holds what a test asks it to.
final class _Core {
  _Core({this.body = ''}) {
    final answering = FakeCoreClient(answering: _answer);
    client = WithholdingCore(answering);
  }

  late final WithholdingCore<FakeCoreClient> client;

  String body;
  var title = '';

  /// The trash stamp the next read answers; a restore clears it.
  int? trashedAt;

  /// What the core would answer as the view of [body]: the count of
  /// changes this shell has not drawn.
  var view = 0;
  var automaticEdits = false;

  /// Where an edit says the caret went: the real core's answer
  /// ([answeredCaret]) unless a test says otherwise for the operations
  /// it is about.
  int? Function(Operation operation) caretFor = answeredCaret;
  int? resolvesTo;
  var opens = 0;
  var holds = 0;
  Failure? _refusal;

  /// The pictures the next read answers. An attach puts one on, marked
  /// [attachedDelivery]; a remove takes it off.
  var attachments = <CardAttachment>[];
  var attachedDelivery = Delivery.delivered;

  /// What every `Note` read is refused with, from when it is set: the
  /// note is gone.
  Failure? refusesReads;

  /// Whether every `Note` read is answered with a reply no read can
  /// have, from when it is set.
  var answersReadsOtherwise = false;

  /// Whether every `HoldCaret` is answered with a reply no hold can
  /// have, from when it is set.
  var answersHoldsOtherwise = false;

  /// Whether a session holds the note. The core answers no read of a
  /// note no session holds, and neither does this.
  var _held = false;

  /// Whether the core writes the text operations it takes into [body]
  /// and [title], and refuses what the real one refuses an editor
  /// drawing a view it no longer holds: an edit or a hold naming a view
  /// below [floor] is `ViewOutOfDate`, and one reaching a closed
  /// session is `NoteNotOpen`. Off, every edit is taken and the text is
  /// what the test sets.
  var writes = false;

  /// The lowest view the note's log holds (`Editors.floor`).
  var floor = 0;

  /// Whether the next `OpenNote` makes the note's log again at a new
  /// floor, as the core's does for a note no session held.
  var _retiresOnOpen = false;

  /// Whether a read answers the body as a checklist, one unticked row
  /// per line.
  var checklist = false;

  /// What a close and reopen, a `Start` or a fork reset does to the
  /// views drawn so far: none holds again, and the next read hands over
  /// one that does. The text stays unless the test moves it.
  void retiresTheViews() {
    floor = view + 1;
    view = floor;
  }

  /// The session closed under the editor, as a `CloseNote` from any
  /// screen leaves it (the copy review closes every note it opened as it
  /// goes and never sends a close later): every edit is refused
  /// `NoteNotOpen` until the note is opened again, which retires every
  /// view drawn before.
  void closesTheSession() {
    _held = false;
    _retiresOnOpen = true;
  }

  /// The views retire right after the next edit is taken: a pass that
  /// lands between two operations of one value.
  void retiresAfterTheNextEdit() => _retiresAfterAnEdit = true;
  var _retiresAfterAnEdit = false;

  /// Every operation sent, taken or refused, in order, caret moves
  /// left out.
  List<Operation> get operationsSent => [
    for (final edit in client.commands.whereType<Command_Edit>())
      if (edit.operation is! Operation_CaretMoved) edit.operation,
  ];

  /// Whether the note has been deleted for good, from [purge] on. As
  /// the core does, the pass that pulled the purge drops the session,
  /// so a read, a keystroke or a caret is refused as not open, and
  /// opening the note again is refused `NoSuchNote`.
  var _purged = false;

  /// How many more `NoSuchNote` refusals opening a purged note gets.
  /// A bound, not a behaviour: an editor that kept asking fails on the
  /// count instead of spinning the test for ever. Past it the note
  /// opens and its read answers a reply no read can have, which ends
  /// any loop as trouble.
  var goneAnswersLeft = 20;

  /// What a pass pulling another device's delete-forever does to the
  /// note: gone, and its session with it.
  void purge() {
    _purged = true;
    _held = false;
  }

  /// Refuses the next edit with [failure]. With [movingTheBodyTo], the
  /// body is that text from the refusal on, under the same view: text
  /// that moved while the refused edit was out.
  void refusesTheNextEdit(Failure failure, {String? movingTheBodyTo}) {
    _refusal = failure;
    _bodyOnRefusal = movingTheBodyTo;
  }

  String? _bodyOnRefusal;

  /// Refusals for the next commands [which] matches, one each, in the
  /// order they were set and ahead of everything else this answers: an
  /// undo or a pin refused, or one burst refused for two reasons.
  void refusesTheNextOf(
    bool Function(Command command) which,
    Failure failure,
  ) => _refusals.add((which: which, failure: failure));

  final _refusals = <({bool Function(Command) which, Failure failure})>[];

  Reply? _refusedInTurn(Command command) {
    if (_refusals.firstOrNull case final next? when next.which(command)) {
      _refusals.removeAt(0);
      return Reply.refused(failure: next.failure);
    }
    return null;
  }

  Failure? _readRefusal;
  Failure? _holdRefusal;

  /// How many more `Note` reads, and `HoldCaret`s, the refusal set by
  /// [refusesEveryRead] and [refusesEveryHold] gets. A bound, not a
  /// behaviour, as [goneAnswersLeft] is: an editor that asks again
  /// fails on the count, and past it the core answers, which ends any
  /// loop.
  var readRefusalsLeft = 0;
  var holdRefusalsLeft = 0;

  /// Every `Note` read of a note a session holds is refused with
  /// [failure] from now on — for ever, as far as the editor can tell.
  void refusesEveryRead(Failure failure) {
    _readRefusal = failure;
    readRefusalsLeft = _forever;
  }

  /// Every `HoldCaret` is refused with [failure] from now on.
  void refusesEveryHold(Failure failure, {int times = _forever}) {
    _holdRefusal = failure;
    holdRefusalsLeft = times;
  }

  static const _forever = 20;

  /// The `Note` reads and the `OpenNote`s sent since the first [before]
  /// commands.
  int readsSince(int before) =>
      client.commands.skip(before).whereType<Command_Note>().length;

  int opensSince(int before) =>
      client.commands.skip(before).whereType<Command_OpenNote>().length;

  Reply? _refusedRead() {
    final refusal = _readRefusal;
    if (refusal == null || readRefusalsLeft == 0) {
      return null;
    }
    readRefusalsLeft -= 1;
    return Reply.refused(failure: refusal);
  }

  Reply? _refusedHold() {
    final refusal = _holdRefusal;
    if (refusal == null || holdRefusalsLeft == 0) {
      return null;
    }
    holdRefusalsLeft -= 1;
    return Reply.refused(failure: refusal);
  }

  void withholds(bool Function(Command command) which) =>
      client.withholds = which;

  void releaseWhatIsHeld() => client.release();

  void raiseRemoteChange() => client.inner.raise(
    const CoreEvent.noteChanged(noteId: _noteId, origin: Origin.remote()),
  );

  void _pictures(Operation operation) {
    switch (operation) {
      case Operation_AttachPicture(:final width, :final height):
        attachments = [
          ...attachments,
          pictureOf(
            'picked-${attachments.length}',
            width: width,
            height: height,
            delivery: attachedDelivery,
          ),
        ];
      case Operation_RemoveAttachment(:final hash):
        attachments = [
          for (final each in attachments)
            if (each.hash != hash) each,
        ];
      default:
        break;
    }
  }

  static const _notOpen = Reply.refused(
    failure: Failure.noteNotOpen(noteId: _noteId),
  );

  /// Which commands meet a core whose actor has stopped, from when it
  /// is set: each throws `CoreUnavailable(stopped)` where its reply
  /// would be, as the bridge's typed calls meet it. Null answers all.
  bool Function(Command command)? stops;

  void stopsAnswering(bool Function(Command command) which) => stops = which;

  /// An edit or a hold the core refuses before it looks at the
  /// operation: the session is closed, or the view is retired
  /// (`Application::edit`, `hold_caret`).
  Reply? _refusedAsTheCoreRefuses(Command command) {
    final int named;
    switch (command) {
      case Command_Edit(:final view) || Command_HoldCaret(:final view):
        named = view;
      default:
        return null;
    }
    if (!_held) {
      return _notOpen;
    }
    if (named < floor) {
      return Reply.refused(
        failure: Failure.viewOutOfDate(
          noteId: _noteId,
          view: named,
          held: view,
        ),
      );
    }
    return null;
  }

  /// Writes a text operation the core took, counted in scalars.
  void _write(Operation operation) {
    switch (operation) {
      case Operation_InsertText(:final at, :final text):
        body = _spliced(body, at, at, text);
      case Operation_SplitLine(:final at):
        body = _spliced(body, at, at, '\n');
      case Operation_DeleteText(:final at, :final end):
        body = _spliced(body, at, end, '');
      case Operation_Backspace(:final caret):
        body = _spliced(body, caret - 1, caret, '');
      case Operation_DeleteForward(:final caret):
        body = _spliced(body, caret, caret + 1, '');
      case Operation_TitleInsert(:final at, :final text):
        title = _spliced(title, at, at, text);
      case Operation_TitleDelete(:final at, :final end):
        title = _spliced(title, at, end, '');
      default:
        break;
    }
  }

  static String _spliced(String text, int at, int end, String inserted) {
    final scalars = text.runes.toList();
    return String.fromCharCodes([
      ...scalars.sublist(0, at),
      ...inserted.runes,
      ...scalars.sublist(end),
    ]);
  }

  /// The body as a checklist: every line an unticked row of its own.
  Note _checklistSaying(String text) {
    final lines = text.split('\n');
    return checklistOf(
      [for (final line in lines) lineSaying(line)],
      unchecked: [for (var line = 0; line < lines.length; line++) rowOf(line)],
      title: title,
      view: view,
    );
  }

  Reply _answer(Command command) {
    if (stops case final which? when which(command)) {
      throw _stopped;
    }
    if (_refusedInTurn(command) case final refused?) {
      return refused;
    }
    if (writes) {
      if (_refusedAsTheCoreRefuses(command) case final refused?) {
        return refused;
      }
    }
    switch (command) {
      case Command_OpenNote() when _purged && goneAnswersLeft > 0:
        goneAnswersLeft -= 1;
        return const Reply.refused(
          failure: Failure.noSuchNote(noteId: _noteId),
        );
      case Command_OpenNote():
        opens += 1;
        _held = true;
        if (_retiresOnOpen) {
          _retiresOnOpen = false;
          retiresTheViews();
        }
        return const Reply.done();
      case Command_Note() when _purged && _held:
        return const Reply.done();
      case Command_Edit() || Command_HoldCaret() when _purged && !_held:
        return _notOpen;
      case Command_CloseNote():
        _held = false;
        return const Reply.done();
      case Command_Note() when !_held:
        return const Reply.refused(
          failure: Failure.noteNotOpen(noteId: _noteId),
        );
      case Command_Note():
        if (_refusedRead() case final refused?) {
          return refused;
        }
        if (refusesReads case final refusal?) {
          return Reply.refused(failure: refusal);
        }
        if (answersReadsOtherwise) {
          return const Reply.done();
        }
        if (checklist) {
          return Reply.noteRead(note: _checklistSaying(body));
        }
        return Reply.noteRead(
          note: noteSaying(
            body,
            title: title,
            view: view,
            trashedAt: trashedAt,
            attachments: attachments,
          ),
        );
      case Command_Trash(:final noteId) ||
              Command_Restore(:final noteId) ||
              Command_DeleteForever(:final noteId)
          when noteId != _noteId:
        return Reply.refused(failure: Failure.noSuchNote(noteId: noteId));
      case Command_Restore():
        trashedAt = null;
        return const Reply.done();
      case Command_Edit(:final operation):
        final refusal = _refusal;
        if (refusal != null) {
          _refusal = null;
          if (_bodyOnRefusal case final moved?) {
            body = moved;
            _bodyOnRefusal = null;
          }
          return Reply.refused(failure: refusal);
        }
        _pictures(operation);
        if (writes) {
          _write(operation);
        }
        if (_retiresAfterAnEdit) {
          _retiresAfterAnEdit = false;
          retiresTheViews();
        }
        return Reply.edited(
          changed: true,
          automatic: automaticEdits,
          caret: caretFor(operation),
          canUndo: true,
          canRedo: false,
        );
      case Command_HoldCaret():
        if (_refusedHold() case final refused?) {
          return refused;
        }
        if (answersHoldsOtherwise) {
          return const Reply.done();
        }
        holds += 1;
        return Reply.caretHeld(anchorId: holds);
      case Command_ResolveCaret():
        final at = resolvesTo;
        return at == null
            ? const Reply.refused(failure: Failure.noSuchAnchor(anchorId: 0))
            : Reply.caretAt(at: at);
      default:
        return const Reply.done();
    }
  }
}

/// The shared fake's record of commands, read through the hold over it.
extension on WithholdingCore<FakeCoreClient> {
  List<Command> get commands => inner.commands;
}
