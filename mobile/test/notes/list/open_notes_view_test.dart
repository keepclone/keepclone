import 'dart:async';

import 'package:checks/checks.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/core/core_bindings.dart';
import 'package:keepclone/core/core_client.dart';
import 'package:keepclone/notes/list/open_notes_view.dart';

import '../../support/fake_core_client.dart';
import '../../support/withholding_core.dart';

/// A core that answers a view of [cards], with [pinned] of them leading.
///
/// The view id it answers changes on every `OpenView`, which is what
/// lets a test tell a re-opened view from the one it replaced.
final class _Account {
  _Account({required int cards, int pinned = 0, int archived = 0})
    : _ids = _numbered(cards),
      _pinned = pinned,
      _archived = archived;

  /// The notes the view holds, in its order: `note-0` onwards until a
  /// test deletes some.
  List<String> _ids;
  int _pinned;
  final int _archived;
  var _opened = 0;

  /// Views the core has been asked to close, in order.
  final closed = <String>[];

  /// What `ViewCount` and `ViewWindow` answer for a view of this id, or
  /// null to answer for whatever is asked. Every other id gets
  /// `NoSuchView`, which is what a dropped view answers.
  String? refusingEverythingBut;

  /// A refusal `ViewCount` answers with whatever the id, for the cases
  /// that are not about a view going away.
  Failure? refusingCountWith;

  /// A refusal `ViewCount` answers for one view id alone: the re-opened
  /// view's count refused while the dropped one answers `NoSuchView`.
  final refusingCountOf = <String, Failure>{};

  /// View ids whose `ViewCount` fails with `CoreUnavailable(stopped)`,
  /// as the bridge fails a command once the core is gone.
  final goneOn = <String>{};

  late final core = FakeCoreClient(answering: _answer);

  String get viewId => 'view-$_opened';

  void holds({required int cards, int? pinned}) {
    _ids = _numbered(cards);
    if (pinned != null) _pinned = pinned;
  }

  /// The notes [gone] leave the view, wherever they stand, and every
  /// note after them moves up.
  void deletes(Set<String> gone) =>
      _ids = [..._ids.where((id) => !gone.contains(id))];

  /// Every card now reads differently, so a position that was not
  /// re-windowed still carries what it carried before.
  void rewriteEveryCard() => _version++;

  /// The note [id] alone now reads differently.
  void edits(String id) => _edits[id] = (_edits[id] ?? 0) + 1;

  var _version = 1;
  final _edits = <String, int>{};

  /// Every card's title as the core reads it now, in the view's order.
  List<String> get titles => [
    for (final card in _window(0, _ids.length)) card.title,
  ];

  static List<String> _numbered(int cards) => [
    for (var index = 0; index < cards; index++) 'note-$index',
  ];

  Reply _answer(Command command) => switch (command) {
    Command_OpenView() => Reply.viewOpened(viewId: 'view-${++_opened}'),
    Command_CloseView(:final viewId) => _closing(viewId),
    Command_ViewCount(:final viewId) =>
      _refusingCount(viewId) ??
          _gone(viewId) ??
          Reply.counted(
            count: _ids.length,
            pinnedCount: _pinned,
            archivedCount: _archived,
          ),
    Command_ViewWindow(:final viewId, :final offset, :final count) =>
      _gone(viewId) ?? Reply.window(cards: _window(offset, count)),
    _ => const Reply.done(),
  };

  Reply _closing(String viewId) {
    closed.add(viewId);
    return const Reply.viewClosed();
  }

  Reply? _refusingCount(String viewId) {
    if (goneOn.contains(viewId)) throw _stopped;
    final failure = refusingCountWith ?? refusingCountOf[viewId];
    return failure == null ? null : Reply.refused(failure: failure);
  }

  Reply? _gone(String viewId) {
    final live = refusingEverythingBut;
    if (live == null || viewId == live) return null;
    return Reply.refused(failure: Failure.noSuchView(viewId: viewId));
  }

  /// How far a window reaches, when the view shrank between the count
  /// and the window: null answers every card the count said.
  int? windowReachesOnly;

  List<Card> _window(int offset, int count) => [
    for (
      var index = offset;
      index < offset + count && index < (windowReachesOnly ?? _ids.length);
      index++
    )
      _card(_ids[index], _title(_ids[index])),
  ];

  String _title(String id) => '$id v${_version + (_edits[id] ?? 0)}';
}

Card _card(String id, [String? title]) => Card(
  id: id,
  title: title ?? id,
  preview: const CardPreview(lines: [], tickedCount: 0, truncated: false),
  pinned: false,
  archived: false,
  labels: const [],
  showsCheckboxes: false,
  attachments: const [],
);

/// Opens a view over [account] and settles the first draw.
Future<OpenNotesView> _opened(_Account account) async {
  final view = OpenNotesView(core: account.core);
  await view.open(const ViewSort.manual(), const ViewFilter.notes());
  return view;
}

/// The core says positions [from] to [to] of the view it last opened
/// moved.
void _moved(_Account account, int from, int to) => account.core.raise(
  CoreEvent.viewChanged(
    viewId: account.viewId,
    from: from,
    to: to,
    origin: const Origin.remote(),
  ),
);

/// Turns of the event loop enough for every answer not held to land.
Future<void> _settled() async {
  for (var turn = 0; turn < 8; turn++) {
    await Future<void>.delayed(Duration.zero);
  }
}

/// Which lands first in Dart: the event of a change made between a
/// count and its window, or that window's answer. Over the bridge they
/// travel on different channels, so either can.
enum _Landing {
  eventFirst('before the window answers'),
  windowFirst('after the window answers');

  const _Landing(this.words);

  final String words;
}

/// The count held in [holding] goes through, answered as the account
/// stood when it was sent; the window that follows is sent under the
/// account as it stands now, and held. Answers how many commands the
/// core had been sent once that window was.
Future<int> _countThroughWindowHeld(
  _Account account,
  WithholdingCore holding,
) async {
  holding.withholds = (command) => command is Command_ViewWindow;
  holding.letThrough();
  await _settled();
  check(holding.holding).equals(1);
  check(account.core.commands.last).isA<Command_ViewWindow>();
  return account.core.commands.length;
}

/// Lets the held window through and raises the change's event, in the
/// order [landing] says.
Future<void> _land(
  _Landing landing,
  WithholdingCore holding,
  void Function() raiseTheChange,
) async {
  if (landing == _Landing.eventFirst) {
    raiseTheChange();
    await _settled();
  }
  holding.release();
  await _settled();
  if (landing == _Landing.windowFirst) {
    raiseTheChange();
    await _settled();
  }
}

void main() {
  test('a view is opened under the sort the device settings carry', () async {
    final account = _Account(cards: 2);
    final view = await _opened(account);
    addTearDown(view.dispose);

    check(account.core.commands.first).equals(
      const Command.openView(
        sort: ViewSort.manual(),
        filter: ViewFilter.notes(),
      ),
    );
    check(view.cards.map((card) => card.id)).deepEquals(['note-0', 'note-1']);
  });

  test('the screen going closes the view exactly once', () async {
    final account = _Account(cards: 2);
    final view = await _opened(account);
    final id = account.viewId;

    view.dispose();
    await Future<void>.delayed(Duration.zero);

    check(account.closed).deepEquals([id]);
  });

  test('a window answer that lands after the screen went is dropped', () async {
    // The id captured before the window is no longer the one held, so
    // the answer is dropped rather than spliced into a notifier that is
    // gone.
    final account = _Account(cards: 3);
    final holding = WithholdingCore(
      account.core,
      withholds: WithholdingCore.everything,
    );
    final view = OpenNotesView(core: holding);
    unawaited(view.open(const ViewSort.manual(), const ViewFilter.notes()));
    holding.letThrough();
    await Future<void>.delayed(Duration.zero);
    holding.letThrough();
    await Future<void>.delayed(Duration.zero);

    // The window is in flight.
    view.dispose();
    holding.release();
    for (var turn = 0; turn < 4; turn++) {
      await Future<void>.delayed(Duration.zero);
    }

    check(view.cards).isEmpty();
    check(account.closed).deepEquals(['view-1']);
  });

  test('a window answer for a replaced view is dropped', () async {
    // The first count answers NoSuchView, so the view is re-opened and
    // the id captured before the await is no longer the one held.
    final account = _Account(cards: 2);
    final view = await _opened(account);
    addTearDown(view.dispose);
    final first = account.viewId;
    account.refusingEverythingBut = 'view-2';

    account.core.raise(
      CoreEvent.viewChanged(
        viewId: first,
        from: 0,
        to: 2,
        origin: const Origin.local(commandId: 1),
      ),
    );
    await Future<void>.delayed(Duration.zero);
    await Future<void>.delayed(Duration.zero);

    check(view.cards.length).equals(2);
    check(view.trouble).isNull();
  });

  test('a view the core no longer holds is re-opened, quietly', () async {
    final account = _Account(cards: 2);
    final view = await _opened(account);
    addTearDown(view.dispose);
    final dropped = account.viewId;
    account.refusingEverythingBut = 'view-2';

    account.core.raise(
      CoreEvent.viewChanged(
        viewId: dropped,
        from: 0,
        to: 2,
        origin: const Origin.remote(),
      ),
    );
    await Future<void>.delayed(Duration.zero);
    await Future<void>.delayed(Duration.zero);

    check(account.viewId).equals('view-2');
    check(view.trouble).isNull();
    check(view.cards.length).equals(2);
  });

  test('a re-open the core refuses is not asked again', () async {
    // Every view is gone and none can be opened, so a recovery that
    // retried itself would never stop.
    final account = _Account(cards: 2);
    final view = await _opened(account);
    addTearDown(view.dispose);
    final dropped = account.viewId;
    account.refusingEverythingBut = 'nothing at all';

    account.core.raise(
      CoreEvent.viewChanged(
        viewId: dropped,
        from: 0,
        to: 2,
        origin: const Origin.local(commandId: 1),
      ),
    );
    for (var turn = 0; turn < 8; turn++) {
      await Future<void>.delayed(Duration.zero);
    }

    check(view.trouble).equals(NotesViewTrouble.refused);
    final opens = account.core.commands.whereType<Command_OpenView>();
    check(opens.length).equals(2);
  });

  group('a view the core dropped', () {
    const fault = Failure.internal(message: 'a row that does not read');

    test('keeps its cards and both section ends when the re-opened view '
        'is refused', () async {
      final account = _Account(cards: 4, pinned: 1, archived: 1);
      final view = await _opened(account);
      addTearDown(view.dispose);
      account
        ..refusingEverythingBut = 'view-2'
        ..refusingCountOf['view-2'] = fault;

      _moved(account, 0, 4);
      await _settled();

      check(view.trouble).equals(NotesViewTrouble.refused);
      check(view.refusal).isA<Failure_Internal>();
      check(
        view.cards.map((card) => card.id),
      ).deepEquals(['note-0', 'note-1', 'note-2', 'note-3']);
      check(view.pinnedCount).equals(1);
      check(view.archivedCount).equals(1);
    });

    test('keeps its cards when the re-opened view is dropped too', () async {
      final account = _Account(cards: 2);
      final view = await _opened(account);
      addTearDown(view.dispose);
      account.refusingEverythingBut = 'nothing at all';

      _moved(account, 0, 2);
      await _settled();

      check(view.refusal).isA<Failure_NoSuchView>();
      check(view.cards.length).equals(2);
    });

    test('keeps its cards when the core is gone during the re-draw', () async {
      final account = _Account(cards: 2);
      final view = await _opened(account);
      addTearDown(view.dispose);
      account
        ..refusingEverythingBut = 'view-2'
        ..goneOn.add('view-2');

      _moved(account, 0, 2);
      await _settled();

      check(view.trouble).equals(NotesViewTrouble.coreIsGone);
      check(view.cards.length).equals(2);
    });

    test('holds its cards while the re-opened view is counted', () async {
      final account = _Account(cards: 2);
      final holding = WithholdingCore(account.core);
      final view = OpenNotesView(core: holding);
      addTearDown(view.dispose);
      await view.open(const ViewSort.manual(), const ViewFilter.notes());
      account
        ..refusingEverythingBut = 'view-2'
        ..rewriteEveryCard();
      holding.withholds = (command) =>
          command is Command_ViewCount && command.viewId == 'view-2';

      _moved(account, 0, 2);
      await _settled();

      check(holding.holding).equals(1);
      check(
        view.cards.map((card) => card.title),
      ).deepEquals(['note-0 v1', 'note-1 v1']);

      holding.release();
      await _settled();
      check(
        view.cards.map((card) => card.title),
      ).deepEquals(['note-0 v2', 'note-1 v2']);
    });

    test('is drawn from what the re-opened view answered alone', () async {
      // Every card reads differently and two are gone: a position the
      // re-draw did not answer for would still carry the old card.
      final account = _Account(cards: 5);
      final view = await _opened(account);
      addTearDown(view.dispose);
      account
        ..refusingEverythingBut = 'view-2'
        ..holds(cards: 3)
        ..rewriteEveryCard();

      _moved(account, 4, 5);
      await _settled();

      check(view.trouble).isNull();
      check(
        view.cards.map((card) => card.title),
      ).deepEquals(['note-0 v2', 'note-1 v2', 'note-2 v2']);
    });

    test('is drawn again by Try again after its re-draw was refused', () async {
      final account = _Account(cards: 2);
      final view = await _opened(account);
      addTearDown(view.dispose);
      account
        ..refusingEverythingBut = 'view-2'
        ..refusingCountOf['view-2'] = fault;
      _moved(account, 0, 2);
      await _settled();
      account
        ..refusingCountOf.clear()
        ..holds(cards: 3)
        ..rewriteEveryCard();

      await view.retry();

      check(view.trouble).isNull();
      check(view.refusal).isNull();
      check(
        view.cards.map((card) => card.title),
      ).deepEquals(['note-0 v2', 'note-1 v2', 'note-2 v2']);
      final opens = account.core.commands.whereType<Command_OpenView>();
      check(opens.length).equals(2);
    });
  });

  test('a range naming the whole tail redraws from the core', () async {
    final account = _Account(cards: 2);
    final view = await _opened(account);
    addTearDown(view.dispose);
    account.holds(cards: 3);

    account.core.raise(
      CoreEvent.viewChanged(
        viewId: account.viewId,
        from: 0,
        to: 3,
        origin: const Origin.local(commandId: 1),
      ),
    );
    await Future<void>.delayed(Duration.zero);
    await Future<void>.delayed(Duration.zero);

    check(view.cards.length).equals(3);
    check(
      account.core.commands.last,
    ).equals(Command.viewWindow(viewId: account.viewId, offset: 0, count: 3));
  });

  test('a range naming one position costs one card', () async {
    final account = _Account(cards: 4);
    final view = await _opened(account);
    addTearDown(view.dispose);

    account.core.raise(
      CoreEvent.viewChanged(
        viewId: account.viewId,
        from: 2,
        to: 3,
        origin: const Origin.remote(),
      ),
    );
    await Future<void>.delayed(Duration.zero);
    await Future<void>.delayed(Duration.zero);

    check(
      account.core.commands.last,
    ).equals(Command.viewWindow(viewId: account.viewId, offset: 2, count: 1));
    check(view.cards.length).equals(4);
  });

  test('a view that shrank drops the cards it left behind', () async {
    // The range runs over both lengths, so its `to` lies past the new
    // end: a shell that took the length from `to` would keep two cards
    // that are not there.
    final account = _Account(cards: 5);
    final view = await _opened(account);
    addTearDown(view.dispose);
    account.holds(cards: 3);

    account.core.raise(
      CoreEvent.viewChanged(
        viewId: account.viewId,
        from: 3,
        to: 5,
        origin: const Origin.remote(),
      ),
    );
    await Future<void>.delayed(Duration.zero);
    await Future<void>.delayed(Duration.zero);

    check(view.cards.length).equals(3);
  });

  test('the pinned count is the core\'s and not a card\'s flag', () async {
    final account = _Account(cards: 4, pinned: 2);
    final view = await _opened(account);
    addTearDown(view.dispose);

    check(view.pinnedCount).equals(2);
    check(view.cards.every((card) => !card.pinned)).isTrue();
  });

  test('a pinned count past the end never sections past the end', () async {
    // The count and the window are two commands, and the view can move
    // between them.
    final account = _Account(cards: 0, pinned: 3);
    final view = await _opened(account);
    addTearDown(view.dispose);

    check(view.pinnedCount).equals(0);
  });

  test('the archived count is the core\'s and not a card\'s flag', () async {
    final account = _Account(cards: 4, pinned: 1, archived: 2);
    final view = await _opened(account);
    addTearDown(view.dispose);

    check(view.archivedCount).equals(2);
    check(view.cards.every((card) => !card.archived)).isTrue();
  });

  test('an archived count never reaches into the pinned section', () async {
    // Counted and windowed apart, as the pinned count is: the view can
    // shrink between the two, and the sections must not overlap.
    final account = _Account(cards: 2, pinned: 1, archived: 3);
    final view = await _opened(account);
    addTearDown(view.dispose);

    check(view.pinnedCount).equals(1);
    check(view.archivedCount).equals(1);
  });

  test('a list held short of the count draws no Archive rather than a '
      'wrong one', () async {
    // The count says ten with the last three archived; the window
    // answers seven, so the held list is short and ends in live cards.
    final account = _Account(cards: 10, archived: 3)..windowReachesOnly = 7;
    final view = await _opened(account);
    addTearDown(view.dispose);

    check(view.cards.length).equals(7);
    check(view.archivedCount).equals(0);
  });

  group('a list read across a change ends whole', () {
    // A count and its window are two commands, and the core can move
    // the view between them. The window then comes back short, and the
    // list holds no second read for it: the move's own `ViewChanged`,
    // over both lengths, is drawn next, and that draw is the whole cost.
    for (final landing in _Landing.values) {
      test('when notes at the end go before the first window, the event '
          'landing ${landing.words}', () async {
        final account = _Account(cards: 5);
        final holding = WithholdingCore(
          account.core,
          withholds: (command) => command is Command_ViewCount,
        );
        final view = OpenNotesView(core: holding);
        addTearDown(view.dispose);
        final opening = view.open(
          const ViewSort.manual(),
          const ViewFilter.notes(),
        );
        await _settled();
        account.deletes({'note-3', 'note-4'});
        final sent = await _countThroughWindowHeld(account, holding);

        await _land(landing, holding, () => _moved(account, 3, 5));
        await opening;

        check(view.cards.map((card) => card.title)).deepEquals(account.titles);
        check(view.cards.length).equals(3);
        check(
          account.core.commands.skip(sent),
        ).deepEquals([const Command.viewCount(viewId: 'view-1')]);
      });

      test('when notes in the middle go while a window over a held list '
          'is out, the event landing ${landing.words}', () async {
        final account = _Account(cards: 6);
        final holding = WithholdingCore(account.core);
        final view = OpenNotesView(core: holding);
        addTearDown(view.dispose);
        await view.open(const ViewSort.manual(), const ViewFilter.notes());
        holding.withholds = (command) => command is Command_ViewCount;
        account.edits('note-4');
        _moved(account, 4, 5);
        await _settled();
        account.deletes({'note-1', 'note-2'});
        final sent = await _countThroughWindowHeld(account, holding);

        await _land(landing, holding, () => _moved(account, 1, 6));

        check(
          view.cards.map((card) => card.title),
        ).deepEquals(['note-0 v1', 'note-3 v1', 'note-4 v2', 'note-5 v1']);
        check(view.cards.map((card) => card.title)).deepEquals(account.titles);
        check(account.core.commands.skip(sent)).deepEquals([
          const Command.viewCount(viewId: 'view-1'),
          Command.viewWindow(viewId: 'view-1', offset: 1, count: 3),
        ]);
      });

      test('when notes at the end go before a re-opened view\'s window, '
          'the event landing ${landing.words}', () async {
        // The dropped view's cards are held through the re-opened view's
        // draw, so its short window leaves two of them past the new end
        // until the re-opened view's event is drawn.
        final account = _Account(cards: 5);
        final holding = WithholdingCore(account.core);
        final view = OpenNotesView(core: holding);
        addTearDown(view.dispose);
        await view.open(const ViewSort.manual(), const ViewFilter.notes());
        account
          ..refusingEverythingBut = 'view-2'
          ..rewriteEveryCard();
        holding.withholds = (command) =>
            command is Command_ViewCount && command.viewId == 'view-2';
        _moved(account, 0, 5);
        await _settled();
        check(account.viewId).equals('view-2');
        account.deletes({'note-3', 'note-4'});
        final sent = await _countThroughWindowHeld(account, holding);

        await _land(landing, holding, () => _moved(account, 3, 5));

        check(view.trouble).isNull();
        check(
          view.cards.map((card) => card.title),
        ).deepEquals(['note-0 v2', 'note-1 v2', 'note-2 v2']);
        check(
          account.core.commands.skip(sent),
        ).deepEquals([const Command.viewCount(viewId: 'view-2')]);
      });
    }
  });

  test('a view whose update failed is read whole, notes added during the '
      'fault included', () async {
    // A failed update raises one event over the cards the view held,
    // and the count that follows walks every note and raises nothing:
    // the two notes added meanwhile lie past the event's range.
    final account = _Account(cards: 5);
    final view = await _opened(account);
    addTearDown(view.dispose);
    final sent = account.core.commands.length;
    account.holds(cards: 7);

    _moved(account, 0, 5);
    await _settled();

    check(view.cards.map((card) => card.title)).deepEquals(account.titles);
    check(view.cards.length).equals(7);
    check(account.core.commands.skip(sent)).deepEquals([
      const Command.viewCount(viewId: 'view-1'),
      Command.viewWindow(viewId: 'view-1', offset: 0, count: 7),
    ]);
  });

  test('an empty account sends no window at all', () async {
    final account = _Account(cards: 0);
    final view = await _opened(account);
    addTearDown(view.dispose);

    check(account.core.commands.whereType<Command_ViewWindow>()).isEmpty();
    check(view.cards).isEmpty();
  });

  test('a paused view asks the core for nothing', () async {
    final account = _Account(cards: 2);
    final view = await _opened(account);
    addTearDown(view.dispose);
    final sent = account.core.commands.length;
    view.pause();

    for (var keystroke = 0; keystroke < 3; keystroke++) {
      account.core.raise(
        CoreEvent.viewChanged(
          viewId: account.viewId,
          from: 0,
          to: 2,
          origin: const Origin.local(commandId: 1),
        ),
      );
      await Future<void>.delayed(Duration.zero);
    }

    check(account.core.commands.length).equals(sent);
  });

  test('and drains once when the route on top of it is left', () async {
    // Two ranges at opposite ends: the range that covers both is what
    // has to be drawn, so a drain that kept only the last one would
    // leave the first position carrying what it carried before.
    final account = _Account(cards: 6);
    final view = await _opened(account);
    addTearDown(view.dispose);
    view.pause();
    account.rewriteEveryCard();

    for (final range in [(0, 1), (5, 6)]) {
      account.core.raise(
        CoreEvent.viewChanged(
          viewId: account.viewId,
          from: range.$1,
          to: range.$2,
          origin: const Origin.local(commandId: 1),
        ),
      );
      await Future<void>.delayed(Duration.zero);
    }
    final sent = account.core.commands.length;
    await view.resume();

    check(view.cards.first.title).equals('note-0 v2');
    check(view.cards.last.title).equals('note-5 v2');
    // One count and one window: the two ranges union into one.
    check(account.core.commands.length).equals(sent + 2);
  });

  test(
    'a route that throws still resumes the view, and says it threw',
    () async {
      final account = _Account(cards: 2);
      final view = await _opened(account);
      addTearDown(view.dispose);

      final returned = await view.pausedDuring(
        () async => throw StateError('the route could not be pushed'),
      );

      check(returned).isFalse();
      check(view.isPaused).isFalse();
    },
  );

  test('a route that returns resumes the view once', () async {
    final account = _Account(cards: 2);
    final view = await _opened(account);
    addTearDown(view.dispose);
    var pausedWhileAway = false;

    final returned = await view.pausedDuring(
      () async => pausedWhileAway = view.isPaused,
    );

    check(returned).isTrue();
    check(pausedWhileAway).isTrue();
    check(view.isPaused).isFalse();
  });

  test('two pauses stay quiet until both have resumed', () async {
    // A colour sheet's taps can overlap: the first run to finish must
    // not drain in the middle of the second.
    final account = _Account(cards: 2);
    final view = await _opened(account);
    addTearDown(view.dispose);
    view
      ..pause()
      ..pause();
    account.core.raise(
      CoreEvent.viewChanged(
        viewId: account.viewId,
        from: 0,
        to: 2,
        origin: const Origin.local(commandId: 1),
      ),
    );
    await Future<void>.delayed(Duration.zero);
    final sent = account.core.commands.length;

    await view.resume();
    check(account.core.commands.length).equals(sent);
    check(view.isPaused).isTrue();

    await view.resume();
    check(account.core.commands.length).equals(sent + 2);
    check(view.isPaused).isFalse();
  });

  test('a route left under a standing pause leaves that pause standing, '
      'and the last resume drains once', () async {
    // A card tapped in the trash during Empty trash: the editor's
    // resume must not lift the run's pause.
    final account = _Account(cards: 2);
    final view = await _opened(account);
    addTearDown(view.dispose);
    view.pause();
    final sent = account.core.commands.length;

    await view.pausedDuring(() async {
      account.core.raise(
        CoreEvent.viewChanged(
          viewId: account.viewId,
          from: 0,
          to: 2,
          origin: const Origin.local(commandId: 1),
        ),
      );
      await Future<void>.delayed(Duration.zero);
    });

    check(view.isPaused).isTrue();
    check(account.core.commands.length).equals(sent);

    await view.resume();
    check(view.isPaused).isFalse();
    check(account.core.commands.length).equals(sent + 2);
  });

  test('the view is opened under the filter it is given', () async {
    final account = _Account(cards: 1);
    final view = OpenNotesView(core: account.core);
    addTearDown(view.dispose);

    await view.open(const ViewSort.manual(), const ViewFilter.archive());

    check(
      account.core.commands.whereType<Command_OpenView>().single.filter,
    ).equals(const ViewFilter.archive());
  });

  test('and a view the core dropped is re-opened under that filter', () async {
    final account = _Account(cards: 1);
    final view = OpenNotesView(core: account.core);
    addTearDown(view.dispose);
    await view.open(
      const ViewSort.title(zToA: false),
      const ViewFilter.label(labelId: 'label-1'),
    );
    account.refusingEverythingBut = 'view-2';

    account.core.raise(
      const CoreEvent.viewChanged(
        viewId: 'view-1',
        from: 0,
        to: 1,
        origin: Origin.remote(),
      ),
    );
    await Future<void>.delayed(Duration.zero);
    await Future<void>.delayed(Duration.zero);

    final reopened = account.core.commands.whereType<Command_OpenView>().last;
    check(reopened.filter).equals(const ViewFilter.label(labelId: 'label-1'));
    check(reopened.sort).equals(const ViewSort.title(zToA: false));
  });

  test('showing another view closes this one and opens that one', () async {
    final account = _Account(cards: 3);
    final view = await _opened(account);
    addTearDown(view.dispose);
    account.holds(cards: 1);

    await view.showAnother(
      sort: const ViewSort.manual(),
      filter: const ViewFilter.archive(),
    );

    check(account.closed).deepEquals(['view-1']);
    check(
      account.core.commands.whereType<Command_OpenView>().last.filter,
    ).equals(const ViewFilter.archive());
    check(view.cards.length).equals(1);
  });

  test('a window answer for the view just closed is dropped', () async {
    final account = _Account(cards: 2);
    final holding = WithholdingCore(account.core);
    final view = OpenNotesView(core: holding);
    addTearDown(view.dispose);
    await view.open(const ViewSort.manual(), const ViewFilter.notes());
    holding.withholds = WithholdingCore.everything;
    account.core.raise(
      const CoreEvent.viewChanged(
        viewId: 'view-1',
        from: 0,
        to: 2,
        origin: Origin.remote(),
      ),
    );
    await Future<void>.delayed(Duration.zero);
    final swapping = view.showAnother(
      sort: const ViewSort.manual(),
      filter: const ViewFilter.archive(),
    );

    // Only the old view's count answers; the new view's open is held.
    holding.releaseOldest();
    await Future<void>.delayed(Duration.zero);
    await Future<void>.delayed(Duration.zero);

    check(view.cards).isEmpty();
    check(
      account.core.commands.whereType<Command_ViewWindow>().where(
        (window) => window.viewId == 'view-1',
      ),
    ).length.equals(1);
    holding.release();
    await swapping;
    check(view.isOpen).isTrue();
    check(view.cards.length).equals(2);
  });

  test('a destination chosen while the first open is in flight wins', () async {
    final account = _Account(cards: 1);
    final holding = WithholdingCore(
      account.core,
      withholds: WithholdingCore.everything,
    );
    final view = OpenNotesView(core: holding);
    addTearDown(view.dispose);
    final opening = view.open(
      const ViewSort.manual(),
      const ViewFilter.notes(),
    );

    // Not awaited before the release: it waits for the open in flight,
    // whose answer is held.
    final swapping = view.showAnother(
      sort: const ViewSort.manual(),
      filter: const ViewFilter.archive(),
    );
    holding.release();
    await Future.wait([opening, swapping]);

    check(account.closed).deepEquals(['view-1']);
    check(
      account.core.commands.whereType<Command_OpenView>().last.filter,
    ).equals(const ViewFilter.archive());
    check(view.isOpen).isTrue();
  });

  test('a change that lands during the first draw waits for it, then '
      'costs only the range it named', () async {
    final account = _Account(cards: 3);
    final holding = WithholdingCore(
      account.core,
      withholds: WithholdingCore.everything,
    );
    final view = OpenNotesView(core: holding);
    addTearDown(view.dispose);
    final opening = view.open(
      const ViewSort.manual(),
      const ViewFilter.notes(),
    );
    holding.letThrough();
    await _settled();

    // The first count is in flight, and a fourth note arrives.
    account.holds(cards: 4);
    _moved(account, 3, 4);
    await _settled();
    check(account.core.commands.length).equals(2);

    holding.release();
    await opening;
    await _settled();

    check(account.core.commands.skip(2)).deepEquals([
      Command.viewWindow(viewId: 'view-1', offset: 0, count: 3),
      const Command.viewCount(viewId: 'view-1'),
      Command.viewWindow(viewId: 'view-1', offset: 3, count: 1),
    ]);
    check(
      view.cards.map((card) => card.id),
    ).deepEquals(['note-0', 'note-1', 'note-2', 'note-3']);
  });

  test('a second open while one is in flight is answered once the view '
      'is drawn', () async {
    final account = _Account(cards: 2);
    final holding = WithholdingCore(
      account.core,
      withholds: WithholdingCore.everything,
    );
    final view = OpenNotesView(core: holding);
    addTearDown(view.dispose);
    final first = view.open(const ViewSort.manual(), const ViewFilter.notes());
    int? drawnWhenAnswered;
    final second = view
        .open(const ViewSort.manual(), const ViewFilter.notes())
        .then((_) => drawnWhenAnswered = view.cards.length);
    await _settled();
    check(drawnWhenAnswered).isNull();

    holding.release();
    await Future.wait([first, second]);

    check(drawnWhenAnswered).equals(2);
  });

  test('showing another view while the old one is drawing is answered '
      'once the new one is drawn', () async {
    final account = _Account(cards: 2);
    final holding = WithholdingCore(account.core);
    final view = OpenNotesView(core: holding);
    addTearDown(view.dispose);
    await view.open(const ViewSort.manual(), const ViewFilter.notes());
    holding.withholds = (command) => command is Command_ViewCount;
    _moved(account, 0, 2);
    await _settled();

    // The old view's count is in flight; the new view's answers are not
    // held.
    holding.withholds = WithholdingCore.nothing;
    account.holds(cards: 1);
    int? drawnWhenAnswered;
    final swapping = view
        .showAnother(
          sort: const ViewSort.manual(),
          filter: const ViewFilter.archive(),
        )
        .then((_) => drawnWhenAnswered = view.cards.length);
    await _settled();
    holding.releaseOldest();
    await swapping;

    check(drawnWhenAnswered).equals(1);
    check(account.viewId).equals('view-2');
  });

  test('a change raised as a draw lands is still drawn', () async {
    final account = _Account(cards: 2);
    final view = await _opened(account);
    addTearDown(view.dispose);
    var raised = false;
    view.addListener(() {
      if (raised) return;
      raised = true;
      account.holds(cards: 3);
      _moved(account, 2, 3);
    });

    _moved(account, 0, 1);
    await _settled();

    check(raised).isTrue();
    check(view.cards.length).equals(3);
  });

  test('a resume with nothing to draw leaves later changes drawn', () async {
    final account = _Account(cards: 2);
    final view = await _opened(account);
    addTearDown(view.dispose);
    view.pause();
    await view.resume();

    account.holds(cards: 3);
    _moved(account, 2, 3);
    await _settled();

    check(view.cards.length).equals(3);
  });

  test('a view opened under a pause is drawn once the last pause is '
      'lifted', () async {
    final account = _Account(cards: 2);
    final view = OpenNotesView(core: account.core);
    addTearDown(view.dispose);
    view
      ..pause()
      ..pause();

    await view.open(const ViewSort.manual(), const ViewFilter.notes());
    check(account.core.commands.length).equals(1);
    check(view.isOpen).isTrue();
    check(view.cards).isEmpty();

    await view.resume();
    check(account.core.commands.length).equals(1);

    await view.resume();
    check(account.core.commands.skip(1)).deepEquals([
      const Command.viewCount(viewId: 'view-1'),
      Command.viewWindow(viewId: 'view-1', offset: 0, count: 2),
    ]);
    check(view.cards.length).equals(2);
  });

  test('a refusal that is not a missing view stops and says so', () async {
    final account = _Account(cards: 2);
    final view = OpenNotesView(core: account.core);
    addTearDown(view.dispose);
    account.refusingCountWith = const Failure.signedOut();

    await view.open(const ViewSort.manual(), const ViewFilter.notes());

    check(view.trouble).equals(NotesViewTrouble.refused);
    check(view.refusal).isA<Failure_SignedOut>();
  });

  test('a list that could not be brought up to date says so, and comes '
      'back on the next change or on Try again', () async {
    final account = _Account(cards: 2);
    final view = await _opened(account);
    addTearDown(view.dispose);
    const fault = Failure.internal(message: 'a row that does not read');
    Future<void> changed() async {
      account.core.raise(
        CoreEvent.viewChanged(
          viewId: account.viewId,
          from: 0,
          to: 3,
          origin: const Origin.local(commandId: 1),
        ),
      );
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);
    }

    account.refusingCountWith = fault;
    await changed();
    check(view.trouble).equals(NotesViewTrouble.refused);
    check(view.refusal).isA<Failure_Internal>();

    account.refusingCountWith = null;
    account.holds(cards: 3);
    await changed();
    check(view.trouble).isNull();
    check(view.cards.length).equals(3);

    account.refusingCountWith = fault;
    await changed();
    check(view.trouble).equals(NotesViewTrouble.refused);
    account.refusingCountWith = null;
    await view.retry();
    check(view.trouble).isNull();
    check(view.refusal).isNull();
    check(view.cards.length).equals(3);
  });

  test('a core that answers nothing is a different state', () async {
    final view = OpenNotesView(core: _Silent());
    addTearDown(view.dispose);

    await view.open(const ViewSort.manual(), const ViewFilter.notes());

    check(view.trouble).equals(NotesViewTrouble.coreIsGone);
    check(view.refusal).isNull();
  });
}

/// The core as a process that is not there: every reply fails with
/// `CoreUnavailable(stopped)`, as the bridge fails it.
final class _Silent implements CoreClient {
  @override
  Stream<CoreEvent> get events => const Stream.empty();

  @override
  Sent send(Command command) => Sent(1, Future.error(_stopped));

  @override
  int removedByReturn(String line) => 0;

  @override
  TitleInsertion titleInsertion(int titleLength, String text) =>
      TitleInsertion(text: text, cut: false);
}

/// What the bridge fails a command with once the core is gone.
const _stopped = CoreUnavailable(
  kind: CoreUnavailableKind.stopped,
  message: 'the core is not there',
);
