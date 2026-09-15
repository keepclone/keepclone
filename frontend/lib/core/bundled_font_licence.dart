import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Puts the bundled Roboto's licence into Flutter's licence registry.
///
/// The Open Font License asks that a copy of it travel with every
/// redistributed copy of the font, and serving the web build hands the
/// faces to every browser that loads the app. The registry is the one
/// place a Flutter build carries licence text that ships with it rather
/// than only with the source, so the asset is read back here instead of
/// sitting in the repository alone.
///
/// Lazy by construction: [LicenseRegistry] only drains the stream when
/// something asks what this app is made of, so startup pays nothing.
void registerBundledFontLicence() {
  LicenseRegistry.addLicense(() async* {
    final licence = await rootBundle.loadString('fonts/OFL.txt');
    yield LicenseEntryWithLineBreaks(const ['Roboto'], licence);
  });
}
