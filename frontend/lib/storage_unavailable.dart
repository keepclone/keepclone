import 'package:flutter/material.dart';

/// Thrown when this installation has nowhere to keep an account's notes.
///
/// Only a browser raises it. A device has a filesystem, and a platform that
/// will not give it one has failed in a way no page of ours improves on; a
/// browser refuses for ordinary reasons — site data switched off, a private
/// window, an asset the server did not hand over — and the app has to say so
/// rather than run on a database that forgets the account on reload
/// (`doc/adr/0037-web-is-a-supported-target.md`).
class StorageUnavailable implements Exception {
  const StorageUnavailable([this.reason]);

  /// One sentence a person can read, or null where there is nothing to say
  /// beyond the headline. Never the underlying error: that goes to the log.
  final String? reason;

  @override
  String toString() =>
      reason == null ? 'StorageUnavailable' : 'StorageUnavailable: $reason';
}

/// Whether a database in the storage the browser gave this origin would
/// still be there after a reload.
///
/// drift probes the browser and takes the best it finds. Four of the five it
/// can land on keep what is written — two over the origin private file
/// system, two over IndexedDB — and `inMemory` is the fallback for a browser
/// offering neither, which is a private window or one with site data
/// switched off. A database there works perfectly and loses the account the
/// moment the tab does, which is worse than refusing to start.
///
/// Takes the name rather than `WasmStorageImplementation` itself: that enum
/// reaches this tree through `dart:js_interop`, and a test on a machine
/// cannot compile against it. A drift release that renamed a value would
/// slip past here — and would move the version in `pubspec.lock`, which
/// `web_artefacts_test.dart` does fail on.
bool browserStorageKeepsNotes(String chosenImplementation) =>
    chosenImplementation != _keepsNothing;

/// drift's name for the storage that stores nothing.
const String _keepsNothing = 'inMemory';

/// The whole app, when there is nowhere to keep notes.
///
/// It runs *instead* of the app rather than inside it, so it builds no
/// module, opens nothing and offers no retry: whatever the browser has to be
/// told to do, it is not this page's to do, and reloading is a button the
/// browser already has.
class StorageUnavailableApp extends StatelessWidget {
  const StorageUnavailableApp({this.reason, super.key});

  /// What [StorageUnavailable] knew, where it knew anything.
  final String? reason;

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'KeepClone',
    home: _StorageUnavailablePage(reason: reason),
  );
}

/// Below the `MaterialApp` rather than in it, so `Theme.of` finds the theme
/// the app just built rather than the fallback above it.
class _StorageUnavailablePage extends StatelessWidget {
  const _StorageUnavailablePage({required this.reason});

  final String? reason;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    return Scaffold(
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  'This browser cannot keep your notes',
                  style: text.headlineSmall,
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 12),
                Text(
                  reason ?? _nothingMoreToSay,
                  style: text.bodyMedium,
                  textAlign: TextAlign.center,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

const String _nothingMoreToSay =
    'The app could not open the storage it keeps notes in, so it has not '
    'started.';
