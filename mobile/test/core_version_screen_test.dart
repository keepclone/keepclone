import 'package:checks/checks.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/main.dart';

/// The shell's one screen, driven with the core's answer faked. Nothing
/// here loads the native library: `fvm flutter test` has to pass on a
/// checkout that has never run the Android cross build, so the version
/// the screen shows is injected and the library is the app's business.
void main() {
  testWidgets('the screen shows the version the core answers', (tester) async {
    await tester.pumpWidget(KeepcloneApp(coreVersion: () async => '1.2.3'));
    await tester.pumpAndSettle();

    check(find.text('core 1.2.3').evaluate()).isNotEmpty();
  });

  testWidgets('a core that will not answer says so on the screen', (
    tester,
  ) async {
    await tester.pumpWidget(
      KeepcloneApp(coreVersion: () async => throw StateError('no library')),
    );
    await tester.pumpAndSettle();

    check(find.textContaining('core unavailable').evaluate()).isNotEmpty();
  });
}
