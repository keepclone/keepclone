import 'package:flutter/material.dart';

import '../../../shared/confirm_step.dart';

/// Whether the person confirmed moving [count] notes to the trash.
///
/// Trashing is reversible, but only from the trash and only for the
/// trash's seven days, and the notes are gone from every device
/// meanwhile — so the person is told before it happens. The undo
/// offered beside the notice afterwards, by the list and by the editor,
/// catches a different mistake: a decision that changes once the notes
/// have left the list.
///
/// [windowDays] is the days as `TrashWindow` answered them, never a
/// literal: how long a note is kept is the core's to say, and written
/// once there (ADR-0013).
///
/// A selection of one asks the singular question, word for word, so the
/// same press reads as the same act wherever it is made.
Future<bool> confirmTrashNotes(
  BuildContext context, {
  required int count,
  required int windowDays,
}) {
  final one = count == 1;
  return confirmStep(
    context,
    title: one ? 'Delete note?' : 'Delete $count notes?',
    message:
        '${one ? 'This note' : 'These $count notes'} will be moved to the '
        'trash and permanently deleted from all your devices after '
        '$windowDays days.',
    action: 'Delete',
  );
}
