import 'package:flutter/material.dart';

import '../../shared/confirm_step.dart';

/// Whether the person confirmed signing this device out.
///
/// Signing out empties this device's notes, and a change that has not
/// reached the server is lost with them, so the person is told before
/// it happens. Both ways out ask this one question, word for word: the
/// account screen's `Sign out`, and the opening screen's when the
/// account would not open, which is when changes are most likely to be
/// waiting. How many are waiting, and asking only when some are, is
/// `B204`'s.
Future<bool> confirmSignOut(BuildContext context) {
  return confirmStep(
    context,
    title: 'Sign out?',
    message:
        'Every note on this device is removed. They stay on the server '
        'and come back when you sign in again.\n\n'
        'Changes that have not reached the server yet are lost.\n\n'
        'This device stops syncing at once. Its row stays on the account '
        "until a device that is still signed in removes it — the server's "
        'own copy of the sign-out may not have reached it.',
    action: 'Sign out and delete',
  );
}
