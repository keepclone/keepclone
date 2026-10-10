import 'dart:async';

import 'package:logging/logging.dart';

import 'core_bindings.dart';

/// The core's own logger. The core logs through no crate of its own: it
/// hands its lines over as `CoreEvent.logged`, and this is where they
/// join the shell's records.
final _logger = Logger('core');

/// Writes every line the core raises on [events] through
/// `Logger('core')`, at the level the core gave it, so it reaches
/// `logcat` and the log on the phone as the shell's own records do.
///
/// Listened to in `main()` before the first `Command.start`, because the
/// core raises nothing unasked before it and a listener attached later
/// misses what that start raised.
StreamSubscription<CoreEvent> forwardCoreLines(Stream<CoreEvent> events) =>
    events.listen((event) {
      if (event case CoreEvent_Logged(:final level, :final line)) {
        _logger.log(levelOf(level), line);
      }
    });

/// The core's level as `package:logging` names it.
Level levelOf(LogLevel level) => switch (level) {
  LogLevel.debug => Level.FINE,
  LogLevel.info => Level.INFO,
  LogLevel.warning => Level.WARNING,
  LogLevel.error => Level.SEVERE,
};
