import 'package:appflowy_editor/appflowy_editor.dart';

import 'checklist_order.dart';
import 'checklist_view.dart';
import 'note_preview.dart';
import 'text_markup.dart';

/// What a card draws for [document], derived where the document is written
/// and stored beside it (`data/document_repository.dart`).
///
/// **One rule for every block: draw its text.** A node carrying a delta is a
/// line, whatever its type — a paragraph, a heading, or a node of a type the
/// editor no longer builds and renders through its error builder. A node
/// with no delta contributes nothing. A note carries no list blocks: `• `,
/// `- ` and `1. ` are characters in the line's own delta, so a marker
/// arrives in the preview without a rule of its own
/// (`presentation/note_editor/marker_typing.dart`).
///
/// **Two modes, because a checklist card is a different card.** With the
/// boxes off, every line in order. With them on, the unticked items only, in
/// the document order `ChecklistView` keeps — which is the note's own order,
/// so nothing here sorts — and the count of the ticked ones, whose text a
/// card never draws.
///
/// **The bound is applied here**, because no card can show more:
/// [previewMaxLines] lines in either mode, and each line cut to the
/// characters its own budget can wrap. That shrinks the column, the query,
/// the equality check, the metric's memo key and the shaping all at once.
///
/// Kept outside `EditorSession` since it only ever reads a [Document],
/// typically one deserialized without a live `EditorState`.
NotePreview notePreviewOf(Document document) {
  final root = document.root;
  final lines = _linesUnder(root).toList(growable: false);
  return ChecklistView.showsCheckboxes(root)
      ? _checklistPreview(lines)
      : _textPreview(lines);
}

/// Every line of the document, depth first, in the order it reads.
Iterable<Node> _linesUnder(Node node) sync* {
  if (node.delta != null) yield node;
  for (final child in node.children) {
    yield* _linesUnder(child);
  }
}

/// Every line, with the blank ones at either end dropped.
///
/// **An interior blank line survives**, spends one of the ten and renders as
/// a blank line, which is what the editor shows. One at the top or the
/// bottom is whitespace the writer left behind, and the old projection
/// trimmed it too.
NotePreview _textPreview(List<Node> lines) {
  final body = _withoutBlankEnds(lines);
  final stored = <PreviewLine>[];
  var budget = previewMaxLines * previewCharsPerLine;
  var truncated = false;
  for (final node in body) {
    if (stored.length == previewMaxLines || budget <= 0) {
      truncated = true;
      break;
    }
    final line = _lineOf(node, budget: budget);
    budget -= line.text.length;
    stored.add(line);
  }
  return NotePreview.of(lines: stored, truncated: truncated);
}

/// The unticked items a card draws, and how many are ticked.
///
/// An empty item takes no row: there is nothing to read beside its box, and
/// Keep draws none either. A ticked one is not drawn at all, so its text
/// never reaches the column.
NotePreview _checklistPreview(List<Node> lines) {
  final stored = <PreviewLine>[];
  var ticked = 0;
  var truncated = false;
  for (final node in lines) {
    if (ChecklistView.isChecked(node)) {
      ticked++;
      continue;
    }
    if (node.delta!.toPlainText().isEmpty) continue;
    if (stored.length == previewMaxLines) {
      truncated = true;
      continue;
    }
    stored.add(
      _lineOf(node, budget: previewItemMaxLines * previewCharsPerLine),
    );
  }
  return NotePreview.of(
    lines: stored,
    showsCheckboxes: true,
    tickedCount: ticked,
    truncated: truncated,
  );
}

List<Node> _withoutBlankEnds(List<Node> lines) {
  var first = 0;
  var last = lines.length - 1;
  while (first <= last && lines[first].delta!.toPlainText().isEmpty) {
    first++;
  }
  while (last >= first && lines[last].delta!.toPlainText().isEmpty) {
    last--;
  }
  return lines.sublist(first, last + 1);
}

/// One line, cut to [budget] characters.
///
/// A cut appends `…` to the run it cut, so a card says "there is more"
/// whether the text ran out of budget or ran out of lines.
PreviewLine _lineOf(Node node, {required int budget}) {
  return PreviewLine(
    runs: _runsOf(node.delta!, budget: budget),
    headingLevel: _headingLevelOf(node),
    indented: ChecklistOrder.isIndented(node),
  );
}

/// The line's level when it is a heading, and null when it is anything else.
///
/// A heading with no level readable on it is level one, which is what the
/// editor renders such a node at (`note_editor_style.dart`).
int? _headingLevelOf(Node node) {
  if (node.type != HeadingBlockKeys.type) return null;
  final level = node.attributes[HeadingBlockKeys.level];
  return level is int ? level : 1;
}

/// The delta's text as runs of one style each, adjacent ones merged.
///
/// A delta fragments on every edit, so a sentence typed in one go can arrive
/// as a dozen operations; merging here keeps the stored form small and the
/// span tree a card builds from it shallow.
List<PreviewRun> _runsOf(Delta delta, {required int budget}) {
  final runs = <PreviewRun>[];
  var left = budget;
  for (final operation in delta) {
    if (operation is! TextInsert || operation.text.isEmpty) continue;
    if (left <= 0) break;
    final attributes = operation.attributes;
    final cut = operation.text.length > left;
    final run = PreviewRun(
      cut
          ? '${operation.text.substring(0, left).trimRight()}…'
          : operation.text,
      bold: attributes?[CharacterStyle.bold.attribute] == true,
      italic: attributes?[CharacterStyle.italic.attribute] == true,
      underline: attributes?[CharacterStyle.underline.attribute] == true,
    );
    left -= operation.text.length;
    final previous = runs.isEmpty ? null : runs.last;
    if (previous != null && previous.styledLike(run)) {
      runs[runs.length - 1] = PreviewRun(
        '${previous.text}${run.text}',
        bold: run.bold,
        italic: run.italic,
        underline: run.underline,
      );
    } else {
      runs.add(run);
    }
  }
  return runs;
}
