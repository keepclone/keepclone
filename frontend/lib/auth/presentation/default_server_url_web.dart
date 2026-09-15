import 'package:web/web.dart' as web;

/// The origin this page was served from, which on a self-hosted install is
/// the server itself: the backend serves the build at its root, so one URL
/// is the whole deployment
/// (`doc/adr/0037-web-is-a-supported-target.md` r4).
///
/// The emulator alias the other half offers is wrong in every browser,
/// while the page already knows where it came from. A dev server is the
/// case where it is wrong here too -- `flutter run -d chrome` serves the
/// build from an origin of its own -- and the field is typed over then.
String defaultServerUrlForThisBuild() => web.window.location.origin;
