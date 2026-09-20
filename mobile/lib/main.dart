import 'package:flutter/material.dart';
import 'package:keepclone_core/keepclone_core.dart';

/// The soname Android's linker resolves out of the APK's `lib/<abi>/`,
/// where Gradle packs what `cargo ndk` wrote into `jniLibs/`. The
/// generated loader's default path is a crate-local `target/release/`
/// directory no workspace build ever writes, so the library is always
/// named here rather than left to it.
const _packedLibrary = 'libkeepclone_flutter.so';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await RustLib.init(externalLibrary: ExternalLibrary.open(_packedLibrary));
  runApp(const KeepcloneApp(coreVersion: version));
}

/// The whole shell, for now: it asks the core its version and shows the
/// answer. What replaces this screen is F110's and the units after it.
///
/// `coreVersion` is injected so the widget tree can be exercised with no
/// core library present — the release library is what the app on a
/// device loads, and a widget test must not need one.
class KeepcloneApp extends StatelessWidget {
  const KeepcloneApp({required this.coreVersion, super.key});

  final Future<String> Function() coreVersion;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'keepclone',
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(seedColor: Colors.amber),
      ),
      home: CoreVersionScreen(coreVersion: coreVersion),
    );
  }
}

/// Shows what the core answers, or why it could not be asked.
class CoreVersionScreen extends StatefulWidget {
  const CoreVersionScreen({required this.coreVersion, super.key});

  final Future<String> Function() coreVersion;

  @override
  State<CoreVersionScreen> createState() => _CoreVersionScreenState();
}

class _CoreVersionScreenState extends State<CoreVersionScreen> {
  late final Future<String> _version = widget.coreVersion();

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('keepclone')),
      body: Center(
        child: FutureBuilder<String>(
          future: _version,
          builder: (context, snapshot) {
            if (snapshot.hasError) {
              return Text('core unavailable: ${snapshot.error}');
            }
            final version = snapshot.data;
            if (version == null) {
              return const CircularProgressIndicator();
            }
            return Text(
              'core $version',
              style: Theme.of(context).textTheme.headlineMedium,
            );
          },
        ),
      ),
    );
  }
}
