import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:logging/logging.dart';

import '../../core/core_bindings.dart';
import '../../core/core_client.dart';
import '../../core/core_views.dart';

final _logger = Logger('OpenNotesView');

/// Why the list could not be drawn, as far as a screen needs to know.
///
/// Two cases and no third, because a screen writes one sentence per
/// case and nothing the core answered is ever rendered. `NoSuchView` is
/// not among them: the view is re-opened and the person is shown
/// nothing.
///
/// A trouble never takes the cards away: the [OpenNotesView.cards] last
/// drawn stay held, for a screen to keep showing under its sentence.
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

  /// Where the Archive section starts in the whole view the core
  /// counted: its count less its archived count. Kept as a position
  /// rather than a count from the end, because the held list can be
  /// shorter than the count.
  int _archiveStart = 0;

  /// The range that has arrived and not been drawn, unioned. Null when
  /// there is nothing outstanding.
  ChangedRange? _pending;

  /// The drain that is running, until its last check has found nothing
  /// left to draw. Null while no drain runs.
  Future<void>? _draining;

  var _pauses = 0;

  /// The open in flight, completing once it has drawn. Null once its
  /// `OpenView` has answered, and while no open is in flight.
  Future<void>? _opening;

  NotesViewTrouble? _trouble;

  Failure? _refusal;

  /// The cards the view has answered for, in the order it ordered them.
  List<Card> get cards => _cards;

  /// Where the pinned section ends, as the core counted it. Never
  /// derived from a card's own `pinned`, which a windowed shell has no
  /// business reading.
  int get pinnedCount => math.min(_pinnedCount, _cards.length);

  /// How many of the held cards stand in a label view's Archive section,
  /// as the core counted it: zero in every other view. Never derived
  /// from a card's own `archived`, for the reason [pinnedCount] is not.
  ///
  /// The section starts where the core's count puts it, clamped between
  /// the pinned section's end and the held list's: a list held short of
  /// the count (a view that moved between the count and the window)
  /// draws no Archive rather than live cards under it, until the range
  /// already on its way redraws it.
  int get archivedCount =>
      _cards.length - _archiveStart.clamp(pinnedCount, _cards.length);

  /// Whether a view is open, which is what separates "still loading"
  /// from "this account has no notes".
  bool get isOpen => _viewId != null;

  bool get isPaused => _pauses > 0;

  /// What went wrong, or null while nothing has.
  NotesViewTrouble? get trouble => _trouble;

  /// The reason the core gave, for a screen to switch on and answer with
  /// its own sentence. Null unless [trouble] is
  /// [NotesViewTrouble.refused].
  Failure? get refusal => _refusal;

  /// Opens a view under [sort] and [filter] and draws it.
  ///
  /// Both are recorded, so a view the core dropped is re-opened as the
  /// same view and a retry asks for the same one again. Which notes the
  /// filter admits and in what order the sort puts them are the core's.
  ///
  /// Completes once the first draw has landed, stopped with a [trouble]
  /// or been held by a pause; a view opened while paused is drawn when
  /// the last pause is lifted. The first draw goes through the same one
  /// drain as every later one, so a change that lands while it runs is
  /// drawn after it, for the range the change named.
  ///
  /// Called while an open is already in flight, it records the newer
  /// pair, leaves the send to the open in flight — which checks the
  /// record when its answer lands and asks again if it moved — and
  /// completes when that open does. Called on a view already open, it
  /// does nothing.
  Future<void> open(ViewSort sort, ViewFilter filter) async {
    if (_viewId != null) return;
    _sortOfRecord = sort;
    _filterOfRecord = filter;
    final inFlight = _opening;
    if (inFlight != null) return inFlight;
    final drawn = Completer<void>();
    _opening = drawn.future;
    try {
      await _openThenDraw();
    } finally {
      drawn.complete();
    }
  }

  /// Opens the view as recorded and draws it through [_drain].
  Future<void> _openThenDraw() async {
    final String? id;
    try {
      id = await _openAsRecorded();
    } finally {
      // Cleared once the open has answered, not once it has drawn: a
      // destination chosen during the first draw opens a view of its own.
      _opening = null;
    }
    if (id == null) return;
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
    _pending = const ChangedRange(0, _beyondAnyLength);
    await _drain();
  }

  /// Sends `OpenView` for the recorded pair until the answer that lands
  /// is for the pair still recorded, and answers its id — or null when
  /// the core refused or is gone, which [trouble] then says.
  ///
  /// A view opened for a pair that has since been replaced is closed at
  /// once: nothing will ever draw it, and nothing else knows its id.
  Future<String?> _openAsRecorded() async {
    while (true) {
      final sort = _sortOfRecord;
      final filter = _filterOfRecord;
      final String id;
      try {
        id = await _core.openView(sort: sort, filter: filter);
      } on CoreRefused catch (refused) {
        _stopWith(NotesViewTrouble.refused, refused.failure);
        return null;
      } on Object {
        _stopWith(NotesViewTrouble.coreIsGone, null);
        return null;
      }
      if (_disposed || (sort == _sortOfRecord && filter == _filterOfRecord)) {
        return id;
      }
      unawaited(_close(id));
    }
  }

  /// Closes the open view and opens another under [sort] and [filter]:
  /// a sort chosen, or a destination in the drawer.
  ///
  /// A view's sort and filter are fixed when it is opened, so there is
  /// no changing either in place. The id is cleared before anything is
  /// sent, which is what makes every answer still in flight for the old
  /// view fail its generation check — a window for the view just closed
  /// is dropped exactly as a re-open's is. The cards go with it, so
  /// nothing of the old view is drawn under the new one's title.
  Future<void> showAnother({
    required ViewSort sort,
    required ViewFilter filter,
  }) async {
    final closing = _viewId;
    _viewId = null;
    _cards = const [];
    _pinnedCount = 0;
    _archiveStart = 0;
    _pending = null;
    _trouble = null;
    _refusal = null;
    notifyListeners();
    if (closing != null) unawaited(_close(closing));
    await open(sort, filter);
  }

  /// Stops asking while another route is on top of the screen.
  ///
  /// Every keystroke in the editor reprojects this view and raises a
  /// changed range for a list nobody can see. Those are unioned into one
  /// pending range while paused and drained once on [resume], so the
  /// list is fresh the instant it is visible and asks nothing while it
  /// is not.
  ///
  /// Pauses nest: a batch run while a colour sheet's earlier run is
  /// still going is two pauses, and the list stays quiet until both have
  /// resumed. A flag would let the first run to finish drain in the
  /// middle of the second.
  void pause() => _pauses++;

  /// Draws whatever arrived while paused, once the last pause is lifted.
  Future<void> resume() async {
    if (_pauses == 0) return;
    _pauses--;
    if (_pauses > 0) return;
    await _drain();
  }

  /// Runs [elsewhere] — a route on top of the screen — with the view
  /// paused, and resumes it however that ends. Answers whether it ended
  /// without throwing, for the caller to say so.
  ///
  /// What was thrown is logged as `SEVERE` with its stack trace: a push
  /// throws only on a bug, and the caller's sentence is for the person,
  /// not for the developer who has to fix it.
  ///
  /// The resume is in a `finally`: pauses are counted, and one left
  /// standing by a route that threw would keep the view quiet for good.
  Future<bool> pausedDuring(Future<void> Function() elsewhere) async {
    pause();
    try {
      await elsewhere();
      return true;
    } on Object catch (error, stackTrace) {
      _logger.severe('a route over the list could not open', error, stackTrace);
      return false;
    } finally {
      await resume();
    }
  }

  /// Tries again after [trouble] — the whole of what a screen offers.
  Future<void> retry() async {
    if (_viewId != null) {
      _trouble = null;
      _refusal = null;
      _pending = const ChangedRange(0, _beyondAnyLength);
      await _drain();
      return;
    }
    await open(_sortOfRecord, _filterOfRecord);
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
  /// The one gate every draw goes through, the first included. One at a
  /// time: a second drain over the same range would send the same two
  /// commands twice. Called while a drain runs, it answers that drain's
  /// end, which is when the range just put into [_pending] has been
  /// drawn, stopped with a [trouble] or been held by a pause.
  ///
  /// The gate is taken before the loop and freed in the same step as the
  /// loop's last check, with no `await` between: a range that arrives
  /// after that check finds the gate free and starts a drain of its own.
  /// A drain with nothing to draw takes and frees it in one step.
  Future<void> _drain() async {
    final running = _draining;
    if (running != null) return running;
    final drained = Completer<void>();
    _draining = drained.future;
    try {
      while (_pauses == 0 &&
          !_disposed &&
          _pending != null &&
          _viewId != null) {
        final range = _pending!;
        _pending = null;
        await _redraw(range, mayReopen: true);
      }
    } finally {
      _draining = null;
      drained.complete();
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
    _archiveStart = counted.count - counted.archivedCount;
    _trouble = null;
    _refusal = null;
    notifyListeners();
  }

  /// Which positions actually have to come over the bridge.
  ///
  /// The range the core named, clamped to the length it just stated, and
  /// widened to cover every position the held list cannot answer for.
  ///
  /// The widening is what reads a failed view that grew: its update
  /// failed with one event over the cards it held, and the count after
  /// it walks every note and raises nothing, so notes added during the
  /// fault lie past every range the core named. Without it the list
  /// stays short and nothing would report the hole
  /// (`notes-list.md`, "A window shorter than its count needs no second
  /// read").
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
      // Nothing answers for this position: the view shrank between the
      // count and the window. A window stops at the view's new end, so
      // the list is never shorter than the view the window read. The
      // move raised a `ViewChanged` over both lengths, and its draw
      // re-reads the count and reads every position past this one; a
      // second read here would send what that draw sends
      // (`notes-list.md`, "A window shorter than its count needs no
      // second read").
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
  ///
  /// The cards and both section ends are kept until the re-opened view
  /// has answered. Its redraw asks for the whole view, so every position
  /// it answers for replaces what is held; a recovery that is refused,
  /// or finds the core gone, leaves the person the notes they had.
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
        filter: _filterOfRecord,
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
    await _redraw(const ChangedRange(0, _beyondAnyLength), mayReopen: false);
  }

  /// The sort and the filter the view was opened under, kept so a
  /// re-open is the same view and not a differently ordered or filtered
  /// one. Set by [open] and never chosen here.
  late ViewSort _sortOfRecord;
  late ViewFilter _filterOfRecord;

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
