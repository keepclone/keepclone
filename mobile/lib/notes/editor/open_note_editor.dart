import 'dart:async';
import 'dart:collection';

import 'package:flutter/widgets.dart';
import 'package:keepclone/core/core_bindings.dart';
import 'package:keepclone/core/core_client.dart';
import 'package:keepclone/core/core_editor.dart';
import 'package:keepclone/core/core_notes.dart';

import 'input/body_operations.dart';
import 'input/note_text.dart';
import 'input/scalar_offsets.dart';
import 'input/text_delta.dart';
import 'input/title_operations.dart';
import 'note_body_controller.dart';

/// Why the field and the core may have parted, and therefore why the
/// field has to be written back from the note.
///
/// There are four and only four, which is the property the whole design
/// rests on: an optimistic field that never awaits the core is safe
/// exactly because divergence is enumerable.
enum ReconcileReason {
  /// The core changed the text beyond the operation asked for — `* `
  /// became `• `, a return continued a marker and renumbered the lines
  /// below — or an operation of the shell's own rewrote it, as undo
  /// does.
  automatic,

  /// The core would not take an operation, so the field is showing a
  /// character the note does not have.
  refused,

  /// Another device's edit landed in the open note.
  remote,

  /// The session is gone. The note is opened again before anything
  /// else is worth reading.
  notOpen,
}

/// One note being written, as the screen's view state.
///
/// **It holds no rule.** It never decides what a list marker is, what a
/// heading does to the text, how typing groups into undo steps or what
/// a checklist is: it turns a reported value into operations, sends
/// them, and draws what comes back. Every one of those rules is the
/// core's (`core/doc/architecture/document.md`).
///
/// The three things it does decide are written up on
/// `mobile/doc/architecture/editor.md`: no keystroke waits for the
/// core, nothing is written into a field while a composition is open,
/// and the caret is held by an anchor before another device's edit can
/// land.
class OpenNoteEditor extends ChangeNotifier {
  OpenNoteEditor({
    required CoreClient core,
    required this.noteId,
    this.readOnly = false,
    this.justCreated = false,
  }) : _core = _MineToo(core) {
    body.addListener(_bodyReported);
    title.addListener(_titleReported);
    _listening = _core.events.listen(_raised);
  }

  final String noteId;

  /// Whether this note refuses edits. A parameter and not a derivation:
  /// [Note] carries no `trashed` field, so the screen that opened the
  /// editor is what knows.
  final bool readOnly;

  /// Whether the screen that pushed this editor made the note. A note
  /// made here and left holding nothing is discarded, as Keep does; a
  /// note that already existed and was emptied is an edit and is kept.
  final bool justCreated;

  final body = NoteBodyController();
  final title = TextEditingController();

  final _MineToo _core;
  late final StreamSubscription<CoreEvent> _listening;

  /// The text the shell last accepted from the platform. It is the diff
  /// baseline, and it is what the core holds once every sent operation
  /// has been applied.
  var _shown = '';
  var _shownTitle = '';
  var _shownSelection = const TextSelection.collapsed(offset: 0);

  /// The view [_shown] is the text of: what the core last handed over,
  /// counted in the changes this shell has not drawn. Every operation
  /// names it, so an offset computed here is read against the text this
  /// field is showing and not against the document as it stands.
  var _view = 0;

  /// Counts every value the shell accepted and every write it made. A
  /// reconcile that reads the note while this moves is holding an
  /// answer older than the field, and discards it.
  var _generation = 0;

  /// Operations sent and not yet answered. A reconcile waits for it to
  /// empty, because reading the note mid-flight reads a note the
  /// operations have not reached yet.
  var _inFlight = 0;

  ReconcileReason? _reconcile;
  var _reconciling = false;

  /// The newest caret anchor the core handed back. The anchor itself
  /// never crosses the bridge — this is the token that spends it.
  int? _anchorId;
  var _anchorRequest = 0;

  var _writingTitle = false;
  var _closed = false;
  var _left = false;
  var _disposed = false;

  Note? _note;
  var _canUndo = false;
  var _canRedo = false;
  Object? _trouble;

  /// The note as the core last answered it, or null before it opens.
  Note? get note => _note;

  bool get canUndo => _canUndo;
  bool get canRedo => _canRedo;
  bool get isOpen => _note != null;
  List<String> get labels => _note?.labels ?? const [];
  bool get pinned => _note?.pinned ?? false;
  bool get archived => _note?.archived ?? false;

  /// Something that is not a state to recover from: the core is not
  /// there, or it answered a reply this command cannot have. Never
  /// swallowed — the screen says so.
  Object? get trouble => _trouble;

  /// What the field is showing, as the shell last accepted it.
  @visibleForTesting
  String get shownBody => _shown;

  @visibleForTesting
  ReconcileReason? get pendingReconcile => _reconcile;

  // ---------------------------------------------------------------
  // Opening and leaving
  // ---------------------------------------------------------------

  /// Opens the session and draws the note, caret at the body's end.
  Future<void> open() async {
    try {
      await _core.openNote(noteId);
      final note = await _core.note(noteId);
      // The same shape as the reconcile's: a gate, two awaits, then a
      // write. The screen can be gone by here, and writing into a
      // disposed controller throws where doing nothing is right.
      if (_disposed || _closed) {
        return;
      }
      _show(note, caretAtEnd: true);
    } on CoreRefused catch (refused) {
      _afterRefusal(refused);
    } on Object catch (went) {
      _trouble = went;
      _notify();
    }
  }

  /// Closes the session, and says whether the note was discarded.
  ///
  /// A note this screen created and left holding neither a title nor a
  /// body is discarded; anything else is kept. Leaving is the only
  /// thing that ends a session — a shell that never closes a note keeps
  /// it, its undo stack and its carets for the process's life.
  Future<bool> leave() async {
    if (_left) {
      return false;
    }
    _left = true;
    final discarding = justCreated && _shown.isEmpty && _shownTitle.isEmpty;
    await _closeSession();
    if (discarding) {
      await _asked(() => _core.trash(noteId));
    }
    return discarding;
  }

  /// Ends the session, once, whatever it was that ended the screen.
  ///
  /// **Trashing a note does not close its session** and neither does
  /// deleting it: there is no reaper, and a session nobody closes keeps
  /// the note, its undo stack and its carets for the process's life. So
  /// every way out goes through here, and it goes through here
  /// *first* — before the flag that says the screen is done, which is
  /// what the pop's own `leave` reads on its way past.
  Future<void> _closeSession() async {
    if (_closed) {
      return;
    }
    _closed = true;
    await _asked(() => _core.closeNote(noteId));
  }

  Future<void> _asked(Future<void> Function() call) async {
    try {
      await call();
    } on CoreRefused {
      // The session or the note is already in the state this was
      // taking it to.
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _closed = true;
    unawaited(_listening.cancel());
    body.dispose();
    title.dispose();
    super.dispose();
  }

  /// A reply can land after the screen is gone — nothing is awaited, so
  /// nothing was there to cancel. Notifying a disposed notifier throws,
  /// and a late answer is not a defect worth throwing over.
  void _notify() {
    if (!_disposed) {
      notifyListeners();
    }
  }

  // ---------------------------------------------------------------
  // The keystroke path — nothing here awaits the core
  // ---------------------------------------------------------------

  void _bodyReported() {
    if (body.isWritingFromCore || readOnly || _closed) {
      return;
    }
    final next = body.value;
    final wasAt = _shownSelection.isCollapsed
        ? _shownSelection.baseOffset
        : null;
    final delta = diffTexts(
      _shown,
      next.text,
      caret: next.selection.isCollapsed ? next.selection.baseOffset : null,
    );
    if (delta.isEmpty) {
      // A value with no caret at all is not a caret move: a fresh
      // controller reports -1 before anything has focus.
      if (next.selection != _shownSelection && next.selection.baseOffset >= 0) {
        _shownSelection = next.selection;
        _caretMoved(next.selection);
      }
      _reconcileWhenReady();
      return;
    }
    final operations = bodyOperations(
      delta,
      before: _shown,
      caretCollapsedAtStart:
          next.selection.isCollapsed && next.selection.start == delta.start,
      caretWasAt: wasAt,
    );
    _shown = next.text;
    _shownSelection = next.selection;
    _generation += 1;
    for (final operation in operations) {
      _sendEdit(operation);
    }
    _holdCaret(next.selection.baseOffset);
    _reconcileWhenReady();
  }

  void _titleReported() {
    if (_writingTitle || readOnly || _closed) {
      return;
    }
    final delta = diffTexts(
      _shownTitle,
      title.text,
      caret: title.selection.isCollapsed ? title.selection.baseOffset : null,
    );
    if (delta.isEmpty) {
      return;
    }
    final operations = titleOperations(delta, before: _shownTitle);
    _shownTitle = title.text;
    _generation += 1;
    for (final operation in operations) {
      // A title insert holding a line break comes back folded into a
      // space, and the answer does not carry `automatic`. Nothing else
      // would say the two had parted, so the reconcile is asked for
      // before the reply rather than waiting for a flag that never
      // arrives.
      if (operation case Operation_TitleInsert(
        :final text,
      ) when titleInsertIsRewritten(text)) {
        _wants(ReconcileReason.automatic);
      }
      _sendEdit(operation);
    }
  }

  /// The caret went somewhere no operation took it, which ends the
  /// typing undo step. Without it a checklist undoes two items at once.
  void _caretMoved(TextSelection selection) {
    _sendEdit(const Operation.caretMoved());
    _holdCaret(selection.baseOffset);
  }

  /// Sends one operation and never waits for it.
  ///
  /// Ordering is what makes the offsets correct: `send` puts the
  /// command on the bridge synchronously, so the core applies them in
  /// the order the keystrokes made them.
  void _sendEdit(Operation operation) {
    _inFlight += 1;
    unawaited(
      _core
          .edit(noteId: noteId, operation: operation, view: _view)
          .then(
            _applied,
            onError: (Object went) {
              _inFlight -= 1;
              _afterFailure(went);
            },
          ),
    );
  }

  void _applied(Reply_Edited edited) {
    _inFlight -= 1;
    _canUndo = edited.canUndo;
    _canRedo = edited.canRedo;
    if (edited.automatic) {
      _wants(ReconcileReason.automatic);
    }
    _notify();
    _reconcileWhenReady();
  }

  /// Asks the core to hold this caret, and keeps the newest token.
  ///
  /// **Before, not after.** The shell does not control when a pass
  /// runs, so an anchor taken once a remote edit has landed names a
  /// position in the already-moved text — which is the raw offset the
  /// anchor exists to replace.
  void _holdCaret(int units) {
    if (units < 0 || readOnly) {
      return;
    }
    final at = scalarsBefore(_shown, units);
    final request = ++_anchorRequest;
    unawaited(
      _core.holdCaret(noteId: noteId, at: at, view: _view).then((anchorId) {
        if (request == _anchorRequest) {
          _anchorId = anchorId;
        }
      }, onError: _afterFailure),
    );
  }

  // ---------------------------------------------------------------
  // The reconcile
  // ---------------------------------------------------------------

  void _wants(ReconcileReason reason) {
    // A closed session has to be opened before anything else is worth
    // reading, so it outranks whatever was already waiting.
    if (_reconcile == ReconcileReason.notOpen) {
      return;
    }
    _reconcile = reason;
  }

  /// Runs the reconcile at the first moment it is safe to.
  ///
  /// Safe means three things at once: nothing is in flight, so the note
  /// read is not a note the operations have not reached; neither field
  /// holds a composing region, because writing one restarts the input
  /// method; and no reconcile is already running.
  void _reconcileWhenReady() {
    if (_closed || _reconciling || _reconcile == null || _inFlight > 0) {
      return;
    }
    if (body.isComposing || title.value.composing.isValid) {
      return;
    }
    unawaited(_reconcileNow());
  }

  Future<void> _reconcileNow() async {
    _reconciling = true;
    try {
      final reason = _reconcile;
      if (reason == null) {
        return;
      }
      _reconcile = null;
      final generation = _generation;
      if (reason == ReconcileReason.notOpen) {
        await _core.openNote(noteId);
        // Every caret of the note went with the session that held it.
        _anchorId = null;
      }
      final note = await _core.note(noteId);
      final caret = await _resolvedCaret();
      if (_closed) {
        return;
      }
      // Asked again, because a bridge round trip happened since it was
      // last asked and a region can open over text that did not change
      // — which bumps no generation, so nothing else here can see it.
      if (body.isComposing || title.value.composing.isValid) {
        _wants(reason);
        return;
      }
      if (_generation != generation) {
        // Somebody typed while this was being read, so the answer is
        // older than the field. Ask again rather than rewinding it: the
        // replies to what they typed come back here, and under
        // continuous typing the reconcile waits for the gap between two
        // keystrokes.
        _wants(reason);
        return;
      }
      _show(note, caret: caret);
    } on CoreRefused catch (refused) {
      _afterRefusal(refused);
    } on Object catch (went) {
      _trouble = went;
      _notify();
    } finally {
      _reconciling = false;
      // In the `finally` and not after the block: every early return
      // above — the generation moved, a region opened, the screen went
      // — leaves a reconcile owed, and only the path that owes nothing
      // falls out of the bottom. Below the block this would run for
      // the one case that does not need it, and a remote edit would
      // wait for a keystroke that may never come.
      _reconcileWhenReady();
    }
  }

  /// Where the caret the core was holding is now, or null when there is
  /// no anchor to spend.
  Future<int?> _resolvedCaret() async {
    final anchorId = _anchorId;
    if (anchorId == null) {
      return null;
    }
    _anchorId = null;
    try {
      return await _core.resolveCaret(noteId: noteId, anchorId: anchorId);
    } on CoreRefused {
      // Spent, or named a position this document will no longer place.
      // The field keeps the offset it is already drawing.
      return null;
    }
  }

  /// Draws the note: the runs always, the text and the caret only when
  /// they are not already what the fields show.
  void _show(Note note, {int? caret, bool caretAtEnd = false}) {
    _note = note;
    _canUndo = note.canUndo;
    _canRedo = note.canRedo;
    final text = bodyTextOf(note);
    body.showRuns(runsOf(note));

    final int offset;
    if (caret != null) {
      offset = unitsBefore(text, caret);
    } else if (caretAtEnd) {
      offset = text.length;
    } else {
      offset = body.selection.baseOffset.clamp(0, text.length);
    }
    final moved = text != _shown || offset != body.selection.baseOffset;
    // The text and the view it is the view of are taken together: they
    // are one fact, and a field showing one with the number of the
    // other is the anomaly this pair exists to remove.
    _shown = text;
    _view = note.view;
    if (moved) {
      _generation += 1;
      body.writeValue(text, offset);
      _shownSelection = body.selection;
    }

    if (note.title != _shownTitle) {
      _shownTitle = note.title;
      _writeTitle(note.title);
    }
    _holdCaret(body.selection.baseOffset);
    _notify();
  }

  void _writeTitle(String text) {
    _writingTitle = true;
    try {
      title.value = TextEditingValue(
        text: text,
        selection: TextSelection.collapsed(offset: text.length),
        composing: TextRange.empty,
      );
    } finally {
      _writingTitle = false;
    }
  }

  // ---------------------------------------------------------------
  // What the core raises on its own
  // ---------------------------------------------------------------

  void _raised(CoreEvent event) {
    if (event is! CoreEvent_NoteChanged || event.noteId != noteId) {
      return;
    }
    if (event.origin case Origin_Local(
      :final commandId,
    ) when _core.sentIt(commandId)) {
      return;
    }
    _wants(ReconcileReason.remote);
    _reconcileWhenReady();
  }

  void _afterFailure(Object went) {
    if (went is CoreRefused) {
      _afterRefusal(went);
      return;
    }
    _trouble = went;
    _notify();
  }

  void _afterRefusal(CoreRefused refused) {
    _wants(switch (refused.failure) {
      Failure_NoteNotOpen() => ReconcileReason.notOpen,
      // The core will not read an offset against a view it no longer
      // holds, and there is no retry that could help: reading the note
      // again is the whole answer, and it cannot loop, because the read
      // hands over the view the next operation names.
      Failure_ViewOutOfDate() => ReconcileReason.refused,
      _ => ReconcileReason.refused,
    });
    _notify();
    _reconcileWhenReady();
  }

  // ---------------------------------------------------------------
  // What the bars ask for
  // ---------------------------------------------------------------

  /// A mark over the selection. It changes the spans and not the body,
  /// so the field is repainted and no value is written — which is what
  /// keeps the selection where the person left it.
  Future<void> toggleMark(Mark mark) async {
    final selection = body.selection;
    await _operation(
      Operation.toggleMark(
        at: scalarsBefore(_shown, selection.start),
        end: scalarsBefore(_shown, selection.end),
        mark: mark,
      ),
    );
    await refresh();
  }

  Future<void> clearMarks() async {
    final selection = body.selection;
    await _operation(
      Operation.clearMarks(
        at: scalarsBefore(_shown, selection.start),
        end: scalarsBefore(_shown, selection.end),
      ),
    );
    await refresh();
  }

  Future<void> setHeading(Heading heading) async {
    await _operation(
      Operation.setHeading(
        line: lineAtUnits(_shown, body.selection.baseOffset),
        heading: heading,
      ),
    );
    await refresh();
  }

  /// The heading of the line the caret is in, for a toolbar that shows
  /// which of its controls is on.
  Heading get headingUnderCaret {
    final note = _note;
    if (note == null) {
      return Heading.none;
    }
    return headingAtUnits(note, _shown, body.selection.baseOffset);
  }

  Future<void> undo() => _rewind(() => _core.undo(noteId));

  Future<void> redo() => _rewind(() => _core.redo(noteId));

  Future<void> setPinned({required bool pinned}) async {
    await _changed(() => _core.setPinned(noteId: noteId, pinned: pinned));
  }

  Future<void> setArchived({required bool archived}) async {
    await _changed(() => _core.setArchived(noteId: noteId, archived: archived));
  }

  Future<void> addLabel(String labelId) async {
    await _changed(() => _core.addLabel(noteId: noteId, labelId: labelId));
  }

  Future<void> removeLabel(String labelId) async {
    await _changed(() => _core.removeLabel(noteId: noteId, labelId: labelId));
  }

  Future<String> createLabel(String name) => _core.createLabel(name);

  Future<void> restore() async {
    await _changed(() => _core.restore(noteId));
  }

  /// The labels the account holds, for the `#` picker. Read when the
  /// picker first opens and not before: a note with no `#` in it costs
  /// no round trip.
  Future<List<Label>> labelsOnFile() async {
    try {
      return await _core.labels();
    } on CoreRefused {
      return const [];
    }
  }

  /// Puts the note in the trash. The screen pops after it, so nothing
  /// is re-read.
  Future<void> trashIt() => _leaving(() => _core.trash(noteId));

  Future<void> deleteForever() => _leaving(() => _core.deleteForever(noteId));

  Future<void> _leaving(Future<void> Function() asked) async {
    // The screen pops after this and its `leave` must not discard as
    // well, so the way out is taken here rather than left to it.
    _left = true;
    await _closeSession();
    await _asked(asked);
  }

  /// Re-reads the note and repaints, writing no value.
  ///
  /// What a mark, a heading or a label needs: the chrome and the runs
  /// move, the text does not, and the input method is not touched.
  Future<void> refresh() async {
    try {
      final note = await _core.note(noteId);
      if (_disposed || _closed) {
        return;
      }
      _note = note;
      _canUndo = note.canUndo;
      _canRedo = note.canRedo;
      body.showRuns(runsOf(note));
      _notify();
    } on CoreRefused catch (refused) {
      _afterRefusal(refused);
    }
  }

  /// One operation this screen asked for by name, awaited because
  /// nothing is being typed while a button is pressed.
  Future<void> _operation(Operation operation) async {
    if (readOnly) {
      return;
    }
    _inFlight += 1;
    // Read before the await, as every send does: the view is what the
    // field is showing now, not what it shows when the reply lands.
    final view = _view;
    try {
      final edited = await _core.edit(
        noteId: noteId,
        operation: operation,
        view: view,
      );
      _canUndo = edited.canUndo;
      _canRedo = edited.canRedo;
      if (edited.automatic) {
        _wants(ReconcileReason.automatic);
      }
    } on CoreRefused catch (refused) {
      _afterRefusal(refused);
    } finally {
      _inFlight -= 1;
    }
  }

  /// Undo and redo: the core rewrote the body, so the field is written
  /// back from it.
  Future<void> _rewind(Future<Reply_Edited> Function() asked) async {
    if (readOnly) {
      return;
    }
    _inFlight += 1;
    try {
      final edited = await asked();
      _canUndo = edited.canUndo;
      _canRedo = edited.canRedo;
      _wants(ReconcileReason.automatic);
    } on CoreRefused catch (refused) {
      _afterRefusal(refused);
    } finally {
      _inFlight -= 1;
    }
    _notify();
    _reconcileWhenReady();
  }

  Future<void> _changed(Future<void> Function() asked) async {
    try {
      await asked();
      await refresh();
    } on CoreRefused catch (refused) {
      _afterRefusal(refused);
    }
  }
}

/// The seam, with every command id this editor sent written down.
///
/// The core raises a command's events **before** it answers, and an
/// event carries `Origin.local(commandId:)` — so an editor that waited
/// for the reply to learn its own id would take its own keystroke for
/// another device's edit and reconcile on every character.
final class _MineToo implements CoreClient {
  _MineToo(this._core);

  final CoreClient _core;

  /// The ids of the commands this editor sent. Bounded on purpose: the
  /// core raises a command's events before it answers, so an id is
  /// matched within a handful of commands, and an unbounded set would
  /// grow for the life of the screen.
  final _mine = Queue<int>();

  bool sentIt(int commandId) => _mine.contains(commandId);

  @override
  Stream<CoreEvent> get events => _core.events;

  @override
  Sent send(Command command) {
    final sent = _core.send(command);
    _mine.addLast(sent.commandId);
    if (_mine.length > _remembered) {
      _mine.removeFirst();
    }
    return sent;
  }

  /// Far more commands than the bridge ever has between an event and
  /// the reply that follows it.
  static const _remembered = 64;
}
