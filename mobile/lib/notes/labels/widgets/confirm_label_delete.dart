import 'package:flutter/material.dart';

import '../../../shared/confirm_step.dart';

/// Whether the person confirmed moving the label called [name] to the
/// label trash.
///
/// Honest about what happens, which is little: `TrashLabel` hides the
/// label and touches no note. The notes keep it until it is deleted from
/// the trash, which is why it can come back.
Future<bool> confirmTrashLabel(BuildContext context, {required String name}) =>
    confirmStep(
      context,
      title: 'Delete "$name"?',
      message:
          'This hides it from all your notes. They keep it until you delete '
          'the label from the trash, so you can put it back.',
      action: 'Delete',
    );

/// Whether the person confirmed deleting the trashed label called
/// [name] for good.
///
/// Says what `PurgeLabel` does, because the core does it: the label
/// comes off every note that carried it and out of their history
/// (ADR-0018). Nothing in this shell strips it.
Future<bool> confirmPurgeLabel(BuildContext context, {required String name}) =>
    confirmStep(
      context,
      title: 'Delete "$name" forever?',
      message:
          'The name is removed from every note, on every device, and from '
          'their history. This cannot be undone.',
      action: 'Delete forever',
    );
