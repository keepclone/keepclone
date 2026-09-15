/// What the enrolment screen offers a device that has not been told a
/// server yet: the Android emulator's alias for the machine running it,
/// which is the address a developer's first run needs.
///
/// A device has no way to guess where its server is -- nothing handed it
/// one, unlike a browser, which is handed one by the image that served it
/// (`default_server_url_web.dart`). Wrong for everybody else, and meant to
/// be typed over.
///
/// A future because the other half has a file to fetch, and `main.dart`
/// awaits whichever half this build compiled.
Future<String> defaultServerUrlForThisBuild() async => 'http://10.0.2.2:8080';
