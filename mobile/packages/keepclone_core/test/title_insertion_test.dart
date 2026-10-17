import 'dart:io';

import 'package:checks/checks.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone_core/keepclone_core.dart';

/// The title's synchronous call over the bridge, against the real
/// library: the title field asks it before it draws a keystroke or a
/// paste, so its answer has to be a value and not a `Future`, and it
/// needs no started core (`core/doc/architecture/bindings.md`).
void main() {
  setUpAll(() async {
    final path = Platform.environment['KEEPCLONE_CORE_LIB'] ?? _hostLibrary;
    if (!File(path).existsSync()) {
      fail(
        'no core library at $path; run '
        '`cd core && cargo build -p keepclone-flutter` first',
      );
    }
    await RustLib.init(externalLibrary: ExternalLibrary.open(path));
  });

  test('a paste past the room left is cut to fill the title to 999, '
      'counted in scalars, with no core started', () {
    final answer = titleInsertion(titleLength: 997, text: '😀é😀');

    check(answer).equals(const TitleInsertion(text: '😀é', cut: true));
  });

  test('a paste that fits comes back with its line breaks folded and '
      'is not cut', () {
    final answer = titleInsertion(titleLength: 0, text: 'one\r\ntwo\nthree');

    check(
      answer,
    ).equals(const TitleInsertion(text: 'one two three', cut: false));
  });

  test('a title with no room takes nothing', () {
    final answer = titleInsertion(titleLength: 999, text: 'x');

    check(answer).equals(const TitleInsertion(text: '', cut: true));
  });
}

const _hostLibrary = '../../../core/target/debug/libkeepclone_flutter.so';
