import 'dart:async';

import 'package:appflowy_editor/appflowy_editor.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// The popup a selection in the note's body raises: the platform's own, with
/// the platform's own entries.
///
/// **What appears, in what order and under what words is not decided here.**
/// `AdaptiveTextSelectionToolbar.editable` builds its list through
/// `EditableText.getEditableButtonItems`, which is the call a `TextField`
/// makes — so the title and the body of one note raise the same row by
/// construction rather than by being kept in step, and reading the entries
/// off this file would be reading them off the wrong place. What is decided
/// here is which of the callbacks is non-null, because that is what the
/// framework reads as "this entry applies": every rule below is the one
/// `EditableTextState` applies to a field, restated against an
/// [EditorState].
///
/// **Paste runs `pasteCommand`**, the handler Ctrl+V already runs, whose
/// plain-text path emits one paragraph per line. Deliberately not the
/// package's `handlePaste`, which runs `markdownToDocument` and would make
/// the quotes, lists and code blocks a note does not have (`F062`); `F064`
/// owns flattening a rich paste and needs one door to fix rather than two.
///
/// **Share is `SystemChannels.platform`**, the channel
/// `EditableTextState.shareSelection` uses, so it costs no dependency and
/// offers exactly what the title offers today. It is the first route note
/// text leaves this app by other than the clipboard, and it is
/// user-initiated and client-side (`doc/security.md`).
///
/// Takes an [EditorState] and nothing else of the note, so it is drivable
/// from a test with no note, no database and no sync module.
/// [NoteSelectionToolbar] with the clipboard answered for it.
///
/// **Both hosts build this rather than the toolbar itself**, so that the
/// question "is there anything to paste?" is asked once, in one place, and
/// the two answer a selection identically — which is the whole claim this
/// popup makes against the title's.
///
/// **Nothing is drawn until the answer is in.** Paste is the one entry that
/// arrives late — `Clipboard.hasStrings` is a platform round trip — so a row
/// built before it would appear, then grow a button and move the ones beside
/// it out from under the finger already reaching for them. A popup that is
/// briefly not there is the better of the two, and it is the whole reason
/// this widget exists rather than the toolbar being built directly.
class NoteSelectionMenu extends StatefulWidget {
  const NoteSelectionMenu({
    super.key,
    required this.editorState,
    required this.anchors,
    required this.readOnly,
    required this.onDismiss,
  });

  final EditorState editorState;
  final TextSelectionToolbarAnchors anchors;
  final bool readOnly;
  final VoidCallback onDismiss;

  @override
  State<NoteSelectionMenu> createState() => _NoteSelectionMenuState();
}

class _NoteSelectionMenuState extends State<NoteSelectionMenu> {
  final _clipboard = ClipboardStatusNotifier();

  @override
  void initState() {
    super.initState();
    // `addListener` asks the clipboard itself while the value is unknown,
    // which is the call `EditableText` relies on too.
    _clipboard.addListener(_onClipboardChanged);
  }

  @override
  void dispose() {
    _clipboard.removeListener(_onClipboardChanged);
    _clipboard.dispose();
    super.dispose();
  }

  void _onClipboardChanged() {
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    if (_clipboard.value == ClipboardStatus.unknown) {
      return const SizedBox.shrink();
    }
    return NoteSelectionToolbar(
      editorState: widget.editorState,
      anchors: widget.anchors,
      clipboardStatus: _clipboard.value,
      readOnly: widget.readOnly,
      onDismiss: widget.onDismiss,
    );
  }
}

class NoteSelectionToolbar extends StatelessWidget {
  const NoteSelectionToolbar({
    super.key,
    required this.editorState,
    required this.anchors,
    required this.clipboardStatus,
    required this.readOnly,
    required this.onDismiss,
  });

  /// The document the entries act on. Its selection is what they read, and
  /// what decides which of them apply.
  final EditorState editorState;

  /// Where the popup points: above the selection, or below it when there is
  /// no room above.
  final TextSelectionToolbarAnchors anchors;

  /// Whether there is anything on the clipboard to paste. The framework
  /// renders *nothing at all* while this is [ClipboardStatus.unknown] and
  /// paste is offered, so a host has to have answered it before showing
  /// this.
  final ClipboardStatus clipboardStatus;

  /// Whether the note refuses edits. It takes cut and paste away, exactly as
  /// `readOnly: true` does on a field, and leaves copy, select all and share
  /// — which on a touch platform is the only way a trashed note's text gets
  /// out, since `B016` drops the keyboard service and Ctrl+C with it.
  final bool readOnly;

  /// Closes the popup. Every entry calls it, the way a field's toolbar hides
  /// itself once its button has been pressed.
  final VoidCallback onDismiss;

  Selection? get _selection => editorState.selection?.normalized;

  bool get _isCollapsed => _selection?.isCollapsed ?? true;

  /// Whether the note holds a character anywhere, nested lines included.
  /// An empty note offers no select-all, exactly as an empty field does not.
  bool get _hasText => editorState.document.root.children.any(_holdsText);

  static bool _holdsText(Node node) =>
      (node.delta?.isNotEmpty ?? false) || node.children.any(_holdsText);

  String get _selectedText {
    final selection = _selection;
    if (selection == null) return '';
    return editorState.getTextInSelection(selection).join('\n');
  }

  /// Whether the selection already covers the whole note, which is what
  /// takes select-all off a field's toolbar.
  ///
  /// The end is the last line in the document rather than the last top-level
  /// block, which is where a nested checklist item lives — the same node
  /// `selectAllCommand` itself ends on. It is read off the document and not
  /// through `getLastSelectable`, whose renderer is registered only once an
  /// editor has been built around the state.
  bool get _isEverything {
    final selection = _selection;
    final end = _lastPosition;
    if (selection == null || end == null) return false;
    return selection.start == Position(path: [0]) && selection.end == end;
  }

  Position? get _lastPosition {
    var node = editorState.document.root.children.lastOrNull;
    if (node == null) return null;
    while (node!.children.isNotEmpty) {
      node = node.children.last;
    }
    return Position(path: node.path, offset: node.delta?.length ?? 0);
  }

  bool get _cutEnabled => !readOnly && !_isCollapsed;

  bool get _copyEnabled => !_isCollapsed;

  bool get _pasteEnabled =>
      !readOnly && clipboardStatus == ClipboardStatus.pasteable;

  /// iOS offers select-all only on a caret; every other platform offers it
  /// on anything short of the whole document.
  bool get _selectAllEnabled {
    if (!_hasText) return false;
    return switch (defaultTargetPlatform) {
      TargetPlatform.macOS => false,
      TargetPlatform.iOS => _isCollapsed,
      _ => !_isEverything,
    };
  }

  /// Android and iOS only, and only on a run that is not all whitespace.
  bool get _shareEnabled => switch (defaultTargetPlatform) {
    TargetPlatform.android ||
    TargetPlatform.iOS => !_isCollapsed && _selectedText.trim() != '',
    _ => false,
  };

  void _run(CommandShortcutEvent command) {
    onDismiss();
    command.execute(editorState);
  }

  void _share() {
    onDismiss();
    final text = _selectedText;
    if (text.isEmpty) return;
    unawaited(SystemChannels.platform.invokeMethod('Share.invoke', text));
  }

  @override
  Widget build(BuildContext context) {
    return AdaptiveTextSelectionToolbar.editable(
      clipboardStatus: clipboardStatus,
      onCut: _cutEnabled ? () => _run(cutCommand) : null,
      onCopy: _copyEnabled ? () => _run(copyCommand) : null,
      onPaste: _pasteEnabled ? () => _run(pasteCommand) : null,
      onSelectAll: _selectAllEnabled ? () => _run(selectAllCommand) : null,
      onShare: _shareEnabled ? _share : null,
      // Both are iOS-only in the framework, and iOS is `F037`.
      onLookUp: null,
      onSearchWeb: null,
      // Live Text is a camera feature this app does not offer.
      onLiveTextInput: null,
      anchors: anchors,
    );
  }
}
