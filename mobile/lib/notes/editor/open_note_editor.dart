import 'dart:async';
import 'dart:collection';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:keepclone/core/core_bindings.dart';
import 'package:keepclone/core/core_client.dart';
import 'package:keepclone/core/core_editor.dart';
import 'package:keepclone/core/core_notes.dart';
import 'package:logging/logging.dart';

import '../pictures/attach_pictures.dart';
import 'checklist_fields.dart';
import 'input/body_operations.dart';
import 'input/composing_region.dart';
import 'input/line_starts.dart';
import 'input/note_text.dart';
import 'input/scalar_offsets.dart';
import 'input/text_delta.dart';
import 'input/title_operations.dart';
import 'note_body_controller.dart';

final _logger = Logger('OpenNoteEditor');

/// Where a typed value was drawn ahead of its answer, and the text its
/// offsets were counted in: what a refusal for the view keeps.
typedef _Typed = ({bool inTitle, String countedIn});

/// A typed operation as it was sent, kept to be sent again.
typedef _Sent = ({Operation operation, bool decidesCaret});

/// Which marks the formatting strip draws as on.
typedef _Marks = ({bool bold, bool italic, bool underline});

const _Marks _noMarks = (bold: false, italic: false, underline: false);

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
  /// does, or reshaped the checklist's rows, as a return between rows
  /// and every checklist operation do: which rows there are and where
  /// each stands is the core's answer, so it is read, not guessed. A
  /// return that ends a list is one too, though the field already
  /// draws its text: the read hands over the view the core moved to.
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

/// What the core made of the act a way out asked for: the trash, a
/// delete forever, a restore. The screen leaves on all three; one not
/// answered, and a delete forever refused over [unreadChange], is said
/// over the screen beneath, since the note is then where it was and
/// nothing else on screen would say so.
enum WayOutAnswer {
  /// The core did what was asked.
  taken,

  /// The core refused it: the note is already where it was going, or
  /// the account will not take it. Nothing more is said.
  refused,

  /// The core refused a delete forever because this device holds a
  /// change of the note it cannot read yet, which may be a restore
  /// (`NoteHasUnreadChange`). The note stays in the trash; unlike
  /// [refused], the person is told why.
  unreadChange,

  /// The core did not answer — after the first draw, its actor stopped
  /// — or answered what the command cannot have. Nothing was done.
  notAnswered,
}

/// What the person typed last that could not be placed, and whether the
/// note moved under it ([OpenNoteEditor.takeUnplacedTyping]).
typedef UnplacedTyping = ({String typed, bool noteMoved});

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
/// core, a write carries the keyboard's open composition where its
/// characters still stand, and the caret is held by an anchor before
/// another device's edit can land.
class OpenNoteEditor extends ChangeNotifier {
  OpenNoteEditor({
    required CoreClient core,
    required this.noteId,
    this.justCreated = false,
  }) : _core = _MineToo(core) {
    body.addListener(_bodyReported);
    title.addListener(_titleReported);
    _listening = _core.events.listen(_raised);
  }

  final String noteId;

  /// Whether the screen that pushed this editor made the note. A note
  /// made here and left holding nothing, or only whitespace, is
  /// discarded, as Keep does; a note that already existed and was
  /// emptied is an edit and is kept.
  final bool justCreated;

  final body = NoteBodyController();
  final title = TextEditingController();

  /// The rows' fields while the note shows its checkboxes (`ADR-0039`
  /// r12): one per row, each over one line, each sending the body's
  /// operations with its line's start added.
  late final rows = ChecklistFields(
    onKey: _rowKey,
    onReported: _rowReported,
    onFocus: _rowFocused,
  );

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

  /// One future per picture operation sent and not yet answered,
  /// completed by its answer, refused or not. Leaving a new note waits
  /// for them before it reads what the note holds.
  final _picturesInFlight = <Future<void>>{};

  /// The picks the screen is bringing in, each held by [holdLeaveFor]
  /// from the ask to its last answer. Leaving waits for them.
  final _picks = <Future<void>>{};

  ReconcileReason? _reconcile;
  var _reconciling = false;

  /// The newest caret anchor the core handed back. The anchor itself
  /// never crosses the bridge — this is the token that spends it.
  int? _anchorId;
  var _anchorRequest = 0;

  /// The row the caret was last told to be in. A row taking the focus
  /// from another is a caret move no operation made, and this is what
  /// says it came from another row.
  RowField? _caretRow;

  /// Where the core put the caret, in the note's scalars, when the
  /// newest operation decided it — a return, a join, "add item", a row
  /// value that brought a line break. Spent by the next write-back.
  ///
  /// **Every answer sets it, null included.** The client answers in the
  /// order it was asked (`CoreClient.send`), so the last answer read is
  /// the newest operation's, and a caret an older one decided is a
  /// caret the person has typed away from since. An operation that does
  /// not decide the caret sets it to null whatever it answered: a typed
  /// character's caret is one the row's field already holds, and kept
  /// here it would outlive the text it was counted in.
  int? _answeredCaret;

  /// The token of the marker the core holds at [_answeredCaret], set by
  /// the same answer and by the same rule. Another device's edit can
  /// land between the answer and the read that draws it, and only the
  /// marker moves with that edit; the bare offset does not.
  int? _answeredAnchorId;

  /// Whether the newest operation sent was a `CaretMoved`, so a second
  /// one would end a typing step that is already over.
  var _lastSentCaretMove = false;

  var _writingTitle = false;

  /// Whether the screen is finishing: nothing is drawn, and no picture
  /// is sent but those of a held pick. Not whether the session is
  /// closed — [_sessionClosed].
  var _closed = false;

  /// Whether `CloseNote` has been sent. Only [_closeSession] sets it.
  var _sessionClosed = false;
  var _left = false;
  var _disposed = false;

  Note? _note;

  /// Whether the note as last drawn is in the trash. Set by [_show] and
  /// by nothing else, so the lock lands where the reconcile lands:
  /// after every keystroke already sent has been answered.
  var _trashed = false;

  /// Whether the core said this note is not in the account at all.
  /// Nothing is asked about it after that but the one `CloseNote`.
  ///
  /// **Not [_closed]:** that one stops [_closeSession] too, and a note
  /// that is gone still sends the one close its one open owes. The core
  /// dropped the session, its view log and its anchors in the step that
  /// removed the note, so that close drops nothing more.
  var _gone = false;

  /// The refusal of this editor's own read that no second read cures,
  /// or null while the note reads. Set by [_readRefused], cleared by
  /// [_show] and by nothing else.
  Failure? _readRefusal;

  /// The refusal of an act the core would not store, or null while
  /// every act is taken. Set by [_cannotWrite], cleared by [_show] and
  /// by nothing else.
  Failure? _writeRefusal;

  /// Whether an operation that carried something the person did was
  /// refused, or met a core that did not answer, since the note was
  /// last drawn — anything but a caret move. Only the sentences of a
  /// gone note and of a locked one read it.
  var _refusedAnAct = false;

  /// The text the first typed value refused for a view the core no
  /// longer holds — or for a session it no longer has open — was
  /// counted in, per field, since the note was last drawn. Every value
  /// after it named the same view and was refused too, so the field
  /// holds this text and the burst typed over it. Cleared by [_show]
  /// and by the reconcile that answers it.
  String? _bodyBurst;
  String? _titleBurst;

  /// The burst itself, per field: every typed operation refused for
  /// its view, in the order sent. Each was counted in the burst's text
  /// with the ones before it applied, so replayed in order over that
  /// text they are exactly what the person did — the key's own
  /// operation, nothing between two places touched, the undo steps
  /// theirs. Cleared with the counted-in text.
  final _bodyRefused = <_Sent>[];
  final _titleRefused = <_Sent>[];

  /// Whether a typed value was refused for any other reason since the
  /// note was last drawn. Its text is in the field and not in the note,
  /// so the field is no longer a burst over the text a refused view
  /// counted: the read repaints as it does for any refusal a read
  /// cures, and a refusal no read cures has locked the editor before
  /// any read.
  var _typedRefusedOtherwise = false;

  /// The view a burst was last sent again against. A read handing it
  /// over once more answers a core that refused the view it had just
  /// handed over, and nothing is sent a third time.
  int? _resentAgainst;

  /// The view of the last refused caret hold that asked a read. A view
  /// number is never given out twice for a note while the app runs
  /// (ADR-0043), so a read that cures the refusal hands over a later
  /// view. A hold refused again at this one asks no read: either it was
  /// sent beside the first, before that read landed, and the read is
  /// already asked, or the core refused the view it had just handed
  /// over, which another read would only repeat. Not [_resentAgainst]:
  /// one field for both would let a resend silence a hold, or a hold a
  /// resend.
  int? _holdReadAskedAt;

  /// What [takeUnplacedTyping] answers until it is taken.
  UnplacedTyping? _unplaced;
  var _canUndo = false;
  var _canRedo = false;

  /// The first failure that was not a refusal, since the note was last
  /// drawn or asked for. Set by [open] and [_inTrouble], cleared by
  /// [_show] and by nothing else.
  Object? _trouble;

  /// Whether a caret hold that met trouble has been logged. A hold
  /// carries nothing written, so that is all it does.
  var _loggedHoldTrouble = false;

  /// Whether a hold refused again at the view it already asked a read
  /// for has been logged; see [_holdReadAskedAt].
  var _loggedHoldStop = false;

  /// Whether a way out that met trouble has been logged. A way out
  /// neither locks nor throws, so that is all it does.
  var _loggedWayOutTrouble = false;

  /// Whether the formatting strip is shown. Only then is the core asked
  /// which marks are on, so typing with the strip closed costs no
  /// message more than it did.
  var _markupShown = false;

  /// The core's answer to the newest ask of which marks are on; all off
  /// before it answers, after it fails and while the strip is closed.
  _Marks _marks = _noMarks;

  /// Counts the asks, so an answer about a selection that is gone is
  /// not drawn over the newer one's.
  var _marksRequest = 0;

  /// Whether an ask of the marks that failed has been logged.
  var _loggedMarksTrouble = false;

  /// The note as the core last answered it, or null before it opens.
  Note? get note => _note;

  bool get canUndo => _canUndo;
  bool get canRedo => _canRedo;
  bool get isOpen => _note != null;

  /// Whether the note as last drawn is in the trash, wherever it was
  /// put there. A trashed note is read and never written.
  bool get trashed => _trashed;

  /// Whether the note is gone from the account — deleted for good on
  /// another device, or never there. Set by the core's `NoSuchNote`
  /// naming this note, from any open, read or write, and never
  /// cleared: nothing brings a purged note back. The screen closes on
  /// it; nothing more is asked of the core but the one `CloseNote`.
  bool get gone => _gone;

  /// Whether something the person did since the note was last drawn —
  /// a character, a mark, a checklist move; not a caret move — was
  /// refused, or met a core that did not answer. On a [gone] or locked
  /// note that is what was lost with it.
  bool get refusedAnAct => _refusedAnAct;

  /// Why the core would not answer this editor's read of its note, when
  /// asking again could not change the answer — a storage fault, the
  /// account closed under the open note. Null while the note reads.
  ///
  /// While it is set the editor is locked in place: nothing is written,
  /// no reconcile runs, and the note is read only when asked outright —
  /// [readAgain] for the more sheet's heading, [open] again before the
  /// first draw, which is the retry. That read clears it when it
  /// answers; after the first draw nothing asks for one, and a read
  /// already out when it landed draws nothing, so back is the way out.
  Failure? get readRefusal => _readRefusal;

  /// Why the core would not store something the person did — a full
  /// disk, a session it will not write, a defect — when no read cures
  /// the refusal. Null while every act is taken.
  ///
  /// While it is set the editor is locked in place, as by a
  /// [readRefusal], and **no read is asked**: the core's session holds
  /// what it would not store, so a read answers the text the fields
  /// already show and would draw it as kept. The fields keep it, to be
  /// copied out; leaving and opening the note again is the retry.
  Failure? get writeRefusal => _writeRefusal;

  /// Whether the editor is locked in place, by any of its three
  /// causes: a [readRefusal], a [writeRefusal], or [trouble] — the core
  /// not answering, or answering what the command cannot have. None is
  /// cured by asking again, so all lock the same way; only [_show]
  /// clears them, and a reconcile read already out when the lock lands
  /// does not reach it.
  bool get unreadable =>
      _readRefusal != null || _writeRefusal != null || _trouble != null;

  /// Whether a keystroke is taken: the note has been read, is not in
  /// the trash, is not gone and is not locked. False before the first
  /// read too, because a note opened from the trash must not take a
  /// character in the frames before the read says where it is.
  bool get acceptsEdits => isOpen && !_trashed && !_gone && !unreadable;
  List<String> get labels => _note?.labels ?? const [];

  /// The note's pictures and files, in the record's order, each with
  /// what the account holds of it — as the note was last drawn, so a
  /// delivery that moved arrives with the reconcile that draws it.
  List<CardAttachment> get attachments => _note?.attachments ?? const [];
  bool get pinned => _note?.pinned ?? false;
  bool get archived => _note?.archived ?? false;

  /// Why the note is a kept copy and where the note it was made from
  /// is, as the core last read it; null on every other note, and once
  /// the copy's review is answered.
  CopyNotice? get copyNotice => _note?.copyNotice;

  /// The note's colour as the core last read it, `#RRGGBB` as stored,
  /// or null on Default. What the screen paints; a pick is never
  /// painted ahead of the read that follows it.
  String? get colour => _note?.colour;

  /// Whether the body is drawn as rows, one field each, rather than as
  /// one field. The core's register, read and never set here.
  bool get showsCheckboxes => _note?.showsCheckboxes ?? false;

  /// Something that is not a state to recover from: the core is not
  /// there, or it answered a reply this command cannot have. Before the
  /// first draw the screen says the note could not be opened, with Try
  /// again. After it, any of the editor's own asks meeting it — a
  /// keystroke, the reconcile's reads, a repaint, a button, a picture's
  /// operation and the read after it — locks the editor as a
  /// [readRefusal] does ([unreadable]), and the screen says why. A
  /// caret hold sets it only on `CoreUnavailable`, which no later
  /// command survives; anything else a hold meets is logged once. Only
  /// [_show] clears it.
  Object? get trouble => _trouble;

  /// What the field is showing, as the shell last accepted it.
  @visibleForTesting
  String get shownBody => _shown;

  @visibleForTesting
  ReconcileReason? get pendingReconcile => _reconcile;

  /// What the person typed last that could not be placed, once: the
  /// core refused it for a view it no longer holds, and the read that
  /// followed showed the note moved under it — a fork reset, a pass
  /// while the note was closed — or handed over the view the last
  /// resend was refused for, which only a core refusing its own answer
  /// does. `noteMoved` says which: false where that read's text is the
  /// text the typing was counted in, so the note did not move. The
  /// field shows the note by then; the screen says what happened and
  /// offers `typed` to copy, one line per place it was typed at, the
  /// title's before the body's. `typed` is empty when the burst only
  /// deleted. Null when there is nothing to say, and null again on the
  /// next call: the screen's offer holds it from then on.
  UnplacedTyping? takeUnplacedTyping() {
    final unplaced = _unplaced;
    _unplaced = null;
    return unplaced;
  }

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
      _readRefused(refused, reopened: true);
    } on Object catch (went) {
      _trouble = went;
      _notify();
    }
  }

  /// Whether a pick is being brought in: asked for, decoded, or having
  /// its pictures attached. The screen shows a bar while it is.
  bool get bringingPicturesIn => _picks.isNotEmpty;

  /// Whether the way out has begun — back, or the trash or a delete
  /// forever from this screen. From then on the screen takes nothing
  /// more from the person: a keystroke, a colour or a label sent now
  /// would never be drawn, and one refused would never be said. It
  /// stays true while [leave], [trashIt] or [deleteForever] waits for
  /// a held pick.
  bool get finishing => _left;

  /// Holds the way out for [pick], which completes once the pick has
  /// answered in full — every picture attached or refused, and what
  /// did not go on said. [leave], [trashIt] and [deleteForever] wait
  /// for it before closing.
  ///
  /// Answers false and holds nothing once the way out has begun, or
  /// while the note takes no edits: no pick is started then. [pick]
  /// is expected to complete, never to fail.
  bool holdLeaveFor(Future<void> pick) {
    if (_left || _closed || !acceptsEdits) {
      return false;
    }
    _picks.add(pick);
    _notify();
    unawaited(pick.whenComplete(() => _released(pick)));
    return true;
  }

  void _released(Future<void> pick) {
    _picks.remove(pick);
    _notify();
  }

  /// Closes the session, and says whether the note was discarded.
  ///
  /// A note this screen created and left holding no title, no body and
  /// no picture is discarded, whitespace counting as nothing; anything
  /// else is kept (`ADR-0034`: a picture is content). Leaving is the
  /// only thing that ends a session — a shell that never closes a note
  /// keeps it, its undo stack and its carets for the process's life.
  ///
  /// `CloseNote` is sent by this exactly once, whatever `dispose` sets
  /// meanwhile: the screen's `dispose` calls this and cannot wait for
  /// it. It sets [finishing] and says so, so the screen locks its
  /// fields and controls at once. **A pick held by [holdLeaveFor] is
  /// waited for first**: nothing is drawn meanwhile, and nothing is
  /// sent but the pick's own pictures. A new note with no words is read
  /// before it is closed, since the core answers no read of a note no
  /// session holds. **A new note never drawn is not read**: its fields
  /// took no input and no pick starts before the first draw, so nothing
  /// on this device put content in it, and a read refused once would
  /// keep it as an empty card. A [gone] note is closed and nothing
  /// more, pick or no pick: there is nothing left to discard.
  ///
  /// Answers true only when the core took the trash: a refused one —
  /// the account closed, a write that failed — leaves the note where it
  /// was, and the screen says no discard; so does one the core did not
  /// answer. **Throws nothing**: a `CloseNote` or a trash the core does
  /// not answer is logged ([_asked]), and the screen pops all the same.
  Future<bool> leave() async {
    if (_left) {
      return false;
    }
    _left = true;
    _notify();
    if (!_gone && _picks.isNotEmpty) {
      _closed = true;
      await _picksAnswered();
    }
    if (_gone || !justCreated || !_holdsNoWords) {
      await _closeSession();
      return false;
    }
    _closed = true;
    final empty = !isOpen || await _readHoldsNothing();
    await _closeSession();
    if (!empty) {
      return false;
    }
    return await _asked(() => _core.trash(noteId)) == WayOutAnswer.taken;
  }

  /// Whether the fields show neither a title nor a body, whitespace
  /// aside: a note of spaces and newlines is one the user would say
  /// they never wrote, as the old client and Keep judge it. A
  /// checklist's rows are counted the same way, their boxes being no
  /// text; a list marker is text (`ADR-0039`) and is a word. The text
  /// is only judged here, never trimmed.
  bool get _holdsNoWords => _shown.trim().isEmpty && _shownTitle.trim().isEmpty;

  /// Until every held pick and every picture operation has answered.
  /// Asked again after each wait: a pick's next picture is sent only
  /// once the one before it has answered.
  Future<void> _picksAnswered() async {
    while (_picks.isNotEmpty || _picturesInFlight.isNotEmpty) {
      await Future.wait([..._picks, ..._picturesInFlight]);
    }
  }

  /// Whether the note holds no picture and no word, read from the core
  /// once the picture operations in flight have answered, and before
  /// the session is closed.
  ///
  /// **The words are asked again of the read**, trimmed as
  /// [_holdsNoWords] trims the fields: the fields can show whitespace
  /// while the core holds a character — a refused delete whose
  /// reconcile the leave stopped, or another device's text not yet
  /// drawn — and a note the core holds words in is not discarded.
  ///
  /// **Not [attachments]:** a picture is drawn by the refresh after its
  /// attach answers, and that refresh draws nothing once the screen is
  /// leaving — back pressed mid-attach would read a note without it.
  /// The client answers a read sent while an attach is out after the
  /// attach (ADR-0038, `CoreClient.send`), and the decision rests on
  /// that order; the wait for the attach's own answer is kept as well,
  /// though no test can show it, since the test fakes keep the order
  /// too. An entry counts whatever its delivery.
  ///
  /// A read that brings no note keeps it: nothing says it is empty. A
  /// refusal — the note purged elsewhere, or its session dropped by a
  /// restart — says nothing more. Anything else is logged as the way
  /// out's trouble, once with the `CloseNote` that follows ([_asked]),
  /// rather than thrown out of a leave the screen's pop is waiting on.
  /// Asked only of a note that has been drawn: [leave] discards one
  /// never drawn unread.
  Future<bool> _readHoldsNothing() async {
    await Future.wait(_picturesInFlight.toList());
    try {
      final note = await _core.note(noteId);
      return note.attachments.isEmpty &&
          note.title.trim().isEmpty &&
          bodyTextOf(note).trim().isEmpty;
    } on CoreRefused {
      return false;
    } on Object catch (went, stackTrace) {
      _wayOutInTrouble(went, stackTrace);
      return false;
    }
  }

  /// Ends the session, once, whatever it was that ended the screen.
  ///
  /// **Trashing a note does not close its session** and neither does
  /// deleting it: there is no reaper, and a session nobody closes keeps
  /// the note, its undo stack and its carets for the process's life. So
  /// every way out goes through here. Its own flag says whether
  /// `CloseNote` was sent, so the one that says the screen is done —
  /// set by `dispose`, and by a leave that reads first — never
  /// suppresses it. A `CloseNote` the core does not answer is logged
  /// by [_asked], and the way out goes on.
  Future<void> _closeSession() async {
    _closed = true;
    if (_sessionClosed) {
      return;
    }
    _sessionClosed = true;
    await _asked(() => _core.closeNote(noteId));
  }

  /// Sends a way out's [call], and answers what the core made of it.
  ///
  /// **A way out never throws and never locks**, whatever the core
  /// answers: the screen pops once this returns, and a throw would keep
  /// it up over a core that answers nothing again in this process, with
  /// the next back the only way off it. The lock's sentence would only
  /// flash, then outlive the editor over the screen beneath. So a
  /// failure that is not a refusal is logged — once, and not at all
  /// where the lock has logged one already — and answered.
  Future<WayOutAnswer> _asked(Future<void> Function() call) async {
    try {
      await call();
      return WayOutAnswer.taken;
    } on CoreRefused catch (refused) {
      if (refused.failure is Failure_NoteHasUnreadChange) {
        return WayOutAnswer.unreadChange;
      }
      // The session or the note is already in the state this was
      // taking it to.
      return WayOutAnswer.refused;
    } on Object catch (went, stackTrace) {
      _wayOutInTrouble(went, stackTrace);
      return WayOutAnswer.notAnswered;
    }
  }

  void _wayOutInTrouble(Object went, StackTrace stackTrace) {
    if (_loggedWayOutTrouble || _trouble != null) {
      return;
    }
    _loggedWayOutTrouble = true;
    _logger.severe('the core did not answer the way out', went, stackTrace);
  }

  @override
  void dispose() {
    _disposed = true;
    _closed = true;
    unawaited(_listening.cancel());
    body.dispose();
    title.dispose();
    rows.dispose();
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
    if (body.isWritingFromCore || _closed) {
      return;
    }
    if (!acceptsEdits) {
      _putBackBody();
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
        _caretMoved(next.selection.baseOffset);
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
    final typed = (inTitle: false, countedIn: _shown);
    final ended = _listEndedBy(delta);
    _generation += 1;
    if (ended == null) {
      _shown = next.text;
      _shownSelection = next.selection;
    } else {
      _shown = ended.text;
      body.writeValue(ended.text, ended.caret);
      _shownSelection = body.selection;
      // Its answer is not `automatic`, and the field already shows its
      // text: only a read hands over the view the core moved to.
      _wants(ReconcileReason.automatic);
    }
    for (final operation in operations) {
      _sendEdit(operation, typed: typed);
    }
    _holdCaret(_shownSelection.baseOffset);
    _reconcileWhenReady();
  }

  /// What the field shows for a return the core says ends a list — the
  /// text and the caret, in units — or null for any other change.
  ///
  /// That return removes the line's marker and inserts no line
  /// (`core/doc/architecture/document.md`), so the keyboard's value
  /// holds a line the note never will. The core says how many
  /// characters go before this frame is drawn
  /// ([CoreClient.removedByReturn]); the shell cuts that many from the
  /// line's start and knows no marker. The return is still sent as the
  /// keyboard made it, and the core applies its own rule to it.
  ({String text, int caret})? _listEndedBy(TextDelta delta) {
    if (delta.inserted != '\n' ||
        delta.removedEnd != delta.start ||
        showsCheckboxes) {
      return null;
    }
    final start = delta.start - lineAndOffsetAt(_shown, delta.start).units;
    final end = _shown.indexOf('\n', delta.start);
    final line = _shown.substring(start, end < 0 ? _shown.length : end);
    final removed = _core.removedByReturn(line);
    if (removed == 0) {
      return null;
    }
    final cut = start + unitsBefore(line, removed);
    return (
      text: _shown.substring(0, start) + _shown.substring(cut),
      caret: start,
    );
  }

  void _titleReported() {
    if (_writingTitle || _closed) {
      return;
    }
    if (!acceptsEdits) {
      _putBackTitle();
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
    final typed = (inTitle: true, countedIn: _shownTitle);
    _shownTitle = title.text;
    _generation += 1;
    for (final operation in operations) {
      _sendEdit(operation, typed: typed);
    }
  }

  /// Every field as the shell last accepted it, with no composing
  /// region: what the lock leaves behind. **The fields keep what they
  /// show**, a character the core never took included, and are not
  /// written back from the note: a locked note still allows selection,
  /// so what was lost stays visible to be copied out, and writing the
  /// note over it would destroy the only copy. A value that crossed
  /// the lock on its way in goes. A note that takes no edit has no
  /// word for the keyboard to finish. The framework clears a region
  /// when its field loses the focus, but that is the screen's move to
  /// make, and the lock does not wait on it.
  void _putBack() {
    if (showsCheckboxes) {
      rows.all.forEach(_putBackRow);
    } else {
      _putBackBody();
    }
    _putBackTitle();
  }

  /// A value the platform reported while the note takes no edit: it
  /// is not sent, and the field goes back to what the shell last
  /// accepted, its region cleared. The fields are read-only by then, so
  /// this is the value that crossed the lock on its way in.
  void _putBackBody() {
    if (body.text == _shown && !body.isComposing) {
      return;
    }
    _generation += 1;
    body.writeValue(
      _shown,
      body.selection.baseOffset,
      composing: TextRange.empty,
    );
    _shownSelection = body.selection;
  }

  /// The title's counterpart of [_putBackBody].
  void _putBackTitle() {
    final was = title.value;
    if (was.text == _shownTitle && !was.composing.isValid) {
      return;
    }
    _writingTitle = true;
    try {
      title.value = TextEditingValue(
        text: _shownTitle,
        selection: TextSelection.collapsed(
          offset: _caretCarried(was, _shownTitle, none: _shownTitle.length),
        ),
      );
    } finally {
      _writingTitle = false;
    }
  }

  /// The caret went somewhere no operation took it, which ends the
  /// typing undo step. Without it a checklist undoes two items at once.
  void _caretMoved(int bodyUnits) {
    _sendEdit(const Operation.caretMoved());
    _holdCaret(bodyUnits);
  }

  /// Sends one operation and never waits for it; [decidesCaret] says
  /// whether the caret its answer carries is one to draw, and [typed]
  /// names the field and the text a typed value was counted in, for
  /// an operation that carries what was drawn ahead of its answer.
  ///
  /// Ordering is what makes the offsets correct: the client serves
  /// commands in the order they were sent (`CoreClient.send`), so the
  /// core applies them in the order the keystrokes made them.
  void _sendEdit(
    Operation operation, {
    bool decidesCaret = false,
    _Typed? typed,
  }) {
    _inFlight += 1;
    _lastSentCaretMove = operation is Operation_CaretMoved;
    unawaited(
      _core
          .edit(noteId: noteId, operation: operation, view: _view)
          .then(
            (edited) => _applied(edited, decidesCaret: decidesCaret),
            onError: (Object went) {
              _inFlight -= 1;
              _actRefused(operation);
              _typedRefused(went, typed, (
                operation: operation,
                decidesCaret: decidesCaret,
              ));
              _afterFailure(went);
            },
          ),
    );
  }

  /// Keeps a refused typed operation, and the text its value was
  /// counted in, where the core refused it for a view or a session it
  /// no longer holds: the read that answers the refusal decides whether
  /// the burst is sent again ([_burstSentAgain]). A refusal of any
  /// other kind is the read's to answer, or the lock's
  /// ([_afterRefusal]).
  void _typedRefused(Object went, _Typed? typed, _Sent sent) {
    if (typed == null || went is! CoreRefused) {
      return;
    }
    switch (went.failure) {
      case Failure_ViewOutOfDate() || Failure_NoteNotOpen():
        if (typed.inTitle) {
          _titleBurst ??= typed.countedIn;
          _titleRefused.add(sent);
        } else {
          _bodyBurst ??= typed.countedIn;
          _bodyRefused.add(sent);
        }
      default:
        _typedRefusedOtherwise = true;
    }
  }

  /// Notes that an operation carrying something the person did was
  /// refused, or not answered. A caret move carries nothing they wrote.
  void _actRefused(Operation operation) {
    if (operation is! Operation_CaretMoved) {
      _refusedAnAct = true;
    }
  }

  void _applied(Reply_Edited edited, {required bool decidesCaret}) {
    _inFlight -= 1;
    _answered(edited, decidesCaret: decidesCaret);
    _notify();
    _reconcileWhenReady();
  }

  /// What every answer to an edit carries back: the two buttons, the
  /// flag that says the text moved beyond the operation, and — on a
  /// checklist — where the caret went.
  ///
  /// The caret is read only while the rows are drawn, and only from an
  /// operation that [decidesCaret]. The one field already stands where
  /// the platform put it, and a return or a backspace there is the
  /// platform's own; a row cannot follow a return into a row that does
  /// not exist yet, so there it is the core that says which row the
  /// caret is in. The core answers a caret to every insert and delete
  /// too, but a row's field already holds that one, and the anchor
  /// held after it is what carries it across another device's edit.
  void _answered(Reply_Edited edited, {required bool decidesCaret}) {
    _canUndo = edited.canUndo;
    _canRedo = edited.canRedo;
    if (edited.automatic) {
      _wants(ReconcileReason.automatic);
    }
    if (showsCheckboxes) {
      _answeredCaret = decidesCaret ? edited.caret : null;
      _answeredAnchorId = decidesCaret ? edited.anchorId : null;
    }
  }

  /// Asks the core to hold this caret, and keeps the newest token.
  ///
  /// **Before, not after.** The shell does not control when a pass
  /// runs, so an anchor taken once a remote edit has landed names a
  /// position in the already-moved text — which is the raw offset the
  /// anchor exists to replace.
  ///
  /// The strip's marks are asked after at every hold
  /// ([_askMarksOn]): a hold is made wherever the caret, or the text
  /// under it, may have moved.
  void _holdCaret(int units) {
    _askMarksOn();
    if (units < 0 || !acceptsEdits) {
      return;
    }
    final at = scalarsBefore(_shown, units);
    final request = ++_anchorRequest;
    final view = _view;
    unawaited(
      _core.holdCaret(noteId: noteId, at: at, view: view).then((anchorId) {
        if (request == _anchorRequest) {
          _anchorId = anchorId;
        }
      }, onError: (Object went) => _holdFailed(went, view)),
    );
  }

  /// [view] is the one the hold named: `_view` may have moved since.
  void _holdFailed(Object went, int view) {
    if (went is CoreRefused) {
      _holdRefused(went, view);
      return;
    }
    _holdInTrouble(went);
  }

  /// A hold that met a core that is not there locks, as any ask does:
  /// `CoreUnavailable` is for the rest of the process, and an editor
  /// left editable would send the next keystroke into it and lose it.
  /// Anything else a hold meets is logged once and locks nothing: the
  /// hold carries nothing written. Nothing is logged once locked.
  void _holdInTrouble(Object went) {
    if (went is CoreUnavailable) {
      _inTrouble(went);
      return;
    }
    if (_loggedHoldTrouble || unreadable) {
      return;
    }
    _loggedHoldTrouble = true;
    _logger.warning('the core did not hold the caret: $went');
  }

  /// A hold asks for a read only where a read cures its refusal.
  ///
  /// **Every draw holds the caret again**, so a hold refused for a
  /// reason the read does not change — a fault, an offset this shell
  /// counted wrong — would be refused again after the read it asked
  /// for, without end. Without an anchor the field keeps the caret it
  /// draws, as a refused `ResolveCaret` already leaves it.
  ///
  /// **One read per view the hold named** ([_holdReadAskedAt]): a hold
  /// refused again at a view it already asked a read for asks nothing.
  /// Judged by the hold's own view, not `_view`: with no caret held, a
  /// read sent before the hold draws as soon as it is answered, which
  /// is before the hold's refusal is handed over.
  void _holdRefused(CoreRefused refused, int view) {
    if (_endsWhenGone(refused)) {
      return;
    }
    final reason = switch (refused.failure) {
      Failure_NoteNotOpen() => ReconcileReason.notOpen,
      Failure_ViewOutOfDate() => ReconcileReason.refused,
      _ => null,
    };
    if (reason == null) {
      return;
    }
    if (view == _holdReadAskedAt) {
      _holdStopped(refused);
      return;
    }
    _holdReadAskedAt = view;
    _wants(reason);
    _notify();
    _reconcileWhenReady();
  }

  /// Logged once, by the refusal's case and nothing of the note
  /// ([CoreRefused.toString]): the field keeps the caret it draws.
  void _holdStopped(CoreRefused refused) {
    if (_loggedHoldStop) {
      return;
    }
    _loggedHoldStop = true;
    _logger.warning(
      'a caret hold refused again at its view asks no read: $refused',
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
  /// Safe means two things at once: nothing is in flight, so the note
  /// read is not a note the operations have not reached, and no
  /// reconcile is already running. A composition the keyboard holds
  /// open is not a reason to wait, because a soft keyboard can hold one
  /// until the caret moves: the write carries the region where its
  /// characters still stand (`NoteBodyController.writeValue`). A note
  /// that no longer reads is never safe: the read would be refused
  /// again.
  void _reconcileWhenReady() {
    if (_closed ||
        _gone ||
        unreadable ||
        _reconciling ||
        _reconcile == null ||
        _inFlight > 0) {
      return;
    }
    unawaited(_reconcileNow());
  }

  Future<void> _reconcileNow() async {
    _reconciling = true;
    final reason = _reconcile;
    try {
      if (reason == null) {
        return;
      }
      _reconcile = null;
      final generation = _generation;
      if (reason == ReconcileReason.notOpen) {
        await _core.openNote(noteId);
        // Every caret of the note went with the session that held it.
        _anchorId = null;
        _answeredAnchorId = null;
      }
      final note = await _core.note(noteId);
      final answered = await _answeredNow();
      final caret = await _resolvedCaret();
      // A lock, or the note found gone, can land while the read is out:
      // its caret is asked only once its note has answered, so whatever
      // was sent meanwhile — a pin, a caret move, a repaint — is
      // answered first. The lock keeps the fields as they show, a
      // burst or a write the core would not store included, to be
      // copied out; drawing the read would clear it and write the note
      // over them, and a kept burst would be sent into a gone note.
      // Before the generation check, which would leave a read owed that
      // a locked editor never runs.
      if (_closed || _gone || unreadable) {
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
      // The core's own answer to where an operation put the caret wins
      // over the anchor, which was held where the caret stood before it.
      _answeredCaret = null;
      if (_burstSentAgain(note)) {
        return;
      }
      _show(note, caret: answered ?? caret, caretAnswered: answered != null);
    } on CoreRefused catch (refused) {
      _readRefused(refused, reopened: reason == ReconcileReason.notOpen);
    } on Object catch (went, stackTrace) {
      _inTrouble(went, stackTrace);
    } finally {
      _reconciling = false;
      // In the `finally` and not after the block: every early return
      // above — the generation moved, the screen went — leaves a
      // reconcile owed, and only the path that owes nothing
      // falls out of the bottom. Below the block this would run for
      // the one case that does not need it, and a remote edit would
      // wait for a keystroke that may never come.
      _reconcileWhenReady();
    }
  }

  /// Answers a burst of typing refused for its view with the read that
  /// followed it, and says whether the burst was sent again — the field
  /// then stays as it stands, and the read after the answer draws.
  ///
  /// **Sent again only where the note did not move under it**: the
  /// read's text is, in every field the burst touched, the text it was
  /// counted in, so its offsets still mean what the person saw. That
  /// is a resend, not a merge: no rule here says where text goes in
  /// text that moved. Anywhere else — a fork reset, a pass while the
  /// note was closed, a value whose delete was taken and its insert
  /// refused — nothing is sent: the read is drawn, and what was typed
  /// is kept for the screen to hand over ([takeUnplacedTyping]). So is
  /// a burst refused again for the view the last resend named, kept as
  /// typing over a note that did not move unless its text did. A note
  /// now in the trash says the trash, and a burst holding a value
  /// refused otherwise for a reason a read cures is repainted as such
  /// a refusal is.
  bool _burstSentAgain(Note note) {
    final body = _bodyBurst;
    final title = _titleBurst;
    final bodyTyped = [..._bodyRefused];
    final titleTyped = [..._titleRefused];
    _forgetTheBurst();
    if (body == null && title == null) {
      return false;
    }
    if (_typedRefusedOtherwise || note.trashedAt != null) {
      return false;
    }
    final stands =
        (body == null || body == bodyTextOf(note)) &&
        (title == null || title == note.title);
    if (!stands || note.view == _resentAgainst) {
      _unplaced = (
        typed: [
          _typedIn(titleTyped),
          _typedIn(bodyTyped),
        ].where((typed) => typed.isNotEmpty).join('\n'),
        noteMoved: !stands,
      );
      return false;
    }
    // The view is taken without the text being written, which holds
    // only here: the note's text is the text the burst was counted in,
    // so every operation below is counted in the view it names, and
    // once they land the core holds what the fields show.
    _resentAgainst = note.view;
    _view = note.view;
    _sendAgain(bodyTyped, (inTitle: false, countedIn: body ?? ''));
    _sendAgain(titleTyped, (inTitle: true, countedIn: title ?? ''));
    _wants(ReconcileReason.refused);
    return true;
  }

  /// Drops what [_typedRefused] kept: the burst is answered, or drawn.
  void _forgetTheBurst() {
    _bodyBurst = null;
    _titleBurst = null;
    _bodyRefused.clear();
    _titleRefused.clear();
  }

  /// Sends the refused operations of one field again, in the order they
  /// were first sent, as they were sent: each was counted in [typed]'s
  /// text with the ones before it applied, which is what the read's
  /// view now holds. The fields already show them, so nothing is
  /// written, and the caret and the keyboard's region stay where the
  /// person left them.
  void _sendAgain(List<_Sent> refused, _Typed typed) {
    for (final (:operation, :decidesCaret) in refused) {
      _sendEdit(operation, decidesCaret: decidesCaret, typed: typed);
    }
  }

  /// What one field's refused operations inserted, one line per place,
  /// in the order they were sent: what the person typed there that
  /// could not be placed. A place is a run of inserts each starting
  /// where the one before it ended, counted in scalars as `at` is, so a
  /// "!" typed at the end of two rows comes back as two lines; a return
  /// inside the run continues it.
  ///
  /// A deletion leaves nothing to hand over, and opens no place and
  /// ends none: how much a backspace took is the core's to say (P001),
  /// so what was typed after one may start a line of its own. More is
  /// handed over than stands, never less.
  static String _typedIn(List<_Sent> refused) {
    final places = <StringBuffer>[];
    int? placeEnd;
    for (final (:operation, decidesCaret: _) in refused) {
      final inserted = _insertedBy(operation);
      if (inserted == null) {
        continue;
      }
      if (inserted.at != placeEnd) {
        places.add(StringBuffer());
      }
      places.last.write(inserted.text);
      placeEnd = inserted.at + scalarLength(inserted.text);
    }
    return places.join('\n');
  }

  /// Where [operation] put text, and the text, or null for one that
  /// typed nothing.
  static ({int at, String text})? _insertedBy(Operation operation) =>
      switch (operation) {
        Operation_InsertText(:final at, :final text) => (at: at, text: text),
        Operation_TitleInsert(:final at, :final text) => (at: at, text: text),
        Operation_SplitLine(:final at) => (at: at, text: '\n'),
        _ => null,
      };

  /// Where the caret the newest operation decided stands now, or null
  /// when it decided none: its marker resolved, which carries it across
  /// an edit that landed after the answer, or the bare answer where
  /// there is no marker or the core refuses it. The token is spent
  /// either way.
  Future<int?> _answeredNow() async {
    final answered = _answeredCaret;
    final anchorId = _answeredAnchorId;
    _answeredAnchorId = null;
    if (answered == null || anchorId == null) {
      return answered;
    }
    try {
      return await _core.resolveCaret(noteId: noteId, anchorId: anchorId);
    } on CoreRefused {
      return answered;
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
  ///
  /// [caretAnswered] says the caret is where an operation put it rather
  /// than an anchor carried across somebody else's edit, which is what
  /// lets it take the focus into another row.
  void _show(
    Note note, {
    int? caret,
    bool caretAtEnd = false,
    bool caretAnswered = false,
  }) {
    _note = note;
    _trashed = note.trashedAt != null;
    _readRefusal = null;
    _writeRefusal = null;
    _trouble = null;
    _refusedAnAct = false;
    _forgetTheBurst();
    _typedRefusedOtherwise = false;
    _canUndo = note.canUndo;
    _canRedo = note.canRedo;
    if (note.showsCheckboxes) {
      _showRows(note, caret: caret, caretAnswered: caretAnswered);
    } else {
      _showBody(note, caret: caret, caretAtEnd: caretAtEnd);
    }
    if (note.title != _shownTitle) {
      _shownTitle = note.title;
      _writeTitle(note.title);
    }
    if (_trashed) {
      _putBack();
    }
    _notify();
  }

  void _showBody(Note note, {int? caret, bool caretAtEnd = false}) {
    final text = bodyTextOf(note);
    body.showRuns(runsOf(note));

    final int offset;
    if (caret != null) {
      offset = unitsBefore(text, caret);
    } else if (caretAtEnd) {
      offset = text.length;
    } else {
      offset = _caretCarried(body.value, text, none: 0);
    }
    // `body.text` as well as `_shown`: while the rows were drawn the
    // one field was not, and hiding the boxes can leave the body's text
    // as it was while the field still holds what it held before.
    final moved =
        text != _shown ||
        text != body.text ||
        offset != body.selection.baseOffset;
    // The text and the view it is the view of are taken together: they
    // are one fact, and a field showing one with the number of the
    // other is the anomaly this pair exists to remove.
    _shown = text;
    _view = note.view;
    _caretRow = null;
    rows.keep(const []);
    if (moved) {
      _generation += 1;
      body.writeValue(text, offset);
      _shownSelection = body.selection;
    }
    _holdCaret(body.selection.baseOffset);
  }

  /// Draws the rows: a field for every row the answer names, each
  /// written only where its text is not already what it shows.
  ///
  /// Which rows there are is read off the answer and nowhere else. A
  /// context row is not an item and has no field; its line is drawn
  /// again, greyed, from `Note.lines`.
  void _showRows(Note note, {int? caret, bool caretAnswered = false}) {
    final text = bodyTextOf(note);
    _shown = text;
    _view = note.view;
    // Read before the fields change: the row holding the focus may be
    // the one this answer no longer draws.
    final focusing = caretAnswered || rows.focused != null;
    rows.keep([
      for (final row in [...note.uncheckedRows, ...note.checkedRows])
        if (!row.context) (id: row.id, line: row.line),
    ]);
    for (final row in rows.all) {
      _writeRow(row, note.lines[row.line]);
    }
    if (caret != null) {
      _placeCaret(text, caret, focusing: focusing);
    }
    final held = _caretRow;
    if (held != null && rows.holds(held)) {
      _holdCaret(_rowUnits(held, held.controller.selection.baseOffset));
    }
  }

  /// Writes a row's line into its field, unless the field already
  /// shows it. The field is the row's wherever its line moved, so the
  /// keyboard's region is carried through the row's own text, as the
  /// title's is.
  void _writeRow(RowField row, Line line) {
    final text = textOfLine(line);
    final was = row.controller.value;
    row.controller.showRuns(runsOfLine(line));
    final region = carriedRegion(was.composing, before: was.text, after: text);
    if (row.shown == text && was.text == text && was.composing == region) {
      return;
    }
    _generation += 1;
    row.controller.writeValue(
      text,
      _caretCarried(was, text, none: text.length),
      composing: region,
    );
    row.shown = text;
    row.shownSelection = row.controller.selection;
  }

  /// A field's caret once its text becomes `text`, following the change
  /// so it stays on its character and inside a region carried with it;
  /// `none` where the field had no caret.
  static int _caretCarried(
    TextEditingValue was,
    String text, {
    required int none,
  }) {
    final caret = was.selection.baseOffset;
    if (caret < 0) {
      return none;
    }
    return carriedOffset(caret, before: was.text, after: text);
  }

  /// Puts a caret of the body into the row whose line holds it, and —
  /// when a row had the focus, or an operation just decided where the
  /// caret goes — gives that row the focus. A remote edit landing while
  /// the keyboard is down raises no keyboard.
  void _placeCaret(String text, int caret, {required bool focusing}) {
    final at = lineAndOffsetAt(text, unitsBefore(text, caret));
    final row = rows[at.line];
    if (row == null) {
      return;
    }
    if (row.controller.selection.baseOffset != at.units) {
      _generation += 1;
      row.controller.writeValue(row.shown, at.units);
      row.shownSelection = row.controller.selection;
    }
    if (focusing) {
      _caretRow = row;
      row.focusNode.requestFocus();
    }
  }

  /// A unit offset in `row` as a unit offset of the whole body.
  int _rowUnits(RowField row, int units) =>
      lineStartUnits(_shown, row.line) + (units < 0 ? 0 : units);

  /// Writes the core's title, the caret and the keyboard's region
  /// carried through the change as the body's are.
  void _writeTitle(String text) {
    final was = title.value;
    _writingTitle = true;
    try {
      title.value = TextEditingValue(
        text: text,
        selection: TextSelection.collapsed(
          offset: _caretCarried(was, text, none: text.length),
        ),
        composing: carriedRegion(was.composing, before: was.text, after: text),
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
    _inTrouble(went);
  }

  /// What a refused act — anything the person did — leads to. A
  /// refusal a read cures, and the account's, lead to one read: the
  /// field is showing something the note does not have, and the read
  /// decides what it is. A gone note closes. **Any other refusal locks
  /// the editor, with no read** ([_cannotWrite]), a failure the core
  /// adds later included. [carriedAnAct] says the act is one
  /// [refusedAnAct] counts and its caller has not yet noted. The reads
  /// and the holds have their own paths, [_readRefused] and
  /// [_holdRefused].
  void _afterRefusal(CoreRefused refused, {bool carriedAnAct = false}) {
    if (_endsWhenGone(refused)) {
      return;
    }
    final reason = _readAnswers(refused.failure);
    if (reason == null) {
      if (carriedAnAct) {
        _refusedAnAct = true;
      }
      _cannotWrite(refused.failure);
      return;
    }
    _wants(reason);
    _notify();
    _reconcileWhenReady();
  }

  /// The read a refused act leads to, or null where no read cures it.
  static ReconcileReason? _readAnswers(Failure failure) => switch (failure) {
    Failure_NoteNotOpen() => ReconcileReason.notOpen,
    // The core will not read an offset against a view it no longer
    // holds, and asking again with the same view cannot help: the read
    // is the answer. It hands over the view the next operation names,
    // and where the note did not move under what was typed, the typing
    // is sent again against it, once ([_burstSentAgain]).
    Failure_ViewOutOfDate() ||
    Failure_OffsetOutOfRange() ||
    Failure_NoSuchLine() ||
    Failure_NoSuchGap() ||
    Failure_NoteInTrash() => ReconcileReason.refused,
    // Another note, since this one's ends the editor first
    // ([_endsWhenGone]): it says nothing about this note.
    Failure_NoSuchNote() => ReconcileReason.refused,
    // The account closed under the note: the read is refused the same
    // way and locks with the account's sentence ([_readRefused]).
    Failure_NoAccount() ||
    Failure_AccountNotOpen() ||
    Failure_SignedOut() => ReconcileReason.refused,
    _ => null,
  };

  /// Ends the editor on a note gone from the account, and says whether
  /// it did: every ask after this one would be refused the same way,
  /// and a gone note leaves nothing to show. Its own id only — a label
  /// or another note gone says nothing about this one.
  bool _endsWhenGone(CoreRefused refused) {
    if (refused.failure case Failure_NoSuchNote(
      noteId: final named,
    ) when named == noteId) {
      _goneForGood();
      return true;
    }
    return false;
  }

  /// A refusal of this editor's own read of its note — the first read,
  /// the reconcile's, a repaint's.
  ///
  /// **A read is not asked again for a refusal a read cannot cure.**
  /// Nothing changes between one read and the next, so asking again
  /// is a loop at full speed for as long as the screen is open. Only a
  /// closed session is cured by asking — once: [reopened] says this
  /// read followed a reopen that was sent, and a session a reopen did
  /// not open will not open on the next. Anything else locks the
  /// editor where it stands, a failure the core adds later included.
  void _readRefused(CoreRefused refused, {required bool reopened}) {
    if (_endsWhenGone(refused)) {
      return;
    }
    if (refused.failure is Failure_NoteNotOpen && !reopened) {
      _wants(ReconcileReason.notOpen);
      _notify();
      _reconcileWhenReady();
      return;
    }
    _cannotRead(refused.failure);
  }

  /// Locks the editor on a note it can no longer read, and says so
  /// once in the log, by the failure's case and never its message.
  /// The fields keep what they show, with no region for the keyboard
  /// to finish; the screen says why.
  void _cannotRead(Failure failure) {
    if (_gone) {
      return;
    }
    if (_readRefusal == null) {
      _logger.warning('the note could not be read: ${failure.runtimeType}');
    }
    _readRefusal = failure;
    _lock();
  }

  /// Locks the editor on an act the core would not store, and says so
  /// once in the log, at severe — a storage fault or a defect, as
  /// trouble is — by the failure's case and never its message, which
  /// is the core's and may name a record. The first refusal is the one
  /// kept. The fields keep what they show, the unstored text included,
  /// with no region; the screen says why.
  void _cannotWrite(Failure failure) {
    if (_gone) {
      return;
    }
    if (_writeRefusal == null) {
      _logger.severe('the note could not be stored: ${failure.runtimeType}');
    }
    _writeRefusal ??= failure;
    _lock();
  }

  /// Locks the editor on a core that did not answer one of its asks, or
  /// answered what the command cannot have: neither is cured by asking
  /// again. Logged once, at severe, through the error's `toString`,
  /// which names cases and never note text. The first trouble is the
  /// one kept.
  void _inTrouble(Object went, [StackTrace? stackTrace]) {
    if (_gone) {
      return;
    }
    if (_trouble == null) {
      _logger.severe('the core did not answer the editor', went, stackTrace);
    }
    _trouble ??= went;
    _lock();
  }

  /// What every cause of [unreadable] leaves behind: no reconcile
  /// owed, the fields as they stand with no region, and the screen
  /// told.
  void _lock() {
    _reconcile = null;
    if (isOpen && !_closed) {
      _putBack();
    }
    _notify();
  }

  /// Stops asking about the note, and says so once. The fields keep
  /// what they show; the screen closes over them.
  void _goneForGood() {
    if (_gone) {
      return;
    }
    _gone = true;
    _reconcile = null;
    _notify();
  }

  // ---------------------------------------------------------------
  // What the bars ask for
  // ---------------------------------------------------------------

  /// A mark over the selection. It changes the spans and not the body,
  /// so the field is repainted and no value is written — which is what
  /// keeps the selection where the person left it.
  Future<void> toggleMark(Mark mark) async {
    final selection = _bodySelection;
    await _styled(
      Operation.toggleMark(
        at: scalarsBefore(_shown, selection.start),
        end: scalarsBefore(_shown, selection.end),
        mark: mark,
      ),
    );
  }

  Future<void> clearMarks() async {
    final selection = _bodySelection;
    await _styled(
      Operation.clearMarks(
        at: scalarsBefore(_shown, selection.start),
        end: scalarsBefore(_shown, selection.end),
      ),
    );
  }

  Future<void> setHeading(Heading heading) async {
    await _styled(
      Operation.setHeading(
        line: lineAtUnits(_shown, _bodySelection.baseOffset),
        heading: heading,
      ),
    );
  }

  /// The heading of the line the caret is in, for a toolbar that shows
  /// which of its controls is on.
  Heading get headingUnderCaret {
    final note = _note;
    if (note == null) {
      return Heading.none;
    }
    return headingAtUnits(note, _shown, _bodySelection.baseOffset);
  }

  /// Whether the strip draws [mark] as on: the core's answer for the
  /// selection the strip acts on, never read here off the text. Off
  /// while the strip is closed, until the core answers, and when it
  /// cannot.
  bool markIsOn(Mark mark) => switch (mark) {
    Mark.bold => _marks.bold,
    Mark.italic => _marks.italic,
    Mark.underline => _marks.underline,
  };

  /// The screen says whether the formatting strip is shown. Opening it
  /// asks the core once which marks are on; every caret hold asks again
  /// while it stays open. Closing it stops the asks, and an answer
  /// still out is not drawn.
  void markupShown({required bool shown}) {
    if (shown == _markupShown) {
      return;
    }
    _markupShown = shown;
    _marksRequest += 1;
    _marks = _noMarks;
    _askMarksOn();
  }

  /// Asks the core which marks are on at [_bodySelection], in scalars
  /// and in the view the field shows, while the strip is shown. Never
  /// awaited: whatever led here, a keystroke included, goes on without
  /// it, and only the newest ask's answer is drawn.
  void _askMarksOn() {
    if (!_markupShown || !acceptsEdits) {
      return;
    }
    final request = ++_marksRequest;
    final selection = _bodySelection;
    if (!selection.isValid) {
      _drawMarks(_noMarks);
      return;
    }
    unawaited(
      _core
          .marksOn(
            noteId: noteId,
            at: scalarsBefore(_shown, selection.start),
            end: scalarsBefore(_shown, selection.end),
            view: _view,
          )
          .then(
            (marks) {
              if (request == _marksRequest) {
                _drawMarks((
                  bold: marks.bold,
                  italic: marks.italic,
                  underline: marks.underline,
                ));
              }
            },
            onError: (Object went) =>
                _marksFailed(went, newest: request == _marksRequest),
          ),
    );
  }

  void _drawMarks(_Marks marks) {
    if (marks == _marks) {
      return;
    }
    _marks = marks;
    _notify();
  }

  /// An ask of the marks that did not answer them. `CoreUnavailable`
  /// locks, as every ask does. Anything else draws all three off, which
  /// claims nothing, and is logged once. **No read is asked for**: a
  /// read does not cure an offset this shell counted wrong, and the
  /// draw it led to would ask again, without end.
  void _marksFailed(Object went, {required bool newest}) {
    if (went is CoreUnavailable) {
      _inTrouble(went);
      return;
    }
    if (newest) {
      _drawMarks(_noMarks);
    }
    if (_loggedMarksTrouble || unreadable) {
      return;
    }
    _loggedMarksTrouble = true;
    final what = went is CoreRefused ? went.failure.runtimeType : went;
    _logger.warning('the core did not say which marks are on: $what');
  }

  /// The selection in body units: the one field's, or the caret's row's
  /// with its line's start added. The markup strip acts on either the
  /// same way (V11), because a mark and a heading are per line in both.
  TextSelection get _bodySelection {
    if (!showsCheckboxes) {
      return body.selection;
    }
    final row = _rowWithCaret;
    if (row == null) {
      return const TextSelection.collapsed(offset: 0);
    }
    final start = lineStartUnits(_shown, row.line);
    final selection = row.controller.selection;
    if (!selection.isValid) {
      return TextSelection.collapsed(offset: start);
    }
    return TextSelection(
      baseOffset: start + selection.baseOffset,
      extentOffset: start + selection.extentOffset,
    );
  }

  /// The row holding the focus, or failing that the one the caret was
  /// last put in — as long as that row is still drawn.
  RowField? get _rowWithCaret {
    final focused = rows.focused;
    if (focused != null) {
      return focused;
    }
    final held = _caretRow;
    return held != null && rows.holds(held) ? held : null;
  }

  // ---------------------------------------------------------------
  // The checklist
  //
  // Every one of these is one core operation, and none of them moves a
  // row here: the answer is read back and drawn. What a tick carries
  // with it, where a dropped row lands and at what level, which rows
  // the checked section holds — all of it is `document.md`'s.
  // ---------------------------------------------------------------

  Future<void> showCheckboxes() => _checklist(const Operation.showCheckboxes());

  /// `deleteChecked` is the answer to the question the screen asks
  /// first when something is ticked (V1); asking is the shell's.
  Future<void> hideCheckboxes({required bool deleteChecked}) =>
      _checklist(Operation.hideCheckboxes(deleteChecked: deleteChecked));

  /// A tap on a box. It moves no caret: nothing here touches a field.
  Future<void> setChecked(int line, {required bool checked}) =>
      _checklist(Operation.setChecked(line: line, checked: checked));

  Future<void> uncheckAll() => _checklist(const Operation.uncheckAll());

  Future<void> deleteCheckedItems() =>
      _checklist(const Operation.deleteCheckedItems());

  /// The drawn `List item` row. The core places the item and says where
  /// the caret went, and the row it lands in takes the focus.
  Future<void> appendItem() => _checklist(const Operation.appendItem());

  /// [view] is what `line` was read against, for a gesture that began
  /// before the rows were last drawn (see [drag]); otherwise the view
  /// shown now.
  Future<void> indent(int line, {int? view}) =>
      _checklist(Operation.indent(line: line), view: view);

  Future<void> outdent(int line, {int? view}) =>
      _checklist(Operation.outdent(line: line), view: view);

  /// A drop. `gap` counts the unchecked rows as drawn: 0 above the
  /// first, n below the last. Sent once, on the drop (V2).
  ///
  /// **`view` is the one the drag was lifted in.** The line and the gap
  /// were read off the rows drawn then, and another device's edit can
  /// be drawn while the finger is still down; naming the view shown at
  /// the drop would have the core move whatever row now stands there.
  /// Named as lifted, a moved view is refused and reconciled (V9).
  Future<void> drag(int line, {required int gap, int? view}) => _checklist(
    Operation.drag(line: line, gap: gap),
    view: view,
  );

  /// The view the rows on screen were drawn from — what a gesture
  /// holds on to when it starts, so its drop names it.
  int get shownView => _view;

  /// The `X` on the caret's row (V7). The core does not say where the
  /// caret goes after it, so the shell holds one where Keep puts it —
  /// the end of the row drawn above, or the start of the row that is
  /// first once this one is gone — and the core carries that anchor
  /// through the delete like any other edit.
  Future<void> deleteLine(int line) async {
    if (!acceptsEdits) {
      return;
    }
    final target = _caretAfterDeleting(line);
    if (target != null) {
      _holdCaret(target);
    }
    await _checklist(Operation.deleteLine(line: line));
  }

  /// Where V7 puts the caret once `line` is deleted, in body units, or
  /// null when no row would be left.
  ///
  /// It reads the rows in the order the answer drew them; the rows a
  /// flat row takes with it are the ones the answer names under it.
  int? _caretAfterDeleting(int line) {
    final note = _note;
    if (note == null) {
      return null;
    }
    final drawn = [
      for (final row in [...note.uncheckedRows, ...note.checkedRows])
        if (!row.context) row,
    ];
    final index = drawn.indexWhere((row) => row.line == line);
    if (index < 0) {
      return null;
    }
    if (index > 0) {
      final above = drawn[index - 1];
      final shown = rows.drawing(above.id)?.shown.length ?? 0;
      return lineStartUnits(_shown, above.line) + shown;
    }
    final flat = drawn.first.parent == null;
    final first = drawn
        .skip(1)
        .where((row) => !flat || row.parent != line)
        .firstOrNull;
    return first == null ? null : lineStartUnits(_shown, first.line);
  }

  Future<void> _checklist(Operation operation, {int? view}) async {
    if (!acceptsEdits) {
      return;
    }
    await _operation(operation, view: view);
    _wants(ReconcileReason.automatic);
    _notify();
    _reconcileWhenReady();
  }

  // ---------------------------------------------------------------
  // The rows' keystroke path — as the body's, a row's line start added
  // ---------------------------------------------------------------

  void _rowReported(RowField row) {
    if (row.controller.isWritingFromCore || _closed || !rows.holds(row)) {
      return;
    }
    if (!acceptsEdits) {
      _putBackRow(row);
      return;
    }
    final next = row.controller.value;
    final delta = diffTexts(
      row.shown,
      next.text,
      caret: next.selection.isCollapsed ? next.selection.baseOffset : null,
    );
    if (delta.isEmpty) {
      if (next.selection != row.shownSelection &&
          next.selection.baseOffset >= 0) {
        row.shownSelection = next.selection;
        _rowCaretMoved(row);
      }
    } else {
      _acceptRow(row, delta, next);
    }
    _reconcileWhenReady();
    // The strip's heading control follows the caret's line, as the
    // screen follows the body's one field.
    _notify();
  }

  /// Takes a row's reported value: the operations sent, `_shown` and
  /// the row's baseline moved together, and every row below moved down
  /// by the line breaks the value brought — a return a keyboard typed
  /// as text, or a paste — so no row's index goes stale before the core
  /// answers with the rows it made.
  void _acceptRow(RowField row, TextDelta delta, TextEditingValue next) {
    final wasAt = row.shownSelection.isCollapsed
        ? row.shownSelection.baseOffset
        : null;
    final start = lineStartUnits(_shown, row.line);
    final operations = bodyOperations(
      delta,
      before: row.shown,
      caretCollapsedAtStart:
          next.selection.isCollapsed && next.selection.start == delta.start,
      caretWasAt: wasAt,
      baseScalars: scalarsBefore(_shown, start),
    );
    final breaks = _breaksIn(next.text) - _breaksIn(row.shown);
    final typed = (inTitle: false, countedIn: _shown);
    _shown = _shown.replaceRange(start, start + row.shown.length, next.text);
    row.shown = next.text;
    row.shownSelection = next.selection;
    rows.shiftAfter(row.line, breaks);
    _caretRow = row;
    _generation += 1;
    for (final operation in operations) {
      _sendEdit(operation, decidesCaret: breaks != 0, typed: typed);
    }
    if (breaks != 0) {
      _wants(ReconcileReason.automatic);
    }
    _holdCaret(start + next.selection.baseOffset);
  }

  /// A row's counterpart of [_putBackBody].
  void _putBackRow(RowField row) {
    if (row.controller.text == row.shown && !row.controller.isComposing) {
      return;
    }
    _generation += 1;
    row.controller.writeValue(
      row.shown,
      row.controller.selection.baseOffset,
      composing: TextRange.empty,
    );
    row.shownSelection = row.controller.selection;
  }

  static int _breaksIn(String text) => '\n'.allMatches(text).length;

  /// A row taking the focus from another is a caret move, even when the
  /// tap lands on the offset that row already had and so reports no
  /// value at all. Without it two items typed in turn undo as one.
  ///
  /// The listeners hear of every row gaining or losing the focus: the
  /// focus moving between two rows reaches no `Focus` around them, and
  /// the `#` picker reads the token in the row holding it.
  void _rowFocused(RowField row) {
    if (row.focusNode.hasFocus &&
        acceptsEdits &&
        !_closed &&
        row != _caretRow) {
      _caretRow = row;
      _rowCaretMoved(row);
    }
    _notify();
  }

  /// A tap on another row reports twice — the focus, then the selection
  /// — and the second `CaretMoved` would end a step the first already
  /// ended. So one is sent unless the last operation was one already.
  void _rowCaretMoved(RowField row) {
    _caretRow = row;
    final units = _rowUnits(row, row.controller.selection.baseOffset);
    if (_lastSentCaretMove) {
      _holdCaret(units);
      return;
    }
    _caretMoved(units);
  }

  /// Return and backspace at a row's start, read from the key and not
  /// from a value: a field with nothing before its caret has nothing to
  /// delete and reports no value at all (`U009`), and a return in a
  /// row makes a row the field cannot hold.
  KeyEventResult _rowKey(RowField row, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final selection = row.controller.selection;
    if (!acceptsEdits ||
        _closed ||
        !rows.holds(row) ||
        row.controller.isComposing ||
        !selection.isValid ||
        !selection.isCollapsed) {
      return KeyEventResult.ignored;
    }
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.backspace && selection.baseOffset == 0) {
      _joinRow(row);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter) {
      _splitRow(row, selection.baseOffset);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  /// A return in a row, drawn as the one field would draw it — a `\n` at
  /// the caret in `_shown`, the tail gone from this row — because
  /// `SplitLine`'s offset describes what it writes and the core counts
  /// it as the shell's own. Which row the tail becomes, and where the
  /// caret goes, is the answer's.
  void _splitRow(RowField row, int units) {
    final start = lineStartUnits(_shown, row.line);
    final at = scalarsBefore(_shown, start + units);
    final head = row.shown.substring(0, units);
    final typed = (inTitle: false, countedIn: _shown);
    _shown = _shown.replaceRange(start + units, start + units, '\n');
    rows.shiftAfter(row.line, 1);
    _generation += 1;
    row.controller.writeValue(head, units);
    row.shown = head;
    row.shownSelection = row.controller.selection;
    _caretRow = row;
    _sendEdit(Operation.splitLine(at: at), decidesCaret: true, typed: typed);
    _wants(ReconcileReason.automatic);
    _reconcileWhenReady();
  }

  /// A backspace at a row's start. What it does is the core's — a join
  /// onto the item above, an outdent, nothing on a ticked row — so it
  /// is **not** drawn ahead of the answer: the operation names a line,
  /// the core counts what it wrote as a change this shell has not seen,
  /// and the offsets sent before the answer is read are rebased through
  /// it. The caret is held first, so an outdent leaves it where it was.
  void _joinRow(RowField row) {
    _caretRow = row;
    _holdCaret(lineStartUnits(_shown, row.line));
    _sendEdit(Operation.joinWithPrevious(line: row.line), decidesCaret: true);
    _wants(ReconcileReason.automatic);
    _reconcileWhenReady();
  }

  Future<void> undo() => _rewind(() => _core.undo(noteId));

  Future<void> redo() => _rewind(() => _core.redo(noteId));

  Future<void> setPinned({required bool pinned}) async {
    await _changed(() => _core.setPinned(noteId: noteId, pinned: pinned));
  }

  Future<void> setArchived({required bool archived}) async {
    await _changed(() => _core.setArchived(noteId: noteId, archived: archived));
  }

  /// Gives the note [colour], or clears it with null: Default.
  Future<void> setColour(String? colour) async {
    await _changed(() => _core.setColour(noteId: noteId, colour: colour));
  }

  /// Puts the label on the note, and answers the core's refusal when it
  /// would not — after the read or the lock its refusal leads to
  /// ([_afterRefusal]).
  Future<Failure?> addLabel(String labelId) =>
      _changed(() => _core.addLabel(noteId: noteId, labelId: labelId));

  Future<void> removeLabel(String labelId) async {
    await _changed(() => _core.removeLabel(noteId: noteId, labelId: labelId));
  }

  Future<String> createLabel(String name) => _core.createLabel(name);

  /// Takes the note out of the trash and keeps it open. The lock goes
  /// the way it came, through the read [_show] draws: [refresh] only
  /// repaints, and the `NoteChanged` a restore raises is this editor's
  /// own, which it does not answer.
  ///
  /// Answers what the core made of the `Restore` itself, which the
  /// more sheet's Restore says over the screen beneath when it leaves:
  /// [WayOutAnswer.notAnswered] when the core did not answer it, or had
  /// stopped answering before it ([trouble]: nothing was sent). A read
  /// after a `Restore` the core took locks as any repaint does, and the
  /// note is restored all the same. Throws nothing, as [_changed] does.
  Future<WayOutAnswer> restore() async {
    var taken = false;
    final refused = await _changed(() async {
      await _core.restore(noteId);
      taken = true;
    });
    _wants(ReconcileReason.automatic);
    _reconcileWhenReady();
    if (taken) {
      return WayOutAnswer.taken;
    }
    return refused == null && _trouble != null
        ? WayOutAnswer.notAnswered
        : WayOutAnswer.refused;
  }

  /// The active labels the `#` picker offers for [token], as the core
  /// matches them — case, accents and `ß` folded there, never here. A
  /// note with no `#` in it asks nothing. None when the core refuses
  /// the read; none, and the editor locked, when it does not answer.
  Future<List<Label>> labelsMatching(String token) async {
    try {
      return await _core.labelsMatching(token);
    } on CoreRefused {
      return const [];
    } on Object catch (went, stackTrace) {
      _inTrouble(went, stackTrace);
      return const [];
    }
  }

  /// Puts the note in the trash, and answers what the core made of it,
  /// which is what the screen's undo offer follows. The screen pops
  /// after it, so nothing is re-read. Throws nothing ([_asked]). A pick
  /// held by [holdLeaveFor] is waited for first, as [leave] waits: its
  /// pictures go on and are trashed with the note, and its sentence is
  /// said before the screen's notice replaces it.
  Future<WayOutAnswer> trashIt() => _leaving(() => _core.trash(noteId));

  /// Deletes the note for good, after a held pick as [trashIt] does,
  /// and answers what the core made of it. Throws nothing ([_asked]).
  Future<WayOutAnswer> deleteForever() =>
      _leaving(() => _core.deleteForever(noteId));

  Future<WayOutAnswer> _leaving(Future<void> Function() asked) async {
    // The screen pops after this and its `leave` must not discard as
    // well, so the way out is taken here rather than left to it.
    _left = true;
    _notify();
    if (!_gone && _picks.isNotEmpty) {
      _closed = true;
      await _picksAnswered();
    }
    await _closeSession();
    return _asked(asked);
  }

  /// The note as the core has it now, drawing nothing from it: what
  /// the more sheet's heading reads, since a keystroke the core took as
  /// asked re-reads nothing and [note] can be older than the last edit.
  /// Null when the core refuses the read, which leaves the editor as it
  /// was, and when it does not answer, which locks it. The caller tells
  /// the two apart by [unreadable].
  Future<Note?> readAgain() async {
    if (_gone) {
      return null;
    }
    try {
      return await _core.note(noteId);
    } on CoreRefused {
      return null;
    } on Object catch (went, stackTrace) {
      _inTrouble(went, stackTrace);
      return null;
    }
  }

  /// Re-reads the note and repaints, writing no value.
  ///
  /// What a mark, a heading or a label needs: the chrome and the runs
  /// move, the text does not, and the input method is not touched.
  /// Throws nothing: a core that does not answer locks the editor.
  Future<void> refresh() async {
    if (_gone) {
      return;
    }
    try {
      final note = await _core.note(noteId);
      if (_disposed || _closed) {
        return;
      }
      _note = note;
      _canUndo = note.canUndo;
      _canRedo = note.canRedo;
      body.showRuns(runsOf(note));
      for (final row in rows.all) {
        if (row.line < note.lines.length) {
          row.controller.showRuns(runsOfLine(note.lines[row.line]));
        }
      }
      _notify();
    } on CoreRefused catch (refused) {
      _readRefused(refused, reopened: false);
    } on Object catch (went, stackTrace) {
      _inTrouble(went, stackTrace);
    }
  }

  /// One operation this screen asked for by name, awaited because
  /// nothing is being typed while a button is pressed. Throws nothing:
  /// a core that does not answer locks the editor, the act lost.
  Future<void> _operation(Operation operation, {int? view}) async {
    if (!acceptsEdits) {
      return;
    }
    _inFlight += 1;
    _lastSentCaretMove = false;
    // Read before the await, as every send does: the view is what the
    // field is showing now, not what it shows when the reply lands.
    final named = view ?? _view;
    try {
      final edited = await _core.edit(
        noteId: noteId,
        operation: operation,
        view: named,
      );
      _answered(edited, decidesCaret: true);
    } on CoreRefused catch (refused) {
      _actRefused(operation);
      _afterRefusal(refused);
    } on Object catch (went, stackTrace) {
      _actRefused(operation);
      _inTrouble(went, stackTrace);
    } finally {
      _inFlight -= 1;
    }
  }

  /// A mark or a heading: the operation, then the runs repainted and
  /// the strip's marks asked after, since a press under a caret moves
  /// them with no text moving.
  ///
  /// **The reconcile is asked for again at the end.** A refusal's own
  /// reconcile, or another device's edit, asked while the operation was
  /// in flight and so did not run; without this it would wait for a
  /// keystroke that may never come. A checklist operation asks in
  /// [_checklist], once for the refusal and its own reason together.
  Future<void> _styled(Operation operation) async {
    await _operation(operation);
    await refresh();
    _askMarksOn();
    _reconcileWhenReady();
  }

  /// Puts a picture on the note: its bytes, and what this shell's
  /// decoder measured. Answers the core's refusal, or null once it is
  /// on.
  ///
  /// Throws [NoteTakesNoPictures], sending nothing, on a note that
  /// takes no edits — trashed, gone or locked while the pick was out —
  /// or whose session has closed, and on a screen finishing with no
  /// pick held. A screen finishing while [holdLeaveFor] holds a pick
  /// still takes that pick's pictures. Rethrows what a core that did
  /// not answer threw, once the editor has locked on it.
  Future<Failure?> attachPicture({
    required Uint8List bytes,
    required int width,
    required int height,
    required String mime,
  }) => _picture(
    Operation.attachPicture(
      bytes: bytes,
      width: width,
      height: height,
      mime: mime,
    ),
  );

  /// Takes a picture off the note. Answers as [attachPicture] does.
  Future<Failure?> removeAttachment(String hash) =>
      _picture(Operation.removeAttachment(hash: hash));

  /// One picture operation, awaited as [_operation] is and redrawn as a
  /// mark is: the attachments move, the text does not.
  ///
  /// **A refusal that wrote nothing is answered, not reconciled.** The
  /// three picture refusals mean the note is as it was, and a reconcile
  /// would be a round trip that can rewrite a field for nothing. The
  /// session's own refusals go through [_afterRefusal], as every act's
  /// does: a read where a read cures them, the lock where none does.
  Future<Failure?> _picture(Operation operation) async {
    if (!_takesPictures) {
      throw const NoteTakesNoPictures();
    }
    _inFlight += 1;
    _lastSentCaretMove = false;
    final named = _view;
    final answered = Completer<void>();
    _picturesInFlight.add(answered.future);
    Failure? refusal;
    try {
      _answered(
        await _core.edit(noteId: noteId, operation: operation, view: named),
        decidesCaret: true,
      );
    } on CoreRefused catch (refused) {
      refusal = refused.failure;
      if (!_wroteNothing(refusal)) {
        _actRefused(operation);
        _afterRefusal(refused);
      }
    } on Object catch (went, stackTrace) {
      // Locked as any ask is, and still thrown: the pick says what
      // did not go on, per picture, after the lock has said why.
      _inTrouble(went, stackTrace);
      rethrow;
    } finally {
      _inFlight -= 1;
      _picturesInFlight.remove(answered.future);
      answered.complete();
    }
    // As in [_styled]: what was asked while this was in flight runs
    // now, whether the picture went on or not.
    _reconcileWhenReady();
    if (refusal != null) return refusal;
    // A finishing screen draws nothing, so the read would be for no one.
    if (!_closed) await refresh();
    return null;
  }

  /// Whether a picture operation is sent. The session has to be open
  /// and the note editable; a finishing screen takes only the pictures
  /// of a pick its way out is waiting for.
  bool get _takesPictures =>
      acceptsEdits && !_sessionClosed && (!_closed || _picks.isNotEmpty);

  static bool _wroteNothing(Failure failure) => switch (failure) {
    Failure_PictureTooLarge() ||
    Failure_PictureTooManyPixels() ||
    Failure_PictureUnreadable() => true,
    _ => false,
  };

  /// Undo and redo: the core rewrote the body, so the field is written
  /// back from it.
  Future<void> _rewind(Future<Reply_Edited> Function() asked) async {
    if (!acceptsEdits) {
      return;
    }
    _inFlight += 1;
    try {
      final edited = await asked();
      _canUndo = edited.canUndo;
      _canRedo = edited.canRedo;
      _wants(ReconcileReason.automatic);
    } on CoreRefused catch (refused) {
      _afterRefusal(refused, carriedAnAct: true);
    } on Object catch (went, stackTrace) {
      _refusedAnAct = true;
      _inTrouble(went, stackTrace);
    } finally {
      _inFlight -= 1;
    }
    _notify();
    _reconcileWhenReady();
  }

  /// A write, then the note read again; a refusal is answered, after
  /// the read or the lock it leads to ([_afterRefusal]). A locked note
  /// is not written — a tap already in flight when the lock lands, or
  /// one from a sheet opened after it — and answers its refusal, or
  /// null where the core did not answer.
  /// Null is therefore "written, or locked meanwhile": the lock says
  /// why. Throws nothing.
  Future<Failure?> _changed(Future<void> Function() asked) async {
    if (unreadable) return _readRefusal;
    try {
      await asked();
      await refresh();
      return null;
    } on CoreRefused catch (refused) {
      _afterRefusal(refused, carriedAnAct: true);
      return refused.failure;
    } on Object catch (went, stackTrace) {
      _refusedAnAct = true;
      _inTrouble(went, stackTrace);
      return null;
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

  @override
  int removedByReturn(String line) => _core.removedByReturn(line);

  @override
  TitleInsertion titleInsertion(int titleLength, String text) =>
      _core.titleInsertion(titleLength, text);

  /// Far more commands than the bridge ever has between an event and
  /// the reply that follows it.
  static const _remembered = 64;
}
