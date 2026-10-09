import 'core_bindings.dart';
import 'core_client.dart';

/// What a list offers on a note, and the labels and devices beside it.
///
/// Every setter carries the value rather than toggling: two screens open
/// on one note must not disagree about what a toggle meant.
extension CoreNotes on CoreClient {
  /// Creates the note and leaves it **closed**. Whether an editor
  /// exists is the shell's to decide, so `openNote` is the next command.
  Future<String> createNote() => reading(
    const Command.createNote(),
    (reply) => switch (reply) {
      Reply_NoteCreated(:final noteId) => noteId,
      _ => null,
    },
  );

  Future<void> setPinned({required String noteId, required bool pinned}) =>
      doing(Command.setPinned(noteId: noteId, pinned: pinned));

  Future<void> setArchived({required String noteId, required bool archived}) =>
      doing(Command.setArchived(noteId: noteId, archived: archived));

  /// `colour` absent clears the register, which is the palette's
  /// "Default". Whatever is set is kept verbatim (ADR-0033).
  Future<void> setColour({required String noteId, String? colour}) =>
      doing(Command.setColour(noteId: noteId, colour: colour));

  Future<void> addLabel({required String noteId, required String labelId}) =>
      doing(Command.addLabel(noteId: noteId, labelId: labelId));

  Future<void> removeLabel({required String noteId, required String labelId}) =>
      doing(Command.removeLabel(noteId: noteId, labelId: labelId));

  Future<void> trash(String noteId) => doing(Command.trash(noteId: noteId));

  Future<void> restore(String noteId) => doing(Command.restore(noteId: noteId));

  Future<void> deleteForever(String noteId) =>
      doing(Command.deleteForever(noteId: noteId));

  /// Puts the note between its two neighbours, named by id. The shell
  /// holds no rank; the core reads what those two carry (ADR-0015).
  Future<void> moveNote({
    required String noteId,
    String? previousNoteId,
    String? nextNoteId,
  }) => doing(
    Command.moveNote(
      noteId: noteId,
      previousNoteId: previousNoteId,
      nextNoteId: nextNoteId,
    ),
  );

  /// How many days the trash keeps a note, which the trash banner and
  /// the trash confirmations state: Keep's seven, the same on every
  /// device (ADR-0013). Asked rather than written here, so the figure
  /// lives in one place.
  Future<int> trashWindow() => reading(
    const Command.trashWindow(),
    (reply) => switch (reply) {
      Reply_TrashWindow(:final days) => days,
      _ => null,
    },
  );

  /// Deletes from this device every note whose days in the trash are
  /// up, with or without a network; what the clock sends at the instant
  /// the schedule names (`Schedule.nextTrashDueAt`). A note held open is
  /// left until it is closed. Each delete goes to the server with the
  /// next pass that reaches it.
  Future<void> emptyDueTrash() => doing(const Command.emptyDueTrash());

  Future<List<Label>> labels() => reading(
    const Command.labels(),
    (reply) => switch (reply) {
      Reply_Labels(:final labels) => labels,
      _ => null,
    },
  );

  /// Every active label, in the order [labels] answers them, each with
  /// how much of [noteIds] carries it — the core's count, merged ids
  /// folded in. One document read per named note.
  Future<List<CarriedLabel>> labelsCarried(List<String> noteIds) => reading(
    Command.labelsCarried(noteIds: noteIds),
    (reply) => switch (reply) {
      Reply_LabelsCarried(:final labels) => labels,
      _ => null,
    },
  );

  /// The active labels whose name contains [query], in the order
  /// [labels] answers them — case, accents and `ß` ignored by the core's
  /// fold, so `zurich` finds "Zürich". An empty [query] answers every
  /// active label. A search: it decides no name's sameness.
  Future<List<Label>> labelsMatching(String query) => reading(
    Command.labelsMatching(query: query),
    (reply) => switch (reply) {
      Reply_Labels(:final labels) => labels,
      _ => null,
    },
  );

  Future<String> createLabel(String name) => reading(
    Command.createLabel(name: name),
    (reply) => switch (reply) {
      Reply_LabelCreated(:final labelId) => labelId,
      _ => null,
    },
  );

  Future<void> renameLabel({required String labelId, required String name}) =>
      doing(Command.renameLabel(labelId: labelId, name: name));

  Future<void> trashLabel(String labelId) =>
      doing(Command.trashLabel(labelId: labelId));

  Future<void> restoreLabel(String labelId) =>
      doing(Command.restoreLabel(labelId: labelId));

  /// Takes the label off every note and cuts the record's history, so
  /// the name is in no row the account keeps (ADR-0018).
  Future<void> purgeLabel(String labelId) =>
      doing(Command.purgeLabel(labelId: labelId));

  Future<List<Device>> devices() => reading(
    const Command.devices(),
    (reply) => switch (reply) {
      Reply_Devices(:final devices) => devices,
      _ => null,
    },
  );

  Future<void> renameDevice({required String deviceId, required String name}) =>
      doing(Command.renameDevice(deviceId: deviceId, name: name));

  /// Named by the account's row id, not the installation's. Revoking
  /// the device that is asking is refused.
  Future<void> revokeDevice(String deviceRowId) =>
      doing(Command.revokeDevice(deviceRowId: deviceRowId));
}
