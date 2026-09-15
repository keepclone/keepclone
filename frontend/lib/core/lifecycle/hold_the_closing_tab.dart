/// Holds a closing browser tab while this device still owes the server
/// something, so the last edit does not wait for the next visit.
///
/// One widget and two halves, behind the signature both of them honour:
///
/// ```dart
/// HoldTheClosingTab({
///   required bool Function() whileUndelivered,
///   required Widget child,
/// })
/// ```
///
/// A widget rather than an `install(...)`, for the reason
/// `OnLeavingForeground` beside it already gives: it has a lifetime, and
/// `app.dart` wires it in one line.
///
/// [whileUndelivered] is asked at the instant the tab tries to go, and at
/// no other time. A `ValueListenable` would rebuild the tree on every
/// status tick for a value nothing draws, and a captured `bool` would be
/// the answer to an older question. It must not do I/O: `beforeunload` is
/// synchronous, so nothing started inside it ever finishes
/// (`doc/adr/0037-web-is-a-supported-target.md` r5).
///
/// The browser half registers one `beforeunload` listener for the lifetime
/// of the widget and, on a true answer, asks the browser to confirm. The
/// wording is the browser's own and has been fixed since about 2016, so
/// there is no message to hand in. It fires only once the user has
/// interacted with the page, and a mobile browser may skip it altogether
/// (`frontend/doc/architecture/outbox.md`).
///
/// Every other build renders its child and asks nothing: a desktop close is
/// `didRequestAppExit`, which is an exit this app can wait for rather than
/// one it has to block (ADR-0021).
///
/// Native answers unless `dart:js_interop` is there, which is the browser
/// and nothing else.
library;

export 'hold_the_closing_tab_native.dart'
    if (dart.library.js_interop) 'hold_the_closing_tab_web.dart';
