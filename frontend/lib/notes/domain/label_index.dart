import '../../core/util/name_order.dart';
import 'label_entry.dart';

/// The account's whole label set, as one immutable value with synchronous
/// lookup.
///
/// Notes reference labels by id, and an id may be an alias for another entry,
/// so **every label comparison has to go through [resolve]**. Comparing a raw
/// id against a canonical one does not crash -- it silently misses notes,
/// which is worse (`doc/adr/0018-records-on-the-wire.md`).
///
/// A snapshot rather than a live query: the set is tiny, and holding it as a
/// value is what lets filtering and rendering be ordinary synchronous code
/// instead of an await inside a list builder.
///
/// **Every list of labels this returns is already in display order** -- by
/// name, folding case and accents (`core/util/name_order.dart`). No caller
/// sorts, and no caller should: label order is one rule, and a rule
/// re-decided at each list is a rule that drifts. The drawer, the labels
/// page, a note's card and the editor all read from here, which is why none
/// of them mentions ordering.
class LabelIndex {
  LabelIndex(Map<String, LabelEntry> entries)
    : _entries = Map.unmodifiable(entries);

  static final empty = LabelIndex(const {});

  final Map<String, LabelEntry> _entries;

  /// Terminal entries already found, which is the path compression ADR-0018
  /// asks for: alias chains are walked once per index, not once per lookup.
  /// It caches a pure function of immutable state, so the index stays a
  /// value despite it.
  final Map<String, LabelEntry?> _resolved = {};

  /// The chips already worked out, against the raw ids that produced them.
  ///
  /// [activeOf] runs once per card on every recompute of the notes list, and
  /// resolving, de-duplicating and sorting a handful of ids allocates a set,
  /// a list and a sorted copy each time. The answer is a pure function of
  /// this index, so it is remembered, for the same reason [_resolved] is.
  final Map<String, List<ActiveLabel>> _active = {};

  Iterable<LabelEntry> get entries => _entries.values;

  /// The entry an id ultimately refers to, following `merged` aliases.
  ///
  /// Returns null when the chain leaves what this device knows: an id absent
  /// from the set, or an alias pointing at one. That is a real state, not a
  /// bug -- a note can arrive before the labels record that explains it --
  /// and callers render nothing for it rather than failing.
  LabelEntry? resolve(String id) {
    if (_resolved.containsKey(id)) return _resolved[id];

    final visited = <String>{};
    var current = _entries[id];
    while (current is MergedLabel) {
      // A merge cycle needs two devices aliasing each into the other at the
      // same moment. Vanishingly rare, and cheap to refuse to hang on.
      if (!visited.add(current.id)) {
        current = null;
        break;
      }
      current = _entries[current.into];
    }

    _resolved[id] = current;
    return current;
  }

  /// The name to show for an id, or null when there is nothing to show --
  /// the entry is trashed, purged, or unknown here.
  String? nameOf(String id) {
    final entry = resolve(id);
    return entry is ActiveLabel ? entry.name : null;
  }

  /// The labels to render for a note, from the raw ids it references.
  ///
  /// A note's labels are a set -- nothing stores an order for them -- so
  /// name order is the only order there is. Aliases collapse, so a note
  /// holding two ids that resolve to the same entry shows one chip.
  /// Most notes carry none, and a card that asks for none should allocate
  /// nothing at all: the empty answer is a constant.
  List<ActiveLabel> activeOf(Iterable<String> labelIds) {
    if (labelIds.isEmpty) return const [];
    final key = _keyFor(labelIds);
    final remembered = _active[key];
    if (remembered != null) return remembered;
    final seen = <String>{};
    final result = <ActiveLabel>[];
    for (final id in labelIds) {
      final entry = resolve(id);
      if (entry is ActiveLabel && seen.add(entry.id)) result.add(entry);
    }
    final chips = _inDisplayOrder(result);
    _active[key] = chips;
    return chips;
  }

  /// Whether a note carrying [labelIds] references [labelId].
  ///
  /// Both sides are resolved. This is the comparison that fails silently if
  /// anyone skips it.
  ///
  /// A reference question, not a visibility one: a trashed label still
  /// matches the notes that carry it, which is what makes restoring it put
  /// the label back on exactly those notes. Whether the label is worth
  /// offering at all is [active]'s answer.
  bool carriesLabel(Iterable<String> labelIds, String labelId) =>
      idsResolvingTo(labelIds, labelId).isNotEmpty;

  /// Every raw id in [labelIds] that means [labelId].
  ///
  /// More than one when a note picked up both sides of a merge. Taking a
  /// label off a note has to remove all of them, or it comes straight back.
  List<String> idsResolvingTo(Iterable<String> labelIds, String labelId) {
    final target = resolve(labelId);
    if (target == null) return const [];
    return labelIds
        .where((id) => resolve(id)?.id == target.id)
        .toList(growable: false);
  }

  /// Labels the drawer and the pickers show.
  List<ActiveLabel> get active =>
      _inDisplayOrder(_entries.values.whereType<ActiveLabel>().toList());

  /// The labels a filter or a picker should offer for typed [query].
  ///
  /// Containment through [nameContains], so it folds case and accents the
  /// way [active] is ordered: a list that filtered on raw lower case while
  /// sorting on the fold would hide the entry typing the same text again
  /// would refuse to create. An empty query offers everything.
  List<ActiveLabel> matching(String query) => List.unmodifiable(
    active.where((label) => nameContains(label.name, query)),
  );

  /// The name a picker should offer to create for typed [query], or null
  /// when there is nothing to create.
  ///
  /// Null for an empty query, and null when an active label already answers
  /// to the name -- offering to create one that exists would mint nothing
  /// and confuse everything.
  ///
  /// A *trashed* label answering to it is deliberately not null: the entry
  /// is hidden, so [matching] offers no way to reach it, and creating the
  /// name restores it with the notes it carried
  /// ([LabelService.idForName]). What the user asked for either way is a
  /// label called this.
  ///
  /// The name comes back exactly as it was typed. Which entry it lands on is
  /// the label domain's decision, not the caller's.
  String? nameToCreate(String query) {
    final wanted = query.trim();
    if (wanted.isEmpty) return null;
    final taken = _entries.values.whereType<ActiveLabel>().any(
      (label) => namesMatch(label.name, wanted),
    );
    return taken ? null : wanted;
  }

  /// Labels in the trash, shown only on the label maintenance list.
  List<TrashedLabel> get trashed =>
      _inDisplayOrder(_entries.values.whereType<TrashedLabel>().toList());

  /// The single definition of how labels are ordered on screen.
  ///
  /// By name, through [compareNames], which folds case and accents -- so
  /// "Ärzte" sorts with "Arzt" rather than after "Zoo".
  static int _byName(LabelEntry a, LabelEntry b) =>
      compareNames(a.displayName ?? '', b.displayName ?? '');

  List<T> _inDisplayOrder<T extends LabelEntry>(List<T> labels) =>
      List.unmodifiable(labels..sort(_byName));

  /// The entry holding [name], whatever state it is in, or null.
  ///
  /// Names are unique among the entries a device shows, which is what lets
  /// typing an existing name reuse its id instead of minting a second one.
  /// Same name means [namesMatch] -- the rule the lists above are ordered
  /// by, so a typed name cannot sort as an existing label and still count as
  /// a new one.
  ///
  /// Entries with no name to show, merged and purged ones, answer to
  /// nothing: not even to the empty string.
  /// The ids as one string no other list of ids can produce.
  ///
  /// Length-prefixed rather than joined on a separator, because an id is
  /// whatever a record carries and a separator inside one would make two
  /// different notes share an answer.
  static String _keyFor(Iterable<String> labelIds) {
    final buffer = StringBuffer();
    for (final id in labelIds) {
      buffer
        ..write(id.length)
        ..write(':')
        ..write(id);
    }
    return buffer.toString();
  }

  LabelEntry? findByName(String name) {
    final wanted = name.trim();
    for (final entry in _entries.values) {
      final displayName = entry.displayName;
      if (displayName != null && namesMatch(displayName, wanted)) return entry;
    }
    return null;
  }
}
