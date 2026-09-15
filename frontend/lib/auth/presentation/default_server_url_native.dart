/// What the enrolment screen offers a device that has not been told a
/// server yet: the Android emulator's alias for the machine running it,
/// which is the address a developer's first run needs.
///
/// A device has no way to guess where its server is -- it was not handed
/// one, unlike a browser, which was served by it
/// (`default_server_url_web.dart`). Wrong for everybody else, and meant to
/// be typed over.
String defaultServerUrlForThisBuild() => 'http://10.0.2.2:8080';
