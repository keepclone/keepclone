import 'dart:async';

import 'package:flutter/material.dart';

import '../../core/core_bindings.dart' as core;
import '../../sync/widgets/run_covered.dart';
import '../../sync/widgets/sync_status_action.dart';
import 'layout/masonry_grid_delegate.dart';
import 'layout/masonry_layout.dart';
import 'layout/note_card_metrics.dart';
import 'trash_actions.dart';
import 'widgets/note_card.dart';
import 'widgets/trash_card_actions.dart';

/// The trash as the list draws it: the list's own view, cards and
/// masonry under `ViewFilter.trash()`, with each card's way back and way
/// out beneath it.
///
/// **Which notes are here, and for how long, is the core's.** The Trash
/// filter admits a note only while it is inside its seven days, and
/// `TrashWindow` says how long that is; nothing here works out a
/// deadline, and no card carries one (ADR-0013). Keep states the rule
/// once, above the cards, and so does this.
///
/// **One masonry, no `Pinned` header.** Keep's trash has no pinned
/// section and the core answers a pinned count of 0 for it; the count
/// is not read here at all.
class TrashView extends StatelessWidget {
  const TrashView({
    required this.cards,
    required this.actions,
    required this.columnCount,
    required this.controller,
    required this.onTap,
    required this.onDeleteForever,
    this.banner,
    super.key,
  });

  final List<core.Card> cards;
  final TrashActions actions;
  final int columnCount;
  final ScrollController controller;

  /// Opens the note to be read and not changed.
  final void Function(core.Card card) onTap;

  /// Asks, then deletes: the question is the list's to ask.
  final void Function(core.Card card) onDeleteForever;

  /// What a failed read says above the cards still held, first in the
  /// scroll view and over the window line. Null while the last read
  /// answered.
  final Widget? banner;

  @override
  Widget build(BuildContext context) {
    final banner = this.banner;
    return CustomScrollView(
      controller: controller,
      slivers: [
        if (banner != null) SliverToBoxAdapter(child: banner),
        SliverToBoxAdapter(
          child: _WindowLine(
            days: actions.windowDays,
            unread: actions.windowUnread,
          ),
        ),
        if (cards.isEmpty)
          const SliverFillRemaining(
            hasScrollBody: false,
            child: Center(child: Text('Nothing in Trash')),
          )
        else
          _TrashMasonry(
            cards: cards,
            columnCount: columnCount,
            busy: actions.busy,
            onTap: onTap,
            onRestore: (card) => unawaited(actions.restore(card)),
            onDeleteForever: onDeleteForever,
          ),
      ],
    );
  }
}

/// The trash's bar: its title, `Empty trash` in the overflow while
/// there is something to empty and nothing else is out, and the sync
/// indicator. No sort and no column toggle: the trash takes the list's.
class TrashAppBar extends StatelessWidget implements PreferredSizeWidget {
  const TrashAppBar({
    required this.offersEmpty,
    required this.onEmpty,
    required this.runCovered,
    super.key,
  });

  final bool offersEmpty;
  final VoidCallback onEmpty;

  /// Handed to the sync indicator, whose sync screen covers the list.
  final RunCovered runCovered;

  @override
  Size get preferredSize => const Size.fromHeight(kToolbarHeight);

  @override
  Widget build(BuildContext context) {
    return AppBar(
      title: const Text('Trash'),
      actions: [
        if (offersEmpty)
          PopupMenuButton<void>(
            tooltip: 'More options',
            icon: Icon(Icons.adaptive.more, semanticLabel: 'More options'),
            itemBuilder: (_) => [
              PopupMenuItem<void>(
                onTap: onEmpty,
                child: const Text('Empty trash'),
              ),
            ],
          ),
        SyncStatusAction(runCovered: runCovered),
      ],
    );
  }
}

/// The account's rule, stated once and not per note: a statement, not
/// a countdown, and not dismissible — Keep's is permanent, and the
/// device settings carry no dismissal to remember.
class _WindowLine extends StatelessWidget {
  const _WindowLine({required this.days, required this.unread});

  final int? days;
  final bool unread;

  @override
  Widget build(BuildContext context) {
    final days = this.days;
    final String sentence;
    if (days != null) {
      sentence =
          'Notes in Trash are deleted after $days '
          '${days == 1 ? 'day' : 'days'}.';
    } else if (unread) {
      sentence = 'How long the trash keeps notes could not be read.';
    } else {
      return const SizedBox.shrink();
    }
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
      child: Text(
        sentence,
        textAlign: TextAlign.center,
        style: Theme.of(context).textTheme.bodyMedium,
      ),
    );
  }
}

/// The trash's one masonry, packed from each card's predicted height
/// plus the action row's constant.
///
/// The row is added to the height the packer is given and built in a
/// box of that same constant beneath the card, so the cell is exact by
/// construction and the card's own metric is the list's, unchanged.
class _TrashMasonry extends StatefulWidget {
  const _TrashMasonry({
    required this.cards,
    required this.columnCount,
    required this.busy,
    required this.onTap,
    required this.onRestore,
    required this.onDeleteForever,
  });

  final List<core.Card> cards;
  final int columnCount;

  /// Another action is out, so every card's two buttons are off.
  final bool busy;
  final void Function(core.Card card) onTap;
  final void Function(core.Card card) onRestore;
  final void Function(core.Card card) onDeleteForever;

  @override
  State<_TrashMasonry> createState() => _TrashMasonryState();
}

class _TrashMasonryState extends State<_TrashMasonry> {
  final _kept = NoteCardMetricsCache();

  /// The card's own margin is the whole of the gap, as on the list.
  static const _spacing = 0.0;

  /// A long press here does nothing, but it has to be claimed: with no
  /// long-press recognizer on the card, the tap's wins on release
  /// however long the press, and opens the note. The trash has no
  /// selection to put the card in until B083.
  static void _claimedForNothing(LongPressStartDetails details) {}

  @override
  Widget build(BuildContext context) {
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
          heights: [
            for (final card in widget.cards)
              metrics.heightOf(card) + TrashCardActions.height,
          ],
          columnCount: widget.columnCount,
          width: width,
          crossAxisSpacing: _spacing,
          mainAxisSpacing: _spacing,
        );
        return SliverGrid(
          gridDelegate: MasonryGridDelegate(layout),
          delegate: SliverChildBuilderDelegate((context, index) {
            final card = widget.cards[index];
            return Column(
              key: ValueKey('trash-cell-${card.id}'),
              children: [
                NoteCard(
                  card: card,
                  preview: metrics.planFor(card),
                  attachments: metrics.attachmentsFor(card),
                  onTap: () => widget.onTap(card),
                  onLongPressStart: _claimedForNothing,
                ),
                TrashCardActions(
                  title: card.title,
                  onRestore: widget.busy ? null : () => widget.onRestore(card),
                  onDeleteForever: widget.busy
                      ? null
                      : () => widget.onDeleteForever(card),
                ),
              ],
            );
          }, childCount: widget.cards.length),
        );
      },
    );
  }
}
