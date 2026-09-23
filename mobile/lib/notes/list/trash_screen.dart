import 'dart:async';

import 'package:flutter/material.dart';

import '../../core/core_bindings.dart' as core;
import '../../core/core_bindings.dart' show ViewSort;
import '../../core/core_client.dart';
import '../../core/core_notes.dart';
import '../editor/note_editor_screen.dart';
import 'act_on_selection.dart';
import 'layout/masonry_grid_delegate.dart';
import 'layout/masonry_layout.dart';
import 'layout/note_card_metrics.dart';
import 'open_notes_view.dart';
import 'widgets/confirm_delete_forever.dart';
import 'widgets/note_card.dart';
import 'widgets/trash_card_actions.dart';

/// The trash: the notes list's own view, cards and masonry under
/// `ViewFilter.trash()`, with each card's way back and way out beneath
/// it.
///
/// **Which notes are here, and for how long, is the core's.** The Trash
/// filter admits a note only while it is inside the account's window,
/// and `TrashWindow` says how long that is; nothing here works out a
/// deadline, and no card carries one (ADR-0013). Keep states the rule
/// once, above the cards, and so does this.
///
/// **One masonry, no `Pinned` header.** Keep's trash has no pinned
/// section and the core answers a pinned count of 0 for it; the count
/// is not read here at all.
class TrashScreen extends StatefulWidget {
  const TrashScreen({
    required this.core,
    required this.sort,
    required this.columnCount,
    super.key,
  });

  final CoreClient core;

  /// The sort the list behind this screen is showing, which is the
  /// device's own. The trash is opened under the same one.
  final ViewSort sort;

  /// The list's column count, carried across so the trash is laid out
  /// the way the person last chose.
  final int columnCount;

  @override
  State<TrashScreen> createState() => _TrashScreenState();
}

class _TrashScreenState extends State<TrashScreen> {
  late final OpenNotesView _view = OpenNotesView(core: widget.core);

  /// The account's window as `TrashWindow` answered it; null until it
  /// has, and while it could not be read.
  int? _windowDays;

  var _windowUnread = false;

  /// A restore, a delete forever or an `Empty trash` is out, from its
  /// first tap to its last reply. While it is, no other is offered: a
  /// second tap on a button whose command is in flight would send a
  /// second command for the same note.
  var _busy = false;

  @override
  void initState() {
    super.initState();
    _view.addListener(_redraw);
    unawaited(_view.open(widget.sort, const core.ViewFilter.trash()));
    unawaited(_readWindow());
  }

  @override
  void dispose() {
    _view
      ..removeListener(_redraw)
      ..dispose();
    super.dispose();
  }

  /// No `mounted` check: the listener is removed in [dispose] before
  /// the view is, so nothing the view does afterwards reaches here.
  void _redraw() => setState(() {});

  Future<void> _readWindow() async {
    final int days;
    try {
      days = await widget.core.trashWindow();
    } on Object {
      if (mounted) setState(() => _windowUnread = true);
      return;
    }
    if (mounted) setState(() => _windowDays = days);
  }

  /// Opens a trashed note to be read and not changed.
  ///
  /// The trash is paused for as long as the editor is over it, as the
  /// list is: a full-screen route on top is a full-screen route on top.
  /// The editor is told the note refuses edits because nothing it reads
  /// says the note is trashed.
  Future<void> _read(core.Card card) async {
    final returned = await _view.pausedDuring(
      () => Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => NoteEditorScreen(
            core: widget.core,
            noteId: card.id,
            readOnly: true,
          ),
        ),
      ),
    );
    if (!returned) _say('That note could not be opened. Try again.');
  }

  /// Runs [action] unless another is out, and offers nothing else until
  /// it is done — the account screen's guard, one send per tap.
  Future<void> _once(Future<void> Function() action) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await action();
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _restore(core.Card card) =>
      _once(() => _actOn(() => widget.core.restore(card.id), done: 'restored'));

  /// Asks, then deletes the note — if the trash still holds it.
  ///
  /// The core refuses `DeleteForever` of a note that is not in the
  /// trash, so a note restored while the question was up survives the
  /// confirm either way. Reading the view after the answer is what spares
  /// a card that has already left a round trip and a refusal.
  Future<void> _deleteForever(core.Card card) => _once(() async {
    final confirmed = await confirmDeleteForever(context);
    if (!confirmed || !mounted) return;
    if (!_view.cards.any((held) => held.id == card.id)) {
      _say(_noLongerHere);
      return;
    }
    await _actOn(() => widget.core.deleteForever(card.id), done: 'deleted');
  });

  /// Sends one note's command and answers a refusal with a sentence.
  ///
  /// Nothing is patched on success: the card leaves because the view the
  /// core reprojected no longer holds it.
  Future<void> _actOn(
    Future<void> Function() act, {
    required String done,
  }) async {
    try {
      await act();
    } on CoreRefused catch (refused) {
      _say(switch (refused.failure) {
        core.Failure_NoSuchNote() => _noLongerHere,
        core.Failure_NoteNotInTrash() => _restoredElsewhere,
        core.Failure_SignedOut() => _signedOut,
        _ => 'That note could not be $done. Try again.',
      });
    } on Object {
      _say(_coreIsGone);
    }
  }

  /// Asks, naming how many notes go, then sends one `DeleteForever` per
  /// note the view holds once the question is answered, with the view
  /// paused for the run.
  ///
  /// The core has no command over the whole trash, so emptying it is
  /// one command per note, composed exactly as the list's batches are
  /// (`act_on_selection.dart`).
  ///
  /// **The ids are read after the answer, not before the question.** The
  /// view is live while the question is up, so the ids are the trash the
  /// person confirmed. A note restored after that read is the core's to
  /// refuse, with `NoteNotInTrash`: it stays, the rest go, and nothing is
  /// said about it — the person asked to empty the trash, and the trash
  /// is empty.
  Future<void> _emptyTrash() => _once(() async {
    final count = _view.cards.length;
    final confirmed = await confirmEmptyTrash(context, count: count);
    if (!confirmed || !mounted) return;
    final noteIds = [for (final card in _view.cards) card.id];
    final BatchOutcome outcome;
    _view.pause();
    try {
      outcome = await actOnEach(noteIds, widget.core.deleteForever);
    } on Object {
      _say(_coreIsGone);
      return;
    } finally {
      await _view.resume();
    }
    final refused = _worthSaying(outcome);
    if (refused.isNotEmpty) _say(_sentenceForRefused(refused));
  });

  /// The refusals a sentence is owed: every one but a note restored
  /// since the ids were read, which stayed as the person last left it.
  static Map<String, core.Failure> _worthSaying(BatchOutcome outcome) => {
    for (final MapEntry(:key, :value) in outcome.refused.entries)
      if (value is! core.Failure_NoteNotInTrash) key: value,
  };

  String _sentenceForRefused(Map<String, core.Failure> refused) {
    final failures = refused.values;
    if (failures.any((failure) => failure is core.Failure_SignedOut)) {
      return _signedOut;
    }
    final count = refused.length;
    final notes = count == 1 ? '1 note' : '$count notes';
    if (failures.every((failure) => failure is core.Failure_NoSuchNote)) {
      return '$notes ${count == 1 ? 'was' : 'were'} no longer in the trash.';
    }
    return '$notes could not be deleted. Try again.';
  }

  /// One sentence per refusal, written here. Nothing the core answered
  /// is rendered.
  void _say(String sentence) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..removeCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(sentence)));
  }

  @override
  Widget build(BuildContext context) {
    final offersEmpty = _view.cards.isNotEmpty && !_busy;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Trash'),
        actions: [
          if (offersEmpty)
            PopupMenuButton<void>(
              tooltip: 'More options',
              icon: Icon(Icons.adaptive.more, semanticLabel: 'More options'),
              itemBuilder: (_) => [
                PopupMenuItem<void>(
                  onTap: () => unawaited(_emptyTrash()),
                  child: const Text('Empty trash'),
                ),
              ],
            ),
        ],
      ),
      body: _body(),
    );
  }

  Widget _body() {
    final trouble = _view.trouble;
    if (trouble != null) {
      return _Trouble(sentence: _sentenceFor(trouble), onRetry: _view.retry);
    }
    if (!_view.isOpen) {
      return const Center(child: CircularProgressIndicator());
    }
    return CustomScrollView(
      slivers: [
        SliverToBoxAdapter(
          child: _WindowLine(days: _windowDays, unread: _windowUnread),
        ),
        if (_view.cards.isEmpty)
          const SliverFillRemaining(
            hasScrollBody: false,
            child: Center(child: Text('Nothing in Trash')),
          )
        else
          _TrashMasonry(
            cards: _view.cards,
            columnCount: widget.columnCount,
            busy: _busy,
            onTap: (card) => unawaited(_read(card)),
            onRestore: (card) => unawaited(_restore(card)),
            onDeleteForever: (card) => unawaited(_deleteForever(card)),
          ),
      ],
    );
  }

  String _sentenceFor(NotesViewTrouble trouble) => switch (trouble) {
    NotesViewTrouble.coreIsGone => _coreIsGone,
    NotesViewTrouble.refused => switch (_view.refusal) {
      core.Failure_SignedOut() => _signedOut,
      _ => 'The trash could not be read. Try again.',
    },
  };
}

const _coreIsGone = 'The app could not reach its own core. Try again.';

const _signedOut = 'This device is no longer signed in to the account.';

/// What a note that left the view before its command, or that another
/// device deleted, answers. The next redraw is the core's, and it no
/// longer holds the card.
const _noLongerHere = 'That note is no longer in the trash.';

/// What one card's Delete forever says when the core refused it as no
/// longer trashed: a restore that reached this device after the view was
/// read. The note is kept, and the card leaves on the next redraw.
const _restoredElsewhere = 'Restored on another device — not deleted.';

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
