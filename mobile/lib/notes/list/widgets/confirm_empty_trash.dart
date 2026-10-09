import 'package:flutter/material.dart';

import '../../../shared/confirm_step.dart';

/// Whether the person confirmed deleting all [count] notes in the
/// trash.
///
/// [count] is named because "empty trash" says nothing about how much
/// is in it, and the number is the difference between a tidy-up and a
/// mistake.
Future<bool> confirmEmptyTrash(BuildContext context, {required int count}) =>
    confirmStep(
      context,
      title: 'Empty trash?',
      message:
          '$count ${count == 1 ? 'note' : 'notes'} will be deleted from '
          'every device, with their history. This cannot be undone.',
      action: 'Empty trash',
    );
