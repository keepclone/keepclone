import 'package:flutter/material.dart';

/// The note's title: one field of plain text that wraps, and the clear
/// control that rides its bottom corner.
///
/// Its keyboard key is `next` and hands the caret to the **end** of the
/// body, which is Keep's behaviour and not Flutter's default — the
/// default walks the focus tree and lands wherever the tree happens to
/// put it.
class NoteTitleField extends StatefulWidget {
  const NoteTitleField({
    required this.controller,
    required this.focusNode,
    required this.readOnly,
    required this.onMoveToBody,
    super.key,
  });

  final TextEditingController controller;
  final FocusNode focusNode;
  final bool readOnly;
  final VoidCallback onMoveToBody;

  @override
  State<NoteTitleField> createState() => _NoteTitleFieldState();
}

class _NoteTitleFieldState extends State<NoteTitleField> {
  @override
  void initState() {
    super.initState();
    widget.focusNode.addListener(_redraw);
    widget.controller.addListener(_redraw);
  }

  @override
  void dispose() {
    widget.focusNode.removeListener(_redraw);
    widget.controller.removeListener(_redraw);
    super.dispose();
  }

  void _redraw() {
    if (mounted) {
      setState(() {});
    }
  }

  void _handOffToTheBody() {
    widget.controller.clearComposing();
    widget.onMoveToBody();
  }

  /// Clearing writes the value rather than the text, for the reason the
  /// whole slice does: the text setter drops the composing range.
  ///
  /// A programmatic write never fires `onChanged`, so the listener the
  /// editor put on the controller is what carries it to the core — the
  /// same path a keystroke takes.
  void _clear() {
    widget.controller.value = const TextEditingValue(
      selection: TextSelection.collapsed(offset: 0),
    );
  }

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final showClear =
        !widget.readOnly &&
        widget.focusNode.hasFocus &&
        widget.controller.text.isNotEmpty;
    return Stack(
      alignment: AlignmentDirectional.bottomEnd,
      children: [
        TextField(
          controller: widget.controller,
          focusNode: widget.focusNode,
          readOnly: widget.readOnly,
          maxLines: null,
          textInputAction: TextInputAction.next,
          keyboardType: TextInputType.text,
          onEditingComplete: widget.readOnly ? null : _handOffToTheBody,
          style: text.headlineSmall?.copyWith(height: 1.25),
          decoration: InputDecoration(
            border: InputBorder.none,
            isCollapsed: true,
            hintText: 'Title',
            hintStyle: text.headlineSmall?.copyWith(
              height: 1.25,
              color: Theme.of(context).hintColor,
            ),
            contentPadding: const EdgeInsets.only(top: 45, bottom: 24),
          ),
        ),
        if (showClear)
          // Outside the tap region a pointer-down here takes the focus
          // off the field, the button rebuilds away, and the tap lands
          // on nothing.
          TextFieldTapRegion(
            child: IconButton(
              onPressed: _clear,
              tooltip: 'Clear title',
              icon: const Icon(Icons.close, semanticLabel: 'Clear title'),
            ),
          ),
      ],
    );
  }
}
