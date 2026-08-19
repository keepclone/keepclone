import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../auth/presentation/account_screen.dart';
import '../../../auth/presentation/recovery_kit_banner.dart';
import '../../../sync/domain/sync_status.dart';
import '../../../sync/presentation/record_attention_text.dart';
import '../../../sync/presentation/sync_status_icon.dart';
import '../../../sync/presentation/systemic_hold_banner.dart';
import '../../../sync/presentation/update_required_banner.dart';
import '../../../sync/sync_module.dart';
import '../../domain/label_index.dart';
import '../../domain/note_copy_notice.dart';
import '../../domain/note_list_item.dart';
import '../note_editor/note_editor_screen.dart';
import '../search/search_screen.dart';
import 'layout/masonry_grid_delegate.dart';
import 'layout/masonry_layout.dart';
import 'layout/note_card_metrics.dart';
import 'notes_list_cubit.dart';
import 'notes_list_state.dart';
import 'widgets/app_drawer.dart';
import 'widgets/note_card.dart';
import 'widgets/notes_search_bar.dart';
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

  void _announceCopies(NoteCopyNotice notice) {
    if (!mounted) return;
    final copyId = notice.openableCopyId;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(_sentenceFor(notice)),
        action: copyId == null
            ? null
            : SnackBarAction(
                label: 'Open copy',
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => NoteEditorScreen(noteId: copyId),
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

  @override
  Widget build(BuildContext context) {
    return BlocBuilder<NotesListCubit, NotesListState>(
      builder: (context, state) {
        final cubit = context.read<NotesListCubit>();

        return Scaffold(
          appBar: AppBar(
            titleSpacing: 0,
            title: NotesSearchBar(
              columnCount: state.columnCount,
              onTap: () => Navigator.of(context).push(
                MaterialPageRoute<void>(builder: (_) => const SearchScreen()),
              ),
              onToggleColumns: () =>
                  cubit.setColumnCount(state.columnCount == 1 ? 2 : 1),
              onSelectOrder: () async {
                final order = await showSortOrderSheet(
                  context,
                  selected: state.sortOrder,
                );
                if (order != null) cubit.setSortOrder(order);
              },
            ),
            actions: [
              // Beside the account button, and opening the sync screen
              // rather than the account: what it reports is sync's, and the
              // answer to "why, and what does that cost me" is there
              // (`doc/adr/0032-what-the-app-says-about-sync.md` §6).
              const SyncStatusIcon(),
              IconButton(
                tooltip: 'Account',
                icon: const Icon(Icons.account_circle_outlined),
                onPressed: () => _openAccount(context, cubit),
              ),
              const SizedBox(width: 4),
            ],
          ),
          drawer: AppDrawer(
            view: state.view,
            labelFilterId: state.labelFilterId,
            labelIndex: state.labelIndex,
            onShowNotes: cubit.showActiveNotes,
            onShowArchive: cubit.showArchivedNotes,
            onShowLabel: cubit.showLabel,
          ),
          body: Column(
            children: [
              // First, because it is the one that explains why nothing is
              // reaching the server; the kit reminder can wait behind it.
              const UpdateRequiredBanner(),
              // Between the two on purpose: it explains less than "this app
              // is too old to sync at all" and more than a reminder to save
              // the recovery kit. It shows nothing while that first banner
              // is up.
              const SystemicHoldBanner(),
              const RecoveryKitBanner(),
              Expanded(
                child: _NotesBody(state: state, cubit: cubit),
              ),
            ],
          ),
          floatingActionButton: FloatingActionButton(
            onPressed: () async {
              final note = await cubit.createNote();
              if (!context.mounted) return;
              await Navigator.of(context).push(
                MaterialPageRoute<void>(
                  // The one place that knows the note is new, and therefore
                  // the only one that can say it may be discarded again.
                  builder: (_) =>
                      NoteEditorScreen(noteId: note.id, justCreated: true),
                ),
              );
              await cubit.refreshStatus();
            },
            child: const Icon(Icons.add),
          ),
        );
      },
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

  Future<void> _openNote(BuildContext context, String noteId) async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => NoteEditorScreen(noteId: noteId)),
    );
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
                  width: constraints.maxWidth,
                  onOpenNote: (noteId) => _openNote(context, noteId),
                ),
              ],
            ],
          ),
        );
      },
    );
  }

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
    required this.width,
    required this.onOpenNote,
  });

  final List<NoteListItem> items;

  /// What is left around this section's cards. It comes from the caller
  /// because a sectioned grid gives its top edge to the header above it, and
  /// the geometry is packed across whatever width it leaves.
  final EdgeInsets padding;

  final LabelIndex labelIndex;
  final int columnCount;
  final Map<String, String> attentionMessages;

  /// What the body was given across, padding included.
  final double width;

  final void Function(String noteId) onOpenNote;

  @override
  State<_NotesMasonry> createState() => _NotesMasonryState();
}

class _NotesMasonryState extends State<_NotesMasonry> {
  NoteCardMetrics? _metrics;
  late MasonryLayout _layout;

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
    _recompute();
  }

  /// Whether nothing that can change a card's height has changed.
  bool _readsTheSameAs(_NotesMasonry old) =>
      old.columnCount == widget.columnCount &&
      old.width == widget.width &&
      old.padding == widget.padding &&
      identical(old.labelIndex, widget.labelIndex) &&
      listEquals(old.items, widget.items) &&
      mapEquals(old.attentionMessages, widget.attentionMessages);

  void _recompute() {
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
  NoteCardMetrics _metricsFor(double columnWidth) {
    final fresh = NoteCardMetrics.of(context, columnWidth: columnWidth);
    final kept = _metrics;
    if (kept == null) return fresh;
    return fresh.measuresLike(kept) ? kept : fresh;
  }

  List<double> _heights(NoteCardMetrics metrics) => [
    for (final item in widget.items) _heightOf(item, metrics),
  ];

  double _heightOf(NoteListItem item, NoteCardMetrics metrics) {
    final note = item.note;
    final labels = widget.labelIndex.activeOf(note.labelIds);
    final marked = widget.attentionMessages.containsKey(note.id);
    return metrics.heightOf(item, labels: labels, marked: marked);
  }

  @override
  Widget build(BuildContext context) {
    return SliverPadding(
      padding: widget.padding,
      sliver: SliverGrid.builder(
        gridDelegate: MasonryGridDelegate(_layout),
        itemCount: widget.items.length,
        itemBuilder: _buildCard,
      ),
    );
  }

  /// [index] is this instance's own, never the whole list's: two sections
  /// mean two index spaces, and reading `state.notes` here would repeat the
  /// pinned notes under `Others`.
  Widget _buildCard(BuildContext context, int index) {
    final item = widget.items[index];
    return NoteCard(
      item: item,
      labelIndex: widget.labelIndex,
      attentionMessage: widget.attentionMessages[item.note.id],
      onTap: () => widget.onOpenNote(item.note.id),
    );
  }
}
