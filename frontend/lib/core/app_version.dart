/// This build's version, as `pubspec.yaml` declares it.
///
/// A `const` rather than a read through `package_info_plus`: the one thing
/// that needs it is a diagnostic field on a quarantined record
/// (`doc/adr/0024-unapplicable-records-are-quarantined.md`), and a platform
/// plugin on every target is a steep price for a string. What a hand-kept
/// constant risks is drifting from the manifest, and
/// `test/core/app_version_test.dart` is what removes that risk.
const String appVersion = '1.0.0';
