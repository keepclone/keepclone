import 'note_sort_direction.dart';
import 'note_sort_order.dart';

/// How this device has the notes list arranged: the order, the way that order
/// runs, and how many columns it draws.
///
/// One value rather than three answers, because the three do not resolve
/// apart: a direction only means something on the order beside it, and a
/// caller reading them one at a time is a caller that can pair `manual` with
/// a direction it does not have. Substituting the defaults happens here,
/// once, so nothing else has to decide what an absent preference means --
/// the same shape `ClientSettings` has over the account's settings row.
///
/// These describe the screen in front of the user rather than the account, so
/// they are stored per device and appear in no payload
/// (`frontend/doc/architecture/settings-and-bootstrap.md`).
class NotesListPreferences {
  const NotesListPreferences({
    required this.sortOrder,
    required this.sortDirection,
    required this.columnCount,
  });

  /// What the list opens on before anyone has chosen.
  ///
  /// Resolved rather than restated: it is what nothing stored reads as, so
  /// there is no second statement of the defaults that could disagree with
  /// [NotesListPreferences.fromStored].
  static final NotesListPreferences defaults =
      NotesListPreferences.fromStored();

  /// The order the app starts on: the one the user dragged the notes into
  /// (`doc/adr/0015-ordering-via-rank-strings.md`).
  static const NoteSortOrder defaultSortOrder = NoteSortOrder.manual;

  /// Two columns, which is what Keep opens a phone on.
  static const int defaultColumnCount = 2;

  /// The counts the list's column toggle offers, and therefore the only ones
  /// a stored count may be. A closed set for the reason
  /// `ClientSettings.trashWindowChoices` is one: there is then nothing to
  /// validate anywhere else, and no way to store a layout the pill could
  /// never get back out of.
  static const Set<int> columnCountChoices = {1, 2};

  final NoteSortOrder sortOrder;

  /// Which way [sortOrder] runs, always one it actually has: an order that is
  /// not reversible answers with its `naturalDirection` and nothing else.
  final NoteSortDirection sortDirection;

  final int columnCount;

  /// The values behind three stored strings, each of which may be absent or
  /// written by a build that offered something this one does not.
  ///
  /// Nothing here throws. A value this build cannot read degrades to the
  /// default, the way an unrecognised theme reads as "follow the system":
  /// a later release may add an order, and handing this one back its own
  /// database must open the list rather than refuse to.
  factory NotesListPreferences.fromStored({
    String? order,
    String? direction,
    String? columnCount,
  }) {
    final sortOrder = NoteSortOrder.values.firstWhere(
      (candidate) => candidate.name == order,
      orElse: () => defaultSortOrder,
    );
    return NotesListPreferences(
      sortOrder: sortOrder,
      sortDirection: _directionOn(sortOrder, direction),
      columnCount: _columnCountOf(columnCount),
    );
  }

  /// The direction [order] runs in, given what was stored against it.
  ///
  /// An order that is not reversible has one direction and the sheet offers
  /// no other, so a stored `descending` under `manual` -- a row left by a
  /// different order, or by a build that allowed it -- resolves to that
  /// order's natural direction rather than producing a query nobody can ask
  /// for (`notes/domain/note_sort_order.dart`).
  static NoteSortDirection _directionOn(NoteSortOrder order, String? stored) =>
      order.reversible
      ? NoteSortDirection.values.firstWhere(
          (candidate) => candidate.name == stored,
          orElse: () => order.naturalDirection,
        )
      : order.naturalDirection;

  static int _columnCountOf(String? stored) {
    final count = stored == null ? null : int.tryParse(stored);
    return count != null && columnCountChoices.contains(count)
        ? count
        : defaultColumnCount;
  }

  @override
  bool operator ==(Object other) =>
      other is NotesListPreferences &&
      other.sortOrder == sortOrder &&
      other.sortDirection == sortDirection &&
      other.columnCount == columnCount;

  @override
  int get hashCode => Object.hash(sortOrder, sortDirection, columnCount);
}
