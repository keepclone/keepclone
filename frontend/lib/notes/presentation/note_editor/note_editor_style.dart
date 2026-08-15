import 'package:appflowy_editor/appflowy_editor.dart';
import 'package:flutter/material.dart';

/// What an empty body offers, the way `Title` is what an empty title
/// offers. Keep's body is one field with one hint, and this is it.
const noteBodyPlaceholder = 'Note';

/// The editor's appearance, derived from the app theme.
///
/// AppFlowy's `EditorStyle.desktop()` defaults are built for a document app,
/// not a Keep-style note, and three of them are wrong here:
///
/// - **Padding** defaults to 100px on each side, which turns a note into a
///   narrow centred column and wastes most of a phone's width. A note runs
///   the full width of its screen; the surrounding [Padding] in
///   `note_editor_screen.dart` supplies the only horizontal inset. It is
///   zero on every edge, because `PageBlockComponent` applies this value
///   *around each top-level block* rather than once around the document
///   (`frontend/doc/architecture/things-that-bit-us.md`):
///   any vertical figure here is line spacing, paid between every pair of
///   lines a return separated and again above the first and below the last.
///   What a note is inset by is the header's and the footer's own business.
/// - **Text colour** is hardcoded to `Colors.black`. The app follows
///   `ThemeMode.system`, so that renders body text black-on-dark in dark
///   mode -- effectively invisible.
/// - **The line box** is the font's own ascent and descent, because
///   `applyHeightToFirstAscent` and `applyHeightToLastDescent` both default
///   to false. A wrapped line then sits at `fontSize * lineHeight` while a
///   line of its own sits at whatever the font measures, so the two pitches
///   only ever agree by accident. Applying the height to both ends makes
///   every line box exactly one line high, whatever the font is and
///   whatever the text scale does to it -- which is what lets the paragraph
///   drop its padding without a newline coming out tighter than a wrap.
///
/// Cursor and selection default to a fixed cyan, which ignores the seeded
/// scheme, so they are themed here too.
///
/// Takes [ThemeData] rather than a `BuildContext` so it can be checked
/// directly, without pumping a widget tree.
EditorStyle noteEditorStyle(ThemeData theme) {
  return EditorStyle.desktop(
    padding: EdgeInsets.zero,
    cursorColor: theme.colorScheme.primary,
    selectionColor: theme.colorScheme.primary.withValues(alpha: 0.3),
    textStyleConfiguration: TextStyleConfiguration(
      text:
          theme.textTheme.bodyLarge ??
          TextStyle(fontSize: 16, color: theme.colorScheme.onSurface),
      applyHeightToFirstAscent: true,
      applyHeightToLastDescent: true,
    ),
  );
}

/// The blocks a note is built from: AppFlowy's own map, with the ordinary
/// paragraph reconfigured and every other entry passed through untouched.
///
/// **The paragraph carries no padding of its own.** Every block sits in a
/// `Container` whose packaged padding is `vertical: 4`, so two lines a
/// return separated stood 8px further apart than two lines that wrapped,
/// and a note read as double-spaced wherever the user pressed return. Only
/// the paragraph loses it: a heading, a quote, a list item or a divider
/// keeps the spacing its block type needs. Together with the height
/// behaviour on [noteEditorStyle], that makes the two pitches equal by
/// construction rather than by a measurement that one font change undoes.
///
/// **The paragraph also carries the body's placeholder.** AppFlowy hints on
/// whichever empty paragraph holds the caret -- `Type '/' for commands` on
/// desktop and web -- which would put `Note` in the middle of a note being
/// written and read as content. [_bodyIsEmpty] replaces that rule with
/// Keep's: the hint belongs to the body, so it shows while the whole body
/// is empty, focused or not, and on nothing else. Slash commands still
/// work; they are simply no longer advertised.
///
/// The placeholder is drawn behind the document as a sibling `RichText` and
/// is never written into a [Node], so it cannot reach the stored document,
/// a snapshot, or the preview on a card.
///
/// Takes [ThemeData] for the reason [noteEditorStyle] does: so what it
/// decides can be checked without pumping a widget tree.
Map<String, BlockComponentBuilder> noteBlockComponentBuilders(ThemeData theme) {
  return {
    ...standardBlockComponentBuilderMap,
    ParagraphBlockKeys.type: ParagraphBlockComponentBuilder(
      configuration: standardBlockComponentConfiguration.copyWith(
        padding: (_) => EdgeInsets.zero,
        placeholderText: (_) => noteBodyPlaceholder,
        // A colour delta only, so the hint keeps the body's size and
        // weight -- the relation the title's `hintText` has to its own
        // style. The packaged default is a hardcoded grey, the same class
        // of defect as the hardcoded black [noteEditorStyle] replaces.
        placeholderTextStyle: (_, {textSpan}) =>
            TextStyle(color: theme.colorScheme.onSurfaceVariant),
      ),
      showPlaceholder: _bodyIsEmpty,
    ),
  };
}

/// Whether [node] is the single empty paragraph a wholly empty body
/// consists of.
///
/// Deliberately not "this paragraph is empty": a blank line inside a note
/// that has text is something the user wrote, and a hint sitting on it
/// would read as content that is already there.
bool _bodyIsEmpty(EditorState editorState, Node node) {
  final blocks = editorState.document.root.children;
  if (blocks.length != 1 || !identical(blocks.first, node)) {
    return false;
  }
  return node.delta?.isEmpty ?? false;
}
