import 'package:checks/checks.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/auth/presentation/default_server_url_web.dart';

/// What a browser makes of the `config.json` the web image renders from
/// `KEEPCLONE_BACKEND_URL` (`doc/architecture/deployment.md`).
///
/// The fetch itself is not driven here: it is the one line that needs a
/// page, and what can go wrong in it -- no file, a refusal -- ends in the
/// same empty string these cases do.
void main() {
  test('a config naming a backend is where the server field starts', () {
    final url = backendUrlFromConfig('{"backend_url": "https://api.example"}');

    check(url).equals('https://api.example');
  });

  test('a config the image rendered with nothing to say offers nothing', () {
    final url = backendUrlFromConfig('{"backend_url": ""}');

    check(url).equals('');
  });

  test('a body that is not a config leaves the field empty', () {
    // What a proxy answering with its own error page looks like from here,
    // and what a 200 carrying HTML would be.
    check(backendUrlFromConfig('<!doctype html>')).equals('');
    check(backendUrlFromConfig('')).equals('');
    check(backendUrlFromConfig('["https://api.example"]')).equals('');
    check(backendUrlFromConfig('{"backend_url": 8080}')).equals('');
    check(backendUrlFromConfig('{}')).equals('');
  });
}
