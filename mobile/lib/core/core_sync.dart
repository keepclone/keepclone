import 'core_bindings.dart';
import 'core_client.dart';

/// The pass, the schedule the shell runs a timer on, the status a badge
/// draws, and what is not moving.
///
/// **The core owns the rule and the shell owns the timer.** Connectivity
/// is fed nowhere: being offline is derived from the pass, which is the
/// only source that cannot lie about a private server.
extension CoreSync on CoreClient {
  /// Starts a record pass, and is answered at once: the pass pulls and
  /// pushes while the core serves every other command. How it ended is
  /// a `PassFinished` event and nothing here keeps it; the schedule says
  /// whether a pass is still in flight (`Schedule.passInFlight`), and
  /// the read that follows each `StatusChanged` is what tells. Asked
  /// while a pass is in flight, it is answered the same and does
  /// nothing.
  Future<void> syncPass() async {
    await reading(
      const Command.syncPass(),
      (reply) => switch (reply) {
        Reply_Accepted() => reply,
        _ => null,
      },
    );
  }

  /// The record pass a person asked for, *Sync now*: [syncPass], and on
  /// a full account the storage read on the pass rather than on the
  /// once-a-minute floor, so room freed elsewhere is used at once.
  /// Answered and coalesced as [syncPass] is; a pass already in flight
  /// that has not pushed yet reads for it.
  ///
  /// It also tries every picture now: the core ends each picture's wait,
  /// keeping its length, and makes a transfer due at once, so the
  /// schedule read after it names one and [transferPass] is sent as any
  /// due transfer is. Nothing here sends it.
  Future<void> syncNow() async {
    await reading(
      const Command.syncNow(),
      (reply) => switch (reply) {
        Reply_Accepted() => reply,
        _ => null,
      },
    );
  }

  /// Starts a transfer pass, and is answered at once: the pictures move
  /// while the core serves every other command. How the pass ended is a
  /// `PassFinished` event, and nothing here waits for it or keeps it —
  /// the pass's end moves the schedule, and the read that follows the
  /// `StatusChanged` it raises is what names the next one. Asked while a
  /// pass is in flight, it is answered the same and does nothing.
  Future<void> transferPass() async {
    await reading(
      const Command.transferPass(),
      (reply) => switch (reply) {
        Reply_Accepted() => reply,
        _ => null,
      },
    );
  }

  /// Both axes of ADR-0032, already classified — a shell switches on
  /// the severity, the loudness and the remedy and never derives them.
  Future<Status> status() => reading(
    const Command.status(),
    (reply) => switch (reply) {
      Reply_Status(:final status) => status,
      _ => null,
    },
  );

  /// Three absolute timestamps and no duration, so a republish a few
  /// seconds later is a no-op. Absent means nothing is due until
  /// something changes.
  Future<Schedule> schedule() => reading(
    const Command.schedule(),
    (reply) => switch (reply) {
      Reply_Schedule(:final schedule) => schedule,
      _ => null,
    },
  );

  /// Tells the core where the app is. `going away` seals and sends and
  /// leaves the schedule alone; `background` stops it. Either may
  /// finish a pass on the way out, so the reply is not always `done`.
  Future<Reply> lifecycle(LifecycleEvent event) =>
      answerTo(Command.lifecycle(event: event));

  Future<Reply_HeldRows> heldRows() => reading(
    const Command.heldRows(),
    (reply) => switch (reply) {
      Reply_HeldRows rows => rows,
      _ => null,
    },
  );

  /// Only a row the server refused for good can be retried; the other
  /// two reasons clear when the fact behind them does.
  Future<void> retryHeld(String recordId) =>
      doing(Command.retryHeld(recordId: recordId));

  Future<List<Notice>> notices() => reading(
    const Command.notices(),
    (reply) => switch (reply) {
      Reply_Notices(:final notices) => notices,
      _ => null,
    },
  );

  Future<void> acknowledgeNotice(String copyId) =>
      doing(Command.acknowledgeNotice(copyId: copyId));

  /// Makes the note the notice names read as the copy [copyId], moves
  /// the copy's pictures onto it, trashes the copy and ends the notice —
  /// one write, so no Dart composes one note onto the other.
  ///
  /// Throws [CoreRefused] with `NoSuchNotice`, or with `NoSuchNote` or
  /// `NoteInTrash` naming the note or the copy; a refusal writes
  /// nothing. `NoteChanged` with origin `Local` follows for each note a
  /// session holds open.
  Future<void> keepCopyContent(String copyId) =>
      doing(Command.keepCopyContent(copyId: copyId));

  /// Puts the copy [copyId] in the trash and ends its notice, leaving
  /// the note the notice names as it is — one write, so the copy is
  /// never trashed beside a note that has gone or is in the trash.
  ///
  /// Throws [CoreRefused] as [keepCopyContent] does, in its order:
  /// `NoSuchNotice`, or `NoSuchNote` or `NoteInTrash` naming the note or
  /// the copy; a refusal writes nothing. `NoteChanged` with origin
  /// `Local` follows for the copy where a session holds it open.
  Future<void> keepNote(String copyId) =>
      doing(Command.keepNote(copyId: copyId));

  Future<Settings> settings() => reading(
    const Command.settings(),
    (reply) => switch (reply) {
      Reply_Settings(:final settings) => settings,
      _ => null,
    },
  );

  Future<void> setTrashWindowDays(int days) =>
      doing(Command.setTrashWindowDays(days: days));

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

  /// How many notes a shorter window would stop showing — the warning a
  /// settings screen draws before it shortens one.
  Future<int> trashDueUnder(int days) => reading(
    Command.trashDueUnder(days: days),
    (reply) => switch (reply) {
      Reply_TrashDueUnder(:final count) => count,
      _ => null,
    },
  );
}
