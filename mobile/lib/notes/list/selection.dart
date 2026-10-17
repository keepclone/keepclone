import 'package:flutter/foundation.dart';

import '../../core/core_bindings.dart';

/// Which notes a person has selected on the list, by id.
///
/// **Ids, never cards.** A note another device edits arrives as a new
/// `Card` under the same id, and a set of cards would hold the old one.
///
/// **Selecting is the set being non-empty**, not a flag beside it, so
/// the two can never disagree: deselecting the last note is what leaves
/// the mode, and so is a prune that empties the set.
class NotesSelection extends ChangeNotifier {
  Set<String> _ids = const {};

  var _changesByPerson = 0;

  /// The selected ids, unmodifiable.
  Set<String> get ids => _ids;

  bool get isSelecting => _ids.isNotEmpty;

  int get count => _ids.length;

  /// How many times the person has changed the selection: a [select],
  /// [toggle] or [clear] that changed it. A prune ([keepOnly]) and a
  /// hold ([holdOnly]) are not counted: they are the list's doing.
  ///
  /// Read before a run and again after it, it says whether the person
  /// touched the selection while the run was out.
  int get changesByPerson => _changesByPerson;

  bool contains(String noteId) => _ids.contains(noteId);

  /// Adds [noteId]: the long press that starts a selection or adds to
  /// one. A long press never deselects — a tap does.
  void select(String noteId) => _changeByPerson({..._ids, noteId});

  /// Adds [noteId], or takes it out if it is already in.
  void toggle(String noteId) {
    final next = {..._ids};
    if (!next.remove(noteId)) next.add(noteId);
    _changeByPerson(next);
  }

  /// Leaves the mode: the close control and the system back.
  void clear() => _changeByPerson(const {});

  /// Holds exactly [noteIds] — what a run that was partly refused leaves
  /// behind, so the person can try those again. A clean archive holds
  /// its refused notes too, which are none, and that ends the mode
  /// without counting as the person's. The caller holds them only when
  /// [changesByPerson] has not moved since the run began: a selection
  /// the person cleared or changed meanwhile is theirs.
  void holdOnly(Iterable<String> noteIds) => _replace({...noteIds});

  /// Drops every selected id the view no longer holds.
  ///
  /// Called on every redraw with the ids the view answered, which is what
  /// ends the mode after a trash, or an archive outside a label's view:
  /// the notes leave the view, they leave the selection, and an empty
  /// selection is not selecting.
  void keepOnly(Iterable<String> visibleNoteIds) {
    if (_ids.isEmpty) return;
    final visible = visibleNoteIds.toSet();
    final kept = _ids.where(visible.contains).toSet();
    if (kept.length == _ids.length) return;
    _replace(kept);
  }

  /// Counted before the listeners hear of it, so one that reads
  /// [changesByPerson] reads this change in it.
  void _changeByPerson(Set<String> next) {
    if (setEquals(next, _ids)) return;
    _changesByPerson++;
    _replace(next);
  }

  void _replace(Set<String> next) {
    if (setEquals(next, _ids)) return;
    _ids = Set.unmodifiable(next);
    notifyListeners();
  }
}

/// Whether the pin control unpins: true only when every selected card is
/// already pinned.
///
/// **The one place a card's own `pinned` is read**, as
/// [selectedChangedBy] is for `archived`. The list's sections
/// come from `pinned_count` and never from here; what this answers is
/// which value a press sets. Pin sets a value over the whole selection
/// rather than toggling each note, so a mixed selection pins everything
/// — ten toggles would invert each note instead of doing what was
/// pressed, which is Keep's behaviour and the frontend's.
bool everySelectedIsPinned(List<Card> cards, Set<String> selected) {
  final chosen = cards.where((card) => selected.contains(card.id));
  return chosen.isNotEmpty && chosen.every((card) => card.pinned);
}

/// The selected notes a press setting [archived] would change: those
/// whose card says the other thing.
///
/// Read from a card's own `archived`, and only for what a label view's
/// bar offers and what each of its two actions acts on — a selection
/// there can hold live and archived notes at once. Where the Archive
/// section starts is `archived_count`'s, never this.
List<String> selectedChangedBy(
  List<Card> cards,
  Set<String> selected, {
  required bool archived,
}) => [
  for (final card in cards)
    if (selected.contains(card.id) && card.archived != archived) card.id,
];

/// The colour every selected card wears, or null when they disagree or
/// wear none — which the colour sheet shows as `Default` ticked.
///
/// Only the sheet's tick is seeded from this; nothing is written from
/// it. Compared without regard to case for the reason the palette
/// matches that way: a note carrying a lower-case hex is wearing that
/// swatch, and the value is kept verbatim (ADR-0033).
String? sharedColourOf(List<Card> cards, Set<String> selected) {
  String? shared;
  var first = true;
  for (final card in cards.where((card) => selected.contains(card.id))) {
    final colour = card.colour?.toUpperCase();
    if (first) {
      shared = colour;
      first = false;
    } else if (colour != shared) {
      return null;
    }
  }
  return shared;
}
