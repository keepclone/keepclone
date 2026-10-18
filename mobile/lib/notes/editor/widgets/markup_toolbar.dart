import 'package:flutter/material.dart';
import 'package:keepclone/core/core_bindings.dart';

/// The strip that replaces the bottom bar while formatting: two heading
/// levels and body text, then the three character marks and a clear,
/// with a close pinned at the end.
///
/// **Every control but Clear formatting shows whether it is on**, with
/// one fill, as Keep draws both groups. The heading is read off the
/// note the core hands over. The three marks are the core's answer for
/// the caret or the selection, passed in: under a caret a mark can be
/// a toggle pressed there and not yet typed, which only the core's
/// session knows. Clear formatting is an act, never a state.
class MarkupToolbar extends StatelessWidget {
  const MarkupToolbar({
    required this.heading,
    required this.bold,
    required this.italic,
    required this.underline,
    required this.onHeading,
    required this.onMark,
    required this.onClearMarks,
    required this.onClose,
    this.surface,
    super.key,
  });

  final Heading heading;
  final bool bold;
  final bool italic;
  final bool underline;
  final ValueChanged<Heading> onHeading;
  final ValueChanged<Mark> onMark;
  final VoidCallback onClearMarks;
  final VoidCallback onClose;

  /// The note's colour as the screen paints it, or null on Default. On
  /// a colour the marks while off, and Close, draw `onSurface`, the ink
  /// the fill is sized for; the SDK's `onSurfaceVariant` falls below
  /// 3:1 on some. A mark that is on keeps its fill and `onSurface`.
  final Color? surface;

  @override
  Widget build(BuildContext context) {
    final ink = surface == null
        ? null
        : Theme.of(context).colorScheme.onSurface;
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
                      on: bold,
                      ink: ink,
                      onPressed: () => onMark(Mark.bold),
                    ),
                    _Character(
                      icon: Icons.format_italic,
                      name: 'Italic',
                      on: italic,
                      ink: ink,
                      onPressed: () => onMark(Mark.italic),
                    ),
                    _Character(
                      icon: Icons.format_underlined,
                      name: 'Underline',
                      on: underline,
                      ink: ink,
                      onPressed: () => onMark(Mark.underline),
                    ),
                    _Character(
                      icon: Icons.format_clear,
                      name: 'Clear formatting',
                      on: false,
                      ink: ink,
                      onPressed: onClearMarks,
                    ),
                  ],
                ),
              ),
            ),
            IconButton(
              onPressed: onClose,
              style: IconButton.styleFrom(foregroundColor: ink),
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

/// A mark control: an icon, and the heading control's fill when on.
class _Character extends StatelessWidget {
  const _Character({
    required this.icon,
    required this.name,
    required this.on,
    required this.ink,
    required this.onPressed,
  });

  final IconData icon;
  final String name;
  final bool on;

  /// What the icon is drawn in while off, or null for the SDK's.
  final Color? ink;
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
        foregroundColor: on ? null : ink,
      ),
      icon: Icon(
        icon,
        semanticLabel: name,
        color: on ? colours.onSurface : null,
      ),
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
