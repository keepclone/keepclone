import 'dart:developer' as developer;

import 'package:logging/logging.dart';

/// Initializes the root [Logger] to forward records to `dart:developer`,
/// so they show up in DevTools/IDE consoles with proper severity levels.
void setupAppLogging() {
  Logger.root.level = Level.ALL;
  Logger.root.onRecord.listen((record) {
    developer.log(
      record.message,
      time: record.time,
      sequenceNumber: record.sequenceNumber,
      level: record.level.value,
      name: record.loggerName,
      zone: record.zone,
      error: record.error,
      stackTrace: record.stackTrace,
    );
  });
}
