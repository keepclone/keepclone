import 'package:flutter/foundation.dart';

import 'core_bindings.dart';

/// The core's last [Status], and a signal that it may have moved.
///
/// The port a screen handed the sync presence reads it through, so the
/// editor and the pictures name the core's vocabulary and not the sync
/// slice. `SyncPresence` implements it.
///
/// **Being notified does not mean the status changed.** The presence
/// also notifies when its notices move, so a listener reads [status]
/// again and does not treat being woken as a change.
abstract interface class StatusPresence implements Listenable {
  /// Null until the first read answers: before it nothing is known,
  /// which is not a health value and must not be drawn as one.
  Status? get status;
}
