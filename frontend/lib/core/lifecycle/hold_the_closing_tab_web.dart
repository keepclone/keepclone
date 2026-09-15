/// The browser half: one `beforeunload` listener, and the answer that puts
/// the browser's own confirmation up.
///
/// The contract, and why the predicate is a function rather than a
/// listenable, is on `hold_the_closing_tab.dart`. The exit a device gets
/// instead is `OnLeavingForeground`'s.
library;

import 'dart:js_interop';

import 'package:web/web.dart' as web;

/// Listens until the returned remover is called.
///
/// [whileUndelivered] is asked inside the event, so it must answer without
/// doing any work: the event is synchronous, and a browser that has decided
/// to unload the document does not come back for what was started in it.
void Function() installBeforeUnload(bool Function() whileUndelivered) {
  void onBeforeUnload(web.BeforeUnloadEvent event) {
    if (!whileUndelivered()) return;
    // The trigger the specification names, and then the legacy one older
    // browsers still read. Neither carries a message: the wording is the
    // browser's (`doc/adr/0037-web-is-a-supported-target.md` r5).
    event.preventDefault();
    event.returnValue = '';
  }

  // Converted once, because `.toJS` hands back a **new** JavaScript
  // function on every call: removing through a second conversion removes
  // nothing, and the handler then outlives whatever installed it. The
  // remover closes over this one object (`dart:js_interop`).
  final listener = onBeforeUnload.toJS;
  web.window.addEventListener('beforeunload', listener);
  return () => web.window.removeEventListener('beforeunload', listener);
}
