import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart' show kTouchSlop;
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../auth/presentation/account_screen.dart';
import '../../../auth/presentation/keys_missing_banner.dart';
import '../../../auth/presentation/recovery_kit_banner.dart';
import '../../../sync/domain/sync_status.dart';
import '../../../sync/presentation/record_attention_text.dart';
import '../../../sync/presentation/sync_status_icon.dart';
import '../../../sync/presentation/systemic_hold_banner.dart';
import '../../../sync/presentation/update_required_banner.dart';
import '../../../settings/domain/settings_service.dart';
import '../../../sync/sync_module.dart';
import '../../domain/label_index.dart';
import '../../../core/util/rank_between.dart';
import '../../domain/note_copy_cause.dart';
import '../../domain/note_copy_mark.dart';
import '../../domain/note_copy_notice.dart';
import '../../domain/note_list_item.dart';
import '../../domain/note_sort_order.dart';
import '../attachments/attachment_watch.dart';
import '../conflict_review/conflict_review_screen.dart';
import '../conflict_review/note_copy_text.dart';
import '../labels/labels_screen.dart';
import '../note_editor/note_editor_screen.dart';
import '../note_editor/widgets/note_colour_sheet.dart';
import '../search/search_screen.dart';
import '../trash/widgets/trash_confirmations.dart';
import 'layout/masonry_grid_delegate.dart';
import 'layout/masonry_layout.dart';
import 'layout/note_card_metrics.dart';
import 'layout/note_reorder_drag.dart';
import 'notes_list_cubit.dart';
import 'notes_list_state.dart';
import 'widgets/app_drawer.dart';
import 'widgets/note_card.dart';
import 'widgets/settling_card.dart';
import 'widgets/notes_search_bar.dart';
import 'widgets/selection_app_bar.dart';
import 'widgets/sort_order_sheet.dart';

/// The padding around the grid, and the gap between two cards in it.
///
/// The layout is packed across the width the padding leaves, so these two
/// numbers are what the grid and the geometry have to agree on.
const _gridPadding = EdgeInsets.all(12);
const _cardSpacing = 12.0;

/// The same grid once a header sits above it: the header carries the space
/// at the top, so the grid keeps only its sides and its bottom.
const _sectionGridPadding = EdgeInsets.fromLTRB(12, 0, 12, 12);

/// A header's own space — 12 above it and 8 down to its cards, which leaves
/// 24 between a section's last card and the next header. A section break has
/// to read as wider than the 12 between two cards.
const _sectionHeaderPadding = EdgeInsets.fromLTRB(12, 12, 12, 8);

/// How fast a drag at the list's edge scrolls it, per pixel of overscroll.
///
/// Material's own number for a dragged reorder — `ReorderableListView`'s
/// `_kDefaultAutoScrollVelocityScalar`, which is private — so a drag here
/// scrolls at the speed the platform's own reordering does. The framework
/// requires the value rather than defaulting it, which is why it is written
/// down at all.
const _autoScrollVelocity = 50.0;

class NotesListScreen extends StatefulWidget {
  const NotesListScreen({super.key});

  @override
  State<NotesListScreen> createState() => _NotesListScreenState();
}

class _NotesListScreenState extends State<NotesListScreen> {
  StreamSubscription<NoteCopyNotice>? _copyNotices;
  StreamSubscription<String>? _discards;

  /// Says copies were kept, and offers to open one when there is one.
  ///
  /// A notice and never a modal: both causes are automatic and already
  /// durable, so there is nothing to decide and nothing to interrupt
  /// (`doc/adr/0027-fork-detection-and-resolution.md`). Missing it costs
  /// nothing either — the copies are in the list, titled as copies.
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final cubit = context.read<NotesListCubit>();
    _copyNotices ??= cubit.copyNotices.listen(_announceCopies);
    _discards ??= cubit.discardedNotes.listen(_announceDiscard);
  }

  /// Says an empty new note was thrown away, the way Keep does.
  ///
  /// Here rather than in the editor because the editor has already closed:
  /// this screen is what the user is looking at, and its `ScaffoldMessenger`
  /// is the one that can still show anything. No undo, also like Keep —
  /// nothing was written, so there is nothing to restore.
  void _announceDiscard(String noteId) {
    if (!mounted) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(const SnackBar(content: Text('Empty note discarded')));
  }

  /// Says copies were kept, and offers the review when there is one to
  /// review.
  ///
  /// "Review" rather than "Open copy": what the user wants at that moment is
  /// to see what happened, and the review is where both sides are — including
  /// for the deletion case, where it is the copy alone and an explanation.
  /// Only when there is a single copy, for the reason the notice counts: a
  /// rejoining device settles every note it owes in one pass.
  void _announceCopies(NoteCopyNotice notice) {
    if (!mounted) return;
    final copyId = notice.openableCopyId;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(_sentenceFor(notice)),
        persist: false,
        action: copyId == null
            ? null
            : SnackBarAction(
                label: 'Review',
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => ConflictReviewScreen(copyId: copyId),
                  ),
                ),
              ),
      ),
    );
  }

  /// What happened, in the user's terms rather than the protocol's.
  ///
  /// The deletion case names the count because a rejoining device settles
  /// every note it owes in one pass, and "another device" rather than "the
  /// account": what the user did elsewhere is what they will remember.
  String _sentenceFor(NoteCopyNotice notice) {
    switch (notice.cause) {
      case NoteCopyCause.editedInTwoPlaces:
        return 'This note was edited in two places. Both versions were kept.';
      case NoteCopyCause.deletedElsewhere:
        final notes = notice.count == 1 ? 'note' : 'notes';
        final were = notice.count == 1 ? 'was' : 'were';
        return '${notice.count} $notes you edited $were deleted on another '
            'device. Restored as new $notes.';
    }
  }

  @override
  void dispose() {
    unawaited(_copyNotices?.cancel());
    unawaited(_discards?.cancel());
    super.dispose();
  }

  /// The account screen, and a fresh read of the status on the way back.
  ///
  /// It says nothing about sync -- that is the icon beside this button
  /// (`doc/adr/0032-what-the-app-says-about-sync.md` §6). The status is
  /// re-read anyway, because signing out and coming back is a session
  /// change and the count on the badge has to follow it.
  Future<void> _openAccount(BuildContext context, NotesListCubit cubit) async {
    await Navigator.of(
      context,
    ).push(MaterialPageRoute<void>(builder: (_) => const AccountScreen()));
    await cubit.refreshStatus();
  }

  /// Archives the selection, or takes it back out of the archive, and says
  /// so with an undo.
  ///
  /// No question first: archiving is reversible, the notes are still in the
  /// archive view, and the undo beside the notice is the same call with the
  /// value flipped.
  ///
  /// The ids and the messenger are both read before the write. The selection
  /// empties itself as the notes leave the view — which is what ends
  /// multi-select here — so an undo reading it afterwards would act on
  /// nothing.
  Future<void> _archiveSelection(
    NotesListCubit cubit,
    NotesListState state,
  ) async {
    final noteIds = state.selectedNoteIds.toList(growable: false);
    final archived = state.view != NotesView.archived;
    final messenger = ScaffoldMessenger.of(context);
    await cubit.setArchived(noteIds, archived: archived);
    messenger.showSnackBar(
      SnackBar(
        content: Text(
          '${_countOf(noteIds)} ${archived ? 'archived' : 'unarchived'}',
        ),
        persist: false,
        action: SnackBarAction(
          label: 'Undo',
          onPressed: () => cubit.setArchived(noteIds, archived: !archived),
        ),
      ),
    );
  }

  /// Asks, then moves the selection to the trash, and offers the undo.
  ///
  /// The question names the account's retention window rather than seven
  /// days, for the reason the editor's own trashing does: a device that has
  /// pulled a longer window has to say the longer one. The undo survives it
  /// because the two catch different mistakes — the dialog a press that was
  /// not meant, the notice a decision that changes once the notes are gone
  /// from the list.
  ///
  /// **It also names what the selection takes from the copies that forked
  /// off it** (`doc/adr/0027-fork-detection-and-resolution.md` §4). A copy
  /// selected along with the note it came from does not count towards that:
  /// once both are gone there is nothing live left to have lost anything.
  Future<void> _deleteSelection(
    NotesListCubit cubit,
    NotesListState state,
  ) async {
    final noteIds = state.selectedNoteIds.toList(growable: false);
    final messenger = ScaffoldMessenger.of(context);
    final window = context.read<SettingsService>().current.trashWindow;
    final dependents = await cubit.countHistoryDependentsOf(noteIds);
    if (!mounted) return;
    final confirmed = await confirmTrashNotes(
      context,
      count: noteIds.length,
      window: window,
      historyDependents: dependents,
    );
    if (!confirmed) return;
    await cubit.trashNotes(noteIds);
    messenger.showSnackBar(
      SnackBar(
        content: Text('${_countOf(noteIds)} moved to trash'),
        persist: false,
        action: SnackBarAction(
          label: 'Undo',
          onPressed: () => cubit.restoreNotes(noteIds),
        ),
      ),
    );
  }

  /// Ticks labels over the whole selection, on the screen one note already
  /// uses.
  ///
  /// Nothing to do on the way back: the list watches the notes and the label
  /// set, so whatever happened there has already arrived.
  Future<void> _labelSelection(NotesListState state) =>
      openLabelSelection(context, noteIds: state.selectedNoteIds.toList());

  /// "3 notes", or "1 note", which is how every notice on this screen counts.
  String _countOf(List<String> noteIds) =>
      '${noteIds.length} ${noteIds.length == 1 ? 'note' : 'notes'}';

  @override
  Widget build(BuildContext context) {
    return BlocBuilder<NotesListCubit, NotesListState>(
      builder: (context, state) {
        final cubit = context.read<NotesListCubit>();
        final selected = state.selectedNoteIds.toList(growable: false);

        return PopScope(
          // Back leaves the selection rather than the screen, which is what
          // a user who long-pressed by accident presses. It is the only pop
          // this app intercepts.
          canPop: !state.selecting,
          onPopInvokedWithResult: (didPop, _) {
            if (!didPop) cubit.clearSelection();
          },
          child: Scaffold(
            appBar: state.selecting
                ? SelectionAppBar(
                    count: selected.length,
                    allPinned: state.allSelectedPinned,
                    archived: state.view == NotesView.archived,
                    onClose: cubit.clearSelection,
                    // Sets a value over the whole selection rather than
                    // toggling each note: ten toggles over a mixed selection
                    // invert each note instead of doing what was pressed.
                    onPin: () => cubit.setPinned(
                      selected,
                      pinned: !state.allSelectedPinned,
                    ),
                    onColour: () => showNoteColourSheet(
                      context,
                      selected: state.sharedColour,
                      onChosen: (colour) => cubit.setColour(selected, colour),
                    ),
                    onLabel: () => _labelSelection(state),
                    onArchive: () => _archiveSelection(cubit, state),
                    onDelete: () => _deleteSelection(cubit, state),
                  )
                : _ListAppBar(
                    state: state,
                    cubit: cubit,
                    onOpenAccount: () => _openAccount(context, cubit),
                  ),
            drawer: AppDrawer(
              view: state.view,
              labelFilterId: state.labelFilterId,
              labelIndex: state.labelIndex,
              onShowNotes: cubit.showActiveNotes,
              onShowArchive: cubit.showArchivedNotes,
              onShowLabel: cubit.showLabel,
            ),
            // The edge swipe would otherwise fight the long press that
            // starts a selection, and the drawer goes nowhere a selection
            // survives anyway.
            drawerEnableOpenDragGesture: !state.selecting,
            body: Column(
              children: [
                // First, because it is the one that explains why nothing is
                // reaching the server; the kit reminder can wait behind it.
                const UpdateRequiredBanner(),
                // Next, because it is the only one about something no other
                // device can put right: sync itself is fine here, and what is
                // at stake is every device that has not joined yet.
                const KeysMissingBanner(),
                // Between the two on purpose: it explains less than "this
                // app is too old to sync at all" and more than a reminder to
                // save the recovery kit. It shows nothing while that first
                // banner is up.
                const SystemicHoldBanner(),
                const RecoveryKitBanner(),
                Expanded(
                  child: _NotesBody(state: state, cubit: cubit),
                ),
              ],
            ),
            // Hidden while selecting, as Keep hides it: creating a note has
            // nothing to do with the notes that are selected.
            floatingActionButton: state.selecting
                ? null
                : FloatingActionButton(
                    tooltip: 'New note',
                    onPressed: () async {
                      final note = await cubit.createNote();
                      if (!context.mounted) return;
                      await Navigator.of(context).push(
                        MaterialPageRoute<void>(
                          // The one place that knows the note is new, and
                          // therefore the only one that can say it may be
                          // discarded again.
                          builder: (_) => NoteEditorScreen(
                            noteId: note.id,
                            justCreated: true,
                          ),
                        ),
                      );
                      await cubit.refreshStatus();
                    },
                    child: const Icon(Icons.add, semanticLabel: 'New note'),
                  ),
          ),
        );
      },
    );
  }
}

/// The list's ordinary app bar: the search field, and what is beside it.
///
/// A widget of its own so that the swap to [SelectionAppBar] is one line
/// rather than two bars inlined in a ternary.
class _ListAppBar extends StatelessWidget implements PreferredSizeWidget {
  const _ListAppBar({
    required this.state,
    required this.cubit,
    required this.onOpenAccount,
  });

  final NotesListState state;
  final NotesListCubit cubit;
  final VoidCallback onOpenAccount;

  @override
  Size get preferredSize => const Size.fromHeight(kToolbarHeight);

  @override
  Widget build(BuildContext context) {
    return AppBar(
      titleSpacing: 0,
      title: NotesSearchBar(
        columnCount: state.columnCount,
        onTap: () => Navigator.of(
          context,
        ).push(MaterialPageRoute<void>(builder: (_) => const SearchScreen())),
        onToggleColumns: () =>
            cubit.setColumnCount(state.columnCount == 1 ? 2 : 1),
        onSelectOrder: () async {
          final choice = await showSortOrderSheet(
            context,
            selected: state.sortOrder,
            direction: state.sortDirection,
          );
          if (choice != null) {
            await cubit.setSortOrder(choice.order, choice.direction);
          }
        },
      ),
      actions: [
        // Beside the account button, and opening the sync screen rather than
        // the account: what it reports is sync's, and the answer to "why,
        // and what does that cost me" is there
        // (`doc/adr/0032-what-the-app-says-about-sync.md` §6).
        const SyncStatusIcon(),
        IconButton(
          tooltip: 'Account',
          icon: const Icon(
            Icons.account_circle_outlined,
            semanticLabel: 'Account',
          ),
          onPressed: onOpenAccount,
        ),
        const SizedBox(width: 4),
      ],
    );
  }
}

/// The grid itself, or the empty state that replaces it.
///
/// The grid is rebuilt on the sync status as well as on the notes,
/// because a card says whether its own record is held. The status is one
/// value compared by value, so the five-second republish rebuilds nothing
/// while nothing has moved.
class _NotesBody extends StatelessWidget {
  const _NotesBody({required this.state, required this.cubit});

  final NotesListState state;
  final NotesListCubit cubit;

  /// What a tap on a card does, which is not the same thing twice.
  ///
  /// While a selection is on, a tap adds a note to it or takes it out --
  /// Keep's rule, and the reason a user can build a selection without
  /// long-pressing every card. Otherwise it opens the note.
  void _tapCard(BuildContext context, String noteId) {
    if (state.selecting) {
      cubit.toggleSelected(noteId);
      return;
    }
    unawaited(_openNote(context, noteId));
  }

  Future<void> _openNote(BuildContext context, String noteId) async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => NoteEditorScreen(noteId: noteId)),
    );
    await cubit.refreshStatus();
  }

  /// The review of one conflict, from the marker on either of its two notes.
  ///
  /// The status is re-read on the way back for the reason opening a note
  /// re-reads it: every outcome writes at least one record, and the badge is
  /// a function of the queue.
  Future<void> _openReview(BuildContext context, NoteCopyMark mark) async {
    await openConflictReview(context, mark);
    await cubit.refreshStatus();
  }

  @override
  Widget build(BuildContext context) {
    if (state.notes.isEmpty) {
      return Center(
        child: Text(
          state.view == NotesView.active
              ? 'No notes yet'
              : 'Nothing in ${state.viewTitle}',
        ),
      );
    }

    return ValueListenableBuilder<SyncStatus>(
      valueListenable: context.read<SyncModule>().status,
      builder: (context, status, _) {
        final messages = attentionMessagesFor(status);
        final waiting = waitingMessagesFor(status);
        return LayoutBuilder(
          builder: (context, constraints) => CustomScrollView(
            slivers: [
              for (final section in _sections) ...[
                if (section.header case final header?)
                  SliverToBoxAdapter(child: _SectionHeader(header)),
                _NotesMasonry(
                  items: section.items,
                  padding: section.padding,
                  labelIndex: state.labelIndex,
                  columnCount: state.columnCount,
                  // A note is its own record, so its id is the record's
                  // (`doc/adr/0018-records-on-the-wire.md`). Absent for a
                  // note whose only hold is its own editor's, which is not
                  // a fault.
                  attentionMessages: messages,
                  // Empty unless the account is full, so an account with
                  // room re-lays nothing out on an edit.
                  waitingMessages: waiting,
                  copyMarks: state.copyMarks,
                  onReviewCopy: (mark) => _openReview(context, mark),
                  width: constraints.maxWidth,
                  selectedNoteIds: state.selectedNoteIds,
                  reorderable: _reorderable,
                  onTapNote: (noteId) => _tapCard(context, noteId),
                  onLongPressNote: cubit.toggleSelected,
                  onDragStart: cubit.clearSelection,
                  onMoveNote: cubit.moveNote,
                ),
              ],
            ],
          ),
        );
      },
    );
  }

  /// Whether a held press on a card may drag it somewhere else.
  ///
  /// The main list under the manual order, and nowhere else. The archive, a
  /// label view and the trash offer no order control at all, and the other
  /// three orders are the note's own dates and title -- there is nothing for
  /// a drag to write in any of them. **Nothing says so on screen**: the drag
  /// simply is not there, and a long press still selects, which is also what
  /// Keep does.
  bool get _reorderable =>
      state.view == NotesView.active && state.sortOrder == NoteSortOrder.manual;

  /// How the list is cut up: one unnamed run of every note, or the pinned
  /// ones under their header and the rest under theirs.
  ///
  /// **Headers appear if and only if something is pinned.** With nothing
  /// pinned there is nothing to explain and the list is the flat one it has
  /// always been; with everything pinned there is no second group, and a
  /// header over an empty grid would say the list has more in it than it
  /// does.
  List<_Section> get _sections {
    final pinned = state.pinnedNotes;
    if (pinned.isEmpty) return [_Section(header: null, items: state.notes)];
    final others = state.otherNotes;
    return [
      _Section(header: 'Pinned', items: pinned),
      if (others.isNotEmpty) _Section(header: 'Others', items: others),
    ];
  }
}

/// A run of the list drawn as one grid, and the header naming it.
///
/// A null [header] is the whole list rather than a section of it, which is
/// what the list is whenever nothing is pinned.
class _Section {
  const _Section({required this.header, required this.items});

  final String? header;
  final List<NoteListItem> items;

  EdgeInsets get padding => header == null ? _gridPadding : _sectionGridPadding;
}

/// Names one section of the list.
///
/// Sentence case off the theme, and not Keep's uppercase small caps: every
/// text style here comes from `textTheme` (`frontend/CLAUDE.md`), and a
/// hardcoded letter-spacing would be the one typographic decision in the
/// tree that a raised font scale cannot correct.
class _SectionHeader extends StatelessWidget {
  const _SectionHeader(this.title);

  final String title;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: _sectionHeaderPadding,
      child: Semantics(
        header: true,
        child: Text(
          title,
          style: theme.textTheme.labelMedium?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
      ),
    );
  }
}

/// The notes as a masonry: cards as tall as what they hold, packed into the
/// shortest column.
///
/// **Stateful for one reason: the heights are not worked out in `build`.**
/// Measuring the account costs one [TextPainter] layout per card, and this
/// list rebuilds whenever sync publishes — `frontend/CLAUDE.md` rules out
/// exactly that. The layout is recomputed when something that can move a
/// card moves, and reused otherwise.
///
/// Everything that can move one is an input here, the attention markers
/// included: a marker takes 22 pixels off the title's width, which is enough
/// to wrap it onto another line and make the card taller than the layout
/// says it is.
///
/// **This is a sliver, so it belongs in a [CustomScrollView] and nowhere
/// else.** Two of them ride in the notes list's one scroll view, each over
/// its own section and each with a layout of its own: one layout sliced in
/// half would draw the second section at the first's scroll offsets.
class _NotesMasonry extends StatefulWidget {
  const _NotesMasonry({
    required this.items,
    required this.padding,
    required this.labelIndex,
    required this.columnCount,
    required this.attentionMessages,
    required this.waitingMessages,
    required this.copyMarks,
    required this.onReviewCopy,
    required this.width,
    required this.selectedNoteIds,
    required this.reorderable,
    required this.onTapNote,
    required this.onLongPressNote,
    required this.onDragStart,
    required this.onMoveNote,
  });

  final List<NoteListItem> items;

  /// What is left around this section's cards. It comes from the caller
  /// because a sectioned grid gives its top edge to the header above it, and
  /// the geometry is packed across whatever width it leaves.
  final EdgeInsets padding;

  final LabelIndex labelIndex;
  final int columnCount;
  final Map<String, String> attentionMessages;

  /// What each note with an edit a full account has no room for says, keyed
  /// by note; a marker too, so it moves a card's title the way the others do.
  final Map<String, String> waitingMessages;

  /// Every unreviewed copy in the account, keyed by each note it marks. A
  /// card's marker comes from this, and so does the height its title row
  /// takes.
  final Map<String, NoteCopyMark> copyMarks;

  /// Opening the review of one conflict, from the marker on either side of
  /// it.
  final void Function(NoteCopyMark mark) onReviewCopy;

  /// What the body was given across, padding included.
  final double width;

  /// Which of these notes are selected. Not among the inputs the layout is
  /// recomputed on, and that is the point: a selection border is drawn
  /// inside a card's own bounds, so selecting one cannot change how tall it
  /// is (`widgets/note_card.dart`).
  final Set<String> selectedNoteIds;

  /// Whether a held press on a card may drag it into a new position here.
  ///
  /// False leaves both drag callbacks off the cards, which is the whole of
  /// how the archive, a label view and the other three orders end up with a
  /// working long press and no drag at all.
  final bool reorderable;

  final void Function(String noteId) onTapNote;
  final void Function(String noteId) onLongPressNote;

  /// A drag has taken over from the press that started it, so multi-select
  /// ends and the app bar goes back to normal.
  final VoidCallback onDragStart;

  /// A drop, as the one rank it writes.
  final void Function(String noteId, String rank) onMoveNote;

  @override
  State<_NotesMasonry> createState() => _NotesMasonryState();
}

class _NotesMasonryState extends State<_NotesMasonry> {
  /// Up to two instances, so switching one column to two and back does not
  /// measure the account twice (`layout/note_card_metrics.dart`).
  final NoteCardMetricsCache _metricsCache = NoteCardMetricsCache();

  late NoteCardMetrics _metrics;
  late MasonryLayout _layout;

  /// The order this section is currently drawn in, which is not always the
  /// one it was handed: mid-drag it is the preview, and just after a drop it
  /// is what the drop left behind.
  late List<NoteListItem> _items;

  /// The drag in progress, or null when the finger is not holding a card.
  NoteReorderDrag? _drag;

  /// The order a drop left behind, held until the query comes back with it.
  ///
  /// Without this the cards would snap home the instant the finger lifts and
  /// move again a frame later, when the write reaches the stream — one drop
  /// read as two movements.
  List<NoteListItem>? _settled;

  /// The card under the finger, drawn on the overlay so it is above every
  /// other card and outside this sliver's clip.
  OverlayEntry? _floatingCard;

  /// Where that card is, as its own value so that following the finger
  /// rebuilds one widget rather than the section.
  final ValueNotifier<Offset> _floatingAt = ValueNotifier(Offset.zero);
  Size _floatingSize = Size.zero;

  EdgeDraggingAutoScroller? _autoScroller;

  /// The last global pointer position, kept because the auto-scroller moves
  /// the list under a finger that has not moved and the target has to be
  /// worked out again from where it still is.
  Offset? _pointer;

  /// Here rather than in `initState`, because the text scale and the theme
  /// are dependencies: this runs once before the first build and again
  /// whenever either of them changes.
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _recompute();
  }

  @override
  void didUpdateWidget(covariant _NotesMasonry oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_readsTheSameAs(oldWidget)) return;
    // A fresh list is the query's answer and outranks anything held here.
    if (!listEquals(oldWidget.items, widget.items)) _settled = null;
    _recompute();
  }

  @override
  void dispose() {
    _autoScroller?.stopAutoScroll();
    _floatingCard?.remove();
    _floatingAt.dispose();
    super.dispose();
  }

  /// Whether nothing that can change a card's height has changed.
  bool _readsTheSameAs(_NotesMasonry old) =>
      old.columnCount == widget.columnCount &&
      old.width == widget.width &&
      old.padding == widget.padding &&
      identical(old.labelIndex, widget.labelIndex) &&
      listEquals(old.items, widget.items) &&
      mapEquals(old.attentionMessages, widget.attentionMessages) &&
      mapEquals(old.waitingMessages, widget.waitingMessages) &&
      mapEquals(old.copyMarks, widget.copyMarks);

  void _recompute() {
    final drag = _drag;
    _items = drag != null
        ? drag.previewOrder(widget.items)
        : _settled ?? widget.items;
    final width = math.max(0.0, widget.width - widget.padding.horizontal);
    final columnWidth = MasonryLayout.columnWidthFor(
      width: width,
      columnCount: widget.columnCount,
      crossAxisSpacing: _cardSpacing,
    );
    final metrics = _metricsFor(columnWidth);
    _metrics = metrics;
    final heights = _heights(metrics);
    _layout = MasonryLayout(
      heights: heights,
      columnCount: widget.columnCount,
      width: width,
      crossAxisSpacing: _cardSpacing,
      mainAxisSpacing: _cardSpacing,
    );
  }

  /// The metrics to measure with, keeping the ones already in hand when they
  /// would answer the same, so an edit to one note re-measures that note
  /// rather than the account.
  NoteCardMetrics _metricsFor(double columnWidth) =>
      _metricsCache.take(NoteCardMetrics.of(context, columnWidth: columnWidth));

  List<double> _heights(NoteCardMetrics metrics) => [
    for (final item in _items) _heightOf(item, metrics),
  ];

  double _heightOf(NoteListItem item, NoteCardMetrics metrics) {
    final note = item.note;
    final labels = widget.labelIndex.activeOf(note.labelIds);
    // Every marker takes the same slot at the same size, so the prediction
    // only has to know that there is one (`widgets/note_card.dart`).
    final marked =
        widget.attentionMessages.containsKey(note.id) ||
        widget.copyMarks.containsKey(note.id) ||
        widget.waitingMessages.containsKey(note.id);
    return metrics.heightOf(item, labels: labels, marked: marked);
  }

  @override
  Widget build(BuildContext context) {
    return SliverPadding(
      padding: widget.padding,
      sliver: SliverGrid.builder(
        gridDelegate: MasonryGridDelegate(_layout),
        itemCount: _items.length,
        itemBuilder: _buildCard,
        // Without it a re-pack rebuilds each element at its new index and
        // the settle has no state left to animate from: the card would
        // appear in its new tile rather than travel to it.
        findChildIndexCallback: _indexOfNote,
      ),
    );
  }

  /// Which slot a note is in now, so that a card keeps its element across a
  /// re-pack rather than being rebuilt at whatever index it landed on.
  int? _indexOfNote(Key key) {
    if (key is! ValueKey<String>) return null;
    final index = _items.indexWhere((item) => item.note.id == key.value);
    return index < 0 ? null : index;
  }

  /// [index] is this instance's own, never the whole list's: two sections
  /// mean two index spaces, and reading `state.notes` here would repeat the
  /// pinned notes under `Others`.
  Widget _buildCard(BuildContext context, int index) {
    final item = _items[index];
    // The dragged note's tile paints nothing -- the card the finger is
    // holding is the one on the overlay, and the gap this leaves *is* the
    // preview of where it would land. It stays in the tree all the same,
    // because the gesture is running on **its** recognizer: a tile emptied
    // to a box takes the card out, disposes the recognizer with it, and the
    // drop is never reported at all.
    return Opacity(
      key: ValueKey(item.note.id),
      opacity: item.note.id == _drag?.noteId ? 0 : 1,
      child: SettlingCard(
        placedAt: _layout.rectOf(index).topLeft,
        child: _cardFor(item),
      ),
    );
  }

  NoteCard _cardFor(NoteListItem item, {bool floating = false}) {
    final mark = widget.copyMarks[item.note.id];
    // The module and not the service it currently holds: the pipeline belongs
    // to one session and is rebuilt when that changes, so a card that took
    // the service here would go on asking the previous account's keys for
    // bytes (`../attachments/blob_image.dart`).
    final syncModule = context.read<SyncModule>();
    return NoteCard(
      item: item,
      // The plans the height was taken from, so the card draws exactly the
      // rows and the tiles the packing made room for.
      preview: _metrics.planFor(item),
      attachments: _metrics.attachmentsFor(item),
      blobService: () => syncModule.blobService,
      attachmentWatch: AttachmentWatch(
        pendingUploads: syncModule.pendingUploads,
        tooLarge: syncModule.tooLargeUploads,
        accountFull: syncModule.accountFull,
        arrivals: syncModule.blobArrivals,
      ),
      labelIndex: widget.labelIndex,
      attentionMessage: widget.attentionMessages[item.note.id],
      waitingMessage: widget.waitingMessages[item.note.id],
      copyMessage: mark == null ? null : copyMarkSentenceFor(mark),
      // Nothing to tap on the card under the finger: it is a painting of a
      // card on the overlay, and the list is mid-drag.
      onReviewCopy: mark == null || floating
          ? null
          : () => widget.onReviewCopy(mark),
      selected: floating || widget.selectedNoteIds.contains(item.note.id),
      onTap: floating ? () {} : () => widget.onTapNote(item.note.id),
      onLongPress: floating ? null : () => widget.onLongPressNote(item.note.id),
      onPressMove: !widget.reorderable || floating
          ? null
          : (details, cardRect) => _onPressMove(item, details, cardRect),
      onPressEnd: !widget.reorderable || floating ? null : _onPressEnd,
    );
  }

  /// The finger moving while a card is held: either the start of a drag or
  /// the continuation of one.
  ///
  /// The slop is what keeps a press that wobbles from becoming a drag: below
  /// it this is still the long press that selected the card, and the list is
  /// waiting to hear which of the two gestures the user meant.
  void _onPressMove(
    NoteListItem item,
    LongPressMoveUpdateDetails details,
    Rect cardRect,
  ) {
    _pointer = details.globalPosition;
    if (_drag == null) {
      if (details.offsetFromOrigin.distance < kTouchSlop) return;
      _startDrag(item, details, cardRect);
      return;
    }
    _floatingAt.value = details.globalPosition - _drag!.grab;
    _autoScroller?.startAutoScrollIfNecessary(
      _floatingAt.value & _floatingSize,
    );
    _aimAtPointer();
  }

  /// Takes the card off the list and puts it under the finger.
  ///
  /// The anchor is read here and never again: `cardRect` is where this card
  /// is *before* anything re-packs, so the packed area's origin is that
  /// less the tile the layout has it in. Everything after this is the
  /// scroll offset, which is a number
  /// (`layout/note_reorder_drag.dart`).
  void _startDrag(
    NoteListItem item,
    LongPressMoveUpdateDetails details,
    Rect cardRect,
  ) {
    final scrollable = Scrollable.maybeOf(context);
    final index = _items.indexOf(item);
    if (scrollable == null || index < 0) return;
    // The press selected this card on the way in, and the gesture has just
    // turned out to be the other one.
    widget.onDragStart();
    _floatingSize = cardRect.size;
    _floatingAt.value = cardRect.topLeft;
    _autoScroller = EdgeDraggingAutoScroller(
      scrollable,
      onScrollViewScrolled: _aimAtPointer,
      velocityScalar: _autoScrollVelocity,
    );
    _showFloatingCard(item);
    setState(() {
      _drag = NoteReorderDrag(
        noteId: item.note.id,
        from: index,
        target: index,
        grab: details.globalPosition - cardRect.topLeft,
        origin: cardRect.topLeft - _layout.rectOf(index).topLeft,
        startScrollOffset: scrollable.position.pixels,
      );
      _recompute();
    });
  }

  /// Works out which slot the pointer is over now, and re-packs when it has
  /// changed.
  ///
  /// Also the auto-scroller's callback: the list moving under a stationary
  /// finger changes the answer exactly as moving the finger does.
  void _aimAtPointer() {
    final drag = _drag;
    final pointer = _pointer;
    final scrollable = Scrollable.maybeOf(context);
    if (drag == null || pointer == null || scrollable == null) return;
    final point = drag.pointerInLayout(pointer, scrollable.position.pixels);
    final aimed = drag.towardsPreviewIndex(_layout.insertionIndexAt(point));
    if (aimed.target == drag.target) return;
    setState(() {
      _drag = aimed;
      _recompute();
    });
  }

  /// The drop: one rank for the note that moved, and nothing at all for a
  /// drag that ended where it began.
  void _onPressEnd() {
    final drag = _drag;
    _autoScroller?.stopAutoScroll();
    _autoScroller = null;
    _floatingCard?.remove();
    _floatingCard = null;
    _pointer = null;
    if (drag == null) return;
    final preview = drag.previewOrder(widget.items);
    if (drag.moves) {
      final between = drag.neighboursIn(preview);
      widget.onMoveNote(
        drag.noteId,
        rankBetween(between.previous, between.next),
      );
    }
    setState(() {
      _settled = drag.moves ? preview : null;
      _drag = null;
      _recompute();
    });
  }

  /// Puts the dragged card on the overlay, following [_floatingAt].
  ///
  /// A `Material` around it because an overlay entry has none above it, and
  /// a card is a Material widget; `IgnorePointer` because the gesture that
  /// moves it belongs to the card still in the list.
  void _showFloatingCard(NoteListItem item) {
    final entry = OverlayEntry(
      builder: (context) => ValueListenableBuilder<Offset>(
        valueListenable: _floatingAt,
        child: Material(
          type: MaterialType.transparency,
          child: IgnorePointer(child: _cardFor(item, floating: true)),
        ),
        builder: (context, at, child) => Positioned(
          left: at.dx,
          top: at.dy,
          width: _floatingSize.width,
          height: _floatingSize.height,
          child: child!,
        ),
      ),
    );
    Overlay.of(context).insert(entry);
    _floatingCard = entry;
  }
}
