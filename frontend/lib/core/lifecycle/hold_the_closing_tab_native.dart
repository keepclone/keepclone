/// The half every build but a browser's takes: no hold, and nothing to
/// take off again.
///
/// There is no exit here to block. A window closing asks through
/// `didRequestAppExit`, which `OnLeavingForeground` answers after the flush
/// has had its bounded wait, and a process the system kills announces
/// nothing at all
/// (`doc/adr/0021-foreground-sync-and-best-effort-delivery.md`).
///
/// It takes the predicate and never asks it, which is the price of one
/// signature for both halves — the shape `platform_storage.dart` already
/// settled for a browser-only port.
void Function() installBeforeUnload(bool Function() whileUndelivered) =>
    _nothingToRemove;

void _nothingToRemove() {}
