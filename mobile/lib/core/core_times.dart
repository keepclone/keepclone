/// Every time the core answers, as a [DateTime].
///
/// **The core answers times in three units**, and this file is the one
/// place that knows which field carries which:
///
/// ```yaml
/// Unix millis:      Status.lastSyncedAt, Status.lastSuccessfulSyncAt,
///                   Status.lastStallAt, and the five instants on
///                   Schedule
/// Unix seconds:     Note.updatedAt, Note.trashedAt
/// the server's text: Device.createdAt, Device.lastSeenAt,
///                   ApiKey.createdAt, ApiKey.lastUsedAt
/// ```
///
/// A screen that turned a field into a time itself would pick the unit
/// at the call site, and a seconds field read as millis is a note
/// "edited 20,000 days ago" that only a test of that one screen catches.
/// So each field is read here, once, as a getter named after it with
/// `At` turned into `Time`; a `DateTime` carries no unit, so the
/// mistake cannot come back above this file.
///
/// A getter answers null where the field is absent, and for a server
/// stamp also where the text does not parse; the screen that shows the
/// stamp says the text as it came. A millis or seconds reading answers
/// a local `DateTime` and a parsed stamp a UTC one, so the words that
/// read a calendar day go local themselves
/// (`lib/shared/relative_time.dart`).
library;

import 'core_bindings.dart';

/// The status's instants, in Unix millis.
extension StatusTimes on Status {
  DateTime? get lastSyncedTime => _fromMillis(lastSyncedAt);
  DateTime? get lastSuccessfulSyncTime => _fromMillis(lastSuccessfulSyncAt);
  DateTime? get lastStallTime => _fromMillis(lastStallAt);
}

/// The schedule's instants, in Unix millis.
extension ScheduleTimes on Schedule {
  DateTime? get nextPassTime => _fromMillis(nextPassAt);
  DateTime? get nextTransferTime => _fromMillis(nextTransferAt);
  DateTime? get nextStatusChangeTime => _fromMillis(nextStatusChangeAt);
  DateTime? get nextTrashDueTime => _fromMillis(nextTrashDueAt);
  DateTime? get lastTriedTime => _fromMillis(lastTriedAt);
}

/// A note's stamps, in Unix seconds.
extension NoteTimes on Note {
  DateTime? get updatedTime => _fromSeconds(updatedAt);
  DateTime? get trashedTime => _fromSeconds(trashedAt);
}

/// A device's stamps, as the server wrote them.
extension DeviceTimes on Device {
  DateTime? get createdTime => _fromServer(createdAt);
  DateTime? get lastSeenTime => _fromServer(lastSeenAt);
}

/// A key's stamps, as the server wrote them.
extension ApiKeyTimes on ApiKey {
  DateTime? get createdTime => _fromServer(createdAt);
  DateTime? get lastUsedTime => _fromServer(lastUsedAt);
}

DateTime? _fromMillis(int? millis) =>
    millis == null ? null : DateTime.fromMillisecondsSinceEpoch(millis);

DateTime? _fromSeconds(int? seconds) => seconds == null
    ? null
    : DateTime.fromMillisecondsSinceEpoch(seconds * 1000);

DateTime? _fromServer(String? stamp) =>
    stamp == null ? null : DateTime.tryParse(stamp);
