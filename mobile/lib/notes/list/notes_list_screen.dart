import 'dart:async';

import 'package:flutter/material.dart';

import '../../core/core_bindings.dart' as core;
import '../../core/core_client.dart';
import '../../core/core_notes.dart';
import '../../core/core_sync.dart';
import '../../sync/widgets/sync_banners.dart';
import '../../sync/widgets/sync_status_action.dart';
import '../editor/note_editor_screen.dart';
import '../labels/labels_screen.dart';
import 'act_on_selection.dart';
import 'layout/masonry_grid_delegate.dart';
import 'layout/masonry_layout.dart';
import 'layout/note_card_metrics.dart';
import 'notes_destination.dart';
import 'open_notes_view.dart';
import 'selection.dart';
import 'trash_screen.dart';
import 'widgets/confirm_trash.dart';
import 'widgets/note_card.dart';
import 'widgets/note_colour_sheet.dart';
import 'widgets/notes_drawer.dart';
import 'widgets/selection_app_bar.dart';
import 'widgets/sort_order_sheet.dart';

/// The screen the app opens on: this account's notes, as Keep lays them
/// out, and every view the drawer reaches from it.
///
/// It owns one [OpenNotesView], one [ScrollController], the column
/// count, the destination showing and the selection. Which notes a view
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

  final _selection = NotesSelection();

  /// Created once and kept, which is how the scroll offset survives a
  /// redraw: the position is a number on this controller and the cards
  /// under it are replaced around it.
  final _scroll = ScrollController();

  /// The shell's, not the core's, and not persisted (`F109`): the column
  /// count changes nothing the core knows about.
  var _columnCount = 2;

  /// The sort the view was opened under: the device's own, read at start
  /// and replaced only by a sort the core has stored.
  core.ViewSort _sort = const core.ViewSort.manual();

  /// Which view is showing. Not persisted: Keep opens on the notes too.
  NotesDestination _showing = NotesDestination.notes;

  /// The account's labels as `Labels` last answered them, for the drawer.
  List<core.Label> _labels = const [];

  var _labelsUnread = false;

  /// The settings could not be read, so no view was ever asked for.
  var _couldNotStart = false;

  @override
  void initState() {
    super.initState();
    _view.addListener(_redraw);
    _selection.addListener(_redraw);
    unawaited(_start());
  }

  @override
  void dispose() {
    _view
      ..removeListener(_redraw)
      ..dispose();
    _selection
      ..removeListener(_redraw)
      ..dispose();
    _scroll.dispose();
    super.dispose();
  }

  /// Every redraw also prunes the selection to what the view holds,
  /// which is what ends the mode after an archive or a trash: nothing
  /// clears it explicitly.
  void _redraw() {
    _selection.keepOnly(_view.cards.map((card) => card.id));
    if (mounted) setState(() {});
  }

  /// Reads this device's sort and opens the view under it.
  ///
  /// The sort is `Settings.device.noteSort` and nothing here decides it:
  /// it feeds a projection the core owns (`F109`).
  ///
  /// This is also the retry behind [_Trouble], so the flag it sets is
  /// cleared by the read that succeeds. A retry that left it standing
  /// would draw the trouble for ever over a view that is open behind it.
  Future<void> _start() async {
    try {
      final settings = await widget.core.settings();
      _sort = settings.device.noteSort;
    } on Object {
      if (mounted) setState(() => _couldNotStart = true);
      return;
    }
    if (!mounted) return;
    if (_couldNotStart) setState(() => _couldNotStart = false);
    unawaited(_readLabels());
    await _view.open(_sort, _showing.filter);
  }

  /// Reads the labels the drawer lists. Asked at start, each time the
  /// drawer opens and on return from the labels screen, so a label made
  /// or renamed is there the next time it is looked for.
  Future<void> _readLabels() async {
    final List<core.Label> labels;
    try {
      labels = await widget.core.labels();
    } on Object {
      if (mounted) setState(() => _labelsUnread = true);
      return;
    }
    if (!mounted) return;
    setState(() {
      _labels = labels;
      _labelsUnread = false;
      _showing = _renamed(_showing, labels);
    });
  }

  /// [showing] under the name its label now answers to, found by id.
  ///
  /// A destination keeps the name it was chosen under, and the name is
  /// only its title: a rename leaves the view as it is and the title
  /// stale. A label no longer answered keeps its old title, and its view
  /// says what the core answers for it.
  static NotesDestination _renamed(
    NotesDestination showing,
    List<core.Label> labels,
  ) {
    final filter = showing.filter;
    if (filter is! core.ViewFilter_Label) return showing;
    for (final label in labels) {
      if (label.id == filter.labelId) return NotesDestination.label(label);
    }
    return showing;
  }

  /// Pushes [screen] with the list paused underneath it.
  ///
  /// Every keystroke in the editor reprojects this view, and nobody can
  /// see the list while a full-screen route is over it. The pause and
  /// the resume are one call, `OpenNotesView.pausedDuring`, so that a
  /// push cannot have one without the other even when it throws.
  Future<void> _pushAndDrainOnReturn(Widget screen) async {
    final returned = await _view.pausedDuring(
      () => Navigator.of(
        context,
      ).push(MaterialPageRoute<void>(builder: (_) => screen)),
    );
    if (!returned) _say('That screen could not be opened. Try again.');
  }

  /// The labels screen, and the labels read again on return: a label
  /// renamed there is the list's title if it is the one showing.
  Future<void> _theLabels(LabelsScreen screen) async {
    await _pushAndDrainOnReturn(screen);
    await _readLabels();
  }

  Future<void> _writeANewNote() async {
    final String noteId;
    try {
      noteId = await widget.core.createNote();
    } on CoreRefused catch (refused) {
      _sayWhyNot(refused.failure);
      return;
    } on Object {
      _say(_coreIsGone);
      return;
    }
    if (!mounted) return;
    await _pushAndDrainOnReturn(
      NoteEditorScreen(core: widget.core, noteId: noteId, justCreated: true),
    );
  }

  /// A card's tap: the editor, or while selecting, in or out of the
  /// selection. The editor answers a note that is no longer there
  /// itself, so nothing is checked here first.
  Future<void> _tapped(core.Card card) async {
    if (_selection.isSelecting) {
      _selection.toggle(card.id);
      return;
    }
    await _pushAndDrainOnReturn(
      NoteEditorScreen(core: widget.core, noteId: card.id),
    );
  }

  void _pressed(core.Card card) => _selection.select(card.id);

  /// One sentence per refusal, written here. Nothing the core answered
  /// is rendered.
  void _sayWhyNot(core.Failure failure) => _say(switch (failure) {
    core.Failure_AccountFull() => _accountFull,
    core.Failure_SignedOut() => _signedOut,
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

  /// Sends [act] once per note in [noteIds] with the view paused for the
  /// run, and answers what the core did — or null when it answered
  /// nothing at all, which has been said by then.
  ///
  /// The pause is what turns one reprojection per note into one redraw,
  /// and the `finally` is what stops a run that throws from leaving the
  /// list paused for ever. A run the core half-refused leaves the
  /// selection holding exactly the refused notes, unless
  /// [holdRefused] is false — an undo, whose notes are not the ones on
  /// screen — and says how many could not be [done].
  Future<BatchOutcome?> _run(
    List<String> noteIds,
    Future<void> Function(String noteId) act, {
    required String done,
    bool holdRefused = true,
  }) async {
    final BatchOutcome outcome;
    _view.pause();
    try {
      outcome = await actOnEach(noteIds, act);
    } on Object {
      _say(_coreIsGone);
      return null;
    } finally {
      await _view.resume();
    }
    // The screen can go while the run is out — a sign-out mid-batch —
    // and the selection went with it.
    if (!mounted) return outcome;
    if (!outcome.isClean) {
      if (holdRefused) _selection.holdOnly(outcome.refused.keys);
      _say(_sentenceForRefused(outcome, done: done));
    }
    return outcome;
  }

  /// How many notes a run could not change, in one sentence. The two
  /// refusals a person can act on get their own; the rest are counted.
  String _sentenceForRefused(BatchOutcome outcome, {required String done}) {
    final failures = outcome.refused.values;
    if (failures.any((failure) => failure is core.Failure_SignedOut)) {
      return _signedOut;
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
      (noteId) => widget.core.setPinned(noteId: noteId, pinned: pinned),
      done: pinned ? 'pinned' : 'unpinned',
    );
  }

  /// Opens the palette over the selection. Each tap writes to every
  /// note selected at that moment; the sheet stays open.
  Future<void> _colourSelection() => showNoteColourSheet(
    context,
    selected: sharedColourOf(_view.cards, _selection.ids),
    onChosen: (colour) => unawaited(
      _run(
        _selection.ids.toList(growable: false),
        (noteId) => widget.core.setColour(noteId: noteId, colour: colour),
        done: 'coloured',
      ),
    ),
  );

  /// Archives the selection, or takes it out of the archive, and says so
  /// with an undo — no question first, because both are reversible from
  /// the other view.
  ///
  /// The ids and the messenger are read before the write: the notes
  /// leave the view and the selection empties itself, so an undo that
  /// read the selection afterwards would act on nothing.
  Future<void> _archiveSelection() async {
    final archived = !_showing.isArchive;
    final outcome = await _run(
      _selection.ids.toList(growable: false),
      (noteId) => widget.core.setArchived(noteId: noteId, archived: archived),
      done: archived ? 'archived' : 'unarchived',
    );
    if (outcome == null || !outcome.isClean) return;
    _offerUndo(
      '${_countOf(outcome.applied.length)} '
      '${archived ? 'archived' : 'unarchived'}',
      () => _run(
        outcome.applied,
        (noteId) =>
            widget.core.setArchived(noteId: noteId, archived: !archived),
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
      widget.core.trash,
      done: 'moved to the trash',
    );
    if (outcome == null || !outcome.isClean) return;
    _offerUndo(
      '${_countOf(outcome.applied.length)} moved to trash',
      () => _run(
        outcome.applied,
        widget.core.restore,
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
  /// The sort already in force writes nothing and re-opens nothing.
  Future<void> _chooseSort() async {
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

  /// A destination from the drawer: the view is closed and another
  /// opened under its filter. No route is pushed.
  Future<void> _show(NotesDestination destination) async {
    if (destination == _showing) return;
    setState(() => _showing = destination);
    await _view.showAnother(sort: _sort, filter: destination.filter);
  }

  /// The account, under the same pause as the editor: a route on top is
  /// a route on top, whichever slice owns it.
  Future<void> _theAccount() async {
    final returned = await _view.pausedDuring(widget.onAccount);
    if (!returned) _say('Your account could not be opened. Try again.');
  }

  /// Settings, under the same pause as the account.
  Future<void> _theSettings() async {
    final returned = await _view.pausedDuring(widget.onSettings);
    if (!returned) _say('Settings could not be opened. Try again.');
  }

  @override
  Widget build(BuildContext context) {
    final selecting = _selection.isSelecting;
    return PopScope(
      // Back leaves the selection rather than the screen, which is what a
      // person who long-pressed by accident presses. It is the only pop
      // this screen intercepts.
      canPop: !selecting,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _selection.clear();
      },
      child: Scaffold(
        appBar: selecting ? _selectionBar() : _listBar(),
        drawer: NotesDrawer(
          showing: _showing,
          labels: _labels,
          labelsUnread: _labelsUnread,
          onDestination: (destination) => unawaited(_show(destination)),
          onLabels: () =>
              unawaited(_theLabels(LabelsScreen.edit(core: widget.core))),
          onCreateLabel: () =>
              unawaited(_theLabels(LabelsScreen.create(core: widget.core))),
          onTrash: () => unawaited(
            _pushAndDrainOnReturn(
              TrashScreen(
                core: widget.core,
                sort: _sort,
                columnCount: _columnCount,
              ),
            ),
          ),
          onSettings: () => unawaited(_theSettings()),
          onAccount: _theAccount,
        ),
        onDrawerChanged: (opened) {
          if (opened) unawaited(_readLabels());
        },
        // The edge swipe would fight the long press that starts a
        // selection, and the drawer goes nowhere a selection survives.
        drawerEnableOpenDragGesture: !selecting,
        floatingActionButton: selecting
            ? null
            : FloatingActionButton(
                onPressed: _writeANewNote,
                tooltip: 'New note',
                child: const Icon(Icons.add, semanticLabel: 'New note'),
              ),
        body: _body(),
      ),
    );
  }

  PreferredSizeWidget _listBar() => _ListAppBar(
    title: _showing.title,
    columnCount: _columnCount,
    onToggleColumns: () =>
        setState(() => _columnCount = _columnCount == 1 ? 2 : 1),
    onSort: () => unawaited(_chooseSort()),
  );

  PreferredSizeWidget _selectionBar() => SelectionAppBar(
    count: _selection.count,
    allPinned: everySelectedIsPinned(_view.cards, _selection.ids),
    inArchive: _showing.isArchive,
    onClose: _selection.clear,
    onPin: () => unawaited(_pinSelection()),
    onColour: () => unawaited(_colourSelection()),
    // The label sheet needs to know which of the selected notes carry
    // each label, by id, and no message answers that
    // (`mobile/doc/architecture/notes-list.md`).
    onLabel: null,
    onArchive: () => unawaited(_archiveSelection()),
    onDelete: () => unawaited(_trashSelection()),
  );

  Widget _body() {
    if (_couldNotStart) {
      return _Trouble(
        sentence: "This device's settings could not be read.",
        onRetry: _start,
      );
    }
    final trouble = _view.trouble;
    if (trouble != null) {
      return _Trouble(sentence: _sentenceFor(trouble), onRetry: _view.retry);
    }
    if (!_view.isOpen) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_view.cards.isEmpty) {
      return Center(child: Text(_showing.emptySentence));
    }
    return _NotesScrollView(
      view: _view,
      selection: _selection,
      controller: _scroll,
      columnCount: _columnCount,
      onTap: _tapped,
      onPress: _pressed,
    );
  }

  String _sentenceFor(NotesViewTrouble trouble) => switch (trouble) {
    NotesViewTrouble.coreIsGone => _coreIsGone,
    NotesViewTrouble.refused => switch (_view.refusal) {
      core.Failure_SignedOut() => _signedOut,
      _ => 'Your notes could not be read. Try again.',
    },
  };
}

const _coreIsGone = 'The app could not reach its own core. Try again.';

const _signedOut = 'This device is no longer signed in to the account.';

const _accountFull =
    'This account is full. Empty the trash, or remove some pictures.';

/// "3 notes", or "1 note", which is how every notice on this screen
/// counts.
String _countOf(int count) => '$count ${count == 1 ? 'note' : 'notes'}';

/// The list's own bar: which view is showing, the sort, the column
/// toggle, and the sync indicator.
class _ListAppBar extends StatelessWidget implements PreferredSizeWidget {
  const _ListAppBar({
    required this.title,
    required this.columnCount,
    required this.onToggleColumns,
    required this.onSort,
  });

  final String title;
  final int columnCount;
  final VoidCallback onToggleColumns;
  final VoidCallback onSort;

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
        const SyncStatusAction(),
      ],
    );
  }
}

/// Says what went wrong, in this screen's own words, and offers the one
/// thing there is to do about it.
class _Trouble extends StatelessWidget {
  const _Trouble({required this.sentence, required this.onRetry});

  final String sentence;
  final Future<void> Function() onRetry;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(sentence, textAlign: TextAlign.center),
            const SizedBox(height: 16),
            FilledButton(
              onPressed: () => unawaited(onRetry()),
              child: const Text('Try again'),
            ),
          ],
        ),
      ),
    );
  }
}

/// The two sections over one scroll view.
///
/// **Two masonries and not one sliced in half.** One layout over both
/// sections would draw the second at the first's offsets, and the
/// failure is quiet. Each section packs its own slice, and each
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
  });

  final OpenNotesView view;
  final NotesSelection selection;
  final ScrollController controller;
  final int columnCount;
  final void Function(core.Card card) onTap;
  final void Function(core.Card card) onPress;

  @override
  Widget build(BuildContext context) {
    final pinned = view.cards.take(view.pinnedCount).toList(growable: false);
    final others = view.cards.skip(view.pinnedCount).toList(growable: false);
    return CustomScrollView(
      controller: controller,
      slivers: [
        const SyncBanners(),
        if (pinned.isNotEmpty) ...[
          const _SectionHeader('Pinned'),
          _MasonrySection(
            key: const ValueKey('pinned'),
            cards: pinned,
            selection: selection,
            columnCount: columnCount,
            onTap: onTap,
            onPress: onPress,
          ),
          const _SectionHeader('Others'),
        ],
        _MasonrySection(
          key: const ValueKey('others'),
          cards: others,
          selection: selection,
          columnCount: columnCount,
          onTap: onTap,
          onPress: onPress,
        ),
      ],
    );
  }
}

/// `Pinned` or `Others`. There is no `Others` header when nothing is
/// pinned: a header over the only section claims there is another.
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

/// One section's cards, packed from heights worked out before any card
/// is built.
///
/// The metrics instance is kept across rebuilds by a
/// [NoteCardMetricsCache], so a column toggle one way and back measures
/// nothing twice, and a changed range that replaced one card measures
/// that card and not the account.
class _MasonrySection extends StatefulWidget {
  const _MasonrySection({
    required this.cards,
    required this.selection,
    required this.columnCount,
    required this.onTap,
    required this.onPress,
    super.key,
  });

  final List<core.Card> cards;

  /// Read only for each card's border. Selection is not a layout input:
  /// nothing about it reaches the heights the packer is given.
  final NotesSelection selection;
  final int columnCount;
  final void Function(core.Card card) onTap;
  final void Function(core.Card card) onPress;

  @override
  State<_MasonrySection> createState() => _MasonrySectionState();
}

class _MasonrySectionState extends State<_MasonrySection> {
  final _kept = NoteCardMetricsCache();

  /// The gap between two cards is the two margins meeting, so the
  /// spacings the packer is given are zero and the card's own margin is
  /// the whole of it.
  static const _spacing = 0.0;

  @override
  Widget build(BuildContext context) {
    if (widget.cards.isEmpty) {
      return const SliverToBoxAdapter(child: SizedBox.shrink());
    }
    return SliverLayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.crossAxisExtent;
        final columnWidth = MasonryLayout.columnWidthFor(
          width: width,
          columnCount: widget.columnCount,
          crossAxisSpacing: _spacing,
        );
        final metrics = _kept.take(
          NoteCardMetrics.of(context, columnWidth: columnWidth),
        );
        metrics.retain(widget.cards);
        final layout = MasonryLayout(
          heights: [for (final card in widget.cards) metrics.heightOf(card)],
          columnCount: widget.columnCount,
          width: width,
          crossAxisSpacing: _spacing,
          mainAxisSpacing: _spacing,
        );
        return SliverGrid(
          gridDelegate: MasonryGridDelegate(layout),
          delegate: SliverChildBuilderDelegate((context, index) {
            final card = widget.cards[index];
            return NoteCard(
              card: card,
              preview: metrics.planFor(card),
              attachments: metrics.attachmentsFor(card),
              onTap: () => widget.onTap(card),
              selected: widget.selection.contains(card.id),
              onLongPressStart: (_) => widget.onPress(card),
            );
          }, childCount: widget.cards.length),
        );
      },
    );
  }
}
