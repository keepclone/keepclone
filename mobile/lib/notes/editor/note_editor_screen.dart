import 'dart:async';

import 'package:flutter/material.dart';
import 'package:keepclone/core/core_bindings.dart'
    show
        CoreEvent,
        CoreEvent_LabelsChanged,
        Failure,
        Failure_AccountFull,
        Failure_AccountNotOpen,
        Failure_LabelNameEmpty,
        Failure_LabelNameInUse,
        Failure_NoAccount,
        Failure_NoSuchLabel,
        Failure_NoSuchNote,
        Failure_SignedOut,
        Label,
        Mark;
import 'package:keepclone/core/core_client.dart';
import 'package:keepclone/core/core_notes.dart';
import 'package:keepclone/core/core_times.dart';
import 'package:keepclone/core/status_presence.dart';
import 'package:logging/logging.dart';

import '../../shared/shared_words.dart';
import '../../shared/trouble_panel.dart';
import '../colour/note_colour_sheet.dart';
import '../colour/note_palette.dart';
import '../labels/label_words.dart';
import '../labels/open_label_sheet.dart';
import '../pictures/picking/device_picture_picker.dart';
import '../pictures/picking/picture_picker.dart';
import '../pictures/picture_arrivals.dart';
import '../pictures/picture_source.dart';
import 'note_body_field.dart';
import 'note_checklist_body.dart';
import 'note_pictures.dart';
import 'note_title_field.dart';
import 'open_note_editor.dart';
import 'widgets/at_the_caret.dart';
import 'widgets/caret_anchor.dart';
import 'widgets/checklist_menu.dart';
import 'widgets/confirm_delete_forever.dart';
import 'widgets/confirm_trash.dart';
import 'widgets/copy_notice_line.dart';
import 'widgets/delete_checked_items_dialog.dart';
import 'widgets/editor_bottom_bar.dart';
import 'widgets/hashtag_under_caret.dart';
import 'widgets/inline_label_picker.dart';
import 'widgets/markup_toolbar.dart';
import 'widgets/note_label_chips.dart';
import 'widgets/raise_keyboard_on_tap.dart';
import 'widgets/say_why_disabled.dart';

final _logger = Logger('NoteEditorScreen');

/// Writing one note, or reading one that is in the trash.
///
/// Everything of the note is in one scroll view — Keep scrolls the
/// title away with the body, and the chips belong under it. Only the
/// app bar, the bottom strip and the `#` picker over the note are
/// outside it; the picker follows its line through the scroll.
///
/// Whether the note takes edits is read off the note, never handed in:
/// a note trashed anywhere while it is open locks in place, and one
/// restored anywhere edits again.
class NoteEditorScreen extends StatefulWidget {
  const NoteEditorScreen({
    required this.core,
    required this.noteId,
    this.justCreated = false,
    this.presence,
    this.picker = const DevicePicturePicker(),
    this.now,
    super.key,
  });

  final CoreClient core;
  final String noteId;

  /// The presence the list or the sync screen was under, handed across
  /// the push: this route is not under `SyncRunning`, and a picture
  /// waiting for space says so only through it. Null where sync is not
  /// running.
  final StatusPresence? presence;

  /// Where the add sheet's two picture rows get their pictures.
  final PicturePicker picker;

  /// Whether the screen that pushed this made the note, which is what
  /// decides whether leaving it empty discards it.
  final bool justCreated;

  /// The clock the more sheet says "Edited …" and "Deleted …" against.
  /// Injected so a test sets the time rather than racing it; the real
  /// app takes the platform's clock.
  final DateTime Function()? now;

  @override
  State<NoteEditorScreen> createState() => _NoteEditorScreenState();
}

/// A `#token` under the caret, and the field it was read from: the body
/// when [rowId] is null, otherwise the checklist row of that id.
typedef _TokenAt = ({HashtagUnderCaret hashtag, String? rowId});

class _NoteEditorScreenState extends State<NoteEditorScreen> {
  late final OpenNoteEditor _editor;
  late final _arrivals = PictureArrivals(widget.core);

  /// The collage, so a tap on a picture of a trashed note opens it
  /// rather than saying the note cannot be edited.
  final _collage = GlobalKey();

  /// The kept copy's line, so a tap on its button on a locked note opens
  /// the note rather than saying why this one takes no edit.
  final _copyLine = GlobalKey();
  final _titleFocus = FocusNode();
  final _bodyFocus = FocusNode();

  /// The body's caret, for the `#` picker; a row's is its own.
  final _bodyAnchor = CaretAnchor();

  /// Held by a `Focus` around the checklist's rows, so it has the focus
  /// exactly when one of them does — the rows' counterpart of
  /// [_bodyFocus] for everything that asks "is the caret in the body".
  final _rowsFocus = FocusNode(skipTraversal: true);

  /// Whether the formatting strip replaces the bottom bar. The editor
  /// is told of every change: it asks the core which marks are on only
  /// while the strip is shown.
  bool get _formatting => _formattingShown;
  set _formatting(bool shown) {
    _formattingShown = shown;
    _editor.markupShown(shown: shown);
  }

  var _formattingShown = false;

  /// The labels the `#` picker draws: the core's answer to the latest
  /// token asked, kept while the next answer is out.
  List<Label> _pickerRows = const [];

  /// The token the core was last asked about, or null before a `#` has
  /// been under the caret — or after [_reaskForTheToken] forgot it.
  String? _askedFor;

  /// How many times the core has been asked, so an answer knows whether
  /// a later ask has overtaken it.
  var _asks = 0;

  /// Follows the core's events for `LabelsChanged`, which re-asks the
  /// `#` picker's token; the note's own events are the editor's.
  late final StreamSubscription<CoreEvent> _events;

  /// The label sheet is being read or is open: a second tap while the
  /// read is out would open a second sheet.
  var _labelling = false;

  /// Whether the note was in the trash when last drawn, or null before
  /// the first read — which is what keeps a note opened in the trash
  /// from being said to have moved there.
  bool? _drawnTrashed;

  /// Whether the screen is already closing on a note that is gone.
  var _closingGone = false;

  /// Whether the lock on a note the core no longer reads has been said
  /// since it landed.
  var _saidUnreadable = false;

  /// Whether the fields have been let go of for the way out.
  var _leftTheFields = false;

  @override
  void initState() {
    super.initState();
    _editor = OpenNoteEditor(
      core: widget.core,
      noteId: widget.noteId,
      justCreated: widget.justCreated,
    );
    _editor
      ..addListener(_followTheTrash)
      ..addListener(_closeOnceGone)
      ..addListener(_followTheLock)
      ..addListener(_followTheWayOut)
      ..addListener(_sayWhatCouldNotBePlaced);
    _titleFocus.addListener(_titleFocusChanged);
    _rowsFocus.addListener(_redraw);
    // The picker and the toolbar's heading both follow the caret, so
    // the screen redraws with the field rather than only with a reply;
    // the body taking the focus back puts a token under the caret too.
    _bodyFocus.addListener(_bodyChanged);
    _editor.body.addListener(_bodyChanged);
    _editor.addListener(_rowsChanged);
    _events = widget.core.events.listen(_heard);
    unawaited(_open());
  }

  Future<void> _open() async {
    await _editor.open();
    if (mounted && widget.justCreated && _editor.acceptsEdits) {
      _bodyFocus.requestFocus();
    }
  }

  @override
  void dispose() {
    // `leave` ends the session with exactly one CloseNote whatever
    // `_editor.dispose` sets — for a new note with no words, after it
    // has read the note — so nothing here has to wait for it. The way
    // out's listener goes first: this context reaches no focus scope.
    // The events go before the focus nodes, which a re-ask reads.
    _editor.removeListener(_followTheWayOut);
    unawaited(_events.cancel());
    unawaited(_editor.leave());
    _titleFocus.dispose();
    _bodyFocus.dispose();
    _rowsFocus.dispose();
    _editor.dispose();
    _arrivals.dispose();
    super.dispose();
  }

  void _redraw() {
    if (mounted) {
      setState(() {});
    }
  }

  /// The formatting strip acts on the body, so the title taking the
  /// focus closes it.
  void _titleFocusChanged() {
    if (_titleFocus.hasFocus && _formatting) {
      _formatting = false;
    }
    _redraw();
  }

  /// The title's `next` key: the caret goes to the **end** of the body —
  /// on a checklist, to the end of the first row drawn.
  void _handOffToTheBody() {
    if (!_editor.showsCheckboxes) {
      _bodyFocus.requestFocus();
      _editor.body.selection = TextSelection.collapsed(
        offset: _editor.body.text.length,
      );
      return;
    }
    final first = _editor.note?.uncheckedRows.firstOrNull;
    final field = first == null ? null : _editor.rows.drawing(first.id);
    if (field != null) {
      field.focusNode.requestFocus();
      field.controller.selection = TextSelection.collapsed(
        offset: field.controller.text.length,
      );
    }
  }

  /// "Is the caret in the body", whichever body is drawn.
  bool get _caretInBody => _bodyFocus.hasFocus || _rowsFocus.hasFocus;

  /// Leaves once [OpenNoteEditor.leave] has answered, saying so when the
  /// note was discarded. The discard replaces whatever sentence is on
  /// screen, as every other sentence here does: the messenger is the
  /// app's, so one the list said can still be up.
  ///
  /// A second back while this waits pops at once — `leave` answers it
  /// false — so the messenger and the route are taken first: the
  /// discard is still said, over whatever is underneath by then.
  ///
  /// Back and the more sheet's Restore leave on the first use whatever
  /// the core answers: neither the editor's `leave` nor its `restore`
  /// throws. A Restore the core did not answer is said over the screen
  /// beneath; back says nothing more, since leaving is what it asked
  /// for.
  Future<void> _leave({bool restoring = false}) async {
    final messenger = ScaffoldMessenger.of(context);
    final navigator = Navigator.of(context);
    final route = ModalRoute.of(context);
    final restored = restoring ? await _editor.restore() : null;
    final discarded = await _editor.leave();
    if (_closingGone) {
      return;
    }
    if (discarded) {
      messenger
        ..removeCurrentSnackBar()
        ..showSnackBar(const SnackBar(content: Text('Empty note discarded')));
    }
    // The route stays mounted through its exit animation, so one popped
    // while this awaited — by a second back, or a gone close — would
    // otherwise be popped past, taking the screen beneath with it.
    if (route != null && route.isCurrent) {
      navigator.pop();
    }
    if (restored == WayOutAnswer.notAnswered) {
      sayItWasNotRestored(messenger);
    }
  }

  void _sayItCannotBeEdited() =>
      sayItCannotBeEdited(context, restore: _restoreHere);

  /// A snackbar's Restore: the note comes back and stays open, as the
  /// old client's did. The more sheet's Restore leaves instead.
  void _restoreHere() => unawaited(_editor.restore());

  /// The note went into the trash while it was open — another device
  /// put it there, since this one pops when it trashes. The fields are
  /// already read-only; the keyboard goes, the strip and the picker
  /// close, every popup over the editor closes as the lock's does, and
  /// the move is said once. Coming back out says nothing.
  void _followTheTrash() {
    if (!_editor.isOpen) {
      return;
    }
    final before = _drawnTrashed;
    _drawnTrashed = _editor.trashed;
    if (before != false || !_editor.trashed || !mounted) {
      return;
    }
    FocusScope.of(context).unfocus();
    _formatting = false;
    _closePopupsOverTheEditor();
    sayItWasMovedToTrash(context, restore: _restoreHere);
  }

  /// The note is gone from the account — deleted for good on another
  /// device, most often — so there is nothing left to show or do here.
  /// The screen closes, with every sheet or question open over it, and
  /// the sentence is said over what is underneath. A copy the core kept
  /// is the list's banner's to announce.
  ///
  /// The messenger and the navigator are taken before anything moves:
  /// once the route is gone this context reaches neither. The session
  /// ends through [OpenNoteEditor.leave] like every other way out.
  void _closeOnceGone() {
    if (!_editor.gone || _closingGone || !mounted) {
      return;
    }
    _closingGone = true;
    final messenger = ScaffoldMessenger.of(context);
    final navigator = Navigator.of(context);
    final route = ModalRoute.of(context);
    unawaited(_editor.leave());
    if (route != null && route.isActive) {
      navigator.popUntil((above) => above == route);
      navigator.pop();
    }
    sayItWasDeletedForever(messenger, actLost: _editor.refusedAnAct);
  }

  /// The core will no longer read the note — a fault, the account
  /// closed under it, or the core not answering at all — or would not
  /// store what was done to it, so the editor locked where it stands.
  /// The keyboard goes, the strip closes, every sheet, menu and question
  /// open over the editor closes, and the reason is said once, with
  /// nothing over it; back is the way out. Before the first draw
  /// the [TroublePanel] says it instead, with its Try again.
  void _followTheLock() {
    if (!_editor.isOpen || !mounted) {
      return;
    }
    final said = _saidUnreadable;
    _saidUnreadable = _editor.unreadable;
    if (said || !_editor.unreadable) {
      return;
    }
    FocusScope.of(context).unfocus();
    _formatting = false;
    _closePopupsOverTheEditor();
    _sayItCannotBeRead();
  }

  /// Pops the popups above the editor's route, top first, as a tap
  /// outside each would: a sheet left up would act on a note the
  /// editor refuses — locked, or in the trash — and would hide the
  /// sentence saying so. It stops at the first page — the picture
  /// viewer stays, since such a note's pictures are still looked at,
  /// and drops its Delete by itself — and never reaches below the
  /// editor. Each popup's opener reads the pop as a dismissal.
  void _closePopupsOverTheEditor() {
    final route = ModalRoute.of(context);
    if (route == null || !route.isActive || route.isCurrent) {
      return;
    }
    Navigator.of(
      context,
    ).popUntil((top) => top == route || top is! PopupRoute<Object?>);
  }

  /// Whether the person can change anything here: the note takes edits
  /// and the way out has not begun. Back held by a pick keeps the route
  /// up, but what it would take now would never be drawn or said.
  bool get _editable => _editor.acceptsEdits && !_editor.finishing;

  /// The way out began — back, held while a pick finishes. The keyboard
  /// goes and the strip closes, once; the fields lock with the rebuild.
  void _followTheWayOut() {
    if (!_editor.finishing || _leftTheFields || !mounted) {
      return;
    }
    _leftTheFields = true;
    FocusScope.of(context).unfocus();
    _formatting = false;
  }

  /// A burst of typing the core refused for its view could not be
  /// placed, so the field now shows the note without it: said once per
  /// burst, with what was typed to copy, and with that the note changed
  /// only where it moved under the burst. The editor hands it over
  /// once, and the offer, on the app's messenger, holds it until the
  /// person copies or dismisses it.
  void _sayWhatCouldNotBePlaced() {
    final unplaced = _editor.takeUnplacedTyping();
    if (unplaced != null && mounted) {
      sayTypingCouldNotBePlaced(
        context,
        typed: unplaced.typed,
        noteMoved: unplaced.noteMoved,
      );
    }
  }

  /// The lock's sentence, by its cause: the core's refusal of the read
  /// when there is one, then an act it would not store, then the core
  /// not answering.
  void _sayItCannotBeRead() {
    if (_editor.unreadable) {
      sayItCannotBeRead(
        context,
        refusal: _editor.readRefusal,
        notSaved: _editor.writeRefusal != null,
        actLost: _editor.refusedAnAct,
      );
    }
  }

  /// What a tap on the locked note answers: why it takes no edit.
  void _sayWhyLocked() =>
      _editor.trashed ? _sayItCannotBeEdited() : _sayItCannotBeRead();

  // -----------------------------------------------------------------
  // The `#` picker
  // -----------------------------------------------------------------

  /// The `#token` under the caret of the field holding the focus: the
  /// body's, or on a checklist the focused row's — ticked or not, each
  /// row has a field of its own.
  _TokenAt? get _underCaret {
    if (!_editor.acceptsEdits) {
      return null;
    }
    if (_bodyFocus.hasFocus) {
      final hashtag = _hashtagIn(_editor.body.value);
      return hashtag == null ? null : (hashtag: hashtag, rowId: null);
    }
    final row = _editor.rows.focused;
    final hashtag = row == null ? null : _hashtagIn(row.controller.value);
    return hashtag == null ? null : (hashtag: hashtag, rowId: row!.id);
  }

  static HashtagUnderCaret? _hashtagIn(TextEditingValue value) {
    final selection = value.selection;
    if (!selection.isCollapsed) {
      return null;
    }
    return hashtagUnderCaret(value.text, selection.baseOffset);
  }

  /// The core is asked which labels a token matches each time the token
  /// under the caret changes, and each time the labels move
  /// ([_labelsMoved]), and not before a `#` is there, so a note nobody
  /// labels costs no round trip. The match is the core's: it folds
  /// accents, and a fold here would be a second one.
  void _bodyChanged() {
    _redraw();
    _askWhenTheTokenChanged();
  }

  /// A row's text, caret or focus changing reaches the screen as the
  /// editor's notification, which redraws it; the focus moving from one
  /// row to another is one too (`OpenNoteEditor`'s rows' focus).
  void _rowsChanged() {
    if (_editor.showsCheckboxes) _askWhenTheTokenChanged();
  }

  void _askWhenTheTokenChanged() {
    final token = _underCaret?.hashtag.token;
    if (token == null || token == _askedFor) return;
    unawaited(_askAbout(token));
  }

  /// Draws the core's answer for [token] unless a later ask has gone
  /// out meanwhile: that one's answer is for what is under the caret
  /// now, and an older one landing after it would put back rows for a
  /// token already typed past.
  Future<void> _askAbout(String token) async {
    _askedFor = token;
    final ask = ++_asks;
    final rows = await _editor.labelsMatching(token);
    if (!mounted || ask != _asks) return;
    setState(() => _pickerRows = rows);
  }

  /// `Create "<typed>"`: the name goes to the core as typed, and
  /// whether it is a label already is the core's answer. A name in use
  /// ends on the label that holds it, as the old client's did.
  Future<void> _create(String name, _TokenAt typed) => _label(typed, () async {
    try {
      return await _editor.createLabel(name);
    } on CoreRefused catch (refused) {
      if (refused.failure case Failure_LabelNameInUse(:final labelId)) {
        return labelId;
      }
      rethrow;
    } finally {
      unawaited(_reaskForTheToken());
    }
  });

  Future<void> _pick(Label label, _TokenAt typed) =>
      _label(typed, () async => label.id);

  /// Every tap on the `#` picker ends here: in the label on the note
  /// and the `#token` off the field it was typed in, or in one sentence
  /// with the token left where it was typed. A note locked meanwhile
  /// takes neither; the lock has said why.
  Future<void> _label(_TokenAt typed, Future<String> Function() labelId) async {
    final String? sentence;
    try {
      final id = await labelId();
      // A pass may trash the note while a create is out.
      if (!_editor.acceptsEdits) return;
      final refused = await _editor.addLabel(id);
      sentence = refused == null ? null : _pickerRefused(refused);
    } on CoreRefused catch (refusal) {
      _say(_pickerRefused(refusal.failure));
      return;
    } on Object {
      _say(coreIsGone);
      return;
    }
    if (sentence == null) {
      _takeOff(typed);
    } else {
      _say(sentence);
    }
  }

  /// Takes the `#token` off the field it was typed in, if that field
  /// still reads it as it was typed.
  ///
  /// The field is written the way the platform would write it, so the
  /// delete goes to the core down the same path a backspace does. A row
  /// is looked up by its id now, not the field the tap saw: a create is
  /// out for a round trip, in which the row can be redrawn, moved by
  /// another device's edit, or deleted — and then nothing is taken off.
  void _takeOff(_TokenAt typed) {
    if (!mounted) return;
    final rowId = typed.rowId;
    final field = rowId == null
        ? _editor.body
        : _editor.rows.drawing(rowId)?.controller;
    if (field == null) return;
    final hashtag = typed.hashtag;
    final text = field.text;
    final spelled = '#${hashtag.token}';
    if (!text.startsWith(spelled, hashtag.start)) return;
    field.value = TextEditingValue(
      text: text.replaceRange(
        hashtag.start,
        hashtag.start + spelled.length,
        '',
      ),
      selection: TextSelection.collapsed(offset: hashtag.start),
    );
  }

  /// What a refused create says, in the labels screen's own words:
  /// nothing a `Failure` carries is rendered.
  static String _pickerRefused(Failure failure) => switch (failure) {
    Failure_LabelNameEmpty() => labelNeedsName,
    Failure_NoSuchLabel() => labelIsGone,
    Failure_SignedOut() => signedOut,
    Failure_AccountFull() =>
      'This account is full. Empty the trash, or remove some pictures.',
    _ => labelsNotChanged,
  };

  void _say(String sentence) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..removeCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(sentence)));
  }

  // -----------------------------------------------------------------
  // The label sheet
  // -----------------------------------------------------------------

  /// Opens the batch bar's label sheet over this one note, from a chip
  /// or the more sheet's `Labels`.
  ///
  /// It sends over [NoteEditorScreen.core] and never over the session's
  /// client: each write then raises a `NoteChanged` this editor did not
  /// send, which re-reads the note, so the chips follow every tap while
  /// the sheet is still open. A read that fails opens nothing and says
  /// so here.
  Future<void> _openLabels() async {
    if (_editor.unreadable) {
      _sayItCannotBeRead();
      return;
    }
    if (_labelling) return;
    _labelling = true;
    try {
      final unread = await openLabelSheet(
        context,
        core: widget.core,
        noteIds: [widget.noteId],
      );
      if (!mounted) return;
      if (unread == null) {
        await _reaskForTheToken();
      } else {
        _say(unread);
      }
    } finally {
      _labelling = false;
    }
  }

  void _heard(CoreEvent event) {
    if (event is CoreEvent_LabelsChanged) _labelsMoved();
  }

  /// A label renamed, trashed or made — on another device, on the labels
  /// screen, or by this picker — leaves the `#` picker's rows out of
  /// date. The event says nothing of what moved, so the token under the
  /// caret is asked again as a keystroke would ask it.
  void _labelsMoved() => unawaited(_reaskForTheToken());

  /// A label made in the sheet or by a create is one the `#` picker's
  /// rows do not hold, and one moved anywhere may be drawn as it was: the
  /// core is asked again at once about the token under the caret now,
  /// not on the next keystroke — or, with the focus still in the sheet,
  /// as soon as the body takes it back. With no token there, the token
  /// asked is forgotten, so the next `#` on it asks afresh.
  Future<void> _reaskForTheToken() async {
    _askedFor = null;
    final token = _underCaret?.hashtag.token;
    if (token != null) await _askAbout(token);
  }

  // -----------------------------------------------------------------
  // The note a kept copy was made from
  // -----------------------------------------------------------------

  /// Pushes the editor of the note this copy was made from over this
  /// one, so back returns here. Not the review: the editor may not reach
  /// `sync/`, and the note is all the review would have added.
  ///
  /// This copy is read again on the way back, writing no value: what
  /// was done there — a delete forever, say — moves this line and
  /// raises nothing this editor hears.
  Future<void> _openTheNote(String noteId) async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => NoteEditorScreen(
          core: widget.core,
          noteId: noteId,
          presence: widget.presence,
          picker: widget.picker,
          now: widget.now,
        ),
      ),
    );
    if (mounted) await _editor.refresh();
  }

  // -----------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) {
          unawaited(_leave());
        }
      },
      child: PictureSource(
        core: widget.core,
        arrivals: _arrivals,
        presence: widget.presence,
        child: ListenableBuilder(
          listenable: _editor,
          builder: (context, _) => _scaffold(context),
        ),
      ),
    );
  }

  /// Whether the first read failed, or was refused. The fields refuse
  /// input until a read answers, so without a word here they would sit
  /// empty and locked with nothing said.
  bool get _couldNotOpen => !_editor.isOpen && _editor.unreadable;

  /// What a greyed control answers a tap with: the trash's sentence on
  /// a trashed note, the lock's on one the core no longer reads,
  /// nothing on one not read yet.
  VoidCallback? get _onDisabledTap =>
      _editor.trashed || (_editor.isOpen && _editor.unreadable)
      ? _sayWhyLocked
      : null;

  /// The whole screen wears the note's colour, the way Keep does,
  /// resolved once per draw so the body, both bars and the row in the
  /// hand cannot disagree about it (ADR-0033). Both bars paint nothing
  /// of their own over it: the one visible step a coloured note has
  /// room for is the controls', and a picture's while it is not drawn
  /// yet. Default is null, and every role stays the scheme's.
  Widget _scaffold(BuildContext context) {
    final editing = _editable;
    final colours = Theme.of(context).colorScheme;
    final fill = NotePalette.surfaceOf(_editor.colour, colours);
    final control = fill == null
        ? null
        : NotePalette.controlSurfaceOf(fill, colours);
    return Scaffold(
      backgroundColor: fill,
      appBar: AppBar(
        backgroundColor: fill == null ? null : Colors.transparent,
        scrolledUnderElevation: 0,
        actionsPadding: const EdgeInsetsDirectional.only(end: 12),
        actions: [
          _Pill(
            icon: _editor.pinned ? Icons.push_pin : Icons.push_pin_outlined,
            name: _editor.pinned ? 'Unpin' : 'Pin',
            surface: control,
            onPressed: editing
                ? () => unawaited(_editor.setPinned(pinned: !_editor.pinned))
                : null,
            onDisabledTap: _onDisabledTap,
          ),
          _Pill(
            icon: _editor.archived ? Icons.unarchive : Icons.archive_outlined,
            name: _editor.archived ? 'Unarchive' : 'Archive',
            surface: control,
            onPressed: editing
                ? () => unawaited(
                    _editor.setArchived(archived: !_editor.archived),
                  )
                : null,
            onDisabledTap: _onDisabledTap,
          ),
        ],
        bottom: _editor.bringingPicturesIn ? const _BringingPicturesIn() : null,
      ),
      body: _couldNotOpen
          ? TroublePanel(
              sentence: 'This note could not be opened.',
              onRetry: () => unawaited(_open()),
            )
          : _note(context, fill: fill, control: control),
      bottomNavigationBar: _AboveTheKeyboard(
        child: _strip(fill: fill, control: control),
      ),
    );
  }

  Widget _note(
    BuildContext context, {
    required Color? fill,
    required Color? control,
  }) {
    final readOnly = !_editable;
    final note = SingleChildScrollView(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (_editor.attachments.isNotEmpty)
            NoteCollage(
              key: _collage,
              attachments: _editor.attachments,
              onOpen: _openPicture,
              surface: control,
            ),
          // Edge to edge above, inset below: the collage is drawn where
          // Keep draws it, and the text keeps its margin.
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: NoteTitleField(
                        controller: _editor.title,
                        focusNode: _titleFocus,
                        readOnly: readOnly,
                        onMoveToBody: _handOffToTheBody,
                        askTitleInsertion: widget.core.titleInsertion,
                        // Keep's toast, in its words ("Titel ist zu
                        // lang."), for a paste and a keystroke alike.
                        onTooLong: () => _say('Title is too long'),
                        surface: fill,
                      ),
                    ),
                    if (_editor.showsCheckboxes)
                      Padding(
                        padding: const EdgeInsets.only(top: 36),
                        child: ChecklistMenu(
                          anythingTicked: _anythingTicked,
                          readOnly: readOnly,
                          onSelected: (command) => unawaited(_run(command)),
                          surface: fill,
                        ),
                      ),
                  ],
                ),
                if (_editor.copyNotice case final notice?)
                  CopyNoticeLine(
                    key: _copyLine,
                    notice: notice,
                    onOpenTheNote: (noteId) => unawaited(_openTheNote(noteId)),
                    surface: fill,
                  ),
                if (_editor.showsCheckboxes)
                  Focus(
                    focusNode: _rowsFocus,
                    canRequestFocus: false,
                    child: NoteChecklistBody(
                      editor: _editor,
                      readOnly: readOnly,
                      surface: fill,
                    ),
                  )
                else
                  NoteBodyField(
                    controller: _editor.body,
                    focusNode: _bodyFocus,
                    readOnly: readOnly,
                    anchor: _bodyAnchor,
                  ),
                NoteLabelChips(
                  labels: _editor.labels,
                  readOnly: readOnly,
                  onTap: () => unawaited(_openLabels()),
                ),
              ],
            ),
          ),
        ],
      ),
    );
    final picker = _pickerAtTheCaret();
    // The whole visible note area, however short the note: the picker
    // is placed and clipped in it, and stands over the scroll view, so
    // a tap on it reaches neither the text beneath nor the wrappers.
    return SizedBox.expand(
      child: Stack(
        children: [
          _takingTaps(note),
          if (picker != null) Positioned.fill(child: picker),
        ],
      ),
    );
  }

  Widget _takingTaps(Widget note) {
    if (_editor.trashed || _editor.unreadable) {
      // A `Listener` and not a gesture: it never enters the arena, so
      // selecting and scrolling a locked note still work. A picture is
      // still opened, to be looked at.
      return Listener(
        onPointerUp: (event) {
          if (_onTheCollage(event.position)) return;
          if (_on(_copyLine, event.position)) return;
          _sayWhyLocked();
        },
        child: note,
      );
    }
    if (_editor.finishing) {
      return note;
    }
    return RaiseKeyboardOnTap(
      focusNode: _editor.showsCheckboxes ? _rowsFocus : _bodyFocus,
      child: note,
    );
  }

  /// The `#` picker at the token under the caret, in the field it is
  /// typed in, or null while there is none — or while that row is not
  /// drawn.
  Widget? _pickerAtTheCaret() {
    final typed = _underCaret;
    if (typed == null) return null;
    final rowId = typed.rowId;
    final anchor = rowId == null
        ? _bodyAnchor
        : _editor.rows.drawing(rowId)?.anchor;
    if (anchor == null) return null;
    final hashtag = typed.hashtag;
    return AtTheCaret(
      anchor: anchor,
      start: hashtag.start,
      // The token is what lies between the `#` and the caret.
      caret: hashtag.start + 1 + hashtag.token.length,
      child: InlineLabelPicker(
        token: hashtag.token,
        labels: _pickerRows,
        onCreate: (name) => unawaited(_create(name, typed)),
        onPick: (label) => unawaited(_pick(label, typed)),
      ),
    );
  }

  // -----------------------------------------------------------------
  // The pictures
  // -----------------------------------------------------------------

  bool _onTheCollage(Offset position) => _on(_collage, position);

  /// Whether [position] is inside the widget [key] is on, which is what
  /// keeps a tap on the collage or the copy's line from saying why a
  /// locked note takes no edit: both still answer.
  static bool _on(GlobalKey key, Offset position) {
    final box = key.currentContext?.findRenderObject();
    if (box is! RenderBox || !box.hasSize) return false;
    return (Offset.zero & box.size).contains(box.globalToLocal(position));
  }

  /// The source is built from what this screen holds, never looked up:
  /// the one it mounts is below this context, not above it.
  void _openPicture(int index) {
    // A route pushed now would be the one the way out pops.
    if (_editor.finishing) return;
    FocusScope.of(context).unfocus();
    unawaited(
      openPictureViewer(
        context,
        editor: _editor,
        core: widget.core,
        arrivals: _arrivals,
        presence: widget.presence,
        index: index,
      ),
    );
  }

  void _addPictures({required bool fromTheCamera}) => unawaited(
    addPictures(
      context,
      editor: _editor,
      picker: widget.picker,
      fromTheCamera: fromTheCamera,
    ),
  );

  // -----------------------------------------------------------------
  // The checklist's menu
  // -----------------------------------------------------------------

  bool get _anythingTicked =>
      _editor.note?.checkedRows.any((row) => !row.context) ?? false;

  /// Hiding asks first while something is ticked (V1); the other two
  /// entries ask nothing, because each is one undo step and the strip
  /// below offers the undo.
  Future<void> _run(ChecklistCommand command) async {
    switch (command) {
      case ChecklistCommand.hide:
        await _hideCheckboxes();
      case ChecklistCommand.uncheckAll:
        await _editor.uncheckAll();
      case ChecklistCommand.deleteChecked:
        await _editor.deleteCheckedItems();
    }
  }

  Future<void> _hideCheckboxes() async {
    if (!_anythingTicked) {
      await _editor.hideCheckboxes(deleteChecked: false);
      return;
    }
    final deleting = await askAboutCheckedItems(context);
    if (deleting == null) {
      return;
    }
    await _editor.hideCheckboxes(deleteChecked: deleting);
  }

  /// The palette over this one note, the current colour ticked. Each
  /// pick is sent as it is made and the sheet stays up; the screen
  /// repaints on the colour the core reads back, never on the tap.
  /// A pick never closes it from here: a refused colour leads to the
  /// lock, the trash or the note gone, and each closes every popup over
  /// the editor itself.
  void _openColours() => unawaited(
    showNoteColourSheet(
      context,
      selected: _editor.colour,
      onChosen: (colour) {
        unawaited(_editor.setColour(colour));
        return Future.value(true);
      },
    ),
  );

  Widget _strip({required Color? fill, required Color? control}) {
    if (_formatting && _editable) {
      return MarkupToolbar(
        heading: _editor.headingUnderCaret,
        bold: _editor.markIsOn(Mark.bold),
        italic: _editor.markIsOn(Mark.italic),
        underline: _editor.markIsOn(Mark.underline),
        onHeading: (heading) => unawaited(_editor.setHeading(heading)),
        onMark: (mark) => unawaited(_editor.toggleMark(mark)),
        onClearMarks: () => unawaited(_editor.clearMarks()),
        onClose: () => setState(() => _formatting = false),
        surface: fill,
      );
    }
    return EditorBottomBar(
      controlSurface: control,
      canUndo: _editor.canUndo,
      canRedo: _editor.canRedo,
      canFormat: _caretInBody,
      readOnly: !_editable,
      finishing: _editor.finishing,
      locked: _lockedAfterTheDraw,
      trashed: _editor.trashed,
      readStamps: _readStamps,
      now: widget.now ?? DateTime.now,
      showsCheckboxes: _editor.showsCheckboxes,
      onShowCheckboxes: () => unawaited(_editor.showCheckboxes()),
      onColour: _openColours,
      onTakePhoto: () => _addPictures(fromTheCamera: true),
      onAddImage: () => _addPictures(fromTheCamera: false),
      onFormatting: () => setState(() => _formatting = true),
      onUndo: () => unawaited(_editor.undo()),
      onRedo: () => unawaited(_editor.redo()),
      onDelete: () => unawaited(_trash()),
      onRestore: () => unawaited(_leave(restoring: true)),
      onDeleteForever: () => unawaited(_confirmDeleteForever()),
      onLabels: () => unawaited(_openLabels()),
      onDisabledTap: _onDisabledTap,
    );
  }

  /// Whether the drawn note is locked: the core no longer reads it, or
  /// would not store a write. Before the first draw the [TroublePanel]
  /// stands in for the lock, and More stays as it is.
  bool get _lockedAfterTheDraw => _editor.isOpen && _editor.unreadable;

  /// The stamps for the more sheet's heading, or null when the read
  /// locked the editor and the sheet would cover the lock's sentence. A
  /// read the core refuses locks nothing and heads the sheet from the
  /// drawn note.
  Future<NoteStamps?> _readStamps() async {
    final read = await _editor.readAgain();
    if (_lockedAfterTheDraw) {
      return null;
    }
    final note = read ?? _editor.note;
    return (updatedTime: note?.updatedTime, trashedTime: note?.trashedTime);
  }

  /// Asks the list's question with the trash's days, and trashes
  /// and leaves only on a yes. A note trashed elsewhere while it asks
  /// is not sent again and keeps the editor: the lock has said so,
  /// with Restore.
  ///
  /// A trash the core took is followed by the notice and its Undo, over
  /// whatever pushed the editor: the list, or the sync screen. The
  /// question stays before it because the note leaves every device and
  /// the Undo is gone in seconds. A gone close has said its own
  /// sentence, and a refused trash is offered nothing to undo.
  ///
  /// The messenger, the navigator and the route are taken first: after
  /// a pop this context reaches none of them. The route is popped only
  /// while it is still the current one — back pressed while the `Trash`
  /// is out has popped it already, and the route stays mounted through
  /// its exit, so a second pop would take the screen beneath with it.
  /// Whoever popped, the person is beneath with the note trashed, so
  /// the notice follows either way.
  ///
  /// A `Trash` the core does not answer leaves too, and the screen
  /// beneath says the note was not moved, with nothing to undo. A
  /// window read it does not answer keeps the editor, since nothing was
  /// asked yet, and says the same; a refused one asks to try again.
  Future<void> _trash() async {
    if (_editor.unreadable) {
      _sayItCannotBeRead();
      return;
    }
    final messenger = ScaffoldMessenger.of(context);
    final navigator = Navigator.of(context);
    final route = ModalRoute.of(context);
    final int windowDays;
    try {
      windowDays = await widget.core.trashWindow();
    } on CoreRefused {
      _say('The trash could not be read. Try again.');
      return;
    } on Object catch (went, stackTrace) {
      _logger.severe(
        'the core did not answer the trash window',
        went,
        stackTrace,
      );
      sayItWasNotMovedToTrash(messenger);
      return;
    }
    // Asked over this route only while it is still the top one: back,
    // or the open phase ending, can pop it while the window is read.
    if (!mounted || _editor.gone) return;
    if (route != null && !route.isCurrent) return;
    final going = await confirmTrashNotes(
      context,
      count: 1,
      windowDays: windowDays,
    );
    if (!going || !_editable) return;
    final answer = await _editor.trashIt();
    if (_closingGone) return;
    if (route != null && route.isCurrent) {
      navigator.pop();
    }
    switch (answer) {
      case WayOutAnswer.taken:
        _sayMovedToTrash(messenger, core: widget.core, noteId: widget.noteId);
      case WayOutAnswer.notAnswered:
        sayItWasNotMovedToTrash(messenger);
      case WayOutAnswer.refused || WayOutAnswer.unreadChange:
        break;
    }
  }

  /// Built from the core and the id alone: the Undo is pressed after
  /// this screen has gone, and must not reach back into its state.
  /// `persist: false`, as the list's own, because a snackbar carrying
  /// an action persists by default.
  static void _sayMovedToTrash(
    ScaffoldMessengerState messenger, {
    required CoreClient core,
    required String noteId,
  }) {
    messenger
      ..removeCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          persist: false,
          content: const Text('Note moved to trash'),
          action: SnackBarAction(
            label: 'Undo',
            onPressed: () => unawaited(_undoTheTrash(messenger, core, noteId)),
          ),
        ),
      );
  }

  /// The Undo is a `Restore`, which reaches every device like any
  /// other; the closed session is not reopened for it. Only what went
  /// wrong is said: a restored note is back on the screen beneath.
  ///
  /// A `Restore` is a local write, so the account refusals it meets are
  /// the phase gate's, once the account has closed under this device —
  /// never the server's `SignedOut` or `AccountFull`. The Undo cannot
  /// be pressed again, so nothing is asked to be tried again.
  static Future<void> _undoTheTrash(
    ScaffoldMessengerState messenger,
    CoreClient core,
    String noteId,
  ) async {
    final String sentence;
    try {
      await core.restore(noteId);
      return;
    } on CoreRefused catch (refused) {
      if (refused.failure is Failure_NoSuchNote) {
        sayItWasDeletedForever(messenger, actLost: false);
        return;
      }
      sentence = switch (refused.failure) {
        Failure_NoAccount() ||
        Failure_AccountNotOpen() ||
        Failure_SignedOut() => signedOut,
        _ => 'That note could not be restored. It is still in the trash.',
      };
    } on Object {
      sentence = coreIsGone;
    }
    messenger
      ..removeCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(sentence)));
  }

  /// Asks, then deletes for good and leaves, whatever the core answers.
  /// A delete it did not answer, or refused over a change this device
  /// cannot read yet, is said over the screen beneath, through the
  /// messenger taken before the question: a delete that did nothing must
  /// not look like one that worked.
  ///
  /// It pops only its own route, as the trash does: one popped while the
  /// delete was out — the open phase ending pops every route over it —
  /// is still mounted through its exit animation.
  Future<void> _confirmDeleteForever() async {
    final messenger = ScaffoldMessenger.of(context);
    final navigator = Navigator.of(context);
    final route = ModalRoute.of(context);
    if (await confirmDeleteForever(context)) {
      final answer = await _editor.deleteForever();
      if (mounted && !_closingGone) {
        if (route != null && route.isCurrent) navigator.pop();
        switch (answer) {
          case WayOutAnswer.notAnswered:
            sayItWasNotDeleted(messenger);
          case WayOutAnswer.unreadChange:
            sayItWasNotDeletedOverAnUnreadChange(messenger);
          case WayOutAnswer.taken || WayOutAnswer.refused:
            break;
        }
      }
    }
  }
}

/// The bar under the app bar while a pick is being brought in: the
/// resize `image_picker` runs after the system picker has closed, the
/// attaches, and back held until they have answered. Without it both
/// read as a frozen screen. Its colours are the scheme's.
class _BringingPicturesIn extends StatelessWidget
    implements PreferredSizeWidget {
  const _BringingPicturesIn();

  static const _height = 4.0;

  @override
  Size get preferredSize => const Size.fromHeight(_height);

  @override
  Widget build(BuildContext context) => const LinearProgressIndicator(
    minHeight: _height,
    semanticsLabel: 'Adding pictures',
  );
}

/// Lifts the strip over the keyboard.
///
/// Load-bearing twice: it raises the strip, and it grows the height the
/// body gives up, so the caret never sits under the strip. No animation
/// — the platform's inset already streams in.
class _AboveTheKeyboard extends StatelessWidget {
  const _AboveTheKeyboard({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: child,
    );
  }
}

/// An app bar action, as a rounded pill.
///
/// Neither pill takes an `isSelected` fill: the state is already said
/// twice, by the glyph and by the name, and a fill would put the accent
/// colour in the app bar.
class _Pill extends StatelessWidget {
  const _Pill({
    required this.icon,
    required this.name,
    required this.surface,
    required this.onPressed,
    required this.onDisabledTap,
  });

  final IconData icon;
  final String name;

  /// The pill's fill over a coloured note, or null on Default, where it
  /// takes the scheme's step over `surface`.
  ///
  /// On it the icon is `onSurface`, the pair the colour test holds and
  /// the step is sized for; the SDK's `onSurfaceVariant` falls short of
  /// 4.5:1 there. Only while enabled: greyed, the SDK's faded ink stays.
  final Color? surface;
  final VoidCallback? onPressed;
  final VoidCallback? onDisabledTap;

  @override
  Widget build(BuildContext context) {
    final colours = Theme.of(context).colorScheme;
    return SayWhyDisabled(
      when: onPressed == null && onDisabledTap != null,
      say: onDisabledTap ?? () {},
      child: IconButton(
        onPressed: onPressed,
        tooltip: name,
        style: IconButton.styleFrom(
          backgroundColor: surface ?? colours.surfaceContainerHighest,
          foregroundColor: surface == null ? null : colours.onSurface,
          shape: const RoundedRectangleBorder(
            borderRadius: BorderRadius.all(Radius.circular(12)),
          ),
        ),
        icon: Icon(icon, semanticLabel: name),
      ),
    );
  }
}
