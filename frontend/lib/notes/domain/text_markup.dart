import 'dart:math';

import 'package:appflowy_editor/appflowy_editor.dart';

/// The style of a whole paragraph. Exactly one of these is on at a time,
/// which is why applying one replaces whatever the paragraph had.
///
/// [body] is the absence of a heading rather than a style of its own, and is
/// what a heading returns to.
enum BlockStyle {
  heading1(1),
  heading2(2),
  body(null);

  const BlockStyle(this.headingLevel);

  /// The `level` AppFlowy stores on a `heading` node, or null for the plain
  /// `paragraph` node that carries no level at all.
  final int? headingLevel;
}

/// A style on a run of characters. Any number of these can be on at once, so
/// each is toggled independently of the others.
enum CharacterStyle {
  bold,
  italic,
  underline;

  /// The attribute AppFlowy stores this style under in a node's delta.
  String get attribute => switch (this) {
    CharacterStyle.bold => AppFlowyRichTextKeys.bold,
    CharacterStyle.italic => AppFlowyRichTextKeys.italic,
    CharacterStyle.underline => AppFlowyRichTextKeys.underline,
  };
}

/// The markup a note's text can carry, and how to read and change it on one
/// [EditorState] — everything behind the editor's markup toolbar and nothing
/// else.
///
/// It introduces no node type and no attribute of its own: `heading` and
/// `paragraph` are AppFlowy's own built-in block types, and the three
/// character styles are its own delta attributes
/// (`doc/adr/0006-appflowy-editor-stays.md`). What this class is for is
/// keeping the rules that are *ours* — what an active button means, and when
/// a press should write nothing — out of the widgets and in one testable
/// place.
///
/// Holds no state and is built per frame from `EditorSession.editorState`,
/// which is what makes it correct when a version arriving from the account
/// replaces that state entirely.
///
/// **Every method is silent when there is no selection.** A note that has
/// never been tapped into has no cursor, and a toolbar press then means
/// nothing rather than something to refuse.
class TextMarkup {
  const TextMarkup(this.editorState);

  final EditorState editorState;

  /// Whether every paragraph in the selection is already [style].
  bool isBlockStyleActive(BlockStyle style) {
    final selection = editorState.selection;
    if (selection == null) return false;
    final nodes = editorState.getNodesInSelection(selection);
    if (nodes.isEmpty) return false;
    return nodes.every((node) => _blockStyleOf(node) == style);
  }

  /// Applies [style] to every paragraph in the selection, or returns them to
  /// [BlockStyle.body] when they all already carry it.
  ///
  /// Pressing H1 on a heading that is already H1 therefore switches it off,
  /// which is how AppFlowy's own heading control behaves and what makes the
  /// button a switch rather than a one-way door.
  Future<void> toggleBlockStyle(BlockStyle style) async {
    final selection = editorState.selection;
    if (selection == null) return;
    final wanted = isBlockStyleActive(style) ? BlockStyle.body : style;
    final nodes = editorState.getNodesInSelection(selection);
    // Applying a style the text already has would still be a transaction,
    // and every transaction here is a stored document, a queued snapshot and
    // a sync. An idle press must not queue a version of an unchanged note.
    if (nodes.every((node) => _blockStyleOf(node) == wanted)) return;
    await editorState.formatNode(selection, (node) => _restyled(node, wanted));
  }

  /// Whether pressing [style]'s button would turn it *off*.
  ///
  /// Over a range that is "the whole selection has it". Under a caret it is
  /// the style the next keystroke would carry: the pending toggle if there is
  /// one, and otherwise the style of the character just typed — the same rule
  /// [EditorState.toggleAttribute] uses to decide what the press does, so the
  /// button and its effect always agree.
  bool isCharacterStyleActive(CharacterStyle style) {
    final selection = editorState.selection;
    if (selection == null) return false;
    if (selection.isCollapsed) {
      final pending = editorState.toggledStyle[style.attribute];
      if (pending != null) return pending == true;
      return _isCarriedBefore(selection, style);
    }
    return _isCarriedThroughout(selection, style);
  }

  /// Turns [style] on or off across the selection, or — under a caret — for
  /// whatever is typed next.
  Future<void> toggleCharacterStyle(CharacterStyle style) async {
    if (editorState.selection == null) return;
    await editorState.toggleAttribute(style.attribute);
  }

  /// Strips everything this toolbar can apply: the character styles across
  /// the selection, and the heading on every paragraph it touches.
  ///
  /// The heading is part of it because the button's name is the promise —
  /// somebody who made a line H1 and wants it plain again is asking this
  /// button, and it is what Google Keep's own clear-formatting does.
  ///
  /// The attributes are removed rather than set to false: AppFlowy's
  /// `composeAttributes` drops null values, so the delta ends up with no
  /// mention of the style instead of a stored `bold: false`.
  ///
  /// Under a caret only the paragraph changes. There is no run of characters
  /// to strip, and every one of the seven buttons works that way: the block
  /// styles act on the paragraph the caret is in, the character styles need
  /// text to act on.
  Future<void> clearFormatting() async {
    final selection = editorState.selection;
    if (selection == null) return;
    await toggleBlockStyle(BlockStyle.body);
    await editorState.formatDelta(selection, {
      for (final style in CharacterStyle.values) style.attribute: null,
    });
  }

  /// Which of the three [style]s this node is, or null when it is something
  /// the toolbar has no button for.
  ///
  /// A bulleted list typed as "- " and an H3 typed as "### " are both that:
  /// no button lights up on them, and pressing one converts them, which is
  /// what an explicit press should do.
  BlockStyle? _blockStyleOf(Node node) {
    if (node.type == ParagraphBlockKeys.type) return BlockStyle.body;
    if (node.type != HeadingBlockKeys.type) return null;
    final level = node.attributes[HeadingBlockKeys.level];
    for (final style in BlockStyle.values) {
      if (style.headingLevel == level) return style;
    }
    return null;
  }

  Node _restyled(Node node, BlockStyle style) {
    // Everything else the node carries is kept, its delta included: the
    // point of a style change is the style, not a new paragraph.
    final attributes = Attributes.from(node.attributes)
      ..remove(HeadingBlockKeys.level);
    final level = style.headingLevel;
    if (level != null) attributes[HeadingBlockKeys.level] = level;
    return node.copyWith(
      type: level == null ? ParagraphBlockKeys.type : HeadingBlockKeys.type,
      attributes: attributes,
    );
  }

  bool _isCarriedThroughout(Selection selection, CharacterStyle style) {
    final nodes = editorState.getNodesInSelection(selection);
    return nodes.allSatisfyInSelection(
      selection,
      (delta) => delta.isNotEmpty && _everyCharacterHas(delta, style),
    );
  }

  /// Whether the one character before the caret carries [style].
  ///
  /// A caret at the very start of a paragraph has nothing before it, and the
  /// selection stays collapsed — which `allSatisfyInSelection` answers false
  /// for, the honest answer here.
  bool _isCarriedBefore(Selection caret, CharacterStyle style) {
    final start = caret.start;
    final previous = caret.copyWith(
      start: start.copyWith(offset: max(caret.startIndex - 1, 0)),
    );
    return _isCarriedThroughout(previous, style);
  }

  bool _everyCharacterHas(Delta delta, CharacterStyle style) => delta
      .everyAttributes((attributes) => attributes[style.attribute] == true);
}
