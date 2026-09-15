import 'package:flutter/widgets.dart';

/// The half every build but a browser's takes: the child, and nothing else.
///
/// There is no exit here to block. A window closing asks through
/// `didRequestAppExit`, which `OnLeavingForeground` answers after the flush
/// has had its bounded wait, and a process the system kills announces
/// nothing at all
/// (`doc/adr/0021-foreground-sync-and-best-effort-delivery.md`).
///
/// It takes [whileUndelivered] and never calls it, which is the price of
/// one signature for both halves — the shape `platform_storage.dart`
/// already settled for a browser-only port.
class HoldTheClosingTab extends StatelessWidget {
  const HoldTheClosingTab({
    super.key,
    required this.whileUndelivered,
    required this.child,
  });

  final bool Function() whileUndelivered;
  final Widget child;

  @override
  Widget build(BuildContext context) => child;
}
