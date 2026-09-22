import 'package:keepclone/core/core_bindings.dart';

/// Notes as a test writes them.
///
/// Not a fake — the core's own value classes, with the twelve required
/// fields of [Note] defaulted so a test that cares about the body says
/// only that. It is shared across this slice's tests because a note
/// built two ways is two tests disagreeing about what the core answers.

/// A note whose body is `text`, split at `\n` into unstyled lines.
Note noteSaying(
  String text, {
  String title = '',
  List<String> labels = const [],
  bool pinned = false,
  bool archived = false,
  bool canUndo = false,
  bool canRedo = false,
  int view = 0,
}) => noteOfLines(
  [for (final line in text.split('\n')) lineSaying(line)],
  title: title,
  labels: labels,
  pinned: pinned,
  archived: archived,
  canUndo: canUndo,
  canRedo: canRedo,
  view: view,
);

Note noteOfLines(
  List<Line> lines, {
  String title = '',
  List<String> labels = const [],
  bool pinned = false,
  bool archived = false,
  bool canUndo = false,
  bool canRedo = false,
  int view = 0,
}) => Note(
  view: view,
  title: title,
  lines: lines,
  labels: labels,
  attachments: const [],
  showsCheckboxes: false,
  uncheckedRows: const [],
  checkedRows: const [],
  pinned: pinned,
  archived: archived,
  canUndo: canUndo,
  canRedo: canRedo,
);

Line lineSaying(
  String text, {
  Heading heading = Heading.none,
  bool bold = false,
  bool italic = false,
  bool underline = false,
}) => Line(
  spans: [spanSaying(text, bold: bold, italic: italic, underline: underline)],
  heading: heading,
  checked: false,
  indented: false,
);

Line lineOfSpans(List<Span> spans, {Heading heading = Heading.none}) =>
    Line(spans: spans, heading: heading, checked: false, indented: false);

Span spanSaying(
  String text, {
  bool bold = false,
  bool italic = false,
  bool underline = false,
}) => Span(text: text, bold: bold, italic: italic, underline: underline);
