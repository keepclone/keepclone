import 'dart:async';

import 'package:flutter/material.dart';

import '../../core/core_bindings.dart' as core;
import '../../core/core_client.dart';
import '../../core/core_notes.dart';
import '../../core/core_settings.dart';
import '../../shared/shared_words.dart';
import '../../shared/trouble_panel.dart';
import '../../sync/sync_presence.dart';
import '../../sync/sync_running.dart';
import '../../sync/widgets/run_covered.dart';
import '../../sync/widgets/sync_banners.dart';
import '../../sync/widgets/sync_status_action.dart';
import '../colour/note_colour_sheet.dart';
import '../editor/note_editor_screen.dart';
import '../editor/widgets/confirm_delete_forever.dart';
import '../editor/widgets/confirm_trash.dart';
import '../labels/labels_screen.dart';
import '../labels/open_label_sheet.dart';
import '../pictures/picture_arrivals.dart';
import '../pictures/picture_source.dart';
import 'drag/card_drag.dart';
import 'masonry_section.dart';
import 'notes_destination.dart';
import 'open_notes_view.dart';
import 'selection.dart';
import 'trash_actions.dart';
import 'trash_view.dart';
import 'widgets/confirm_empty_trash.dart';
import 'widgets/notes_drawer.dart';
import 'widgets/read_refused_banner.dart';
import 'widgets/selection_app_bar.dart';
import 'widgets/sort_order_sheet.dart';

/// The screen the app opens on: this account's notes, as Keep lays them
/// out, and every view the drawer reaches from it.
///
/// It owns one [OpenNotesView], one [ScrollController], the layout it
/// draws in, the destination showing and the selection. Which notes a view
/// holds, in what order and where the pinned section ends are none of
/// its business — those are the core's, and this draws what a window of
/// them answered (`mobile/doc/architecture/notes-list.md`).
class NotesListScreen extends StatefulWidget {
  const NotesListScreen({
    required this.core,
    required this.onAccount,
    required this.onSettings,
    super.key,
  });

  final CoreClient core;

  /// Opens the account, and answers when that route is left again.
  ///
  /// A callback rather than a push of its own: the account screens are
  /// `auth`'s and the composition root already reaches them, so the
  /// drawer naming one would put an edge in the registry for one
  /// destination. The pause around it is this screen's either way.
  final Future<void> Function() onAccount;

  /// Opens settings, and answers when that route is left again. A
  /// callback for the reason [onAccount] is one: the kit row on it is
  /// `auth`'s, and the composition root already reaches it.
  final Future<void> Function() onSettings;

  @override
  State<NotesListScreen> createState() => _NotesListScreenState();
}

class _NotesListScreenState extends State<NotesListScreen> {
  late final OpenNotesView _view = OpenNotesView(core: widget.core);

  /// What makes a card's picture ask again once its bytes arrive; one
  /// for every card this screen draws.
  late final _arrivals = PictureArrivals(widget.core);

  final _selection = NotesSelection();

  /// Created once and kept, which is how the scroll offset survives a
  /// redraw: the position is a number on this controller and the cards
  /// under it are replaced around it.
  final _scroll = ScrollController();

  /// The layout every destination is drawn in: the device's own, read
  /// at start and replaced only by a layout the core has stored.
  core.NoteLayout _layout = core.NoteLayout.grid;

  /// A layout is being stored: a tap meanwhile is ignored rather than
  /// queued, since the write is one row and over in milliseconds.
  var _storingLayout = false;

  int get _columnCount => switch (_layout) {
    core.NoteLayout.list => 1,
    core.NoteLayout.grid => 2,
  };

  /// The sort the view was opened under: the device's own, read at start
  /// and replaced only by a sort the core has stored.
  core.ViewSort _sort = const core.ViewSort.manual();

  /// Which view is showing. Not persisted: Keep opens on the notes too.
  NotesDestination _showing = NotesDestination.notes;

  /// The scaffold, asked whether its drawer is open when back comes.
  final _scaffoldKey = GlobalKey<ScaffoldState>();

  /// Whether the drawer is open, as the scaffold last reported it; what
  /// keeps the back scope from popping while it is.
  final _drawerOpen = ValueNotifier(false);

  /// What the trash sends, held while the trash is showing and disposed
  /// on leaving it; null under every other destination.
  TrashActions? _trash;

  /// The account's labels as `Labels` last answered them, for the drawer.
  List<core.Label> _labels = const [];

  var _labelsUnread = false;

  /// Follows the core's events for `LabelsChanged` and
  /// `DeletedNotesReturned`; the view follows its own.
  StreamSubscription<core.CoreEvent>? _events;

  /// How many routes this screen pushed are over it now.
  var _covering = 0;

  /// A `Labels` read is owed for when the last covering route is left.
  var _labelsOwed = false;

  /// A label sheet is being read or is open: a second press on
  /// `Label` while the first read is out would open a second sheet.
  var _labelling = false;

  /// A new note is being made or its editor is open: a second tap on
  /// `+` meanwhile is ignored rather than queued, since it would make a
  /// second note and stack a second editor on the first. Held until the
  /// editor's route returns, so the push animation, while `+` can still
  /// be reached, is covered too.
  var _writingANewNote = false;

  /// The settings could not be read, so no view was ever asked for.
  var _couldNotStart = false;

  /// This device's settings have been read, so [_sort] and [_layout] are
  /// its own. Until then no view is opened and the sort control and the
  /// column toggle do nothing: a view opened under the default sort
  /// would never be re-opened under the device's, and a sort or layout
  /// chosen from the defaults could be written over by the read.
  var _settingsRead = false;

  @override
  void initState() {
    super.initState();
    _view.addListener(_redraw);
    _selection.addListener(_redraw);
    _events = widget.core.events.listen(_heard);
    unawaited(_start());
  }

  @override
  void dispose() {
    unawaited(_events?.cancel());
    _view
      ..removeListener(_redraw)
      ..dispose();
    _selection
      ..removeListener(_redraw)
      ..dispose();
    _leaveTheTrash();
    _scroll.dispose();
    _arrivals.dispose();
    _drawerOpen.dispose();
    super.dispose();
  }

  /// Every redraw also prunes the selection to what the view holds,
  /// which is what ends the mode after a trash, and after an archive
  /// outside a label's view: the notes leave the view.
  void _redraw() {
    _selection.keepOnly(_view.cards.map((card) => card.id));
    if (mounted) setState(() {});
  }

  /// Reads this device's sort and layout, and opens the view under the
  /// sort, for whichever destination is showing by then — one chosen
  /// from the drawer while the read was out, or before a retry, is
  /// opened here and not before.
  ///
  /// The sort is `Settings.device.noteSort` and nothing here decides it:
  /// it feeds a projection the core owns (`F109`). The layout comes in
  /// the same answer, so no card is drawn in a layout it then leaves.
  ///
  /// This is also the retry behind [TroublePanel], so the flag it sets is
  /// cleared by the read that succeeds. A retry that left it standing
  /// would draw the trouble for ever over a view that is open behind it.
  Future<void> _start() async {
    try {
      final settings = await widget.core.settings();
      _sort = settings.device.noteSort;
      _layout = settings.device.noteLayout;
      _settingsRead = true;
    } on Object {
      if (mounted) setState(() => _couldNotStart = true);
      return;
    }
    if (!mounted) return;
    if (_couldNotStart) setState(() => _couldNotStart = false);
    unawaited(_readLabels());
    await _view.open(_sort, _showing.filter);
  }

  void _heard(core.CoreEvent event) {
    switch (event) {
      case core.CoreEvent_LabelsChanged():
        _labelsMoved();
      case core.CoreEvent_DeletedNotesReturned(:final noteIds):
        _deletedNotesReturned(noteIds);
      default:
        break;
    }
  }

  /// The labels moved, here or on another device: read them now, or,
  /// while a route this screen pushed covers it, once that is left.
  ///
  /// **Deferred under a route, not acted on**: a label trashed and
  /// restored on the labels screen raises twice, and a read between the
  /// two would send its view home before the restore brought the label
  /// back. Only the labels as they stand on return decide.
  void _labelsMoved() {
    if (_covering > 0) {
      _labelsOwed = true;
      return;
    }
    unawaited(_readLabels());
  }

  /// Notes this device deleted, forever or by the trash's emptying, are
  /// back: the server refused the delete because another device had
  /// changed the note (ADR-0013). Said at once, over whatever route is
  /// on top, since a sentence kept until the list is in sight again
  /// would arrive when the person no longer expects it. One note can be
  /// opened from it; several may sit in different views, so none is.
  void _deletedNotesReturned(List<String> noteIds) {
    if (noteIds.isEmpty) return;
    if (noteIds.length > 1) {
      _say(
        '${noteIds.length} deleted notes were changed on another device, '
        'so they are back.',
      );
      return;
    }
    _say(
      'A deleted note was changed on another device, so it is back.',
      action: SnackBarAction(
        label: 'Open',
        onPressed: () => unawaited(_openReturned(noteIds.single)),
      ),
    );
  }

  /// The editor on a note that came back, opened as a card's tap opens
  /// it; the editor reads whether it is in the trash off the note.
  Future<void> _openReturned(String noteId) => _pushAndDrainOnReturn(
    NoteEditorScreen(core: widget.core, noteId: noteId, presence: _presence),
  );

  /// Reads the labels the drawer lists. Asked at start, each time the
  /// drawer opens, on return from the labels screen and on
  /// `LabelsChanged`, so a label made or renamed is there the next time
  /// it is looked for.
  ///
  /// The same answer is how the list learns the label it shows was
  /// deleted, here or on another device. The view goes home without a
  /// word: a deleted label's view would be empty under a title that
  /// names nothing. A label merged into another re-opens its view on
  /// that one, just as silently.
  Future<void> _readLabels() async {
    _labelsOwed = false;
    final List<core.Label> labels;
    try {
      labels = await widget.core.labels();
    } on Object {
      if (mounted) setState(() => _labelsUnread = true);
      return;
    }
    if (!mounted) return;
    final kept = _kept(_showing, labels);
    final followed = kept != null && kept != _showing;
    setState(() {
      _labels = labels;
      _labelsUnread = false;
      if (kept != null && !followed) _showing = kept;
    });
    if (kept == null) await _show(NotesDestination.notes);
    if (followed) await _show(kept);
  }

  /// [showing] as [labels] leave it, or null when its label is gone.
  ///
  /// A label destination is found by id and takes the name its label
  /// now answers to: the name is only its title, so a rename leaves the
  /// view as it is. An id a pull merged away is found among its
  /// survivor's `aliases`, and the destination becomes the survivor's,
  /// which the caller re-opens: the core's view is never left on an
  /// alias, which a later rename of it could split off again. Gone is
  /// absent from the answer or in the label trash: purged, or trashed,
  /// its survivor's trash included.
  static NotesDestination? _kept(
    NotesDestination showing,
    List<core.Label> labels,
  ) {
    final filter = showing.filter;
    if (filter is! core.ViewFilter_Label) return showing;
    for (final label in labels) {
      final answers =
          label.id == filter.labelId || label.aliases.contains(filter.labelId);
      if (!answers) continue;
      return label.trashed ? null : NotesDestination.label(label);
    }
    return null;
  }

  /// Pushes [screen] with the list paused underneath it.
  ///
  /// Every keystroke in the editor reprojects this view, and nobody can
  /// see the list while a full-screen route is over it. The pause and
  /// the resume are one call, `OpenNotesView.pausedDuring`, so that a
  /// push cannot have one without the other even when it throws.
  Future<void> _pushAndDrainOnReturn(Widget screen) => _runCovered(
    () => Navigator.of(
      context,
    ).push(MaterialPageRoute<void>(builder: (_) => screen)),
  );

  /// Runs [route] — a push over this screen, this one's or one the sync
  /// surfaces it hosts make — under [_covered], and says it when the
  /// route could not be opened. What the sync surfaces are handed, so
  /// the sync screen and anything pushed over it are a route on top like
  /// any other.
  Future<void> _runCovered(Future<void> Function() route) async {
    final returned = await _covered(route);
    if (!returned) _say('That screen could not be opened. Try again.');
  }

  /// Runs [elsewhere] — a route over this screen — with the view paused
  /// and any `LabelsChanged` held back, and reads the labels on leaving
  /// it if one was. Answers whether it ended without throwing.
  ///
  /// Counted apart from the view's pause, which a drag takes too: the
  /// list is in sight under it, and a read it deferred would wait for a
  /// route that may never come.
  Future<bool> _covered(Future<void> Function() elsewhere) async {
    _covering++;
    try {
      return await _view.pausedDuring(elsewhere);
    } finally {
      _covering--;
      if (_covering == 0 && _labelsOwed && mounted) {
        unawaited(_readLabels());
      }
    }
  }

  /// The labels screen, and the labels read again on return whatever
  /// was raised there: a label renamed there is the list's title if it
  /// is the one showing.
  Future<void> _theLabels(LabelsScreen screen) async {
    _labelsOwed = true;
    await _pushAndDrainOnReturn(screen);
  }

  /// The plus: a new note, and the editor on it. In a label's view the
  /// note is given that label first, as Keep does, so its chip is on
  /// the empty note; a label is not content, and the note left empty
  /// is still discarded.
  ///
  /// **The label goes on before the editor opens.** `CreateNote` leaves
  /// the note closed, so `AddLabel` writes it outside any session; sent
  /// once the editor had sent `OpenNote`, it would be a step of that
  /// session's undo, and Undo would take the label off. A label the core
  /// will not put on is said, and the editor opens on the bare note.
  ///
  /// One at a time ([_writingANewNote]), released on every way out.
  Future<void> _writeANewNote() async {
    if (_writingANewNote) return;
    _writingANewNote = true;
    try {
      final labelId = _showing.labelId;
      final String noteId;
      try {
        noteId = await widget.core.createNote();
      } on CoreRefused catch (refused) {
        _sayWhyNot(refused.failure);
        return;
      } on Object {
        _say(coreIsGone);
        return;
      }
      if (labelId != null) await _labelTheNewNote(noteId, labelId);
      if (!mounted) return;
      await _pushAndDrainOnReturn(
        NoteEditorScreen(
          core: widget.core,
          noteId: noteId,
          justCreated: true,
          presence: _presence,
        ),
      );
    } finally {
      _writingANewNote = false;
    }
  }

  /// Puts [labelId] on the note just made, and says it when that fails.
  /// Said before the editor is pushed, so it shows over the editor,
  /// where the person is looking.
  Future<void> _labelTheNewNote(String noteId, String labelId) async {
    try {
      await widget.core.addLabel(noteId: noteId, labelId: labelId);
    } on CoreRefused catch (refused) {
      _say(_sentenceForRefusedLabel(refused.failure));
    } on Object {
      _say(coreIsGone);
    }
  }

  /// The label sheet's sentences for one note it could not label.
  String _sentenceForRefusedLabel(core.Failure failure) => switch (failure) {
    core.Failure_SignedOut() => signedOut,
    core.Failure_AccountFull() => _accountFull,
    _ => '1 note could not be labelled. Try again.',
  };

  /// A card's tap: the editor, or while selecting, in or out of the
  /// selection. The editor answers a note that is no longer there
  /// itself, and reads whether it is in the trash off the note, so
  /// nothing is checked or told here first.
  Future<void> _tapped(core.Card card) async {
    if (_selection.isSelecting) {
      _selection.toggle(card.id);
      return;
    }
    await _pushAndDrainOnReturn(
      NoteEditorScreen(core: widget.core, noteId: card.id, presence: _presence),
    );
  }

  /// The sync presence this screen is under, handed to the editor it
  /// pushes: a pushed route is not under `SyncRunning`, and a picture
  /// waiting for space says so only through it.
  ///
  /// **Read without depending on it.** `SyncPresenceScope.maybeOf`
  /// registers this screen as a dependent, so after the first tap every
  /// status the presence publishes would rebuild the whole list. The
  /// editor listens to the presence itself; this only hands it over.
  SyncPresence? get _presence =>
      context.getInheritedWidgetOfExactType<SyncPresenceScope>()?.notifier;

  void _pressed(core.Card card) => _selection.select(card.id);

  /// Whether a held press may drag a card to a new place: the notes,
  /// under the manual order, and nowhere else.
  ///
  /// The other sorts are the notes' own dates and title, with nothing
  /// for a drag to write. The archive and a label view are the one
  /// order seen through a filter, and a drop there would name
  /// neighbours the person cannot see. Nothing says so on screen: the
  /// press still selects, and the card does not lift — as in Keep.
  bool get _offersDrag =>
      _showing == NotesDestination.notes && _sort is core.ViewSort_Manual;

  SectionDrag? get _sectionDrag =>
      _offersDrag ? SectionDrag(onLift: _lifted, onDrop: _dropped) : null;

  /// The press became a drag. The selection it made ends, and the view
  /// is paused, so no changed range redraws a card under the finger;
  /// what arrives meanwhile is drawn after the drop.
  void _lifted() {
    _selection.clear();
    _view.pause();
  }

  /// Sends the one move a drop asks for, if it asks for one, and lifts
  /// the pause the lift took — in a `finally`, because a pause left
  /// standing by a refused or thrown send would keep the list quiet for
  /// good. The resume is what draws the core's order.
  Future<void> _dropped(CardMove? move) async {
    try {
      if (move != null) await _move(move);
    } finally {
      await _view.resume();
    }
  }

  Future<void> _move(CardMove move) async {
    try {
      await widget.core.moveNote(
        noteId: move.noteId,
        previousNoteId: move.previousNoteId,
        nextNoteId: move.nextNoteId,
      );
    } on CoreRefused catch (refused) {
      _say(_sentenceForRefusedMove(refused.failure));
    } on Object {
      _say(coreIsGone);
    }
  }

  String _sentenceForRefusedMove(core.Failure failure) => switch (failure) {
    core.Failure_SignedOut() => signedOut,
    core.Failure_AccountFull() => _accountFull,
    _ => 'That note could not be moved. Try again.',
  };

  /// One sentence per refusal, chosen here. Nothing the core answered
  /// is rendered.
  void _sayWhyNot(core.Failure failure) => _say(switch (failure) {
    core.Failure_AccountFull() => _accountFull,
    core.Failure_SignedOut() => signedOut,
    _ => 'That note could not be made. Try again.',
  });

  /// Shows [sentence], with [action] beside it when there is one.
  ///
  /// `persist: false` because a snackbar carrying an action persists by
  /// default: an `Undo` still on screen after the editor was opened and
  /// closed would take back a decision long since made.
  void _say(String sentence, {SnackBarAction? action}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..removeCurrentSnackBar()
      ..showSnackBar(
        SnackBar(content: Text(sentence), action: action, persist: false),
      );
  }

  /// Sends [action] over [noteIds] as one command, and answers what the
  /// core did — or null when it answered nothing at all, which has been
  /// said by then. The core raises one change per open view for the
  /// whole batch, so the list redraws once.
  ///
  /// A run the core half-refused says how many could not be [done], and
  /// leaves the selection holding exactly the refused notes — unless
  /// [holdRefused] is false (an undo, whose notes are not the ones on
  /// screen), or the person changed the selection while the run was
  /// out. Back, the close control, a tap or a long press meanwhile is a
  /// later choice than the run, and stands; the redraw's own prune is
  /// not the person's and does not count.
  ///
  /// [endsSelection] makes a clean run hold its refused notes too —
  /// none, so the mode ends — under the same condition. Archive and
  /// Unarchive ask for it: in a label's view their notes stay, and
  /// Keep ends the mode there as it does where the notes leave.
  Future<BatchOutcome?> _run(
    List<String> noteIds,
    core.NoteAction action, {
    required String done,
    bool holdRefused = true,
    bool endsSelection = false,
  }) async {
    final BatchOutcome outcome;
    final changesBefore = _selection.changesByPerson;
    try {
      outcome = await widget.core.actOnNotes(noteIds, action);
    } on Object {
      _say(coreIsGone);
      return null;
    }
    // The screen can go while the run is out — a sign-out mid-batch —
    // and the selection went with it.
    if (!mounted) return outcome;
    final holds = outcome.isClean ? endsSelection : holdRefused;
    final untouched = _selection.changesByPerson == changesBefore;
    if (holds && untouched) _selection.holdOnly(outcome.refused.keys);
    if (!outcome.isClean) _say(_sentenceForRefused(outcome, done: done));
    return outcome;
  }

  /// How many notes a run could not change, in one sentence. The two
  /// refusals a person can act on get their own; the rest are counted.
  String _sentenceForRefused(BatchOutcome outcome, {required String done}) {
    final failures = outcome.refused.values;
    if (failures.any((failure) => failure is core.Failure_SignedOut)) {
      return signedOut;
    }
    if (failures.any((failure) => failure is core.Failure_AccountFull)) {
      return _accountFull;
    }
    final count = outcome.refused.length;
    final notes = _countOf(count);
    return '$notes could not be $done. Try again.';
  }

  /// Pins the whole selection, or unpins it when every note in it is
  /// already pinned: a value set over the selection, never a toggle per
  /// note.
  Future<void> _pinSelection() async {
    final pinned = !everySelectedIsPinned(_view.cards, _selection.ids);
    await _run(
      _selection.ids.toList(growable: false),
      core.NoteAction.setPinned(pinned: pinned),
      done: pinned ? 'pinned' : 'unpinned',
    );
  }

  /// Opens the palette over the selection. Each tap writes to every
  /// note selected at that moment, and the sheet stays open while every
  /// one takes it. A run refused or unanswered closes the sheet, so the
  /// sentence [_run] says is not under it.
  Future<void> _colourSelection() => showNoteColourSheet(
    context,
    selected: sharedColourOf(_view.cards, _selection.ids),
    onChosen: (colour) async {
      final outcome = await _run(
        _selection.ids.toList(growable: false),
        core.NoteAction.setColour(colour: colour),
        done: 'coloured',
      );
      return outcome?.isClean ?? false;
    },
  );

  /// Opens the label sheet over the selection, on this screen's own
  /// client. A read that fails opens nothing and is said here; what
  /// the sheet's taps answer it says itself.
  Future<void> _labelSelection() async {
    if (_labelling) return;
    _labelling = true;
    try {
      final unread = await openLabelSheet(
        context,
        core: widget.core,
        noteIds: _selection.ids.toList(growable: false),
      );
      if (unread != null) _say(unread);
    } finally {
      _labelling = false;
    }
  }

  /// Sets [archived] on [noteIds] — the selected notes it changes — and
  /// says so with an undo over exactly those: no question first, because
  /// both are reversible from the other view.
  ///
  /// A clean run ends selection mode in every view, a mixed selection's
  /// notes it did not change included: outside a label's view the notes
  /// leave it and the prune empties the selection, and inside one the
  /// run ends it ([_run]'s `endsSelection`), as Keep does.
  ///
  /// The undo's ids are what the run applied, never the selection read
  /// afterwards: that has ended by then, so it would act on nothing.
  Future<void> _archiveSelection(
    List<String> noteIds, {
    required bool archived,
  }) async {
    final outcome = await _run(
      noteIds,
      core.NoteAction.setArchived(archived: archived),
      done: archived ? 'archived' : 'unarchived',
      endsSelection: true,
    );
    if (outcome == null || !outcome.isClean) return;
    _offerUndo(
      '${_countOf(outcome.applied.length)} '
      '${archived ? 'archived' : 'unarchived'}',
      () => _run(
        outcome.applied,
        core.NoteAction.setArchived(archived: !archived),
        done: archived ? 'unarchived' : 'archived',
        holdRefused: false,
      ),
    );
  }

  /// Asks, naming the account's own window, then moves the selection to
  /// the trash and offers the undo.
  Future<void> _trashSelection() async {
    final noteIds = _selection.ids.toList(growable: false);
    final int windowDays;
    try {
      windowDays = await widget.core.trashWindow();
    } on Object {
      _say('The trash could not be read. Try again.');
      return;
    }
    if (!mounted) return;
    final confirmed = await confirmTrashNotes(
      context,
      count: noteIds.length,
      windowDays: windowDays,
    );
    if (!confirmed) return;
    final outcome = await _run(
      noteIds,
      const core.NoteAction.trash(),
      done: 'moved to the trash',
    );
    if (outcome == null || !outcome.isClean) return;
    _offerUndo(
      '${_countOf(outcome.applied.length)} moved to trash',
      () => _run(
        outcome.applied,
        const core.NoteAction.restore(),
        done: 'restored',
        holdRefused: false,
      ),
    );
  }

  void _offerUndo(String sentence, Future<void> Function() undo) => _say(
    sentence,
    action: SnackBarAction(label: 'Undo', onPressed: () => unawaited(undo())),
  );

  /// The sort sheet: the core stores the sort chosen, and the view is
  /// re-opened under it, because a view's sort is fixed when it opens.
  /// The sort already in force writes nothing and re-opens nothing, and
  /// before the settings are read the control does nothing at all.
  Future<void> _chooseSort() async {
    if (!_settingsRead) return;
    final chosen = await showSortOrderSheet(context, inForce: _sort);
    if (chosen == null || chosen == _sort) return;
    try {
      await widget.core.setNoteSort(chosen);
    } on Object {
      _say('The sort could not be changed. Try again.');
      return;
    }
    // Stored, but the view it would re-open went with the screen.
    if (!mounted) return;
    _sort = chosen;
    await _view.showAnother(sort: _sort, filter: _showing.filter);
  }

  /// The column toggle: the core stores the other layout, and the list
  /// is drawn in it once stored, as the sort is. A tap before the
  /// settings are read, or while a layout is being stored, is ignored.
  Future<void> _toggleLayout() async {
    if (!_settingsRead || _storingLayout) return;
    final chosen = switch (_layout) {
      core.NoteLayout.grid => core.NoteLayout.list,
      core.NoteLayout.list => core.NoteLayout.grid,
    };
    _storingLayout = true;
    try {
      await widget.core.setNoteLayout(chosen);
    } on Object {
      _say('The layout could not be changed. Try again.');
      return;
    } finally {
      _storingLayout = false;
    }
    // Stored, but the list it would lay out went with the screen.
    if (!mounted) return;
    setState(() => _layout = chosen);
  }

  /// A destination from the drawer: the view is closed and another
  /// opened under its filter. No route is pushed.
  ///
  /// Before the settings are read the destination is only recorded —
  /// the title and the drawer's mark — and [_start] opens it under the
  /// device's sort once the read answers.
  ///
  /// The trash's actions are made on entering it and disposed on
  /// leaving it: a reply that lands after the trash went says nothing.
  Future<void> _show(NotesDestination destination) async {
    if (destination == _showing) return;
    setState(() {
      _leaveTheTrash();
      _showing = destination;
      if (destination.isTrash) _trash = _enterTheTrash();
    });
    if (!_settingsRead) return;
    await _view.showAnother(sort: _sort, filter: destination.filter);
  }

  TrashActions _enterTheTrash() {
    final actions = TrashActions(core: widget.core, view: _view, say: _say)
      ..addListener(_redraw);
    unawaited(actions.readWindow());
    return actions;
  }

  void _leaveTheTrash() {
    _trash
      ?..removeListener(_redraw)
      ..dispose();
    _trash = null;
  }

  /// Asks, then deletes forever — the question is this screen's, the
  /// sending the trash's.
  void _deleteForever(core.Card card) => unawaited(
    _trash?.deleteForever(card, confirm: () => confirmDeleteForever(context)),
  );

  void _emptyTrash() => unawaited(
    _trash?.emptyTrash(
      confirm: (count) => confirmEmptyTrash(context, count: count),
    ),
  );

  /// The account, under the same pause as the editor: a route on top is
  /// a route on top, whichever slice owns it.
  Future<void> _theAccount() async {
    final returned = await _covered(widget.onAccount);
    if (!returned) _say('Your account could not be opened. Try again.');
  }

  /// Settings, under the same pause as the account.
  Future<void> _theSettings() async {
    final returned = await _covered(widget.onSettings);
    if (!returned) _say('Settings could not be opened. Try again.');
  }

  @override
  Widget build(BuildContext context) {
    final selecting = _selection.isSelecting;
    final leaves = !selecting && _showing == NotesDestination.notes;
    return ValueListenableBuilder(
      valueListenable: _drawerOpen,
      builder: (context, drawerOpen, screen) => PopScope(
        canPop: leaves && !drawerOpen,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop) _stepBack();
        },
        child: screen!,
      ),
      child: _Pictures(
        core: widget.core,
        arrivals: _arrivals,
        child: _scaffold(selecting),
      ),
    );
  }

  /// Back that does not leave the screen takes one step, as Keep's
  /// does: the drawer closes, then a selection clears — what a person
  /// who long-pressed by accident presses — then any destination but
  /// Notes goes to Notes. The drawer is closed here because a scope
  /// that cannot pop keeps it open (the trap "A PopScope that cannot
  /// pop keeps the drawer open" in notes-list.md), and the scope cannot
  /// pop while it is open because on the first route Android would
  /// otherwise take the back (the trap "A drawer on the first route
  /// leaves back with Android while the PopScope can pop").
  void _stepBack() {
    final scaffold = _scaffoldKey.currentState;
    if (scaffold != null && scaffold.isDrawerOpen) {
      scaffold.closeDrawer();
    } else if (_selection.isSelecting) {
      _selection.clear();
    } else {
      unawaited(_show(NotesDestination.notes));
    }
  }

  Widget _scaffold(bool selecting) => Scaffold(
    key: _scaffoldKey,
    appBar: selecting ? _selectionBar() : _bar(),
    drawer: NotesDrawer(
      showing: _showing,
      labels: _labels,
      labelsUnread: _labelsUnread,
      onDestination: (destination) => unawaited(_show(destination)),
      onLabels: () =>
          unawaited(_theLabels(LabelsScreen.edit(core: widget.core))),
      onCreateLabel: () =>
          unawaited(_theLabels(LabelsScreen.create(core: widget.core))),
      onSettings: () => unawaited(_theSettings()),
      onAccount: _theAccount,
    ),
    onDrawerChanged: (opened) {
      _drawerOpen.value = opened;
      if (opened) unawaited(_readLabels());
    },
    // The edge swipe would fight the long press that starts a
    // selection, and the drawer goes nowhere a selection survives.
    drawerEnableOpenDragGesture: !selecting,
    floatingActionButton: selecting || _showing.isTrash
        ? null
        : FloatingActionButton(
            onPressed: _writeANewNote,
            tooltip: 'New note',
            child: const Icon(Icons.add, semanticLabel: 'New note'),
          ),
    body: _body(),
  );

  PreferredSizeWidget _listBar() => _ListAppBar(
    title: _showing.title,
    columnCount: _columnCount,
    onToggleColumns: () => unawaited(_toggleLayout()),
    onSort: () => unawaited(_chooseSort()),
    runCovered: _runCovered,
  );

  PreferredSizeWidget _bar() {
    final trash = _trash;
    return trash == null ? _listBar() : _trashBar(trash);
  }

  PreferredSizeWidget _trashBar(TrashActions trash) => TrashAppBar(
    offersEmpty: _view.cards.isNotEmpty && !trash.busy,
    onEmpty: _emptyTrash,
    runCovered: _runCovered,
  );

  PreferredSizeWidget _selectionBar() {
    final toArchive = _changedBy(archived: true);
    final toUnarchive = _changedBy(archived: false);
    return SelectionAppBar(
      count: _selection.count,
      allPinned: everySelectedIsPinned(_view.cards, _selection.ids),
      onClose: _selection.clear,
      onPin: () => unawaited(_pinSelection()),
      onColour: () => unawaited(_colourSelection()),
      onLabel: () => unawaited(_labelSelection()),
      onArchive: toArchive.isEmpty
          ? null
          : () => unawaited(_archiveSelection(toArchive, archived: true)),
      onUnarchive: toUnarchive.isEmpty
          ? null
          : () => unawaited(_archiveSelection(toUnarchive, archived: false)),
      onDelete: () => unawaited(_trashSelection()),
    );
  }

  /// The selected notes a press setting [archived] acts on, and nothing
  /// when the bar does not offer it. Notes offers `Archive` and the
  /// archive `Unarchive`, each over the whole selection; a label's view
  /// holds both kinds, so each is offered for the selected cards it
  /// would change.
  List<String> _changedBy({required bool archived}) {
    if (_showing.isLabel) {
      return selectedChangedBy(_view.cards, _selection.ids, archived: archived);
    }
    if (archived == _showing.isArchive) return const [];
    return _selection.ids.toList(growable: false);
  }

  /// Every arm stands under [_heading]: the sync banners are about the
  /// account, not the view, so an empty view, a view opening and a
  /// failed read show them too.
  Widget _body() {
    final trouble = _view.trouble;
    final panel = _troublePanel(trouble);
    if (panel != null) {
      return _UnderTheHeading(heading: _heading(), child: panel);
    }
    final heading = _heading(trouble);
    if (!_view.isOpen) {
      return _UnderTheHeading(
        heading: heading,
        child: const Center(child: CircularProgressIndicator()),
      );
    }
    final trash = _trash;
    if (trash != null) return _trashView(trash, heading);
    if (_view.cards.isEmpty) {
      return _UnderTheHeading(
        heading: heading,
        child: Center(child: Text(_showing.emptySentence)),
      );
    }
    return _NotesScrollView(
      view: _view,
      selection: _selection,
      controller: _scroll,
      columnCount: _columnCount,
      onTap: _tapped,
      onPress: _pressed,
      drag: _sectionDrag,
      heading: heading,
    );
  }

  /// What stands in place of the notes when there are none to show
  /// because a read failed: the settings', or the view's with no notes
  /// held. Null when neither did.
  TroublePanel? _troublePanel(NotesViewTrouble? trouble) {
    if (_couldNotStart) {
      return TroublePanel(
        sentence: "This device's settings could not be read.",
        onRetry: () => unawaited(_start()),
      );
    }
    if (trouble == null || _view.cards.isNotEmpty) return null;
    return TroublePanel(
      sentence: _sentenceFor(trouble),
      onRetry: () => unawaited(_view.retry()),
    );
  }

  Widget _trashView(TrashActions trash, List<Widget> heading) => TrashView(
    cards: _view.cards,
    actions: trash,
    columnCount: _columnCount,
    controller: _scroll,
    onTap: _tapped,
    onDeleteForever: _deleteForever,
    heading: heading,
  );

  /// The slivers first in every arm's scroll view, built here and only
  /// here so that no arm can leave one out: a failed read's banner when
  /// [trouble] is set, then the sync banners, which push their routes
  /// through [_runCovered] as every route over this screen does.
  ///
  /// The read-refused banner stands above the sync banners because it is
  /// about these notes. An arm with no notes held is handed no
  /// [trouble]: its panel already says the same sentence.
  List<Widget> _heading([NotesViewTrouble? trouble]) => [
    if (trouble != null) SliverToBoxAdapter(child: _bannerFor(trouble)),
    SyncBanners(runCovered: _runCovered),
  ];

  /// A failed read over notes still held: they stay on screen, and this
  /// says so above them with the panel's sentence and Try again.
  Widget _bannerFor(NotesViewTrouble trouble) => ReadRefusedBanner(
    sentence: _sentenceFor(trouble),
    onRetry: () => unawaited(_view.retry()),
  );

  String _sentenceFor(NotesViewTrouble trouble) => switch (trouble) {
    NotesViewTrouble.coreIsGone => coreIsGone,
    NotesViewTrouble.refused => switch (_view.refusal) {
      core.Failure_SignedOut() => signedOut,
      _ when _showing.isTrash => 'The trash could not be read. Try again.',
      _ => 'Your notes could not be read. Try again.',
    },
  };
}

const _accountFull =
    'This account is full. Empty the trash, or remove some pictures.';

/// "3 notes", or "1 note", which is how every notice on this screen
/// counts.
String _countOf(int count) => '$count ${count == 1 ? 'note' : 'notes'}';

/// What a card's pictures reach: the core, the arrivals, and the sync
/// presence this screen is under.
///
/// A widget of its own so that the presence is looked up here and the
/// dependency is this one's: the presence notifying rebuilds this and
/// nothing under it, since the screen it wraps is the same widget.
class _Pictures extends StatelessWidget {
  const _Pictures({
    required this.core,
    required this.arrivals,
    required this.child,
  });

  final CoreClient core;
  final PictureArrivals arrivals;
  final Widget child;

  @override
  Widget build(BuildContext context) => PictureSource(
    core: core,
    arrivals: arrivals,
    presence: SyncPresenceScope.maybeOf(context),
    child: child,
  );
}

/// The list's own bar: which view is showing, the sort, the column
/// toggle, and the sync indicator.
class _ListAppBar extends StatelessWidget implements PreferredSizeWidget {
  const _ListAppBar({
    required this.title,
    required this.columnCount,
    required this.onToggleColumns,
    required this.onSort,
    required this.runCovered,
  });

  final String title;
  final int columnCount;
  final VoidCallback onToggleColumns;
  final VoidCallback onSort;

  /// Handed to the sync indicator, whose sync screen covers the list.
  final RunCovered runCovered;

  @override
  Size get preferredSize => const Size.fromHeight(kToolbarHeight);

  @override
  Widget build(BuildContext context) {
    final toggle = columnCount == 1 ? 'Grid view' : 'List view';
    return AppBar(
      title: Text(title),
      actions: [
        IconButton(
          onPressed: onSort,
          tooltip: 'Sort order',
          icon: const Icon(Icons.sort, semanticLabel: 'Sort order'),
        ),
        IconButton(
          onPressed: onToggleColumns,
          tooltip: toggle,
          icon: Icon(
            columnCount == 1 ? Icons.grid_view : Icons.view_agenda_outlined,
            semanticLabel: toggle,
          ),
        ),
        SyncStatusAction(runCovered: runCovered),
      ],
    );
  }
}

/// The sections over one scroll view: Pinned and Others, and in a
/// label's view Archive under them. Where each ends is the core's count,
/// never a card's own flag.
///
/// **A masonry per section and not one sliced in parts.** One layout
/// over every section would draw the second at the first's offsets, and
/// the failure is quiet. Each section packs its own slice, and each
/// `itemBuilder` indexes that slice and never the whole list — an
/// itemBuilder reaching the list instead compiles, renders, and repeats
/// the pinned notes under Others.
class _NotesScrollView extends StatelessWidget {
  const _NotesScrollView({
    required this.view,
    required this.selection,
    required this.controller,
    required this.columnCount,
    required this.onTap,
    required this.onPress,
    required this.drag,
    required this.heading,
  });

  final OpenNotesView view;
  final NotesSelection selection;
  final ScrollController controller;
  final int columnCount;
  final void Function(core.Card card) onTap;
  final void Function(core.Card card) onPress;

  /// Handed to every section: a drag in one stays in it.
  final SectionDrag? drag;

  /// The screen's heading slivers, first in the scroll view, so they
  /// scroll away with the notes.
  final List<Widget> heading;

  @override
  Widget build(BuildContext context) {
    final cards = view.cards;
    final othersEnd = cards.length - view.archivedCount;
    final pinned = cards.take(view.pinnedCount).toList(growable: false);
    final others = cards.sublist(view.pinnedCount, othersEnd);
    final archived = cards.sublist(othersEnd);
    // Headed when it holds a card and another section is drawn: a header
    // over nothing claims notes that are not there.
    final headsOthers =
        others.isNotEmpty && (pinned.isNotEmpty || archived.isNotEmpty);
    return CustomScrollView(
      controller: controller,
      slivers: [
        ...heading,
        if (pinned.isNotEmpty) ...[
          const _SectionHeader('Pinned'),
          MasonrySection(
            key: const ValueKey('pinned'),
            cards: pinned,
            selection: selection,
            columnCount: columnCount,
            onTap: onTap,
            onPress: onPress,
            drag: drag,
          ),
        ],
        if (headsOthers) const _SectionHeader('Others'),
        MasonrySection(
          key: const ValueKey('others'),
          cards: others,
          selection: selection,
          columnCount: columnCount,
          onTap: onTap,
          onPress: onPress,
          drag: drag,
        ),
        if (archived.isNotEmpty) ...[
          const _SectionHeader('Archive'),
          MasonrySection(
            key: const ValueKey('archived'),
            cards: archived,
            selection: selection,
            columnCount: columnCount,
            onTap: onTap,
            onPress: onPress,
            drag: drag,
          ),
        ],
      ],
    );
  }
}

/// An arm with no notes to draw — the spinner, an empty view's sentence,
/// a trouble panel — under the screen's heading: a scroll view of the
/// heading and [child] filling what is left, the shape the trash's
/// "Nothing in Trash" has. A banner then sits where it sits over notes,
/// and a child taller than what is left scrolls rather than overflows.
///
/// No controller: nothing reads a position here, and the list's own
/// stays with the scroll views that hold notes.
class _UnderTheHeading extends StatelessWidget {
  const _UnderTheHeading({required this.heading, required this.child});

  final List<Widget> heading;
  final Widget child;

  @override
  Widget build(BuildContext context) => CustomScrollView(
    slivers: [
      ...heading,
      SliverFillRemaining(hasScrollBody: false, child: child),
    ],
  );
}

/// `Pinned`, `Others` or `Archive`, each drawn only over a card. There
/// is no `Others` header when it is the only section drawn, nor when it
/// is empty: a header over the only section claims there is another,
/// and a header over an empty one claims notes that are not there.
class _SectionHeader extends StatelessWidget {
  const _SectionHeader(this.title);

  final String title;

  @override
  Widget build(BuildContext context) {
    return SliverToBoxAdapter(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
        child: Text(title, style: Theme.of(context).textTheme.labelLarge),
      ),
    );
  }
}
