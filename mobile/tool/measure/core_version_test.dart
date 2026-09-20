import 'dart:io';

import 'package:checks/checks.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone_core/keepclone_core.dart';

/// The shell's side of the bridge against the real core, on the host and
/// with no device: the library `cd core && cargo build -p
/// keepclone-flutter` wrote is opened by path and asked its version.
///
/// It is a test root of its own because `fvm flutter test` collects
/// `test/` and only `test/`, and this one needs a built library —
/// U008 measured a `linux/` runner against exactly this and this is what
/// earns its keep. It fails, not skips, when the library is not there.
///
/// `cd mobile && fvm flutter test tool/measure` is the line;
/// `KEEPCLONE_CORE_LIB` names another file.
const _hostLibrary = '../core/target/debug/libkeepclone_flutter.so';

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

  test('the core names its version through the bridge', () async {
    check(await version()).matchesPattern(RegExp(r'^\d+\.\d+\.\d+'));
  });
}
