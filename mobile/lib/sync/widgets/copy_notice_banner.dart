import 'dart:async';

import 'package:flutter/material.dart';

import '../../core/core_bindings.dart';
import '../copy_review_screen.dart';
import '../copy_words.dart';
import '../sync_presence.dart';
import 'run_covered.dart';

/// What explains the duplicate at the top of the notes list.
///
/// A device that was away for longer than the account keeps its history
/// cannot have its edit merged, and one whose note was deleted for good
/// elsewhere has nothing to merge it into; either way the core keeps it
/// as an ordinary note ranked above every other (ADR-0027, ADR-0013).
/// After that the list simply shows a note with nothing saying why —
/// this is what says it, where it appears, in the words of its cause.
///
/// **The user is told, never asked.** *Not now* hides the banner for
/// this run and acknowledges nothing, so the next `Command.Start`
/// raises it again: a dismissal that wrote to the core would destroy the
/// only record that the copy is a copy.
class CopyNoticeBanner extends StatelessWidget {
  const CopyNoticeBanner({
    required this.presence,
    required this.runCovered,
    super.key,
  });

  final SyncPresence presence;

  /// How the host runs the copy review over itself.
  final RunCovered runCovered;

  @override
  Widget build(BuildContext context) {
    final notices = presence.notices;
    if (notices.isEmpty) return const SizedBox.shrink();
    // One at a time. Each copy is its own review, and a stack of banners
    // over the list would bury the notes the person came for.
    final notice = notices.first;
    final theme = Theme.of(context);
    return MaterialBanner(
      backgroundColor: theme.colorScheme.secondaryContainer,
      leading: Icon(
        Icons.difference_outlined,
        color: theme.colorScheme.onSecondaryContainer,
        semanticLabel: 'A copy was kept',
      ),
      content: Text(
        copyNoticeSentence(notice.cause),
        style: theme.textTheme.bodyMedium?.copyWith(
          color: theme.colorScheme.onSecondaryContainer,
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => unawaited(_review(context, notice)),
          child: const Text(reviewLabel),
        ),
        TextButton(
          onPressed: () => presence.hide(notice.copyId),
          child: const Text(notNowLabel),
        ),
      ],
    );
  }

  Future<void> _review(BuildContext context, Notice notice) {
    final navigator = Navigator.of(context);
    return runCovered(
      () => navigator.push(
        MaterialPageRoute<void>(
          builder: (_) => CopyReviewScreen(presence: presence, notice: notice),
        ),
      ),
    );
  }
}
