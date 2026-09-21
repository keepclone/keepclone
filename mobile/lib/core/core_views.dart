import 'core_bindings.dart';
import 'core_client.dart';

/// The projections a list screen draws from.
///
/// A view is opened, sized and asked for a range; its id is a string a
/// message carries, never a handle. **A screen that never closes one
/// leaks a projection per navigation** — there is no reaper and no
/// timeout, and only a second `Command.start` drops them all.
extension CoreViews on CoreClient {
  Future<String> openView({
    required ViewSort sort,
    required ViewFilter filter,
  }) => reading(
    Command.openView(sort: sort, filter: filter),
    (reply) => switch (reply) {
      Reply_ViewOpened(:final viewId) => viewId,
      _ => null,
    },
  );

  Future<void> closeView(String viewId) => reading(
    Command.closeView(viewId: viewId),
    (reply) => reply is Reply_ViewClosed ? true : null,
  );

  /// How many cards the view holds, and how many of the leading ones are
  /// pinned — which is where the "Pinned" section ends, and is rule
  /// state a windowed shell cannot find by scanning.
  Future<Reply_Counted> viewCount(String viewId) => reading(
    Command.viewCount(viewId: viewId),
    (reply) => switch (reply) {
      Reply_Counted counted => counted,
      _ => null,
    },
  );

  Future<List<Card>> viewWindow({
    required String viewId,
    required int offset,
    required int count,
  }) => reading(
    Command.viewWindow(viewId: viewId, offset: offset, count: count),
    (reply) => switch (reply) {
      Reply_Window(:final cards) => cards,
      _ => null,
    },
  );
}
