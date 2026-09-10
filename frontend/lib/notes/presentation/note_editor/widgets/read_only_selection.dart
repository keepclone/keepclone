import 'package:appflowy_editor/appflowy_editor.dart';
import 'package:flutter/material.dart';

/// Keeps a note that refuses edits down to text: no caret in its body, and
/// one selection across the whole note rather than one per field.
///
/// **A caret means "type here", and a note that will not take typing should
/// not draw one.** Every other control on the screen says the note cannot be
/// written — the app bar's are greyed, the bottom bar's are greyed — and the
/// title already refuses a caret for free, because
/// `TextField(readOnly: true)` resolves `showCursor` to `!readOnly`. Only the
/// body disagreed. This is the reversal of the half of `B016` that kept it.
///
/// **The range stays, and that is the whole point of doing this by hand.**
/// `disableSelectionService: true` would take the caret and the drag
/// handles, the magnifier and the range with it, and the range is how text
/// leaves a note this device may not write — a conflict copy worth rescuing,
/// or a note in the trash. On Android it is the only route, since `B016`
/// dropped the keyboard service and the hardware copy shortcuts with it.
/// Google Keep refuses the selection too; this app differs deliberately
/// (`frontend/doc/architecture/editor-screen.md`).
///
/// **The value is refused, never the gesture.** What separates a caret from a
/// range here is which gesture made it — a tap against a long press or a drag
/// — and the package's `registerGestureInterceptor` cannot be used to tell
/// them apart: the mobile selection service keeps the interceptor list and
/// never asks it, so a rule built on it would pass a widget test, which
/// always builds the desktop service, and change nothing on the device it was
/// written for. A collapsed selection arriving is cleared instead. Both
/// services listen to `selectionNotifier` themselves and drop their painted
/// cursor when it goes null, so nothing else has to be told.
///
/// **Which direction is built on what.** The screen's own pair for a live
/// note (`note_editor_screen.dart`) is both halves on focus: the title taking
/// focus clears the body's selection, and the body taking the caret hands
/// focus to the editor. Neither works here, because a read-only note on a
/// phone is built with `disableKeyboardService: true`, which builds no
/// `KeyboardServiceWidget` — and that widget is the only thing
/// `AppFlowyEditor.focusNode` is ever passed to, so the body has no focus to
/// take and the title is never asked to give its own up. So the *watching*
/// is on the two selections. What the body's range then takes from the title
/// is both its selection and its focus.
///
/// **The focus has to go, because collapsing the selection is not enough and
/// the framework will not let it be.** A collapsed selection in a read-only
/// field paints no cursor, but a touch platform still draws the collapsed
/// *drag handle* over it: `SelectionOverlay` builds a start handle for a
/// collapsed selection and hides only the end one. Clearing to
/// `TextSelection.invalid` does not help, because
/// `EditableTextState._didChangeTextEditingValue` puts the cursor back at the
/// end of the text whenever a focused field is left with an invalid one —
/// and its own comment says why it does it there rather than on focus:
/// doing it through focus "makes selection handles visible on Android". A
/// focused field always holds a valid selection, and a valid selection on a
/// touch platform always has a handle. Losing focus is what disposes the
/// overlay (`EditableTextState._handleFocusChanged`), and it is the mechanism
/// two ordinary text fields already use on each other.
///
/// **Taking it costs the desktop nothing, and no platform test is needed to
/// see that.** `unfocus()` hands focus to the enclosing `FocusScope`, an
/// ancestor of the editor's own node, which would take the hardware Ctrl+C
/// down with it — except that on any platform where the editor still has a
/// keyboard service, that service requests focus for itself for every
/// selection arriving as a `SelectionUpdateReason.uiEvent`
/// (`keyboard_service_widget.dart`), which is what a gesture-made range is.
/// This listener runs first, so the unfocus is transient exactly where it
/// would have cost something and load-bearing exactly where nothing is left
/// below the title to feed.
///
/// Disabled, it leaves the child untouched and holds no listener, so a note
/// the device may write carries none of this.
class ReadOnlySelection extends StatefulWidget {
  const ReadOnlySelection({
    super.key,
    required this.editorState,
    required this.titleController,
    required this.titleFocus,
    required this.enabled,
    required this.child,
  });

  /// The body whose selection is watched. May be replaced: a version
  /// arriving from the account swaps the session's whole state, and a
  /// listener left on the old one is a leak one way and a silently dead rule
  /// the other (`doc/adr/0030-versions-arriving-under-a-live-editor.md`).
  final EditorState editorState;

  /// The title, which is the note's other selection.
  final TextEditingController titleController;

  /// Whether the note refuses edits. False holds no listener at all.
  final bool enabled;

  /// The title's focus, dropped along with its selection when the body
  /// takes the note's selection.
  final FocusNode titleFocus;

  final Widget child;

  @override
  State<ReadOnlySelection> createState() => _ReadOnlySelectionState();
}

class _ReadOnlySelectionState extends State<ReadOnlySelection> {
  /// What the two listeners are registered against, or null while this does
  /// not apply. Held rather than re-derived, because both are replaceable.
  EditorState? _watchedBody;
  TextEditingController? _watchedTitle;

  @override
  void initState() {
    super.initState();
    _followTheNote();
  }

  @override
  void didUpdateWidget(ReadOnlySelection oldWidget) {
    super.didUpdateWidget(oldWidget);
    _followTheNote();
  }

  @override
  void dispose() {
    _watchedBody?.selectionNotifier.removeListener(_onBodySelectionChanged);
    _watchedTitle?.removeListener(_onTitleSelectionChanged);
    super.dispose();
  }

  /// Watches the note this now applies to instead of whatever it was
  /// watching, and takes a caret that was already standing on it.
  void _followTheNote() {
    final wasWatching = _watchedBody;
    final body = widget.enabled ? widget.editorState : null;
    final title = widget.enabled ? widget.titleController : null;
    if (!identical(body, _watchedBody)) {
      _watchedBody?.selectionNotifier.removeListener(_onBodySelectionChanged);
      _watchedBody = body;
      body?.selectionNotifier.addListener(_onBodySelectionChanged);
    }
    if (!identical(title, _watchedTitle)) {
      _watchedTitle?.removeListener(_onTitleSelectionChanged);
      _watchedTitle = title;
      title?.addListener(_onTitleSelectionChanged);
    }
    if (body != null && !identical(body, wasWatching)) {
      _takeAStandingCaret();
    }
  }

  /// Drops a caret the body was already holding when the note stopped
  /// taking edits — sync freezing it under the user is the case — and leaves
  /// a standing range alone.
  ///
  /// **After the frame, because this is reached from [didUpdateWidget].**
  /// Clearing the selection notifies listeners, and the bottom strip is one
  /// of them: marking it dirty from inside the build that reached here is
  /// the framework's "setState called during build".
  void _takeAStandingCaret() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final body = _watchedBody;
      final standing = body?.selection;
      if (body == null || standing == null || !standing.isCollapsed) return;
      body.selection = null;
    });
  }

  /// Refuses a caret in the body, and gives the note's one selection to a
  /// range that lands there.
  ///
  /// Clearing re-enters this listener with a null selection, which returns
  /// at the first line — so a tap on a read-only body terminates in two
  /// passes.
  ///
  /// **The selection is cleared plainly**, unlike the screen's own
  /// `_onTitleFocusChanged`, which routes its clear through
  /// `selectionExtraInfo` to keep the keyboard service from closing an IME
  /// the title is at that moment attaching. There is nothing to protect here
  /// — a read-only note on a phone has no keyboard service at all — and that
  /// key outlives the caret move that sets it: one set here would still be
  /// standing for the next caret the screen places with the plain setter, on
  /// a note restored underneath it
  /// (`frontend/doc/architecture/editor-screen.md`).
  void _onBodySelectionChanged() {
    final body = _watchedBody;
    final selection = body?.selection;
    if (body == null || selection == null) return;
    if (selection.isCollapsed) {
      body.selection = null;
      return;
    }
    _takeTheTitlesSelection();
  }

  /// Gives the note's one selection to a range in the title.
  ///
  /// A controller reports every change it has, text included, so the range
  /// is what is read rather than the fact that it fired. The guard on the
  /// body already being clear is what keeps this from re-notifying a
  /// notifier that fires on every assignment, equal or not.
  void _onTitleSelectionChanged() {
    final title = _watchedTitle;
    final body = _watchedBody;
    if (title == null || body == null) return;
    if (title.selection.isCollapsed || body.selection == null) return;
    body.selection = null;
  }

  /// Leaves the title selectable and takes the run it is holding, along
  /// with the focus that would go on drawing a handle over it.
  ///
  /// The selection is collapsed rather than invalidated, because a focused
  /// field refuses to hold an invalid one — and it is collapsed as well as
  /// unfocused, because a range left standing in the controller is painted
  /// again by any route that returns focus without placing a caret.
  ///
  /// **A collapsed title needs neither.** `TextField._shouldShowSelectionHandles`
  /// already answers false for a read-only field whose selection is
  /// collapsed, so a title that was only tapped into has no handle to take
  /// and no focus worth taking.
  void _takeTheTitlesSelection() {
    final title = _watchedTitle;
    if (title == null) return;
    final selection = title.selection;
    if (selection.isCollapsed) return;
    title.selection = TextSelection.collapsed(offset: selection.extentOffset);
    widget.titleFocus.unfocus();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
