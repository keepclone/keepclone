import 'package:appflowy_editor/appflowy_editor.dart';
import 'package:flutter/material.dart';

import '../../../domain/text_markup.dart';

/// The markup strip: H1, H2, Aa, bold, italic, underline and clear
/// formatting, with a fixed close button on the right.
///
/// It takes the place of `EditorBottomBar` rather than opening over it, which
/// is the shape Google Keep uses and the reason the seven controls fit on a
/// phone at all. The row scrolls horizontally; the close button does not,
/// because a control the user has to scroll to in order to get back out is a
/// trap.
///
/// The buttons act on whatever the editor's selection is at the moment of the
/// press. That selection outlives the tap — AppFlowy keeps it on the
/// [EditorState] rather than deriving it from Flutter's focus — so pressing
/// one of these formats the text the user left highlighted.
class MarkupToolbar extends StatelessWidget {
  const MarkupToolbar({
    super.key,
    required this.editorState,
    required this.onClose,
  });

  /// The document being formatted. Taken rather than the `EditorSession`
  /// that owns it, because it is the whole of what this row touches — which
  /// lets the row be driven from a test with no note, no database and no
  /// sync module, the way `EditorBottomBar` beside it can.
  final EditorState editorState;

  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final markup = TextMarkup(editorState);
    return BottomAppBar(
      child: Row(
        children: [
          Expanded(
            // Rebuilt on both of the things a button state is read from: the
            // selection, which `EditorState.apply` reassigns at the end of
            // every transaction, and the pending style a caret carries.
            child: ListenableBuilder(
              listenable: Listenable.merge([
                editorState.selectionNotifier,
                editorState.toggledStyleNotifier,
              ]),
              builder: (context, _) => _MarkupButtons(markup: markup),
            ),
          ),
          IconButton(
            tooltip: 'Close formatting',
            icon: const Icon(Icons.close),
            onPressed: onClose,
          ),
        ],
      ),
    );
  }
}

/// The seven controls, in the order the product spec lists them.
class _MarkupButtons extends StatelessWidget {
  const _MarkupButtons({required this.markup});

  final TextMarkup markup;

  @override
  Widget build(BuildContext context) {
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        children: [
          for (final style in BlockStyle.values)
            _BlockStyleButton(style: style, markup: markup),
          for (final style in CharacterStyle.values)
            _CharacterStyleButton(style: style, markup: markup),
          IconButton(
            tooltip: 'Clear formatting',
            icon: const Icon(Icons.format_clear),
            onPressed: markup.clearFormatting,
          ),
        ],
      ),
    );
  }
}

/// One of the three paragraph styles, labelled the way Keep labels them.
///
/// A label rather than an icon because that is what the styles are called on
/// screen — "H1" says more than any glyph for it would — and because Material
/// has no heading icons to reach for.
class _BlockStyleButton extends StatelessWidget {
  const _BlockStyleButton({required this.style, required this.markup});

  final BlockStyle style;
  final TextMarkup markup;

  @override
  Widget build(BuildContext context) {
    final active = markup.isBlockStyleActive(style);
    final colours = Theme.of(context).colorScheme;
    return IconButton(
      tooltip: style.tooltip,
      isSelected: active,
      onPressed: () => markup.toggleBlockStyle(style),
      // `IconButton` colours an `Icon` child through an `IconTheme` a `Text`
      // does not read, so the label states the colour Material 3 would have
      // given the four icons beside it.
      icon: Text(
        style.label,
        style: TextStyle(
          color: active ? colours.primary : colours.onSurfaceVariant,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }
}

class _CharacterStyleButton extends StatelessWidget {
  const _CharacterStyleButton({required this.style, required this.markup});

  final CharacterStyle style;
  final TextMarkup markup;

  @override
  Widget build(BuildContext context) {
    return IconButton(
      tooltip: style.tooltip,
      isSelected: markup.isCharacterStyleActive(style),
      icon: Icon(style.icon),
      onPressed: () => markup.toggleCharacterStyle(style),
    );
  }
}

extension on BlockStyle {
  String get label => switch (this) {
    BlockStyle.heading1 => 'H1',
    BlockStyle.heading2 => 'H2',
    BlockStyle.body => 'Aa',
  };

  String get tooltip => switch (this) {
    BlockStyle.heading1 => 'Heading 1',
    BlockStyle.heading2 => 'Heading 2',
    BlockStyle.body => 'Body text',
  };
}

extension on CharacterStyle {
  IconData get icon => switch (this) {
    CharacterStyle.bold => Icons.format_bold,
    CharacterStyle.italic => Icons.format_italic,
    CharacterStyle.underline => Icons.format_underlined,
  };

  String get tooltip => switch (this) {
    CharacterStyle.bold => 'Bold',
    CharacterStyle.italic => 'Italic',
    CharacterStyle.underline => 'Underline',
  };
}
