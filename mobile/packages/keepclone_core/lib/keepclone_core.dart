/// The Dart half of the Flutter binding to the Rust core: the facade's
/// functions and types as `flutter_rust_bridge` generated them, and
/// `RustLib`, which a caller initialises once with the `ExternalLibrary`
/// to load.
library;

export 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart'
    show ExternalLibrary;

export 'src/rust/api.dart';
export 'src/rust/frb_generated.dart' show RustLib;
