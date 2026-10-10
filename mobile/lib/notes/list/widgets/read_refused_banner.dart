import 'package:flutter/material.dart';

/// What the list shows above the notes it still holds when a read of its
/// view failed: [sentence], and a Try again that calls [onRetry].
///
/// **Over the notes, not in place of them.** The notes already read are
/// still the person's, and Keep never takes them off screen because a
/// refresh failed; the banner says the list may be out of date. With no
/// notes held there is nothing to keep, and the screen shows the
/// `TroublePanel` instead.
///
/// In the place and the look of the sync banners — the first thing in
/// the scroll view, on `errorContainer` — so it scrolls away with the
/// notes, and a person who knows one banner knows this one. It is not
/// one of them: a read of the list is this slice's, not sync's.
///
/// The icon is drawn and not named: the sentence says what went wrong,
/// and a name on the icon would make a screen reader say it twice.
class ReadRefusedBanner extends StatelessWidget {
  const ReadRefusedBanner({
    required this.sentence,
    required this.onRetry,
    super.key,
  });

  final String sentence;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final colours = Theme.of(context).colorScheme;
    return MaterialBanner(
      backgroundColor: colours.errorContainer,
      leading: Icon(Icons.error_outline, color: colours.onErrorContainer),
      content: Text(
        sentence,
        style: Theme.of(
          context,
        ).textTheme.bodyMedium?.copyWith(color: colours.onErrorContainer),
      ),
      actions: [TextButton(onPressed: onRetry, child: const Text('Try again'))],
    );
  }
}
