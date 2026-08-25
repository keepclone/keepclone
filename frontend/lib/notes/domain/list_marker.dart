/// The marker at the start of a note's line — as arithmetic over strings,
/// with no editor beneath it.
///
/// **Keep's list marker is text, not a block type.** A line typed `* ` reads
/// `• ` from then on, a line typed `- ` keeps its dash, and a line typed
/// `1. ` keeps its number: in every case the characters are in the line's own
/// delta, so they copy with the text, land in a card's preview, and are
/// struck by a tick in the same run as the words
/// (`doc/adr/0006-appflowy-editor-stays.md`).
///
/// Three things follow, and all three are here: what a marker is, what the
/// marker after one is, and which run of lines a renumber walks.
/// `presentation/note_editor/marker_typing.dart` is what writes any of it.
///
/// **Nothing here renumbers a note.** A shift is asked for once, by the
/// automatic edit that causes it; once that edit is committed the markers are
/// only text, and deleting a line out of the middle of a numbered list leaves
/// the gap — which is what Keep does.
class ListMarker {
  const ListMarker._(this.text, [this.number]);

  /// Keep's own bullet, and the only glyph a typed character becomes.
  static const bullet = ListMarker._('• ');

  /// A dash, which is **not** transformed: a line typed with one keeps it,
  /// and is a marked line all the same.
  static const dash = ListMarker._('- ');

  /// The one character a typed space rewrites, and only at the start of a
  /// line: `-` and `1.` are left exactly as they were typed.
  static const asterisk = '*';

  /// The marker a numbered line counting at [number] reads.
  static ListMarker numbered(int number) => ListMarker._('$number. ', number);

  static final _numbered = RegExp(r'^(\d+)\. ');

  /// The characters the marker is, its trailing space included.
  ///
  /// Read off the line rather than rebuilt from [number], so a line typed
  /// `007. ` reports the five characters it actually carries.
  final String text;

  /// What a numbered marker counts at, and null on the ones that count
  /// nothing.
  final int? number;

  /// The marker [line] begins with, or null where it begins with none.
  ///
  /// A marker is the glyph *and* the space after it. `-` on its own is not
  /// one, and neither is `1.`: the space is what the reader sees between the
  /// marker and the words.
  static ListMarker? of(String line) {
    if (line.startsWith(bullet.text)) return bullet;
    if (line.startsWith(dash.text)) return dash;
    final match = _numbered.firstMatch(line);
    if (match == null) return null;
    final number = int.tryParse(match.group(1)!);
    return number == null ? null : ListMarker._(match.group(0)!, number);
  }

  /// Whether the space just typed after [textBeforeTheCaret] transforms it
  /// into [bullet].
  ///
  /// The whole of the line up to the caret has to be the asterisk: `a* ` is
  /// two words and a star, not a list.
  static bool transforms(String textBeforeTheCaret) =>
      textBeforeTheCaret == asterisk;

  /// The numbered markers of the run at the head of [lines].
  ///
  /// Every consecutive line carrying a numbered marker, stopping at the first
  /// one that does not — which is exactly how far an automatic edit's
  /// renumbering reaches.
  static List<ListMarker> numberedRunIn(Iterable<String> lines) {
    final run = <ListMarker>[];
    for (final line in lines) {
      final marker = of(line);
      if (marker == null || !marker.isNumbered) break;
      run.add(marker);
    }
    return run;
  }

  bool get isNumbered => number != null;

  /// The marker the line after one carrying this reads: the next number, or
  /// the same glyph again.
  ListMarker get next => shiftedBy(1);

  /// This marker counted [by] further on.
  ///
  /// A bullet and a dash count nothing, so they are their own shift — which
  /// is what lets one rule cover all three kinds of marker.
  ListMarker shiftedBy(int by) =>
      number == null ? this : numbered(number! + by);
}
