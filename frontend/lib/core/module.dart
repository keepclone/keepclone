import 'package:provider/single_child_widget.dart';

/// A feature that wires itself
/// (`doc/adr/0022-features-are-modules.md`).
///
/// One class per feature folder builds the feature's parts, publishes what
/// the rest of the app may reach, and tears down what it built. `app.dart`
/// constructs the modules in dependency order, flattens their [providers]
/// into one `MultiProvider`, and disposes them; it wires, it does not
/// implement.
///
/// What the interface obliges:
///
/// - **A module builds its own parts** in its constructor.
/// - **It takes what it needs from other modules as constructor arguments**,
///   so a feature's dependency list is readable in one place.
/// - **[providers] is its public API.** What is not on the list is the
///   feature's own business.
/// - **[dispose] tears down what the constructor built**, and nothing else.
abstract class Module {
  /// Itself, plus anything a caller should reach with `context.read<…>()`.
  List<SingleChildWidget> get providers;

  /// Releases what this module built.
  ///
  /// Deliberately `void`: a module is disposed from a widget's `dispose`,
  /// which cannot await. A module whose teardown is asynchronous starts it
  /// here and does not block the widget tree on it.
  void dispose();
}
