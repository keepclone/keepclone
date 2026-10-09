import 'package:flutter/material.dart';

/// What a screen shows in place of its content when the read it draws
/// from failed: [sentence], centred, and a Try again under it that calls
/// [onRetry] once per tap.
///
/// Try again is a filled button because it is the only thing on the
/// screen the person can do. A caller whose retry is a `Future` wraps
/// it in `unawaited`: the retry reports its own outcome by redrawing the
/// screen, so the panel has nothing to wait for.
class TroublePanel extends StatelessWidget {
  const TroublePanel({
    super.key,
    required this.sentence,
    required this.onRetry,
  });

  final String sentence;
  final VoidCallback onRetry;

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
            FilledButton(onPressed: onRetry, child: const Text('Try again')),
          ],
        ),
      ),
    );
  }
}
