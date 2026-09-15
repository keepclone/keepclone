import 'dart:convert';

import 'package:http/http.dart' as http;

/// The key the API's address is carried under in `config.json`.
const backendUrlKey = 'backend_url';

/// What the enrolment screen offers a browser: the address the image that
/// served this page was told its API is at.
///
/// The app and the API are two images on two origins
/// (`doc/adr/0037-web-is-a-supported-target.md` r4), so the page's own
/// origin is no longer an answer -- it is the web port. The web image
/// renders `config.json` from `KEEPCLONE_BACKEND_URL` when it starts
/// (`doc/architecture/deployment.md`), which is what makes one published
/// image serve any deployment.
///
/// Resolved against [Uri.base] rather than the origin: that is the page's
/// own URL, path and all, so an app served under a proxy's path prefix
/// looks for the file where the proxy actually put it.
///
/// An empty string is the answer to every failure -- no file, an
/// unreadable one, a body that is not the object it should be. The field is
/// editable and a typed address works, which is what a device build does
/// anyway, so a missing config costs a browser the prefill and nothing
/// else.
Future<String> defaultServerUrlForThisBuild() async {
  final http.Response response;
  try {
    response = await http.get(Uri.base.resolve('config.json'));
  } on Exception {
    return '';
  }
  if (response.statusCode != 200) return '';
  return backendUrlFromConfig(response.body);
}

/// The address a `config.json` [body] names, or an empty string where it
/// names none.
///
/// Separate from the fetch so it can be driven without a browser: anything
/// reaching for `window` could not be tested at all
/// (`frontend/doc/architecture/testing.md`).
String backendUrlFromConfig(String body) {
  final Object? decoded;
  try {
    decoded = jsonDecode(body);
  } on FormatException {
    return '';
  }
  if (decoded is! Map<String, dynamic>) return '';
  final url = decoded[backendUrlKey];
  return url is String ? url : '';
}
