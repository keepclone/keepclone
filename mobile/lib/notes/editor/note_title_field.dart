import 'package:flutter/material.dart';

import 'title_insert_formatter.dart';

/// The note's title: one field of plain text that wraps, and the clear
/// control that rides its bottom corner.
///
/// Its keyboard key is `next` and hands the caret to the **end** of the
/// body, which is Keep's behaviour and not Flutter's default — the
/// default walks the focus tree and lands wherever the tree happens to
/// put it.
///
/// Every value that inserts text is drawn as the core will write it
/// ([TitleInsertFormatter]): [askTitleInsertion] is the core's answer,
/// and [onTooLong] runs when it cut what was typed or pasted.
class NoteTitleField extends StatefulWidget {
  const NoteTitleField({
    required this.controller,
    required this.focusNode,
    required this.readOnly,
    required this.onMoveToBody,
    required this.askTitleInsertion,
    required this.onTooLong,
    this.surface,
    super.key,
  });

  final TextEditingController controller;
  final FocusNode focusNode;
  final bool readOnly;
  final VoidCallback onMoveToBody;
  final AskTitleInsertion askTitleInsertion;
  final VoidCallback onTooLong;

  /// The note's colour as the screen paints it, or null on Default. On
  /// a colour the clear control draws `onSurface`, the ink the fill is
  /// sized for; the SDK's `onSurfaceVariant` falls below 3:1 on some.
  final Color? surface;

  @override
  State<NoteTitleField> createState() => _NoteTitleFieldState();
}

class _NoteTitleFieldState extends State<NoteTitleField> {
  late final _asTheCoreWrites = TitleInsertFormatter(
    ask: (titleLength, text) => widget.askTitleInsertion(titleLength, text),
    onCut: () => widget.onTooLong(),
  );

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
          inputFormatters: [_asTheCoreWrites],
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
              style: IconButton.styleFrom(
                foregroundColor: widget.surface == null
                    ? null
                    : Theme.of(context).colorScheme.onSurface,
              ),
              tooltip: 'Clear title',
              icon: const Icon(Icons.close, semanticLabel: 'Clear title'),
            ),
          ),
      ],
    );
  }
}
