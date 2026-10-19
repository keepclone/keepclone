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
  int? trashedAt,
  int? updatedAt,
  bool canUndo = false,
  bool canRedo = false,
  int view = 0,
  List<CardAttachment> attachments = const [],
  NoteColour? colour,
  CopyNotice? copyNotice,
}) => noteOfLines(
  [for (final line in text.split('\n')) lineSaying(line)],
  title: title,
  labels: labels,
  attachments: attachments,
  pinned: pinned,
  archived: archived,
  trashedAt: trashedAt,
  updatedAt: updatedAt,
  canUndo: canUndo,
  canRedo: canRedo,
  view: view,
  colour: colour,
  copyNotice: copyNotice,
);

Note noteOfLines(
  List<Line> lines, {
  String title = '',
  List<String> labels = const [],
  List<CardAttachment> attachments = const [],
  bool pinned = false,
  bool archived = false,
  int? trashedAt,
  int? updatedAt,
  bool canUndo = false,
  bool canRedo = false,
  int view = 0,
  bool showsCheckboxes = false,
  List<ChecklistRow> uncheckedRows = const [],
  List<ChecklistRow> checkedRows = const [],
  NoteColour? colour,
  CopyNotice? copyNotice,
}) => Note(
  view: view,
  title: title,
  lines: lines,
  labels: labels,
  attachments: attachments,
  showsCheckboxes: showsCheckboxes,
  uncheckedRows: uncheckedRows,
  checkedRows: checkedRows,
  pinned: pinned,
  archived: archived,
  trashedAt: trashedAt,
  colour: colour,
  updatedAt: updatedAt,
  canUndo: canUndo,
  canRedo: canRedo,
  copyNotice: copyNotice,
);

/// A checklist as the core answers it: `lines` in text order, and the
/// two sections exactly as given — **never worked out from the lines**,
/// because a test that derived them would be the checklist rule the
/// shell may not hold, written a second time.
Note checklistOf(
  List<Line> lines, {
  required List<ChecklistRow> unchecked,
  List<ChecklistRow> checked = const [],
  String title = '',
  int? trashedAt,
  bool canUndo = false,
  int view = 0,
  NoteColour? colour,
}) => noteOfLines(
  lines,
  title: title,
  trashedAt: trashedAt,
  canUndo: canUndo,
  view: view,
  showsCheckboxes: true,
  uncheckedRows: unchecked,
  checkedRows: checked,
  colour: colour,
);

/// A picture on a note, at the shape its box is reserved in. The
/// delivery is `required` on the core's value; a test that is not about
/// the mark takes the one with none.
CardAttachment pictureOf(
  String hash, {
  int width = 400,
  int height = 300,
  Delivery delivery = Delivery.delivered,
}) => CardAttachment(
  hash: hash,
  mime: 'image/jpeg',
  isImage: true,
  width: width,
  height: height,
  delivery: delivery,
);

/// One row of a section: the line it names, the flat line it renders
/// under, and whether it is the greyed parent above ticked children.
/// Its id is the line's, unless the test moves lines under a row and
/// names it.
ChecklistRow rowOf(int line, {String? id, int? parent, bool context = false}) =>
    ChecklistRow(
      line: line,
      id: id ?? '$line',
      parent: parent,
      context: context,
    );

/// A line saying [text] in one span. An empty line has no spans, as the
/// core answers one (`fixtures/golden-path/trash.json`, `trashedNote`).
Line lineSaying(
  String text, {
  Heading heading = Heading.none,
  bool bold = false,
  bool italic = false,
  bool underline = false,
  bool checked = false,
  bool indented = false,
}) => Line(
  spans: [
    if (text.isNotEmpty)
      spanSaying(text, bold: bold, italic: italic, underline: underline),
  ],
  heading: heading,
  checked: checked,
  indented: indented,
);

Line lineOfSpans(
  List<Span> spans, {
  Heading heading = Heading.none,
  bool checked = false,
}) => Line(spans: spans, heading: heading, checked: checked, indented: false);

Span spanSaying(
  String text, {
  bool bold = false,
  bool italic = false,
  bool underline = false,
}) => Span(text: text, bold: bold, italic: italic, underline: underline);
