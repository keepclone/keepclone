import 'dart:async';

import 'package:flutter/material.dart';

import '../../core/core_bindings.dart' as core;
import '../../core/core_client.dart';
import '../../core/core_notes.dart';
import '../../core/core_sync.dart';
import '../editor/note_editor_screen.dart';
import 'layout/masonry_grid_delegate.dart';
import 'layout/masonry_layout.dart';
import 'layout/note_card_metrics.dart';
import 'open_notes_view.dart';
import 'widgets/note_card.dart';
import 'widgets/notes_drawer.dart';

/// The screen the app opens on: this account's notes, as Keep lays them
/// out.
///
/// It owns one [OpenNotesView], one [ScrollController] and the column
/// count. Which notes it holds, in what order and where the pinned
/// section ends are none of its business — those are the core's, and
/// this draws what a window of them answered
/// (`mobile/doc/architecture/notes-list.md`).
class NotesListScreen extends StatefulWidget {
  const NotesListScreen({
    required this.core,
    required this.onAccount,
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

  @override
  State<NotesListScreen> createState() => _NotesListScreenState();
}

class _NotesListScreenState extends State<NotesListScreen> {
  late final OpenNotesView _view = OpenNotesView(core: widget.core);

  /// Created once and kept, which is how the scroll offset survives a
  /// redraw: the position is a number on this controller and the cards
  /// under it are replaced around it.
  final _scroll = ScrollController();

  /// The shell's, not the core's, and not persisted (`F109`): the column
  /// count changes nothing the core knows about.
  var _columnCount = 2;

  /// The sort the view was opened under, kept so a retry re-opens the
  /// same view rather than a differently ordered one.
  core.ViewSort _sort = const core.ViewSort.manual();

  /// The settings could not be read, so no view was ever asked for.
  var _couldNotStart = false;

  @override
  void initState() {
    super.initState();
    _view.addListener(_redraw);
    unawaited(_start());
  }

  @override
  void dispose() {
    _view
      ..removeListener(_redraw)
      ..dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _redraw() {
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
    await _view.open(_sort);
  }

  /// Pushes [screen] with the list paused underneath it.
  ///
  /// Every keystroke in the editor reprojects this view, and nobody can
  /// see the list while a full-screen route is over it. The pause and
  /// the resume are one call so that a push cannot have one without the
  /// other.
  Future<void> _pushAndDrainOnReturn(Widget screen) async {
    _view.pause();
    await Navigator.of(
      context,
    ).push(MaterialPageRoute<void>(builder: (_) => screen));
    await _view.resume();
  }

  Future<void> _writeANewNote() async {
    final String noteId;
    try {
      noteId = await widget.core.createNote();
    } on CoreRefused catch (refused) {
      _sayWhyNot(refused.failure);
      return;
    } on Object {
      _say('The app could not reach its own core. Try again.');
      return;
    }
    if (!mounted) return;
    await _pushAndDrainOnReturn(
      NoteEditorScreen(core: widget.core, noteId: noteId, justCreated: true),
    );
  }

  /// A card's tap. The editor answers a note that is no longer there
  /// itself, so nothing is checked here first: the card was drawn from a
  /// window that was true a moment ago.
  Future<void> _open(core.Card card) => _pushAndDrainOnReturn(
    NoteEditorScreen(core: widget.core, noteId: card.id),
  );

  /// One sentence per refusal, written here. Nothing the core answered
  /// is rendered.
  void _sayWhyNot(core.Failure failure) => _say(switch (failure) {
    core.Failure_AccountFull() =>
      'This account is full. Empty the trash, or remove some pictures.',
    core.Failure_SignedOut() =>
      'This device is no longer signed in to the account.',
    _ => 'That note could not be made. Try again.',
  });

  void _say(String sentence) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..removeCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(sentence)));
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Notes'),
        actions: [
          IconButton(
            onPressed: () =>
                setState(() => _columnCount = _columnCount == 1 ? 2 : 1),
            tooltip: _columnCount == 1 ? 'Grid view' : 'List view',
            icon: Icon(
              _columnCount == 1 ? Icons.grid_view : Icons.view_agenda_outlined,
              semanticLabel: _columnCount == 1 ? 'Grid view' : 'List view',
            ),
          ),
          // The slot `F115` fills: one AppBar action for the sync
          // indicator. Nothing of the indicator is built here.
          const SizedBox.shrink(),
        ],
      ),
      drawer: NotesDrawer(onAccount: _theAccount),
      floatingActionButton: FloatingActionButton(
        onPressed: _writeANewNote,
        tooltip: 'New note',
        child: const Icon(Icons.add, semanticLabel: 'New note'),
      ),
      body: _body(),
    );
  }

  /// The account, under the same pause as the editor: a route on top is
  /// a route on top, whichever slice owns it.
  Future<void> _theAccount() async {
    _view.pause();
    await widget.onAccount();
    await _view.resume();
  }

  Widget _body() {
    if (_couldNotStart) {
      return _Trouble(
        sentence: "This device's settings could not be read.",
        onRetry: _start,
      );
    }
    final trouble = _view.trouble;
    if (trouble != null) {
      return _Trouble(sentence: _sentenceFor(trouble), onRetry: _retry);
    }
    if (!_view.isOpen) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_view.cards.isEmpty) {
      return const Center(child: Text('No notes yet'));
    }
    return _NotesScrollView(
      view: _view,
      controller: _scroll,
      columnCount: _columnCount,
      onOpen: _open,
    );
  }

  Future<void> _retry() => _view.retry(_sort);

  String _sentenceFor(NotesViewTrouble trouble) => switch (trouble) {
    NotesViewTrouble.coreIsGone =>
      'The app could not reach its own core. Try again.',
    NotesViewTrouble.refused => switch (_view.refusal) {
      core.Failure_SignedOut() =>
        'This device is no longer signed in to the account.',
      _ => 'Your notes could not be read. Try again.',
    },
  };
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
    required this.controller,
    required this.columnCount,
    required this.onOpen,
  });

  final OpenNotesView view;
  final ScrollController controller;
  final int columnCount;
  final void Function(core.Card card) onOpen;

  @override
  Widget build(BuildContext context) {
    final pinned = view.cards.take(view.pinnedCount).toList(growable: false);
    final others = view.cards.skip(view.pinnedCount).toList(growable: false);
    return CustomScrollView(
      controller: controller,
      slivers: [
        // The slot `F115` fills: the copy notice's banner sits above the
        // first sliver. Nothing of the banner is built here.
        const SliverToBoxAdapter(child: SizedBox.shrink()),
        if (pinned.isNotEmpty) ...[
          const _SectionHeader('Pinned'),
          _MasonrySection(
            key: const ValueKey('pinned'),
            cards: pinned,
            columnCount: columnCount,
            onOpen: onOpen,
          ),
          const _SectionHeader('Others'),
        ],
        _MasonrySection(
          key: const ValueKey('others'),
          cards: others,
          columnCount: columnCount,
          onOpen: onOpen,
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
    required this.columnCount,
    required this.onOpen,
    super.key,
  });

  final List<core.Card> cards;
  final int columnCount;
  final void Function(core.Card card) onOpen;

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
              onTap: () => widget.onOpen(card),
            );
          }, childCount: widget.cards.length),
        );
      },
    );
  }
}
