import 'package:keepclone/core/core_bindings.dart';

/// The caret the real core answers to [operation], in Unicode scalars,
/// or null where it answers none: the default every editor test fake
/// answers, so a test that types runs against the core the device has.
///
/// The five operations whose answer follows from their own offsets, as
/// `keepclone-document` computes it:
///
/// - an insert, `at` plus the scalars typed (`editor::insert_text`);
/// - a delete, the span's start, and none for an empty span
///   (`editor::delete_text`);
/// - a backspace, the caret less one, and none at the body's start
///   (`Session::backspace` deleting the character before it);
/// - a forward delete, the caret (`editor::delete_forward`);
/// - a return, `at + 1` (`editor::split_line`).
///
/// **Not exact everywhere, and the shell reads none of the cases it
/// misses.** The shell reads an answer only while checkboxes show, and
/// only to an operation that decides the caret (`_answered` in
/// `open_note_editor.dart`). With checkboxes shown, a forward delete at
/// a row's end or at the body's end answers none
/// (`editor::delete_forward`), not the caret; a forward delete never
/// decides the caret. With them hidden the core can answer otherwise —
/// a backspace that takes an automatic edit back answers none, a return
/// that continues a list answers after the marker — and the shell drops
/// the answer there.
///
/// **A join and an added item answer none here.** The core answers the
/// end of the item above in the checklist's order and the new item's
/// start; both follow from the order, which no fake keeps, so a test
/// about either sets its caret itself. Every other operation answers
/// none, as in the core.
int? answeredCaret(Operation operation) => switch (operation) {
  Operation_InsertText(:final at, :final text) => at + text.runes.length,
  Operation_DeleteText(:final at, :final end) => at == end ? null : at,
  Operation_Backspace(:final caret) => caret == 0 ? null : caret - 1,
  Operation_DeleteForward(:final caret) => caret,
  Operation_SplitLine(:final at) => at + 1,
  _ => null,
};
