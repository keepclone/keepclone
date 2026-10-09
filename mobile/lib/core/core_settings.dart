import 'core_bindings.dart';
import 'core_client.dart';

/// The settings: what every device on the account reads and what this
/// device alone reads, answered together in one [Settings].
///
/// **The device's half stays on the device.** Its sort and its layout
/// are written here and no pass carries them, so another device keeps
/// its own.
extension CoreSettings on CoreClient {
  Future<Settings> settings() => reading(
    const Command.settings(),
    (reply) => switch (reply) {
      Reply_Settings(:final settings) => settings,
      _ => null,
    },
  );

  Future<void> setSnapshotCadenceSeconds(int seconds) =>
      doing(Command.setSnapshotCadenceSeconds(seconds: seconds));

  /// There is no way to unsay it: a kit that was saved once was out of
  /// the app, and nothing in the core can know it was destroyed.
  Future<void> markRecoveryKitSaved() =>
      doing(const Command.markRecoveryKitSaved());

  /// This device's own order. No pass carries it.
  Future<void> setNoteSort(ViewSort sort) =>
      doing(Command.setNoteSort(sort: sort));

  /// This device's layout of every list view, the trash's included. No
  /// pass carries it either.
  Future<void> setNoteLayout(NoteLayout layout) =>
      doing(Command.setNoteLayout(layout: layout));
}
