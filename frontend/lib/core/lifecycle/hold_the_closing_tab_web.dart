/// The browser half of `hold_the_closing_tab.dart`: one `beforeunload`
/// listener, and the answer that puts the browser's own confirmation up.
library;

import 'dart:js_interop';

import 'package:flutter/widgets.dart';
import 'package:web/web.dart' as web;

/// Asks before the tab goes, while [whileUndelivered] says this device is
/// still holding something the server has not got.
///
/// The contract, and why the predicate is a function rather than a
/// listenable, is on `hold_the_closing_tab.dart`.
class HoldTheClosingTab extends StatefulWidget {
  const HoldTheClosingTab({
    super.key,
    required this.whileUndelivered,
    required this.child,
  });

  final bool Function() whileUndelivered;
  final Widget child;

  @override
  State<HoldTheClosingTab> createState() => _HoldTheClosingTabState();
}

class _HoldTheClosingTabState extends State<HoldTheClosingTab> {
  /// Converted once, because `.toJS` hands back a **new** JavaScript
  /// function on every call: removing the listener through a second
  /// conversion removes nothing, and the handler then outlives the widget
  /// holding a reference to it (`dart:js_interop`).
  late final JSFunction _listener = _onBeforeUnload.toJS;

  @override
  void initState() {
    super.initState();
    web.window.addEventListener('beforeunload', _listener);
  }

  @override
  void dispose() {
    web.window.removeEventListener('beforeunload', _listener);
    super.dispose();
  }

  /// Reads one value and answers. Nothing here may push, await or log: the
  /// event is synchronous, and a browser that has decided to unload the
  /// document does not come back for what was started inside it.
  void _onBeforeUnload(web.BeforeUnloadEvent event) {
    if (!widget.whileUndelivered()) return;
    // The trigger the specification names, and then the legacy one older
    // browsers still read. Neither carries a message: the wording is the
    // browser's (`doc/adr/0037-web-is-a-supported-target.md` r5).
    event.preventDefault();
    event.returnValue = '';
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
