import 'package:flutter/widgets.dart';

import '../../core/core_client.dart';
import '../../core/status_presence.dart';
import 'picture_arrivals.dart';

/// What a drawn picture reaches: the core its bytes come from, the
/// arrivals that make it ask again, and the sync presence that says
/// whether the account is full and which pictures' downloads failed.
///
/// Mounted by the list and by the editor, and handed across every push
/// to the viewer. **Not found by looking up from a pushed route**: a
/// route sits beside the one that pushed it in the navigator, not
/// under it, so each route that draws a picture mounts its own.
///
/// Where there is none — a card pumped on its own in a test — a tile
/// draws the reserved box and nothing else: no load, no mark.
class PictureSource extends InheritedWidget {
  const PictureSource({
    required this.core,
    required this.arrivals,
    required this.presence,
    required super.child,
    super.key,
  });

  final CoreClient core;
  final PictureArrivals arrivals;

  /// The one `SyncRunning` publishes, handed across each push; null
  /// where sync is not running, which reads as an account with room and
  /// no failed download.
  ///
  /// **A pushed route is not under `SyncRunning`**, which sits inside
  /// `MaterialApp.home`, so looking it up from the editor or the viewer
  /// answers null and a picture waiting for space would read as merely
  /// owed (`mobile/doc/architecture/pictures.md`).
  final StatusPresence? presence;

  static PictureSource? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<PictureSource>();

  @override
  bool updateShouldNotify(PictureSource oldWidget) =>
      core != oldWidget.core ||
      arrivals != oldWidget.arrivals ||
      presence != oldWidget.presence;
}
