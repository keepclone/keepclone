import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../core/theme/note_palette.dart';
import '../../domain/note_copy_mark.dart';
import '../../domain/note_list_item.dart';
import '../../domain/note_service.dart';
import 'conflict_review_cubit.dart';
import 'conflict_review_state.dart';
import 'note_copy_text.dart';

/// Past this, the two versions sit side by side; below it they stack.
///
/// Material's compact/medium boundary. Two columns narrower than this leave
/// each version about twenty characters wide, which is not a comparison —
/// and this app ships to a phone, a browser and a desktop window from one
/// tree, so the answer cannot be a device class.
const double _sideBySideFrom = 600;

/// Between the two versions, and around the column they make.
const _gap = 16.0;
const _padding = EdgeInsets.all(16);

/// The two sides of one conflict, and the three ways out of it.
///
/// **Reading and choosing, never merging.** There is no diff, no three-way
/// merge and no apply-this-change: a diff would have to run over the editor's
/// document structure, and a merge nobody can use confidently is worse than
/// three clear buttons
/// (`doc/design-notes/2026-08-20-one-conflict-algorithm.md`).
///
/// **It works on any device**, because both sides are ordinary synced notes —
/// the device that made the copy is often not the one the user is holding
/// when they get round to it.
///
/// Addressed by the copy, never by the note it forked off: one note can have
/// more than one copy against it, and each of those is its own conflict.
class ConflictReviewScreen extends StatelessWidget {
  const ConflictReviewScreen({super.key, required this.copyId});

  final String copyId;

  @override
  Widget build(BuildContext context) {
    return BlocProvider<ConflictReviewCubit>(
      create: (context) => ConflictReviewCubit(
        noteService: context.read<NoteService>(),
        copyId: copyId,
      ),
      child: const _ConflictReviewBody(),
    );
  }
}

class _ConflictReviewBody extends StatelessWidget {
  const _ConflictReviewBody();

  @override
  Widget build(BuildContext context) {
    return BlocConsumer<ConflictReviewCubit, ConflictReviewState>(
      // Every outcome ends the same way -- the mark stops arriving -- so
      // there is one place the screen takes itself off, and it covers a
      // resolution made on another device as well as one made here.
      listenWhen: (previous, current) => current.isFinished,
      listener: (context, state) => _leave(context),
      builder: (context, state) => Scaffold(
        appBar: AppBar(title: Text(_titleFor(state))),
        body: switch (state.status) {
          ConflictReviewStatus.loading => const Center(
            child: CircularProgressIndicator(),
          ),
          // Nothing, rather than the spinner beside it: this screen is on
          // its way out, and a widget that animates forever is one no
          // caller can wait for.
          ConflictReviewStatus.gone => const SizedBox.shrink(),
          ConflictReviewStatus.dangling => _Dangling(state: state),
          ConflictReviewStatus.comparing => _Comparison(state: state),
        },
      ),
    );
  }

  /// Closes the screen if there is anything to close it onto.
  ///
  /// There always is in the app — every way in pushes a route — and a
  /// mounted-as-root instance simply empties instead, which is what the body
  /// above renders for a review with nothing left in it.
  void _leave(BuildContext context) {
    final navigator = Navigator.of(context);
    if (navigator.canPop()) navigator.pop();
  }

  String _titleFor(ConflictReviewState state) {
    final mark = state.mark;
    return mark == null ? '' : copyReviewTitleFor(mark);
  }
}

/// The copy alone, and what happened to the note it came from.
class _Dangling extends StatelessWidget {
  const _Dangling({required this.state});

  final ConflictReviewState state;

  @override
  Widget build(BuildContext context) {
    final mark = state.mark;
    final mine = state.mine;
    if (mark == null || mine == null) return const SizedBox.shrink();
    return ListView(
      padding: _padding,
      children: [
        Text(
          danglingExplanationFor(mark),
          style: Theme.of(context).textTheme.bodyMedium,
        ),
        const SizedBox(height: _gap),
        _VersionCard(item: mine, heading: keptEditHeading, subheading: null),
        const SizedBox(height: _gap),
        Align(
          alignment: AlignmentDirectional.centerEnd,
          child: FilledButton(
            onPressed: () => context.read<ConflictReviewCubit>().acknowledge(),
            child: const Text(acknowledgeDanglingLabel),
          ),
        ),
      ],
    );
  }
}

/// Both versions, labelled which is whose, and the three outcomes.
class _Comparison extends StatelessWidget {
  const _Comparison({required this.state});

  final ConflictReviewState state;

  @override
  Widget build(BuildContext context) {
    final mine = state.mine;
    final theirs = state.theirs;
    if (mine == null || theirs == null) return const SizedBox.shrink();
    return ListView(
      padding: _padding,
      children: [
        Text(comparisonLead, style: Theme.of(context).textTheme.bodyMedium),
        const SizedBox(height: _gap),
        LayoutBuilder(
          builder: (context, constraints) =>
              constraints.maxWidth >= _sideBySideFrom
              ? _SideBySide(mine: mine, theirs: theirs)
              : _Stacked(mine: mine, theirs: theirs),
        ),
        const SizedBox(height: _gap),
        const _Outcomes(),
      ],
    );
  }
}

class _SideBySide extends StatelessWidget {
  const _SideBySide({required this.mine, required this.theirs});

  final NoteListItem mine;
  final NoteListItem theirs;

  @override
  Widget build(BuildContext context) {
    return Row(
      // Two versions of one note are rarely the same length, and a stretched
      // row would draw the shorter one as a tall box of empty surface.
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          child: _VersionCard(
            item: mine,
            heading: mineHeading,
            subheading: mineSubheading,
          ),
        ),
        const SizedBox(width: _gap),
        Expanded(
          child: _VersionCard(
            item: theirs,
            heading: theirsHeading,
            subheading: theirsSubheading,
          ),
        ),
      ],
    );
  }
}

class _Stacked extends StatelessWidget {
  const _Stacked({required this.mine, required this.theirs});

  final NoteListItem mine;
  final NoteListItem theirs;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        _VersionCard(
          item: mine,
          heading: mineHeading,
          subheading: mineSubheading,
        ),
        const SizedBox(height: _gap),
        _VersionCard(
          item: theirs,
          heading: theirsHeading,
          subheading: theirsSubheading,
        ),
      ],
    );
  }
}

/// One version: whose it is, its title, and its text.
///
/// It wears the note's own colour, the way every other surface showing a note
/// does (`doc/adr/0033-note-colour-is-a-hex-rendered-per-brightness.md`), so
/// two versions that differ only in colour are still telling the user apart.
///
/// The text is the stored preview rather than the document: this is a
/// comparison of what the two say, not a rendering of either, and the
/// boundary this task drew is that there is no rich-text comparison.
class _VersionCard extends StatelessWidget {
  const _VersionCard({
    required this.item,
    required this.heading,
    required this.subheading,
  });

  final NoteListItem item;
  final String heading;
  final String? subheading;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final subtitle = subheading;
    return Card(
      margin: EdgeInsets.zero,
      color: NotePalette.surfaceOf(
        item.note.colour,
        theme.colorScheme.brightness,
      ),
      surfaceTintColor: Colors.transparent,
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              heading,
              style: theme.textTheme.labelLarge?.copyWith(
                color: theme.colorScheme.primary,
              ),
            ),
            if (subtitle != null)
              Text(
                subtitle,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            const SizedBox(height: 8),
            Text(
              item.note.title.isEmpty ? 'Untitled note' : item.note.title,
              style: theme.textTheme.titleMedium,
            ),
            const SizedBox(height: 4),
            Text(item.preview.plainText, style: theme.textTheme.bodyMedium),
          ],
        ),
      ),
    );
  }
}

/// The three outcomes, each saying what it will do before it is pressed.
///
/// Keep-one goes through the ordinary trash, so it is undoable for the
/// retention window (`doc/adr/0013-deletion-via-tombstone-and-purge.md`) and
/// there is nothing here to confirm first.
class _Outcomes extends StatelessWidget {
  const _Outcomes();

  @override
  Widget build(BuildContext context) {
    final cubit = context.read<ConflictReviewCubit>();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        _Outcome(
          label: keepBothLabel,
          explanation: keepBothExplanation,
          filled: true,
          onPressed: () => _resolve(
            context,
            cubit.keepBoth,
            keptBothSentence,
            undoable: false,
          ),
        ),
        const SizedBox(height: 8),
        _Outcome(
          label: keepMineLabel,
          explanation: keepMineExplanation,
          filled: false,
          onPressed: () => _resolve(context, cubit.keepMine, keptOneSentence),
        ),
        const SizedBox(height: 8),
        _Outcome(
          label: keepTheirsLabel,
          explanation: keepTheirsExplanation,
          filled: false,
          onPressed: () => _resolve(context, cubit.keepTheirs, keptOneSentence),
        ),
      ],
    );
  }

  /// Runs one outcome and says what happened, from the messenger this screen
  /// is about to leave.
  ///
  /// The messenger and the service are both read before the write, because
  /// the write is what takes this screen off: the notice belongs to the
  /// screen the user lands back on, and reading either after the pop would be
  /// reading a dead context.
  ///
  /// **The undo is the restore, not a second mechanism.** Keep-one trashes
  /// the copy, so taking it back out is what undoes the decision — and the
  /// marking comes back with the note, because the mark is derived from the
  /// copy being live rather than stored beside it. Keep-both has nothing to
  /// restore: both notes stayed, and the marking is one tap away again from
  /// either of them.
  void _resolve(
    BuildContext context,
    Future<void> Function() outcome,
    String sentence, {
    bool undoable = true,
  }) {
    final messenger = ScaffoldMessenger.of(context);
    final notes = context.read<NoteService>();
    final copyId = context.read<ConflictReviewCubit>().copyId;
    unawaited(
      outcome().then((_) {
        messenger.showSnackBar(
          SnackBar(
            content: Text(sentence),
            persist: false,
            action: undoable
                ? SnackBarAction(
                    label: 'Undo',
                    onPressed: () => unawaited(notes.restore(copyId)),
                  )
                : null,
          ),
        );
      }),
    );
  }
}

class _Outcome extends StatelessWidget {
  const _Outcome({
    required this.label,
    required this.explanation,
    required this.filled,
    required this.onPressed,
  });

  final String label;
  final String explanation;
  final bool filled;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        filled
            ? FilledButton(onPressed: onPressed, child: Text(label))
            : OutlinedButton(onPressed: onPressed, child: Text(label)),
        Padding(
          padding: const EdgeInsets.only(top: 2),
          child: Text(
            explanation,
            textAlign: TextAlign.center,
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ),
      ],
    );
  }
}

/// Opens the review of one copy, from wherever the user found it.
///
/// One function rather than a `MaterialPageRoute` at each call site: the card
/// marker, the editor's strip and the copy notice all lead here, and a screen
/// pushed three ways is a screen constructed three ways
/// (`frontend/CLAUDE.md`, "Routing" — there is no router).
Future<void> openConflictReview(BuildContext context, NoteCopyMark mark) {
  return Navigator.of(context).push(
    MaterialPageRoute<void>(
      builder: (_) => ConflictReviewScreen(copyId: mark.copyId),
    ),
  );
}
