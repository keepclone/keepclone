import 'package:flutter/material.dart';
import 'package:keepclone/core/core_bindings.dart';

/// The strip that replaces the bottom bar while formatting: two heading
/// levels and body text, then the three character marks and a clear,
/// with a close pinned at the end.
///
/// **The heading controls show which one is on and the mark controls do
/// not.** A line's heading is on the note the core hands over, so it can
/// be drawn exactly. Whether a mark is on is not: under a caret it is
/// the session's pending toggle, which never crosses the bridge, and a
/// button that is right about half the time is worse than one that says
/// nothing.
class MarkupToolbar extends StatelessWidget {
  const MarkupToolbar({
    required this.heading,
    required this.onHeading,
    required this.onMark,
    required this.onClearMarks,
    required this.onClose,
    super.key,
  });

  final Heading heading;
  final ValueChanged<Heading> onHeading;
  final ValueChanged<Mark> onMark;
  final VoidCallback onClearMarks;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        child: Row(
          children: [
            Expanded(
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: [
                    _Block(
                      label: 'H1',
                      name: 'Heading 1',
                      on: heading == Heading.one,
                      onPressed: () => onHeading(Heading.one),
                    ),
                    _Block(
                      label: 'H2',
                      name: 'Heading 2',
                      on: heading == Heading.two,
                      onPressed: () => onHeading(Heading.two),
                    ),
                    _Block(
                      label: 'Aa',
                      name: 'Body text',
                      on: heading == Heading.none,
                      onPressed: () => onHeading(Heading.none),
                    ),
                    const _GroupDivider(),
                    _Character(
                      icon: Icons.format_bold,
                      name: 'Bold',
                      onPressed: () => onMark(Mark.bold),
                    ),
                    _Character(
                      icon: Icons.format_italic,
                      name: 'Italic',
                      onPressed: () => onMark(Mark.italic),
                    ),
                    _Character(
                      icon: Icons.format_underlined,
                      name: 'Underline',
                      onPressed: () => onMark(Mark.underline),
                    ),
                    _Character(
                      icon: Icons.format_clear,
                      name: 'Clear formatting',
                      onPressed: onClearMarks,
                    ),
                  ],
                ),
              ),
            ),
            IconButton(
              onPressed: onClose,
              tooltip: 'Close formatting',
              icon: const Icon(Icons.close, semanticLabel: 'Close formatting'),
            ),
          ],
        ),
      ),
    );
  }
}

/// A heading control: a word, not an icon, and a fill when it is on.
class _Block extends StatelessWidget {
  const _Block({
    required this.label,
    required this.name,
    required this.on,
    required this.onPressed,
  });

  final String label;
  final String name;
  final bool on;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final colours = Theme.of(context).colorScheme;
    return IconButton(
      onPressed: onPressed,
      tooltip: name,
      isSelected: on,
      style: IconButton.styleFrom(
        backgroundColor: on ? colours.secondaryContainer : null,
      ),
      icon: Text(
        label,
        semanticsLabel: name,
        style: TextStyle(fontWeight: FontWeight.w600, color: colours.onSurface),
      ),
    );
  }
}

/// A mark control. It carries no on-state, for the reason the class
/// above it gives.
class _Character extends StatelessWidget {
  const _Character({
    required this.icon,
    required this.name,
    required this.onPressed,
  });

  final IconData icon;
  final String name;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    return IconButton(
      onPressed: onPressed,
      tooltip: name,
      icon: Icon(icon, semanticLabel: name),
    );
  }
}

/// A hairline between the block group and the character group, with no
/// space of its own.
class _GroupDivider extends StatelessWidget {
  const _GroupDivider();

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 1,
      height: 24,
      color: Theme.of(context).colorScheme.outlineVariant,
    );
  }
}
