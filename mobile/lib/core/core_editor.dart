import 'dart:typed_data';

import 'core_bindings.dart';
import 'core_client.dart';

/// One note being written: the session, the operations, undo and redo,
/// the carets the core holds, which marks are on and a picture's bytes.
///
/// **Every offset here counts Unicode scalar values**, `\n`s included —
/// not UTF-16 code units, which is what a Dart text field speaks. The
/// mapping between them belongs to the screen that owns the field
/// (`F113`); a shell that gets it wrong meets `Failure.offsetOutOfRange`
/// with nothing written.
///
/// **A shell that never closes a note keeps that session, its undo stack
/// and its carets for the process's life.**
extension CoreEditor on CoreClient {
  /// Opens the editor session. A note already open answers as it is and
  /// keeps the session it has; there is no reference count under it.
  Future<void> openNote(String noteId) =>
      doing(Command.openNote(noteId: noteId));

  Future<void> closeNote(String noteId) =>
      doing(Command.closeNote(noteId: noteId));

  /// The whole note, unbounded — a card's preview is cut and an
  /// editor's lines are not, which is why this is not the `Card`.
  Future<Note> note(String noteId) => reading(
    Command.note(noteId: noteId),
    (reply) => switch (reply) {
      Reply_NoteRead(:final note) => note,
      _ => null,
    },
  );

  /// One editor operation, stored at once and sealed by the next pass.
  /// `can_undo` and `can_redo` ride on the answer, so the two buttons
  /// cost no round trip of their own.
  ///
  /// **`view` is what the offsets are counted in**: the note the shell
  /// last drew, plus every operation it has sent since — `Note.view`,
  /// carried back. The core reads them through whatever landed after
  /// that view, so a character typed while another device's edit is in
  /// the note lands where it was typed. One naming a view the core no
  /// longer holds is `Failure.viewOutOfDate`, with nothing written and
  /// no retry: the shell reads the note again.
  Future<Reply_Edited> edit({
    required String noteId,
    required Operation operation,
    required int view,
  }) => reading(
    Command.edit(noteId: noteId, operation: operation, view: view),
    (reply) => switch (reply) {
      Reply_Edited edited => edited,
      _ => null,
    },
  );

  Future<Reply_Edited> undo(String noteId) => reading(
    Command.undo(noteId: noteId),
    (reply) => switch (reply) {
      Reply_Edited edited => edited,
      _ => null,
    },
  );

  Future<Reply_Edited> redo(String noteId) => reading(
    Command.redo(noteId: noteId),
    (reply) => switch (reply) {
      Reply_Edited edited => edited,
      _ => null,
    },
  );

  /// Asks the core to hold the caret across what a pass brings in, and
  /// answers a token. The anchor never leaves the core; the token is
  /// spent by resolving it, and there is no release command. The core
  /// keeps only the newest held caret per note: each hold replaces the
  /// note's previous one, whose token [resolveCaret] then refuses.
  /// `view` is as [edit]'s: an anchor is taken against the view the
  /// caret was counted in, not against the document as it stands.
  Future<int> holdCaret({
    required String noteId,
    required int at,
    required int view,
  }) => reading(
    Command.holdCaret(noteId: noteId, at: at, view: view),
    (reply) => switch (reply) {
      Reply_CaretHeld(:final anchorId) => anchorId,
      _ => null,
    },
  );

  Future<int> resolveCaret({required String noteId, required int anchorId}) =>
      reading(
        Command.resolveCaret(noteId: noteId, anchorId: anchorId),
        (reply) => switch (reply) {
          Reply_CaretAt(:final at) => at,
          _ => null,
        },
      );

  /// Which of bold, italic and underline the formatting strip shows as
  /// on for the selection `at..end`: what a press, or a character typed
  /// there, would act on. Under a caret that is a toggle pressed there
  /// since the caret last moved, else the mark of the character before
  /// it; over a range, a mark every character of it carries. `view` is
  /// as [edit]'s. It reads and changes nothing, the pressed toggle
  /// included; refused as [holdCaret] is.
  Future<Reply_MarksOn> marksOn({
    required String noteId,
    required int at,
    required int end,
    required int view,
  }) => reading(
    Command.marksOn(noteId: noteId, at: at, end: end, view: view),
    (reply) => switch (reply) {
      Reply_MarksOn marks => marks,
      _ => null,
    },
  );

  /// The picture's bytes, from this device or by one download. It reads
  /// and changes nothing, which is why it is a command and not an
  /// operation.
  Future<Uint8List> attachmentBytes(String hash) => reading(
    Command.attachmentBytes(hash: hash),
    (reply) => switch (reply) {
      Reply_Bytes(:final bytes) => bytes,
      _ => null,
    },
  );

  /// Ends the wait on one picture whose download failed, so the next
  /// [attachmentBytes] for it asks the account at once: a person's tap
  /// on the picture's tile. Every other picture keeps its wait. It asks
  /// nothing itself; the tile then loads the picture again.
  Future<void> tryPictureAgain(String hash) =>
      doing(Command.tryPictureAgain(hash: hash));
}
