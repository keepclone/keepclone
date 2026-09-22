import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import '../../core/core_bindings.dart';
import '../../core/core_client.dart';
import '../../core/core_views.dart';

/// Why the list could not be drawn, as far as a screen needs to know.
///
/// Three cases and no fourth, because a screen writes one sentence per
/// case and nothing the core answered is ever rendered. `NoSuchView` is
/// not among them: the view is re-opened and the person is shown
/// nothing.
enum NotesViewTrouble {
  /// The core would not open or read the view, and said why. The
  /// [OpenNotesView.refusal] carries the reason for a screen to switch
  /// on.
  refused,

  /// The actor is gone — a different thing from a refusal. Nothing
  /// answered at all.
  coreIsGone,
}

/// A half-open range of a view's positions.
@immutable
class ChangedRange {
  const ChangedRange(this.from, this.to);

  final int from;
  final int to;

  bool get isEmpty => to <= from;

  /// The range covering both, which is what a pause coalesces into.
  ///
  /// A union rather than a queue: `moved_range` already hands the shell
  /// at most one range per open view per command or pass, and two of
  /// them that have not been drained say the same thing as the range
  /// over them.
  ChangedRange union(ChangedRange other) =>
      ChangedRange(math.min(from, other.from), math.max(to, other.to));
}

/// The notes list's view of the account: one projection the core owns,
/// the cards that have arrived out of it, and where its pinned section
/// ends.
///
/// **It holds no rule.** Not the filter, not the sort, not the ordering,
/// not which notes the view contains and not where Pinned stops. Every
/// one of those is the core's, answered in four commands: `OpenView`,
/// `ViewCount`, `ViewWindow` and `CloseView`
/// (`core/doc/architecture/application-api.md`).
///
/// **The view id is the generation.** Every `await` is followed by a
/// check that the id captured before it is still the one this notifier
/// holds. A re-open after `NoSuchView` mints a new id and [dispose]
/// clears it, so the two defect shapes this repository keeps meeting —
/// a view closed while its window is in flight, and a newer range event
/// overtaking an older window answer — have one guard and no counter.
///
/// **Nothing infers a length.** `ViewCount` is re-read before every
/// window because it is the only statement of the new length: a changed
/// range runs over both the old and the new length, so its `to` may lie
/// past the new end.
///
/// **Being offline is not an error.** None of the four commands reaches
/// a server.
class OpenNotesView extends ChangeNotifier {
  OpenNotesView({required CoreClient core}) : _core = core;

  final CoreClient _core;

  /// The generation. Null before the view is open and after it is
  /// closed, which is what makes every post-`await` gate one comparison.
  String? _viewId;

  StreamSubscription<CoreEvent>? _following;

  List<Card> _cards = const [];

  int _pinnedCount = 0;

  /// The range that has arrived and not been drawn, unioned. Null when
  /// there is nothing outstanding.
  ChangedRange? _pending;

  var _draining = false;

  var _paused = false;

  var _opening = false;

  NotesViewTrouble? _trouble;

  Failure? _refusal;

  /// The cards the view has answered for, in the order it ordered them.
  List<Card> get cards => _cards;

  /// Where the pinned section ends, as the core counted it. Never
  /// derived from a card's own `pinned`, which a windowed shell has no
  /// business reading.
  int get pinnedCount => math.min(_pinnedCount, _cards.length);

  /// Whether a view is open, which is what separates "still loading"
  /// from "this account has no notes".
  bool get isOpen => _viewId != null;

  bool get isPaused => _paused;

  /// What went wrong, or null while nothing has.
  NotesViewTrouble? get trouble => _trouble;

  /// The reason the core gave, for a screen to switch on and answer with
  /// its own sentence. Null unless [trouble] is
  /// [NotesViewTrouble.refused].
  Failure? get refusal => _refusal;

  /// Opens a view under [sort] and draws it.
  ///
  /// The filter is the live notes and is not a parameter: the archive
  /// and the label views are sibling units', and each opens a view of
  /// its own.
  Future<void> open(ViewSort sort) async {
    if (_opening || _viewId != null) return;
    _opening = true;
    _sortOfRecord = sort;
    final String id;
    try {
      id = await _core.openView(sort: sort, filter: const ViewFilter.notes());
    } on CoreRefused catch (refused) {
      _opening = false;
      _stopWith(NotesViewTrouble.refused, refused.failure);
      return;
    } on Object {
      _opening = false;
      _stopWith(NotesViewTrouble.coreIsGone, null);
      return;
    }
    _opening = false;
    if (_disposed) {
      // The screen went while the open was in flight. Nobody else holds
      // this id, and there is no reaper: closing it here is the only
      // way it is ever closed.
      unawaited(_close(id));
      return;
    }
    _viewId = id;
    _following ??= _core.events.listen(_followed);
    _trouble = null;
    _refusal = null;
    await _redraw(ChangedRange(0, _beyondAnyLength), mayReopen: true);
  }

  /// Stops asking while another route is on top of the screen.
  ///
  /// Every keystroke in the editor reprojects this view and raises a
  /// changed range for a list nobody can see. Those are unioned into one
  /// pending range while paused and drained once on [resume], so the
  /// list is fresh the instant it is visible and asks nothing while it
  /// is not.
  void pause() => _paused = true;

  /// Draws whatever arrived while another route was on top.
  Future<void> resume() async {
    if (!_paused) return;
    _paused = false;
    await _drain();
  }

  /// Tries again after [trouble] — the whole of what a screen offers.
  Future<void> retry(ViewSort sort) async {
    if (_viewId != null) {
      _trouble = null;
      _refusal = null;
      _pending = const ChangedRange(0, _beyondAnyLength);
      await _drain();
      return;
    }
    await open(sort);
  }

  @override
  void dispose() {
    _disposed = true;
    unawaited(_following?.cancel());
    _following = null;
    final id = _viewId;
    // Cleared before the close is sent, so a second dispose closes
    // nothing and every answer still in flight fails its gate.
    _viewId = null;
    if (id != null) unawaited(_close(id));
    super.dispose();
  }

  var _disposed = false;

  void _followed(CoreEvent event) {
    if (event is! CoreEvent_ViewChanged) return;
    if (event.viewId != _viewId) return;
    final range = ChangedRange(event.from, event.to);
    _pending = _pending?.union(range) ?? range;
    unawaited(_drain());
  }

  /// Draws the pending range, and whatever arrived while it was drawn.
  ///
  /// One at a time: a second drain over the same range would send the
  /// same two commands twice and splice the older answer over the
  /// newer.
  Future<void> _drain() async {
    if (_draining) return;
    _draining = true;
    try {
      while (!_paused && !_disposed && _pending != null && _viewId != null) {
        final range = _pending!;
        _pending = null;
        await _redraw(range, mayReopen: true);
      }
    } finally {
      _draining = false;
    }
  }

  /// Re-reads the count, re-windows what the range names, and splices.
  ///
  /// [mayReopen] is false on the pass that follows a re-open, which is
  /// what stops a core that keeps answering `NoSuchView` from being
  /// asked forever.
  Future<void> _redraw(ChangedRange range, {required bool mayReopen}) async {
    final id = _viewId;
    if (id == null) return;

    final Reply_Counted counted;
    try {
      counted = await _core.viewCount(id);
    } on CoreRefused catch (refused) {
      await _recoverFrom(refused.failure, id, mayReopen: mayReopen);
      return;
    } on Object {
      _stopWith(NotesViewTrouble.coreIsGone, null);
      return;
    }
    if (!_stillHolds(id)) return;

    final window = _toFetch(range, count: counted.count);
    var fetched = const <Card>[];
    if (!window.isEmpty) {
      try {
        fetched = await _core.viewWindow(
          viewId: id,
          offset: window.from,
          count: window.to - window.from,
        );
      } on CoreRefused catch (refused) {
        await _recoverFrom(refused.failure, id, mayReopen: mayReopen);
        return;
      } on Object {
        _stopWith(NotesViewTrouble.coreIsGone, null);
        return;
      }
      if (!_stillHolds(id)) return;
    }

    _cards = _spliced(window.from, fetched, length: counted.count);
    _pinnedCount = counted.pinnedCount;
    _trouble = null;
    _refusal = null;
    notifyListeners();
  }

  /// Which positions actually have to come over the bridge.
  ///
  /// The range the core named, clamped to the length it just stated, and
  /// widened to cover every position the held list cannot answer for. A
  /// view that grew names its new positions, so the widening is a floor
  /// under the contract rather than a second reading of it — and without
  /// it a splice would leave a hole nothing would report.
  ChangedRange _toFetch(ChangedRange range, {required int count}) {
    var from = math.min(range.from, count);
    var to = math.min(range.to, count);
    if (from > _cards.length) from = _cards.length;
    if (count > _cards.length && to < count) to = count;
    return ChangedRange(from, to);
  }

  /// The list rebuilt to [length]: the fetched cards where they belong,
  /// and the ones already held everywhere else.
  ///
  /// Rebuilt from the core's count rather than edited in place, which is
  /// what makes a view that shrank drop the cards it left behind.
  List<Card> _spliced(int offset, List<Card> fetched, {required int length}) {
    final next = <Card>[];
    for (var index = 0; index < length; index++) {
      if (index >= offset && index < offset + fetched.length) {
        next.add(fetched[index - offset]);
        continue;
      }
      if (index < _cards.length) {
        next.add(_cards[index]);
        continue;
      }
      // Nothing answers for this position: the view moved between the
      // count and the window. The range that moved it is already on its
      // way, and a short list is better than a wrong one.
      break;
    }
    return next;
  }

  /// What a refusal on a count or a window means.
  ///
  /// `NoSuchView` is not an error the person sees: it says the core no
  /// longer holds this view — a second `Start`, or a hot restart against
  /// a live core — and there is one path for it because a dropped view
  /// and a hand-closed one answer alike.
  Future<void> _recoverFrom(
    Failure failure,
    String id, {
    required bool mayReopen,
  }) async {
    if (failure is! Failure_NoSuchView || !mayReopen) {
      // A second `NoSuchView` on the pass that followed a re-open is
      // where the recovery stops. Asking again is what would loop, and
      // an empty list that says nothing is worse than a sentence.
      _stopWith(NotesViewTrouble.refused, failure);
      return;
    }
    if (!_stillHolds(id)) return;
    final String reopened;
    try {
      reopened = await _core.openView(
        sort: _sortOfRecord,
        filter: const ViewFilter.notes(),
      );
    } on CoreRefused catch (refused) {
      _stopWith(NotesViewTrouble.refused, refused.failure);
      return;
    } on Object {
      _stopWith(NotesViewTrouble.coreIsGone, null);
      return;
    }
    if (!_stillHolds(id)) {
      unawaited(_close(reopened));
      return;
    }
    _viewId = reopened;
    _cards = const [];
    _pinnedCount = 0;
    await _redraw(const ChangedRange(0, _beyondAnyLength), mayReopen: false);
  }

  /// The sort the view was opened under, kept so a re-open is the same
  /// view and not a differently ordered one.
  ViewSort _sortOfRecord = const ViewSort.manual();

  /// Whether the id captured before an `await` is still the one held.
  ///
  /// The whole of the generation check: a `dispose` cleared it, and a
  /// re-open replaced it, so either answers false and the caller writes
  /// nothing.
  bool _stillHolds(String id) => !_disposed && _viewId == id;

  void _stopWith(NotesViewTrouble trouble, Failure? refusal) {
    if (_disposed) return;
    _trouble = trouble;
    _refusal = refusal;
    notifyListeners();
  }

  /// Closes a view and swallows what that answered.
  ///
  /// A view the core has already dropped answers `NoSuchView`, which is
  /// the outcome asked for; a core that is gone answers nothing at all.
  /// Neither is news to a screen that is going away.
  Future<void> _close(String id) async {
    try {
      await _core.closeView(id);
    } on Object {
      // Nothing to report and nobody to report it to.
    }
  }
}

/// Larger than any view a phone will hold, so the first draw asks for
/// every card without the shell claiming to know how many there are —
/// the count that comes back is what bounds it.
///
/// The window *shape* is kept in full: the refresh really does window
/// `from..to`, so the day the whole view stops being the right first
/// ask, this number becomes a page size and nothing else on the screen
/// changes (`mobile/doc/architecture/notes-list.md`).
const _beyondAnyLength = 1 << 30;
