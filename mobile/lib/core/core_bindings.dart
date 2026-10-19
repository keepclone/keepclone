/// The one file in this tree that names the generated package.
///
/// Everything the binding generated — `Command`, `Reply`, `CoreEvent`,
/// `Failure` and every value they carry — is re-exported from here, so a
/// screen speaks the core's vocabulary without a second set of models
/// and a converter between them. What must be reached in one place is
/// the machinery around those values: `RustLib`, `ExternalLibrary` and
/// the generated free functions.
library;

import 'package:keepclone_core/keepclone_core.dart' as generated;

export 'package:keepclone_core/keepclone_core.dart'
    hide RustLib, ExternalLibrary;

/// The generated free functions, as a seam.
///
/// An interface rather than a direct call, because everything above it
/// is then exercisable with no core library present — which is what
/// `fvm flutter test` runs.
abstract interface class CoreBindings {
  /// Subscribes the event stream and starts the core.
  ///
  /// **The future answers once the core has started, or once a second
  /// call has re-subscribed**: the new stream is the one the core raises
  /// into from then on. A core that could not start throws
  /// `CoreUnavailable` from it. A `dispatch` made before it answered
  /// can reach the core first (`core/doc/architecture/bindings.md`).
  ///
  /// **`BridgeCoreClient` is where that throw stops.** It sends no
  /// command before the future has answered and none after it threw,
  /// and what a screen sees is `CoreClient.events`, which carries
  /// events and never an error.
  ///
  /// [mover] says who carries a picture's upload: the core itself, or
  /// this shell, with the directory the core writes each order's file
  /// copy into. A call that only re-subscribes a live core reads it
  /// not: one process holds one session.
  Future<Stream<generated.CoreEvent>> start({
    required String databasePath,
    required generated.UploadMover mover,
    required Future<generated.StoreEntry> Function(String name) read,
    required Future<generated.StoreWrite> Function(String name, String value)
    write,
    required Future<generated.StoreWrite> Function(String name) remove,
  });

  Future<generated.Reply> dispatch({
    required int commandId,
    required generated.Command command,
  });

  /// Removes the database at [databasePath] with its side files, and
  /// binds a new one to the account the store's kept entries name; the
  /// entries themselves stay. What a shell offers after a start that
  /// could not open its notes, before starting again.
  ///
  /// It sends no command and needs no started core: it is refused, and
  /// removes nothing, while a live one holds the database. A refusal is
  /// thrown as `CoreStartOverError`. The store's three functions are
  /// [start]'s.
  Future<void> startOver({
    required String databasePath,
    required Future<generated.StoreEntry> Function(String name) read,
    required Future<generated.StoreWrite> Function(String name, String value)
    write,
    required Future<generated.StoreWrite> Function(String name) remove,
  });

  /// The core's own version, for the header of a shared log. It needs
  /// the library loaded and no started core.
  Future<String> version();

  /// The app's colours: the two schemes the theme is built from and the
  /// palette the colour sheet offers. It needs the library loaded and no
  /// started core, and it does not fail.
  Future<generated.ThemeColours> theme();

  /// How many scalars a return on [line] removes while the checkboxes
  /// are hidden: the whole line where that return ends a list, 0
  /// otherwise. **Synchronous**, as [titleInsertion] is: it is pure,
  /// and needs the library loaded and no started core.
  int removedByReturn(String line);

  /// What a title insert of [text] writes into a title of
  /// [titleLength] scalars, counted without the range the same edit
  /// deletes: the text folded to one line and cut to the room left,
  /// and whether it was cut. **Synchronous** and pure, as
  /// [removedByReturn] is.
  generated.TitleInsertion titleInsertion(int titleLength, String text);
}

/// The real bindings, over the library the process loaded.
final class GeneratedCoreBindings implements CoreBindings {
  const GeneratedCoreBindings();

  @override
  Future<Stream<generated.CoreEvent>> start({
    required String databasePath,
    required generated.UploadMover mover,
    required Future<generated.StoreEntry> Function(String name) read,
    required Future<generated.StoreWrite> Function(String name, String value)
    write,
    required Future<generated.StoreWrite> Function(String name) remove,
  }) => generated.start(
    databasePath: databasePath,
    mover: mover,
    read: read,
    write: write,
    remove: remove,
  );

  @override
  Future<generated.Reply> dispatch({
    required int commandId,
    required generated.Command command,
  }) => generated.dispatch(commandId: commandId, command: command);

  @override
  Future<void> startOver({
    required String databasePath,
    required Future<generated.StoreEntry> Function(String name) read,
    required Future<generated.StoreWrite> Function(String name, String value)
    write,
    required Future<generated.StoreWrite> Function(String name) remove,
  }) => generated.startOver(
    databasePath: databasePath,
    read: read,
    write: write,
    remove: remove,
  );

  @override
  Future<String> version() => generated.version();

  @override
  Future<generated.ThemeColours> theme() => generated.theme();

  @override
  int removedByReturn(String line) => generated.removedByReturn(line: line);

  @override
  generated.TitleInsertion titleInsertion(int titleLength, String text) =>
      generated.titleInsertion(titleLength: titleLength, text: text);
}

/// Opens the core's library for this process. The generated loader's
/// own default path is a crate-local directory no workspace build ever
/// writes, so the library is always named rather than left to it.
Future<void> loadCoreLibrary(String soname) => generated.RustLib.init(
  externalLibrary: generated.ExternalLibrary.open(soname),
);
