import 'dart:io';

import 'package:checks/checks.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone_core/keepclone_core.dart';

/// What a return removes, one of the two synchronous calls over the
/// bridge, against the real library: the body field asks it inside the
/// keyboard's report, so its answer has
/// to be a value and not a `Future`, and it needs no started core
/// (`core/doc/architecture/bindings.md`).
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

  test('a return on a line of spaces and a marker removes the whole line, '
      'counted in scalars, with no core started', () {
    final int removed = removedByReturn(line: '  • ');

    check(removed).equals(4);
  });

  test('a return on a line with text after its marker removes nothing', () {
    check(removedByReturn(line: '• milk')).equals(0);
    check(removedByReturn(line: '')).equals(0);
  });
}

const _hostLibrary = '../../../core/target/debug/libkeepclone_flutter.so';
