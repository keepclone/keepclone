import 'settings_snapshot.dart';

/// The account's settings as the values that act on them: durations, not
/// nullable columns.
///
/// The row stores null for a setting nobody has changed
/// (`settings/data/settings_table.dart`), and every consumer wants a duration
/// it can use. Substituting the default happens here, once, so that no caller
/// has to decide what an absent setting means -- and so that reading one can
/// never write the row, which is what keeps the settings record absent until
/// a user actually changes something (`doc/security.md`).
class ClientSettings {
  const ClientSettings({
    this.trashWindow = defaultTrashWindow,
    this.snapshotCadence = defaultSnapshotCadence,
  });

  /// The values a device uses before it has heard otherwise.
  ///
  /// Seven days, like Keep's
  /// (`doc/adr/0013-deletion-via-tombstone-and-purge.md`).
  static const Duration defaultTrashWindow = Duration(days: 7);

  /// Five seconds rather than one: it cuts queued rows roughly fivefold, and
  /// every queued row becomes a retained server-side version
  /// (`doc/adr/0016-snapshot-cadence-and-retention.md`).
  static const Duration defaultSnapshotCadence = Duration(seconds: 5);

  /// What the settings screen offers for the trash window.
  ///
  /// A closed set rather than free entry, so there is nothing to validate and
  /// no way to ask for a window that would purge the trash the moment it was
  /// chosen.
  static const List<Duration> trashWindowChoices = [
    Duration(days: 7),
    Duration(days: 14),
    Duration(days: 30),
  ];

  /// What the settings screen offers for the snapshot cadence, closed for the
  /// same reason.
  static const List<Duration> snapshotCadenceChoices = [
    Duration(seconds: 2),
    Duration(seconds: 5),
    Duration(seconds: 10),
    Duration(seconds: 30),
  ];

  /// How long a trashed note is kept before the account may drop it.
  final Duration trashWindow;

  /// How long a record stays quiet before its snapshot is taken.
  final Duration snapshotCadence;

  /// The values behind a settings row, or the defaults when there is no row
  /// yet -- which is the state of every account that has never changed one.
  factory ClientSettings.fromSnapshot(SettingsSnapshot? snapshot) {
    final trashWindowDays = snapshot?.trashWindowDays;
    final snapshotCadenceSeconds = snapshot?.snapshotCadenceSeconds;
    return ClientSettings(
      trashWindow: trashWindowDays == null
          ? defaultTrashWindow
          : Duration(days: trashWindowDays),
      snapshotCadence: snapshotCadenceSeconds == null
          ? defaultSnapshotCadence
          : Duration(seconds: snapshotCadenceSeconds),
    );
  }

  @override
  bool operator ==(Object other) =>
      other is ClientSettings &&
      other.trashWindow == trashWindow &&
      other.snapshotCadence == snapshotCadence;

  @override
  int get hashCode => Object.hash(trashWindow, snapshotCadence);
}
