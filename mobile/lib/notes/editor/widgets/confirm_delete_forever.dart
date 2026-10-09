import 'package:flutter/material.dart';

import '../../../shared/confirm_step.dart';

/// Whether the person confirmed deleting one trashed note for good.
///
/// A delete forever is the one act on a note that destroys something,
/// on every device, with no way back (ADR-0013), so it is asked about
/// every time, in the same words from the trash and from the editor. It
/// says nothing about copies made of the note: a copy owns its text,
/// its pictures and its history, so a delete takes nothing from one
/// (`core/doc/architecture/sync.md`).
///
/// It lives in the editor, though the trash asks it too, because the
/// list already reaches the editor and the editor cannot reach the list.
Future<bool> confirmDeleteForever(BuildContext context) => confirmStep(
  context,
  title: 'Delete forever?',
  message:
      'This note is deleted from every device, with its history. This '
      'cannot be undone.',
  action: 'Delete forever',
);
