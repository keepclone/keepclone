import 'dart:async';

import 'package:appflowy_editor/appflowy_editor.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../../core/theme/app_theme.dart';
import '../../domain/checklist_order.dart';
import '../../domain/checklist_view.dart';
import '../note_text_styles.dart';
import 'checked_section.dart';
import 'line_reorder_controller.dart';
import 'marker_typing.dart';
import 'widgets/drawn_rows.dart';
import 'widgets/note_line_clear.dart';
import 'widgets/note_line_gutter.dart';
import 'widgets/note_line_row.dart';
import 'widgets/reordering_line.dart';

/// What an empty body offers, the way `Title` is what an empty title
/// offers. Keep's body is one field with one hint, and this is it.
const noteBodyPlaceholder = 'Note';

/// How tall one line of the note's body is, as a multiple of its font size.
///
/// **Google Keep's own pitch**, read off a Galaxy S23 frame where 3px is
/// exactly 1dp: body text at 16sp in a 20dp line box. Material's `bodyLarge`
/// carries 1.50 — a document's pitch, and what a note was inheriting rather
/// than choosing.
///
/// It is stated once and read twice, by [noteEditorStyle] and by
/// [noteBodyLineHeight], so the box the editor lays out and the figure the
/// rest of the note measures against cannot drift.
const noteBodyLineHeightRatio = 1.25;

/// How wide the caret is, in both of the note's text stacks.
///
/// Keep draws a 1dp bar. AppFlowy's packaged `EditorStyle` defaults to 2.0
/// and Flutter's `TextField` to the same, so the title states it too and the
/// user is shown one caret rather than two.
const noteCaretWidth = 1.0;

/// How wide a selection handle is drawn, and where the figure comes from.
///
/// Material's own `_kHandleSize` (`material/text_selection.dart`), which is
/// private, so the number is written here beside the name it belongs to
/// rather than reached for. AppFlowy draws its ball at twice
/// `mobileDragHandleBallSize.width` (`mobile_basic_handle.dart`), so the
/// style is given half of it.
const noteSelectionHandleSize = 22.0;

/// How long the caret's own handle stays up once the caret has settled.
///
/// AppFlowy tears the collapsed handle down on a timer of this length, and
/// `EditorStyle.desktop()` sets it to zero — so the handle the caret is
/// dragged by was being removed on the tick after it was drawn. A note
/// leaves it up: it is the only grip on a caret placed by touch, and
/// nothing but another tap brings it back once it is gone. A day is
/// "never" said in the units the field takes.
const noteCollapsedHandleLinger = Duration(days: 1);

/// The editor's appearance, derived from the app theme.
///
/// AppFlowy's `EditorStyle.desktop()` defaults are built for a document app,
/// not a Keep-style note, and five of them are wrong here:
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
/// - **The line box's own size** is 1.50, which is Material's figure for a
///   document. A note is pitched at [noteBodyLineHeightRatio], which is
///   Keep's. It is stated as `lineHeight` and not as a `height` on the text
///   style: `AppFlowyRichText` rebuilds every span as
///   `textStyleConfiguration.text.copyWith(height: lineHeight)`, so a height
///   set on the style is overwritten with the packaged 1.5 and the note
///   would go on rendering at a pitch nothing chose
///   (`frontend/doc/architecture/editor-screen.md`).
/// - **Every mobile field is hardcoded**, and none of them is a parameter of
///   that constructor: the magnifier and the drag handles are set to
///   `Size.zero`, the handle colour to transparent, haptics to false and the
///   collapsed handle's dismissal to zero seconds. A note built with it on a
///   phone therefore *has* selection handles — the touch service extends
///   their hit rect deliberately — and paints nothing at all where they are,
///   so a selection can be made and then never adjusted
///   (`frontend/doc/architecture/editor-screen.md`). [softKeyboard] picks
///   `EditorStyle.mobile()` instead, and every figure below is passed
///   explicitly because that constructor's own defaults are not Material's
///   either: its ball is 8 where Material's is 11, it draws a 2dp bar
///   Material has none of, its magnifier is 72x48 rather than 77.37x37.9,
///   and its handle colour is the same fixed cyan.
///
/// Cursor and selection default to a fixed cyan, which ignores the seeded
/// scheme, so they are themed here too. The caret takes a neutral read off
/// the note's own text ([AppTheme.noteCaret]) and Keep's width
/// ([noteCaretWidth]); the selection keeps the accent, because a selection is
/// not a caret and nothing was measured about it. The *handles* do not follow
/// the caret: they take the expression Material's own `buildHandle`
/// evaluates, so the body's handles and the title `TextField`'s are the same
/// colour by construction rather than by being kept in step. The mismatch
/// that leaves between a neutral caret and a primary handle is the one a real
/// `TextField` already has.
///
/// **[readOnly] chooses the link decorator, and that is the whole of what it
/// does here.** `EditorStyle.mobile()`'s own decorator opens a URL on a single
/// tap and raises the package's edit-link dialog on a long press; that dialog
/// writes through `EditorState.apply`, which returns early on a note that
/// refuses edits, so on a trashed or frozen note it would take an edit and
/// silently drop it. Such a note names `defaultTextSpanDecoratorForAttribute`
/// instead, whose `!editorState.editable` branch opens the link on a single
/// tap and raises no menu at all — which is what a note the user may read and
/// not write should do. `EditorStyle.desktop()` hardcodes that same decorator,
/// so the question does not arise off a touch platform.
///
/// Takes [ThemeData] rather than a `BuildContext` so it can be checked
/// directly, without pumping a widget tree — which is what lets a test read
/// all four combinations of [softKeyboard] and [readOnly] off it.
EditorStyle noteEditorStyle(
  ThemeData theme, {
  bool softKeyboard = false,
  bool readOnly = false,
}) {
  final textStyleConfiguration = TextStyleConfiguration(
    text:
        theme.textTheme.bodyLarge ??
        TextStyle(
          fontSize: noteBodyReferenceSize,
          color: theme.colorScheme.onSurface,
        ),
    lineHeight: noteBodyLineHeightRatio,
    applyHeightToFirstAscent: true,
    applyHeightToLastDescent: true,
  );
  final caretColour = AppTheme.noteCaret(theme.colorScheme);
  final selectionColour = theme.colorScheme.primary.withValues(alpha: 0.3);

  if (!softKeyboard) {
    return EditorStyle.desktop(
      padding: EdgeInsets.zero,
      cursorColor: caretColour,
      cursorWidth: noteCaretWidth,
      selectionColor: selectionColour,
      textStyleConfiguration: textStyleConfiguration,
    );
  }

  return EditorStyle.mobile(
    padding: EdgeInsets.zero,
    cursorColor: caretColour,
    cursorWidth: noteCaretWidth,
    selectionColor: selectionColour,
    textStyleConfiguration: textStyleConfiguration,
    textSpanDecorator: readOnly
        ? defaultTextSpanDecoratorForAttribute
        : mobileTextSpanDecoratorForAttribute,
    // The expression Material's `buildHandle` evaluates, so the body's
    // handles are the title's handles rather than a second reading of the
    // theme.
    dragHandleColor:
        theme.textSelectionTheme.selectionHandleColor ??
        theme.colorScheme.primary,
    // Half of [noteSelectionHandleSize], because the ball is drawn at twice
    // this width.
    mobileDragHandleBallSize: const Size(
      noteSelectionHandleSize / 2,
      noteSelectionHandleSize / 2,
    ),
    // Material draws no bar up the edge of the line, only the ball.
    mobileDragHandleWidth: 0,
    magnifierSize: Magnifier.kDefaultMagnifierSize,
    // Android's own behaviour while a handle is dragged over text.
    enableHapticFeedbackOnAndroid: true,
    autoDismissCollapsedHandleDuration: noteCollapsedHandleLinger,
  );
}

/// The blocks a note is built from: a page, a paragraph and a heading, and a
/// net under anything else.
///
/// **This is not AppFlowy's map.** What a note could hold used to be
/// `standardBlockComponentBuilderMap` inherited by a spread — a quote, a
/// divider, an image, a table, a `todo_list` and two kinds of list block,
/// none of which anybody chose and none of which Google Keep has. A note
/// carries what the toolbar can make, and its list markers are characters in
/// the line's own delta rather than a block type
/// (`doc/adr/0006-appflowy-editor-stays.md`, `marker_typing.dart`).
///
/// **The two text blocks each gain a gutter and a struck style.** Which
/// lines actually show one is the document's own business, not this map's —
/// see [_boxed] — so the map is built once per theme and never rebuilt when
/// the mode is switched. They are fresh builder instances rather than the
/// packaged ones with their fields set: `showActions`,
/// `actionTrailingBuilder` and `configuration` are mutable, and the packaged
/// map is a single global shared by every editor in the process.
///
/// **[reorder] and [noteColour] are required**, because a note built without
/// them is a note whose lines cannot be dragged and which says nothing about
/// it — the failure a call site would ship silently.
///
/// **The paragraph carries no padding of its own.** Every block sits in a
/// `Container` whose packaged padding is `vertical: 4`, so two lines a
/// return separated stood 8px further apart than two lines that wrapped,
/// and a note read as double-spaced wherever the user pressed return. Only
/// the paragraph loses it: a heading keeps the spacing its block type needs.
/// Together with the height behaviour on [noteEditorStyle], that makes the
/// two pitches equal by construction rather than by a measurement that one
/// font change undoes.
///
/// **The paragraph also carries the body's placeholder.** AppFlowy hints on
/// whichever empty paragraph holds the caret -- `Type '/' for commands` on
/// desktop and web -- which would put `Note` in the middle of a note being
/// written and read as content. [_bodyIsEmpty] replaces that rule with
/// Keep's: the hint belongs to the body, so it shows while the whole body
/// is empty, focused or not, and on nothing else. There are no slash
/// commands left to advertise either way.
///
/// The placeholder is drawn behind the document as a sibling `RichText` and
/// is never written into a [Node], so it cannot reach the stored document,
/// a snapshot, or the preview on a card.
///
/// **The error builder is a net, not a feature.** A node whose type has no
/// builder renders as a blank 30px box with its text still in the document
/// and nowhere on screen, and a lost line is the one outcome worse than a
/// gesture this app does not offer. Nothing a user can type here makes such
/// a node and no paste delivers one either, but a document written before
/// the sweep -- or arriving by sync from a client that predates it -- still
/// carries them (`editor.md`).
///
/// Takes [ThemeData] for the reason [noteEditorStyle] does: so what it
/// decides can be checked without pumping a widget tree.
Map<String, BlockComponentBuilder> noteBlockComponentBuilders(
  ThemeData theme, {
  required LineReorderController reorder,
  required Color noteColour,
}) {
  TextStyle struckWhenChecked(Node node, {TextSpan? textSpan}) =>
      _checkedLineStyle(node, theme);
  return {
    PageBlockKeys.type: PageBlockComponentBuilder(),
    ParagraphBlockKeys.type: _boxed(
      _ReorderableParagraph(
        configuration: standardBlockComponentConfiguration.copyWith(
          padding: (_) => EdgeInsets.zero,
          placeholderText: (_) => noteBodyPlaceholder,
          // A colour delta only, so the hint keeps the body's size and
          // weight -- the relation the title's `hintText` has to its own
          // style. The packaged default is a hardcoded grey, the same class
          // of defect as the hardcoded black [noteEditorStyle] replaces.
          placeholderTextStyle: (_, {textSpan}) =>
              TextStyle(color: theme.colorScheme.onSurfaceVariant),
          textStyle: struckWhenChecked,
        ),
        showPlaceholder: _bodyIsEmpty,
      ),
      reorder: reorder,
      noteColour: noteColour,
    ),
    HeadingBlockKeys.type: _boxed(
      _ReorderableHeading(
        configuration: standardBlockComponentBuilderMap[HeadingBlockKeys.type]!
            .configuration
            .copyWith(textStyle: struckWhenChecked),
        textStyleBuilder: noteHeadingTextStyle,
      ),
      reorder: reorder,
      noteColour: noteColour,
    ),
    errorBlockComponentBuilderKey: _boxed(
      _UnknownLine(
        configuration: standardBlockComponentConfiguration.copyWith(
          padding: (_) => EdgeInsets.zero,
          textStyle: struckWhenChecked,
        ),
      ),
      reorder: reorder,
      noteColour: noteColour,
    ),
  };
}

/// Gives [builder]'s blocks a gutter, on the lines that take one, and puts
/// every one of them under the drag [reorder] runs.
///
/// **The gutter goes in `actionTrailingBuilder`, not in `actionBuilder`.**
/// Both are slots in the same row in front of a block, and only this one is
/// drawn unconditionally; the other is behind a `MouseRegion` and would be
/// invisible on a phone. The handle joins the box here rather than taking
/// it, which is also what makes the two one gutter
/// (`widgets/note_line_gutter.dart`). The hover-gated slot stays empty.
///
/// `showActions` is read off the node's own document, so nothing here has to
/// be rebuilt when the mode is switched: flipping the flag on the root
/// rebuilds the page under it, and every block re-asks.
T _boxed<T extends _Reorderable>(
  T builder, {
  required LineReorderController reorder,
  required Color noteColour,
}) {
  builder
    ..reorder = reorder
    ..noteColour = noteColour
    ..showActions = _lineTakesABox
    // Last in the cascade on purpose: a `..` after a lambda would continue
    // on what the lambda returns rather than on the builder.
    ..actionTrailingBuilder = (blockComponentContext, _) =>
        NoteLineGutter(node: blockComponentContext.node, controller: reorder);
  return builder;
}

/// Wraps whatever a packaged builder produces in a [ReorderingLine], so that
/// a drag of one line can move the rest of them aside.
///
/// A mixin over the text builders rather than a wrapper around them: the
/// map's values stay the builders they always were, so `configuration`,
/// `showActions` and `validate` are still read straight off them and only
/// what they *build* changes. It has to hang off the builders and not off
/// `AppFlowyEditor`'s `blockWrapper`, which reaches top-level blocks only
/// (`frontend/doc/architecture/editor-screen.md`).
mixin _Reorderable on BlockComponentBuilder {
  late final LineReorderController reorder;
  late final Color noteColour;

  @override
  BlockComponentWidget build(BlockComponentContext blockComponentContext) =>
      ReorderingLine(
        block: super.build(blockComponentContext),
        controller: reorder,
        noteColour: noteColour,
      );
}

class _ReorderableParagraph extends ParagraphBlockComponentBuilder
    with _Reorderable {
  _ReorderableParagraph({super.configuration, super.showPlaceholder});
}

class _ReorderableHeading extends HeadingBlockComponentBuilder
    with _Reorderable {
  _ReorderableHeading({super.configuration, super.textStyleBuilder});
}

/// A node of a type this note has no builder for, drawn as an ordinary line.
///
/// The paragraph's own widget, so the text is on screen, selectable and
/// struck by a tick like any other line -- and nothing at all where there is
/// no delta to draw, because a divider left over from before the sweep would
/// otherwise throw inside the very builder that exists to rescue it.
class _UnknownLine extends ParagraphBlockComponentBuilder with _Reorderable {
  _UnknownLine({super.configuration});

  @override
  BlockComponentWidget build(BlockComponentContext blockComponentContext) {
    final node = blockComponentContext.node;
    if (node.delta == null) {
      return _NothingToDraw(
        // The node's own key, so its rect is the empty slot it actually
        // occupies: the caret's hit-test binary-searches those rects, and a
        // keyless block reports `Rect.zero` at the origin
        // (`frontend/doc/architecture/editor-screen.md`).
        key: node.key,
        node: node,
        configuration: configuration,
      );
    }
    return super.build(blockComponentContext);
  }
}

class _NothingToDraw extends BlockComponentStatelessWidget {
  const _NothingToDraw({
    super.key,
    required super.node,
    required super.configuration,
  });

  @override
  Widget build(BuildContext context) => const SizedBox.shrink();
}

/// Whether [node] is a line of a note that is showing its checkboxes.
///
/// A divider and an image carry no delta: there is no text on them to tick
/// off, and they get no box.
bool _lineTakesABox(Node node) =>
    ChecklistView.showsCheckboxes(node) && node.delta != null;

/// The stroke through a ticked line, and nothing else.
///
/// **The decoration, and no colour.** What a ticked line is dimmed by is
/// [noteLineWrapper], over the whole row; setting a colour here as well would
/// dim the text twice and leave the box beside it at full strength.
///
/// **Every struck line is struck at the same weight.** `decorationThickness`
/// is a multiplier over the thickness the *font* draws a strike at, which is
/// itself proportional to the font size — so an untouched H1 would be struck
/// at 28/16 of a body line's weight, and Google Keep strikes a heading no
/// harder than a sentence. Pinning the multiplier to the ratio of the two
/// sizes makes the painted stroke constant.
///
/// **It reaches a list marker because the marker is text.** `• `, `- ` and
/// `1. ` are characters in the line's own delta, so the stroke runs from the
/// marker to the last letter in one unbroken run. A marker drawn as a widget
/// beside the text -- which is what a `bulleted_list` block does -- left a
/// gap of roughly the marker column's width in the middle of the stroke, and
/// closing that gap is half of why the marker is text at all
/// (`marker_typing.dart`). The checkbox is ours and takes none of it.
TextStyle _checkedLineStyle(Node node, ThemeData theme) {
  if (!ChecklistView.isChecked(node)) return const TextStyle();
  return TextStyle(
    decoration: TextDecoration.lineThrough,
    decorationThickness: noteBodyFontSize(theme) / _fontSizeOf(node, theme),
  );
}

/// What a heading is sized and weighted at.
///
/// Exactly what AppFlowy's own `defaultTextStyle` produces — this is a move,
/// not a restyle. It is taken over so that [_checkedLineStyle] can read a
/// heading's size from the same table rather than from a copy of it, which is
/// what keeps the stroke on an H1 the same weight as the stroke on a
/// sentence.
///
/// The numbers are `noteHeadingSizes` (`../note_text_styles.dart`), which a
/// card reads the same table for and renders at its own body size, so the
/// two cannot drift into styling one note two ways. The editor asks for them
/// at [noteBodyReferenceSize], which is the size it draws body text at, so
/// nothing here moves by a pixel.
TextStyle noteHeadingTextStyle(int level) =>
    noteHeadingStyleFor(level, bodyFontSize: noteBodyReferenceSize);

/// How big one character of the note's body is.
///
/// **Read through a `BuildContext`, or it is a guess.** `ThemeData.textTheme`
/// carries only colours until `Theme.of` has localised it against the script
/// — the sizes and the line heights are the typography's geometry and are
/// merged in there — so a `ThemeData` built by calling `AppTheme.light()`
/// directly answers null here and takes the fallback. The fallback is
/// Material's own body size, so it agrees with what the app resolves; a test
/// that measures the rendered text has to take its theme from a context all
/// the same.
double noteBodyFontSize(ThemeData theme) =>
    theme.textTheme.bodyLarge?.fontSize ?? 16;

double _fontSizeOf(Node node, ThemeData theme) {
  if (node.type != HeadingBlockKeys.type) return noteBodyFontSize(theme);
  final level = node.attributes[HeadingBlockKeys.level];
  return noteHeadingSize(level is int ? level : 1);
}

/// How tall one line of the note's body is, leading included.
///
/// The line *box* rather than the font size: [noteEditorStyle] applies the
/// text style's height to the first ascent and the last descent, so this is
/// what every body line measures, wrapped or not — and it is stated at
/// [noteBodyLineHeightRatio] rather than read back off the theme, which
/// would answer Material's document pitch and not the note's.
///
/// Nothing in the editor is laid out *from* it: a control beside a line is
/// sized to its own glyph and the row it stands in is
/// [noteBoxedLineMinHeight]. This is the answer to "how tall is a line",
/// for whatever has to measure against one.
double noteBodyLineHeight(ThemeData theme) =>
    noteBodyFontSize(theme) * noteBodyLineHeightRatio;

/// Every line of a note, with what the checklist puts around it.
///
/// The `blockWrapper` `AppFlowyEditor` applies around each top-level block,
/// which is the one hook that reaches a whole row: the section's header, the
/// copy of a parent whose child has sunk away from it, the inset a nested
/// line reads at, and the dim over a ticked one. Each of those is about the
/// row rather than about the words in it — a colour set through the text
/// style would leave a ticked item with a full-strength checkbox and a
/// full-strength bullet beside faded words.
///
/// **The drawn rows go inside the wrapper of the line they head**, not in
/// among the page's own items: the editor maps the scroll list's item
/// indices onto the document root's children one for one when it works out
/// which lines are on screen, so a row inserted there degrades the caret
/// (`widgets/drawn_rows.dart`).
///
/// **A line with a box in front of it stands in a row, not in a line box.**
/// [noteBoxedLineMinHeight] is applied here rather than inside the gutter,
/// because the gutter rides in the block's own `actionTrailingBuilder` slot
/// and a minimum set there would move the box and leave the line where it
/// was. It is what makes a 24dp glyph legal beside a 20dp line of text —
/// take it away and a run of ticked items reads as a stack of touching
/// boxes. A line the mode gives no box gets no row either: a node with no
/// delta draws nothing, and a 48dp gap is not nothing.
///
/// **It listens to the node and to [section].** The wrapper is applied
/// outside the `ChangeNotifierProvider<Node>` every block is built inside, so
/// a tick that notified only its own line would repaint that line's box and
/// leave every other line's header, copy and inset as they were
/// (`frontend/doc/architecture/editor-screen.md`).
BlockComponentWrapper noteLineWrapper({required CheckedSection section}) {
  return (context, {required node, required child}) =>
      _NoteLine(node: node, section: section, child: child);
}

class _NoteLine extends StatelessWidget {
  const _NoteLine({
    required this.node,
    required this.section,
    required this.child,
  });

  final Node node;
  final CheckedSection section;
  final Widget child;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([node, section]),
    // Built once and handed through: what is around a line changes far more
    // often than the line does.
    child: child,
    builder: (context, child) => _rowsAround(context, child!),
  );

  /// The row that adds a line, the row the line stands in, and the row that
  /// adds a line again — in that order.
  ///
  /// **[NoteLineRow] is the slot the line occupies, and only that.** A drag
  /// stacks every unit it could land between from the height of that row
  /// ([NoteLineRow.around], `line_reorder_controller.dart`), so a control
  /// drawn inside it makes the line measure taller than a line and the drop
  /// lands a slot out. The header and the copy of a parent are inside it and
  /// stay there: both belong to a ticked line, and a ticked line is not one
  /// a drag ever measures. [AddListItemRow] follows an *unticked* one, so it
  /// stands outside.
  ///
  /// The slots are always there, and empty rather than absent when there is
  /// nothing to put in them: a widget that comes and goes takes the
  /// subtree's element with it, and a zero-size box costs a layout and
  /// nothing else. A ticked line under a collapsed section fills none of the
  /// inner three and its header still stands, and so does the row that adds
  /// a line where the collapsed section is the whole note.
  ///
  /// **[AddListItemRow] has two slots because it stands in two places**: at
  /// the end of the unticked run, and above the checked section's header
  /// where the note has no unticked line for it to follow. A note with no
  /// line at all has no wrapper to ride and the screen draws it
  /// (`note_editor_screen.dart`).
  Widget _rowsAround(BuildContext context, Widget block) {
    if (!ChecklistView.showsCheckboxes(node)) return NoteLineRow(child: block);
    final editorState = context.read<EditorState>();
    final order = ChecklistOrder(node.parent?.children ?? [node]);
    final ticked = ChecklistView.isChecked(node);
    final folded = ticked && section.isCollapsed;
    final header = order.headsTheCheckedSection(node)
        ? CheckedSectionHeader(
            count: order.ticked.length,
            collapsed: section.isCollapsed,
            onToggle: section.toggle,
          )
        : null;
    final drawnParent = folded ? null : order.drawnParentFor(node);
    // Absent on a note this device may not write and on one in the trash,
    // the way the drag handle is: a control whose only purpose is to add is
    // a control that lies when it cannot.
    final row = editorState.editable
        ? AddListItemRow(
            onTap: () => unawaited(ChecklistView(editorState).addItem()),
          )
        : null;
    final above = order.unticked.isEmpty && header != null ? row : null;
    final below =
        order.unticked.isNotEmpty && identical(order.unticked.last, node)
        ? row
        : null;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        above ?? _nothing,
        NoteLineRow(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              header ?? _nothing,
              drawnParent == null
                  ? _nothing
                  : _inARow(DuplicatedParentLine(parent: drawnParent)),
              folded
                  ? _nothing
                  : Padding(
                      padding: EdgeInsets.only(
                        left: ChecklistOrder.isIndented(node)
                            ? NoteLineGutter.indentStep
                            : 0,
                      ),
                      child: Opacity(
                        opacity: ticked ? AppTheme.checkedLineOpacity : 1.0,
                        child: _lineTakesABox(node)
                            ? _inARow(_theLineAndItsClear(block))
                            : block,
                      ),
                    ),
            ],
          ),
        ),
        below ?? _nothing,
      ],
    );
  }

  /// An empty slot: a zero-size box costs a layout and nothing else, where a
  /// widget that came and went would take the subtree's element with it.
  static const _nothing = SizedBox.shrink();

  /// The line, and the control that takes it away at the note's right edge.
  ///
  /// A [Row] inside the line's own row rather than a slot in the gutter: the
  /// gutter rides in the block's `actionTrailingBuilder`, which is a slot in
  /// front of the block, and nothing put there can reach the other end of
  /// the line ([NoteLineClear]). Its children start at the top for the
  /// reason the gutter's do — a line that wraps keeps one control beside its
  /// first visual line rather than a centred one beside its middle.
  Widget _theLineAndItsClear(Widget block) => Row(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Expanded(child: block),
      NoteLineClear(node: node),
    ],
  );

  /// [row] standing in a checklist row: [noteBoxedLineMinHeight] at the
  /// least, its content centred while it is shorter than that, and growing
  /// with its text past it.
  ///
  /// **A `heightFactor`, because the note's rows have no height to fill.**
  /// Every line renders in a `ScrollablePositionedList`, which hands its
  /// items an unbounded height, and an alignment with nothing to shrink-wrap
  /// resolves to infinity there. The factor pins the box to the child's own
  /// height first, so the minimum is the only thing that raises it.
  Widget _inARow(Widget row) => ConstrainedBox(
    constraints: const BoxConstraints(minHeight: noteBoxedLineMinHeight),
    child: Align(heightFactor: 1, child: row),
  );
}

/// What a note's editor answers a typed character with.
///
/// **An allow-list, and deliberately not a deny-list.** What a note could
/// hold used to be AppFlowy's own set minus the four events that turn
/// brackets into a checkbox, so every event the package adds at the next
/// upgrade would arrive in a note without anybody choosing it — which is the
/// failure this list exists to correct once. Google Keep renders no inline
/// markdown at all: `> `, `---`, `` ` ``, `**`, `*italic*`, `~~`, `# `,
/// `[text](url)`, `--`, `=>` and the slash menu all leave their characters
/// exactly as they were typed, because none of them is named here.
///
/// **`#` is the one exception, and it is Keep's own**: it opens the label
/// picker (`domain/label_hashtag.dart`), which reads the caret rather than a
/// shortcut — so dropping `formatSignToHeading` is all it needed, and it
/// settles a real conflict, since the very next space used to convert the
/// line to a heading underneath the open picker.
///
/// What is left is return, and the list marker's own two automatic edits
/// (`marker_typing.dart`). [marker] holds the pending edit the backspace
/// after one takes back, so the events are built from it rather than being
/// constants.
List<CharacterShortcutEvent> noteCharacterShortcutEvents(MarkerTyping marker) {
  return [
    // '\n' — first match wins, and a marked line is continued rather than
    // merely split.
    marker.continuation,
    insertNewLineAfterHeading,
    insertNewLine,

    // ' '
    marker.transform,
  ];
}

/// What a note's editor answers a keyboard command with.
///
/// **A deny-list over AppFlowy's own, and this one stays one**: forty
/// navigation, deletion and clipboard commands named one by one would drift
/// the other way. What it removes is short — a shortcut may exist only for
/// something the toolbar also offers.
///
/// Gone: the todo toggle, highlight, strikethrough, code, the link *menu*,
/// the table commands, and H3. Gone too are indent and outdent, which make
/// node depth: nesting here is the drag handle moved sideways and it is an
/// attribute, not a level in the tree
/// (`doc/adr/0007-checklists-are-a-view.md`).
///
/// **Links survive.** Keep renders a pasted URL as a link and opens it, so
/// `openInlineLinkCommand` and `openLinksCommand` stay, and so does the
/// `href` `pasteCommand` gives a pasted URL. Only making a link from a
/// selection with a keyboard shortcut goes, which Keep has no equivalent
/// for.
///
/// [marker]'s own backspace goes in front of the packaged one, so a marker
/// an automatic edit just wrote is taken back whole rather than a character
/// at a time.
List<CommandShortcutEvent> noteCommandShortcutEvents(MarkerTyping marker) {
  return [
    marker.undoCommand,
    for (final event in standardCommandShortcutEvents)
      if (!_makesMarkupNoButtonOffers.contains(event) &&
          event.key != _headingThreeKey)
        event,
  ];
}

final _makesMarkupNoButtonOffers = [
  toggleTodoListCommand,
  toggleHighlightCommand,
  toggleStrikethroughCommand,
  toggleCodeCommand,
  showLinkMenuCommand,
  ...tableCommands,
  indentCommand,
  outdentCommand,
];

/// `toggleH3` by its key, because the package does not export it.
///
/// The four heading toggles reach `standardCommandShortcutEvents` through a
/// `toggleHeadingCommands` list that is not public API either, so there is no
/// instance to compare against. H1, H2 and body each have a toolbar button
/// and stay; H3 has none. `note_editor_style_test.dart` reads the difference
/// between the two lists, which is what catches this key going stale.
const _headingThreeKey = 'toggle into Heading 3';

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
