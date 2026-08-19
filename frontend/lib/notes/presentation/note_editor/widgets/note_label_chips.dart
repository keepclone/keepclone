import 'package:flutter/material.dart';

import '../../../../core/theme/app_theme.dart';
import '../../../domain/label_entry.dart';

/// The note's labels, as they read under its body.
///
/// **One gesture, and no field.** Tapping any chip opens the label-selection
/// screen -- the same route the more menu takes -- which is where labels are
/// ticked on and off. Adding one while writing is the `#` picker's job
/// (`hashtag_label_picker.dart`), so a permanent "add label" box would be a
/// third way to do a thing the editor already offers twice.
///
/// The chips carry no delete handle for the same reason: the screen a tap
/// opens is where removing one lives, and two gestures on one small target
/// for two different outcomes is how a user removes a label they meant to
/// look at.
///
/// Renders nothing when the note has no labels. It sits inside the editor's
/// scroll container, and an empty strip there would be a permanent blank gap
/// under every unlabelled note.
///
/// **The chips paint no fill of their own** ([AppTheme.chipsWithoutAFill]).
/// They sit on the note, and on a coloured one a `Chip`'s opaque
/// `canvasColor` would be a grey blob in the middle of a screen that is
/// otherwise all one colour. On an uncoloured note it changes nothing: the
/// fill and the screen behind it are the same `surface`.
class NoteLabelChips extends StatelessWidget {
  const NoteLabelChips({
    super.key,
    required this.labels,
    required this.onOpenLabels,
    this.enabled = true,
  });

  final List<ActiveLabel> labels;

  /// Opens the label-selection screen.
  final VoidCallback onOpenLabels;

  /// Whether this note's labels may be changed.
  ///
  /// False for a record this device may not write. The chips stay, because
  /// which labels a note has is worth reading; what goes is the tap, since
  /// the screen it opens exists to change them (ADR-0024).
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    if (labels.isEmpty) return const SizedBox.shrink();
    return Theme(
      data: AppTheme.chipsWithoutAFill(Theme.of(context)),
      child: Padding(
        padding: const EdgeInsets.only(top: 8, bottom: 16),
        child: Wrap(
          spacing: 8,
          runSpacing: 4,
          children: [
            for (final label in labels)
              ActionChip(
                label: Text(label.name),
                visualDensity: VisualDensity.compact,
                onPressed: enabled ? onOpenLabels : null,
              ),
          ],
        ),
      ),
    );
  }
}
