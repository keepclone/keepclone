/// Sentences more than one slice says, spelled once so a change to the
/// words reaches every screen that says them.
///
/// A screen decides which sentence fits; this file only spells it.
library;

/// The fact of a core that did not answer, without what it means for
/// the act that met it. A screen that says what was not done builds on
/// it: `'$coreUnreachable, so the note was not deleted.'`.
const String coreUnreachable = 'The app could not reach its own core';

/// What a screen says when a call to the core threw rather than
/// answering, and nothing more particular fits.
const String coreIsGone = '$coreUnreachable. Try again.';

/// What a screen says when the core refused because this device is no
/// longer signed in to its account.
const String signedOut = 'This device is no longer signed in to the account.';

/// What a Delete forever says when the core refused it because this
/// device holds a change of the note it cannot read yet: that change may
/// be a restore, and the note stays in the trash as this device last read
/// it. No remedy is named: it depends on the cause (a key arrives by
/// itself, a newer format needs an update), and the sync screen says it.
/// The trash's Delete forever and the editor's say it alike.
const String notDeletedOverAnUnreadChange =
    'Not deleted: another device changed this note, and this device cannot '
    'read that change yet.';
