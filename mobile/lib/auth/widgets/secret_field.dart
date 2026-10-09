import 'package:flutter/material.dart';

/// A field a secret is typed into: obscured, revealable, and with every
/// property that would otherwise carry what was typed off the screen
/// pinned by hand.
///
/// **No default here is taken on trust.** Flutter infers `autocorrect`,
/// leaves the keyboard's personalised learning on, and derives
/// `smartDashesType` and `smartQuotesType` from `obscureText` **at
/// construction** — so revealing the field turns smart quotes back on
/// and a typed `--` becomes an em dash in a recovery code. The table
/// with the citations is on `mobile/doc/architecture/auth.md`.
///
/// [label] names the field in a few words: Flutter draws a label on one
/// line and cuts it with an ellipsis, so anything longer goes in
/// [helper], which wraps.
///
/// Enter moves on or submits. With [nextField] set, the keyboard's
/// action key reads "next" and Enter puts the focus in that field, so
/// the keyboard stays open; [onSubmitted] is not called. Without it,
/// the key reads "done", Enter closes the keyboard and calls
/// [onSubmitted]. [focusNode] is this field's own, for a field before
/// it to name as its [nextField].
class SecretField extends StatefulWidget {
  const SecretField({
    required this.controller,
    required this.label,
    this.helper,
    this.hint,
    this.enabled = true,
    this.onSubmitted,
    this.focusNode,
    this.nextField,
    super.key,
  });

  final TextEditingController controller;
  final String label;
  final String? helper;
  final String? hint;
  final bool enabled;
  final VoidCallback? onSubmitted;
  final FocusNode? focusNode;
  final FocusNode? nextField;

  @override
  State<SecretField> createState() => _SecretFieldState();
}

class _SecretFieldState extends State<SecretField> {
  var _hidden = true;

  /// Named rather than left to Flutter's "next", which walks reading
  /// order and lands on this field's own eye: the keyboard closes.
  void _moveOn() {
    widget.controller.clearComposing();
    widget.nextField?.requestFocus();
  }

  @override
  Widget build(BuildContext context) {
    final movesOn = widget.nextField != null;
    return TextField(
      controller: widget.controller,
      focusNode: widget.focusNode,
      enabled: widget.enabled,
      obscureText: _hidden,
      enableSuggestions: false,
      autocorrect: false,
      enableIMEPersonalizedLearning: false,
      smartDashesType: SmartDashesType.disabled,
      smartQuotesType: SmartQuotesType.disabled,
      autofillHints: const <String>[],
      textCapitalization: TextCapitalization.none,
      maxLines: 1,
      textInputAction: movesOn ? TextInputAction.next : TextInputAction.done,
      decoration: InputDecoration(
        labelText: widget.label,
        hintText: widget.hint,
        helperText: widget.helper,
        helperMaxLines: _helperLines,
        suffixIcon: _RevealToggle(
          hidden: _hidden,
          label: widget.label,
          onPressed: () => setState(() => _hidden = !_hidden),
        ),
      ),
      onEditingComplete: movesOn ? _moveOn : null,
      onSubmitted: movesOn ? null : (_) => widget.onSubmitted?.call(),
    );
  }
}

/// More lines than any helper here takes at the largest font. Left
/// null, Flutter cuts a helper to one line with an ellipsis.
const _helperLines = 8;

/// The eye. Several of these can be on one screen, so its name says
/// which field it belongs to rather than "Show" three times over.
class _RevealToggle extends StatelessWidget {
  const _RevealToggle({
    required this.hidden,
    required this.label,
    required this.onPressed,
  });

  final bool hidden;
  final String label;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final what = hidden ? 'Show' : 'Hide';
    return IconButton(
      icon: Icon(
        hidden ? Icons.visibility : Icons.visibility_off,
        semanticLabel: '$what $label',
      ),
      tooltip: what,
      onPressed: onPressed,
    );
  }
}
