import 'package:flutter/material.dart';

import 'note_body_controller.dart';
import 'widgets/caret_anchor.dart';

/// The whole body, as one text field.
///
/// There is no editor package under this and no per-line field: while
/// the checkboxes are hidden the body is one run of text with `\n`s in
/// it, which is exactly what a `TextField` holds. The marks are painted
/// by the controller's `buildTextSpan`, so a bold word costs no widget.
class NoteBodyField extends StatelessWidget {
  const NoteBodyField({
    required this.controller,
    required this.focusNode,
    required this.readOnly,
    required this.anchor,
    super.key,
  });

  final NoteBodyController controller;
  final FocusNode focusNode;
  final bool readOnly;

  /// What the `#` picker reads the caret from and follows.
  final CaretAnchor anchor;

  @override
  Widget build(BuildContext context) {
    final colours = Theme.of(context).colorScheme;
    final body = Theme.of(context).textTheme.bodyLarge?.copyWith(height: 1.25);
    return CaretAnchorTarget(
      anchor: anchor,
      child: TextField(
        controller: controller,
        focusNode: focusNode,
        readOnly: readOnly,
        maxLines: null,
        keyboardType: TextInputType.multiline,
        textInputAction: TextInputAction.newline,
        textCapitalization: TextCapitalization.sentences,
        style: body,
        cursorWidth: 1,
        cursorColor: colours.onSurface,
        decoration: InputDecoration(
          border: InputBorder.none,
          isCollapsed: true,
          // Shown while the whole body is empty, which is what
          // `hintText` already means on a single decoration.
          hintText: 'Note',
          hintStyle: body?.copyWith(color: Theme.of(context).hintColor),
        ),
      ),
    );
  }
}
