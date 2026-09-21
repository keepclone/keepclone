/// The Dart half of the Flutter binding to the Rust core: the facade's
/// functions and types as `flutter_rust_bridge` generated them, and
/// `RustLib`, which a caller initialises once with the `ExternalLibrary`
/// to load.
library;

export 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart'
    show ExternalLibrary;

export 'src/rust/api.dart';
export 'src/rust/frb_generated.dart' show RustLib;
// The command vocabulary, generated from
// `keepclone_core::application::messages` rather than from `api.rs`, so
// it lands in its own file. It is the same surface and reaches a caller
// through the same import.
export 'src/rust/third_party/keepclone_core.dart';
export 'src/rust/third_party/keepclone_core/application/messages.dart';
