import 'package:flutter/material.dart';

/// The note's labels, under the body and inside the scroll view.
///
/// **No fill.** An opaque chip canvas is a grey blob on a coloured
/// note, and the note's colour is what the chips sit on. A chip's
/// `backgroundColor` does not reach that canvas: `RawChip` wraps itself
/// in a `Material` of the canvas type with no colour of its own, which
/// paints the theme's `canvasColor`, so that is taken away for the
/// strip (`doc/architecture/editor.md`). On a Default note it costs
/// nothing: what the chips stop painting is the surface behind them.
class NoteLabelChips extends StatelessWidget {
  const NoteLabelChips({
    required this.labels,
    required this.readOnly,
    required this.onTap,
    super.key,
  });

  /// The names, as the core resolved them through the alias chain and
  /// in the order the strip draws them.
  final List<String> labels;
  final bool readOnly;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    if (labels.isEmpty) {
      return const SizedBox.shrink();
    }
    final theme = Theme.of(context);
    return Theme(
      data: theme.copyWith(canvasColor: Colors.transparent),
      child: Padding(
        padding: const EdgeInsets.only(top: 8, bottom: 16),
        child: Wrap(
          spacing: 8,
          runSpacing: 4,
          children: [
            for (final label in labels)
              ActionChip(
                label: Text(label),
                visualDensity: VisualDensity.compact,
                backgroundColor: Colors.transparent,
                // Readable on a trashed note, and no longer a control.
                onPressed: readOnly ? null : onTap,
              ),
          ],
        ),
      ),
    );
  }
}
