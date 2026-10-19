import 'package:checks/checks.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/core/core_bindings.dart';

import '../../test/support/theme_fixture.dart';
import 'support/measure.dart';

/// The shell's side of the bridge against the real core, on the host and
/// with no device: the library `cd core && cargo build -p
/// keepclone-flutter` wrote is opened by path and asked its version and
/// the app's colours.
///
/// It is a test root of its own because `fvm flutter test` collects
/// `test/` and only `test/`, and this one needs a built library —
/// U008 measured a `linux/` runner against exactly this and this is what
/// earns its keep. It fails, not skips, when the library is not there.
///
/// `cd mobile && fvm flutter test tool/measure` is the line;
/// `KEEPCLONE_CORE_LIB` names another file.
void main() {
  setUpAll(() async {
    await loadCoreLibrary(coreLibraryPath());
  });

  test('the core names its version through the bridge', () async {
    check(await version()).matchesPattern(RegExp(r'^\d+\.\d+\.\d+'));
  });

  test('the core answers, through the seam main reads it from, the '
      "colours the shell's widget tests draw with", () async {
    final answered = await const GeneratedCoreBindings().theme();

    final fixture = ThemeFixture.colours;
    check(rolesOf(answered.light)).deepEquals(rolesOf(fixture.light));
    check(rolesOf(answered.dark)).deepEquals(rolesOf(fixture.dark));
    check(
      describedPalette(answered.palette),
    ).deepEquals(describedPalette(fixture.palette));
  });
}
