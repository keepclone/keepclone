import 'dart:convert';

/// How many lines of a note are stored for its card, and therefore the most
/// any card can draw.
///
/// The list's own bound, applied at the write because an eleventh line can
/// never be reached: the notes list shows ten wrapped lines of a text note
/// and ten items of a checklist, and the trash shows fewer still.
const previewMaxLines = 10;

/// How many wrapped lines one checklist item may take before it ellipses.
///
/// Keep counts a checklist card's budget in items rather than in wrapped
/// lines: an item that wraps still spends one of the ten, and wraps to at
/// most this many.
const previewItemMaxLines = 3;

/// Roughly one wrapped line at the widest column this app renders, at
/// `bodyMedium`.
///
/// A **storage** bound, not the visible one. Fourteen logical pixels come to
/// roughly seven per character, so a single-column card on a maximised
/// desktop window fits around 270 characters on a line; 300 covers that with
/// room left over. It is the 3000 the plain-text projection used, divided
/// over the ten lines that bound it.
const previewCharsPerLine = 300;

/// A run of characters on a preview line, and the markup it carries.
///
/// The three styles the toolbar makes (`text_markup.dart`) and no others: a
/// paste can leave a link, a strike, code or a highlight behind, and a card
/// draws none of them.
class PreviewRun {
  const PreviewRun(
    this.text, {
    this.bold = false,
    this.italic = false,
    this.underline = false,
  });

  final String text;
  final bool bold;
  final bool italic;
  final bool underline;

  /// Whether [other] is styled the way this run is, so the two can be one
  /// run rather than two. A delta fragments on every edit, and the runs a
  /// preview stores are what a span tree is built from.
  bool styledLike(PreviewRun other) =>
      bold == other.bold &&
      italic == other.italic &&
      underline == other.underline;
}

/// One line of a preview: what it says, and what the line as a whole is.
///
/// [headingLevel] is null on a body line and the heading's own level
/// otherwise; a card renders it at the same ratio over body text the editor
/// does. [indented] is a checklist item nested under the one above it, which
/// is an attribute rather than a level in the tree
/// (`doc/adr/0007-checklists-are-a-view.md`).
class PreviewLine {
  const PreviewLine({
    this.runs = const [],
    this.headingLevel,
    this.indented = false,
  });

  final List<PreviewRun> runs;
  final int? headingLevel;
  final bool indented;

  /// The line without its markup, for a reader that wants the words only.
  String get text => [for (final run in runs) run.text].join();

  bool get isEmpty => text.isEmpty;
}

/// What a card draws for a note, derived when its document was written.
///
/// **Local, derived data, and never a note's content.** It is stored in the
/// `documents.preview` column, is not on `NoteSnapshot`, never crosses the
/// wire and changes no payload format (`doc/adr/0026-payload-format-
/// versioning.md`). The document is the note; this is a projection of it
/// that exists so a card can be drawn, and measured, without parsing one
/// (`frontend/doc/architecture/notes-list.md`).
///
/// **It decodes on demand.** `NoteRepository` builds one `NoteListItem` per
/// note on every emission of a watched query, and `documents` is written on
/// every editor transaction — so a 500-note account would decode 500
/// previews per keystroke if reading the column meant parsing it. What is
/// held is the column's own text; [lines] and the three flags beside it
/// parse it the first time something asks, which is the card the metric has
/// not already remembered. The cache is a pure function of immutable state,
/// the same licence `LabelIndex` takes for its resolved entries.
///
/// **Equality is the stored form's**, which is what keeps `NoteListItem`'s
/// equality a string compare and the metric's memo key cheap.
///
/// **The empty string is the only value the decoder answers for.** It is
/// what a note nobody has opened reads as, and what a document that would
/// not parse stores. Anything else that is not this format throws: there is
/// no install worth migrating, and the standing answer to a stored value
/// this build cannot read is to clear the app data
/// (`database/app_database.dart`).
class NotePreview {
  /// The value as the column holds it. Decodes when something asks.
  NotePreview.stored(this.stored) : _content = null;

  /// The value the projection and the tests build. Encodes eagerly, and
  /// keeps what it encoded, so nothing decodes it again.
  factory NotePreview.of({
    List<PreviewLine> lines = const [],
    bool showsCheckboxes = false,
    int tickedCount = 0,
    bool truncated = false,
  }) {
    final content = _Content(
      lines: List.unmodifiable(lines),
      showsCheckboxes: showsCheckboxes,
      tickedCount: tickedCount,
      truncated: truncated,
    );
    return NotePreview._(_encode(content), content);
  }

  NotePreview._(this.stored, this._content);

  /// A note nobody has opened, and what an unreadable document stores.
  static final empty = NotePreview.of();

  /// The encoded form, which is what the column holds and what equality is.
  final String stored;

  _Content? _content;

  _Content get _decoded => _content ??= _decode(stored);

  /// The lines a card draws, already bounded to what one can show.
  ///
  /// In checklist mode these are the unticked items only, in the note's own
  /// order; the ticked ones are [tickedCount] and are not drawn.
  List<PreviewLine> get lines => _decoded.lines;

  /// Whether the note is rendering its lines with checkboxes, so its card
  /// draws Keep's checklist card rather than a run of text.
  bool get showsCheckboxes => _decoded.showsCheckboxes;

  /// How many of the note's items are ticked, and zero on a text note.
  int get tickedCount => _decoded.tickedCount;

  /// Whether lines were dropped when this was derived, so a card can say
  /// there is more than it holds.
  bool get truncated => _decoded.truncated;

  /// The words, with the markup and the boxes left out.
  ///
  /// For a reader comparing what two versions of a note *say* rather than
  /// rendering either (`presentation/conflict_review/`).
  String get plainText => [for (final line in lines) line.text].join('\n');

  @override
  bool operator ==(Object other) =>
      identical(this, other) || other is NotePreview && other.stored == stored;

  @override
  int get hashCode => stored.hashCode;

  @override
  String toString() => 'NotePreview(${stored.length} characters)';
}

/// Everything the stored form carries, once it has been read.
class _Content {
  const _Content({
    required this.lines,
    required this.showsCheckboxes,
    required this.tickedCount,
    required this.truncated,
  });

  static const nothing = _Content(
    lines: [],
    showsCheckboxes: false,
    tickedCount: 0,
    truncated: false,
  );

  final List<PreviewLine> lines;
  final bool showsCheckboxes;
  final int tickedCount;
  final bool truncated;

  bool get isNothing =>
      lines.isEmpty && !showsCheckboxes && tickedCount == 0 && !truncated;
}

const _linesKey = 'lines';
const _runsKey = 'runs';
const _textKey = 'text';
const _boldKey = 'bold';
const _italicKey = 'italic';
const _underlineKey = 'underline';
const _headingKey = 'heading';
const _indentedKey = 'indented';
const _checkboxesKey = 'checkboxes';
const _tickedKey = 'ticked';
const _truncatedKey = 'truncated';

/// JSON, with everything that is at its default left out.
///
/// A preview that says nothing encodes as the empty string, which is what a
/// note nobody has opened already stored and what the column defaults to.
String _encode(_Content content) {
  if (content.isNothing) return '';
  return jsonEncode({
    if (content.lines.isNotEmpty)
      _linesKey: [
        for (final line in content.lines)
          {
            if (line.runs.isNotEmpty)
              _runsKey: [
                for (final run in line.runs)
                  {
                    _textKey: run.text,
                    if (run.bold) _boldKey: true,
                    if (run.italic) _italicKey: true,
                    if (run.underline) _underlineKey: true,
                  },
              ],
            if (line.headingLevel != null) _headingKey: line.headingLevel,
            if (line.indented) _indentedKey: true,
          },
      ],
    if (content.showsCheckboxes) _checkboxesKey: true,
    if (content.tickedCount > 0) _tickedKey: content.tickedCount,
    if (content.truncated) _truncatedKey: true,
  });
}

_Content _decode(String stored) {
  if (stored.isEmpty) return _Content.nothing;
  final json = jsonDecode(stored) as Map<String, Object?>;
  final lines = json[_linesKey] as List<Object?>? ?? const [];
  return _Content(
    lines: List.unmodifiable([for (final line in lines) _lineOf(line)]),
    showsCheckboxes: json[_checkboxesKey] == true,
    tickedCount: json[_tickedKey] as int? ?? 0,
    truncated: json[_truncatedKey] == true,
  );
}

PreviewLine _lineOf(Object? json) {
  final line = json as Map<String, Object?>;
  final runs = line[_runsKey] as List<Object?>? ?? const [];
  return PreviewLine(
    runs: List.unmodifiable([for (final run in runs) _runOf(run)]),
    headingLevel: line[_headingKey] as int?,
    indented: line[_indentedKey] == true,
  );
}

PreviewRun _runOf(Object? json) {
  final run = json as Map<String, Object?>;
  return PreviewRun(
    run[_textKey] as String,
    bold: run[_boldKey] == true,
    italic: run[_italicKey] == true,
    underline: run[_underlineKey] == true,
  );
}
