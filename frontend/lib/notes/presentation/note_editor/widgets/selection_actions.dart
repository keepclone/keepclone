import 'package:appflowy_editor/appflowy_editor.dart';
import 'package:flutter/material.dart';

import 'note_selection_toolbar.dart';

/// Raises the platform's selection popup over the note's body on a touch
/// platform, and takes it away again.
///
/// **AppFlowy offers no hook for this on a phone.** Its touch selection
/// service draws the two drag handles and the magnifier itself and has no
/// `contextMenuBuilder` — the package's own answer is `MobileFloatingToolbar`,
/// which supplies no row of its own, hands its builder only the top of the
/// selection, and would need an `EditorScrollController` rebuilt every time a
/// version replaces the `EditorState` (`ADR-0030`). So the popup is hosted
/// here, on the framework's own [ContextMenuController], which is what a
/// `TextField` uses: one menu app-wide, in the root overlay, with the ambient
/// themes captured.
///
/// **The selection is watched rather than the gesture**, so every route into
/// one is covered — a long press, a drag of a handle, select-all from the
/// toolbar itself, Ctrl+A.
///
/// **What that watching has to distinguish is a caret from a re-tapped
/// caret**, because a field does: placing the caret shows no popup, and
/// tapping it where it already sits does. Both arrive here as one
/// assignment to `selectionNotifier`, and the pair that tells them apart is
/// the value and the reason — AppFlowy re-assigns the *same* collapsed
/// selection on the second tap (`PropertyValueNotifier` fires on every
/// assignment, equal or not) and marks it
/// `SelectionUpdateReason.uiEvent`, which a transaction's own re-assignment
/// is not. A range needs neither test: it shows however it was made.
///
/// Three further things are load-bearing:
///
/// - the listener is moved in [didUpdateWidget], because a version arriving
///   from the account replaces the whole [EditorState] (`ADR-0030`) and a
///   listener left on the old one would hold the popup over a document that
///   no longer holds that run;
/// - the anchors are read in a post-frame callback, because
///   `EditorState.selectionRects` reads render objects that, while the
///   notifier is firing, still describe the frame before the change — the
///   same reason `HashtagLabelPicker` beside this defers its placement;
/// - the popup it shows is [NoteSelectionMenu] rather than the toolbar
///   itself, so the clipboard is answered the same way it is for the
///   right-click host, and the two cannot come to different conclusions
///   about paste.
///
/// A scroll takes it away, and so does the note turning read-only under it:
/// it is anchored to a rectangle in screen coordinates, and its entries were
/// built against a note that still took edits.
class SelectionActions extends StatefulWidget {
  const SelectionActions({
    super.key,
    required this.editorState,
    required this.enabled,
    required this.readOnly,
    required this.child,
  });

  /// The body whose selection is watched. May be replaced (`ADR-0030`).
  final EditorState editorState;

  /// Whether this host is the live one. False on desktop and web, where the
  /// package's own `contextMenuBuilder` raises the same widget on a
  /// right-click and two hosts would disagree about one selection.
  final bool enabled;

  /// Whether the note refuses edits, which decides what the popup offers.
  final bool readOnly;

  final Widget child;

  @override
  State<SelectionActions> createState() => _SelectionActionsState();
}

class _SelectionActionsState extends State<SelectionActions> {
  final _menu = ContextMenuController();

  /// The selection the popup should be up for, or null for none. Decided
  /// when the notifier fires and not when the frame is built, because the
  /// re-tap it turns on can only be read at that moment.
  Selection? _wanted;

  /// What the notifier last reported, which is what a re-tap is equal to.
  Selection? _seen;

  bool _refreshQueued = false;

  @override
  void initState() {
    super.initState();
    widget.editorState.selectionNotifier.addListener(_onSelectionChanged);
  }

  @override
  void didUpdateWidget(SelectionActions oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.editorState != widget.editorState) {
      oldWidget.editorState.selectionNotifier.removeListener(
        _onSelectionChanged,
      );
      widget.editorState.selectionNotifier.addListener(_onSelectionChanged);
      _seen = null;
      _hide();
    }
    // A note frozen by sync while its popup is up is offering cut and paste
    // it would drop on the floor: `EditorState.apply` returns early once the
    // editor is not editable.
    if (oldWidget.readOnly != widget.readOnly ||
        oldWidget.enabled != widget.enabled) {
      _hide();
    }
  }

  @override
  void dispose() {
    widget.editorState.selectionNotifier.removeListener(_onSelectionChanged);
    _menu.remove();
    super.dispose();
  }

  /// Decides what the popup should be up for, then defers the showing.
  void _onSelectionChanged() {
    final selection = widget.editorState.selection;
    final wasSeen = _seen;
    _seen = selection;
    _wanted = switch (selection) {
      null => null,
      final it when !it.isCollapsed => it,
      final it when _isARetap(it, wasSeen) => it,
      _ => null,
    };
    _queueRefresh();
  }

  /// Whether the caret was tapped where it already sat, which is the one way
  /// a collapsed selection raises a popup.
  bool _isARetap(Selection selection, Selection? wasSeen) =>
      selection == wasSeen &&
      widget.editorState.selectionUpdateReason == SelectionUpdateReason.uiEvent;

  /// Recomputes after the frame, and only once per frame.
  void _queueRefresh() {
    if (_refreshQueued) return;
    _refreshQueued = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _refreshQueued = false;
      if (mounted) _refresh();
    });
  }

  void _refresh() {
    final anchors = widget.enabled && _wanted != null
        ? _anchorsAtSelection()
        : null;
    if (anchors == null) {
      _hide();
      return;
    }
    _show(anchors);
  }

  void _show(TextSelectionToolbarAnchors anchors) {
    _menu.remove();
    _menu.show(
      context: context,
      contextMenuBuilder: (_) => NoteSelectionMenu(
        editorState: widget.editorState,
        anchors: anchors,
        readOnly: widget.readOnly,
        onDismiss: _hide,
      ),
    );
  }

  void _hide() => _menu.remove();

  /// Where the popup points, in the screen's coordinates — which is the
  /// root overlay's own frame, and what `selectionRects` already returns.
  ///
  /// Above the selection by preference and below it when there is no room,
  /// which is the pair both `TextSelectionToolbar` and its Cupertino
  /// counterpart read.
  TextSelectionToolbarAnchors? _anchorsAtSelection() {
    if (widget.editorState.selection == null) return null;
    final rects = widget.editorState.selectionRects();
    if (rects.isEmpty) return null;
    final area = rects.reduce((a, b) => a.expandToInclude(b));
    // A rect read before the line it belongs to has been laid out has no
    // height, and anchoring to it would put the popup at the screen's top.
    if (area.height <= 0) return null;
    return TextSelectionToolbarAnchors(
      primaryAnchor: Offset(area.center.dx, area.top),
      secondaryAnchor: Offset(area.center.dx, area.bottom),
    );
  }

  @override
  Widget build(BuildContext context) {
    return NotificationListener<ScrollNotification>(
      onNotification: (_) {
        _hide();
        return false;
      },
      child: widget.child,
    );
  }
}
