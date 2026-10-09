import 'dart:async';

import 'package:flutter/material.dart';
import 'package:logging/logging.dart';

import '../core/core_bindings.dart';
import '../core/core_client.dart';
import '../core/core_settings.dart';
import 'secret_crossing.dart';
import 'sensitive_clipboard.dart';

final _logger = Logger('RecoveryKitDialog');

/// Why the kit is being shown, which is all that changes about it.
enum RecoveryKitPurpose {
  /// A key minted to connect another device, shown beside the code that
  /// device will also need.
  newDevice,

  /// Shown on demand, from the account screen.
  reminder,
}

/// Shows the recovery kit, and answers whether the person said they
/// saved it.
///
/// **The one place a secret is revealed.** The two plaintexts are read
/// here, live in this dialog's own `State`, and go when the route does
/// — Dart cannot wipe a `String`, so what the design buys is reach and
/// not erasure (`mobile/doc/architecture/auth.md`).
Future<bool?> showRecoveryKitDialog({
  required BuildContext context,
  required CoreClient core,
  required SecretCrossing crossing,
  required Reply_RecoveryKit kit,
  RecoveryKitPurpose purpose = RecoveryKitPurpose.reminder,
}) => showDialog<bool>(
  context: context,
  barrierDismissible: false,
  builder: (_) => _RecoveryKitDialog(
    core: core,
    crossing: crossing,
    kit: kit,
    purpose: purpose,
  ),
);

class _RecoveryKitDialog extends StatefulWidget {
  const _RecoveryKitDialog({
    required this.core,
    required this.crossing,
    required this.kit,
    required this.purpose,
  });

  final CoreClient core;
  final SecretCrossing crossing;
  final Reply_RecoveryKit kit;
  final RecoveryKitPurpose purpose;

  @override
  State<_RecoveryKitDialog> createState() => _RecoveryKitDialogState();
}

class _RecoveryKitDialogState extends State<_RecoveryKitDialog> {
  /// The kit as a person reads it, once the two handles have been
  /// opened. Null while they have not.
  String? _kit;

  /// Why it could not be opened, which replaces it: there is nothing
  /// to keep and nothing to copy.
  String? _couldNotOpen;

  /// This dialog is on its way out. **One pop, ever**: a second tap, or
  /// a back gesture landing inside the write below, would pop the
  /// screen underneath as well.
  var _leaving = false;

  @override
  void initState() {
    super.initState();
    _reveal();
  }

  Future<void> _reveal() async {
    final String apiKey;
    final String code;
    try {
      apiKey = await widget.crossing.revealed(widget.kit.apiKey);
      code = await widget.crossing.revealed(widget.kit.recoveryCode);
    } on Object {
      _couldNotOpenIt();
      return;
    }
    if (!mounted) {
      return;
    }
    setState(
      () => _kit =
          'keepclone recovery kit\n'
          'Server: ${widget.kit.serverUrl}\n'
          'API key: $apiKey\n'
          'Recovery code: $code\n',
    );
  }

  void _couldNotOpenIt() {
    if (!mounted) {
      return;
    }
    setState(
      () => _couldNotOpen =
          'This kit could not be opened, so there is nothing to keep '
          'yet. Close this and ask for it again.',
    );
  }

  /// Records that the kit is out of the app, and leaves.
  ///
  /// "Saved" rather than "Done": it records the person's answer, which
  /// is all anything can know — nothing here can tell whether the kit
  /// reached a safe place (`doc/recovery.md`).
  ///
  /// It leaves only if its own route is still the top one: back, or the
  /// open phase ending, can pop the dialog while this awaits, and a
  /// second pop would take the screen beneath.
  Future<void> _saveIt({required bool copyFirst}) async {
    final navigator = Navigator.of(context);
    final route = ModalRoute.of(context);
    final kit = _kit;
    if (kit == null || _leaving) {
      return;
    }
    setState(() => _leaving = true);
    if (copyFirst) {
      try {
        await copySensitive(kit);
      } on Object catch (error) {
        // A clipboard that refused is not a reason to keep the kit on
        // screen, and it is not this dialog's to report. The type alone
        // is logged: a message could quote the kit.
        _logger.warning('The kit was not copied: ${error.runtimeType}');
      }
    }
    try {
      await widget.core.markRecoveryKitSaved();
    } on Object {
      // Nothing useful follows from a failed note-to-self: the row on
      // the account screen goes on saying the kit is not saved, which
      // is the honest answer.
    }
    if (route != null && route.isCurrent) {
      navigator.pop(true);
    }
  }

  void _close() {
    if (_leaving) {
      return;
    }
    setState(() => _leaving = true);
    Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final kit = _kit;
    final couldNotOpen = _couldNotOpen;
    if (couldNotOpen != null) {
      return AlertDialog(
        scrollable: true,
        title: const Text('Your recovery kit'),
        content: Text(couldNotOpen),
        actions: [FilledButton(onPressed: _close, child: const Text('Close'))],
      );
    }
    return AlertDialog(
      scrollable: true,
      title: Text(switch (widget.purpose) {
        RecoveryKitPurpose.newDevice => 'Key for your new device',
        RecoveryKitPurpose.reminder => 'Your recovery kit',
      }),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(switch (widget.purpose) {
            RecoveryKitPurpose.newDevice =>
              'Enter both lines on the other device. You will not be able '
                  'to see this key again, but you can always make another.',
            RecoveryKitPurpose.reminder =>
              'Keep this somewhere safe, like a password manager. Without '
                  'the recovery code your notes cannot be read on a new '
                  'device — not by you, and not by whoever runs the server.',
          }),
          if (widget.purpose == RecoveryKitPurpose.reminder) ...[
            const SizedBox(height: 8),
            // Showing the kit mints a key, because the server cannot
            // show an old one again: it keeps a hash (`ApiKey`). Saying
            // so is the difference between a list that grows for no
            // reason and one a person can read.
            Text(
              'A fresh key was made for this kit. Keys made earlier go on '
              'working until you revoke them, under Devices.',
              style: theme.textTheme.bodySmall,
            ),
          ],
          const SizedBox(height: 16),
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: theme.colorScheme.surfaceContainerHighest,
              borderRadius: BorderRadius.circular(8),
            ),
            child: kit == null
                ? const Text('Opening the kit…')
                // Every copy of the kit goes through [copySensitive]: the
                // keyboard's shortcut here, the toolbar's Copy below.
                : Actions(
                    actions: {CopySelectionTextIntent: _MarkedCopyAction()},
                    child: SelectableText(
                      kit,
                      style: theme.textTheme.bodySmall?.copyWith(
                        fontFamily: 'monospace',
                      ),
                      contextMenuBuilder: _toolbarWithMarkedCopy,
                    ),
                  ),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: kit == null || _leaving
              ? null
              : () => _saveIt(copyFirst: true),
          child: const Text('Copy and close'),
        ),
        FilledButton(
          onPressed: kit == null || _leaving
              ? null
              : () => _saveIt(copyFirst: false),
          child: const Text('I have saved this'),
        ),
      ],
    );
  }
}

/// Flutter's own selection toolbar, with its Copy routed through
/// [copySensitive]. Every other item is left as Flutter builds it.
Widget _toolbarWithMarkedCopy(BuildContext context, EditableTextState field) {
  final items = [
    for (final item in field.contextMenuButtonItems)
      item.type == ContextMenuButtonType.copy
          ? item.copyWith(onPressed: () => _copyFromToolbar(field))
          : item,
  ];
  return AdaptiveTextSelectionToolbar.buttonItems(
    anchors: field.contextMenuAnchors,
    buttonItems: items,
  );
}

/// What Flutter's Copy does on Android, but marked: the selection is
/// copied, the toolbar goes, and the selection collapses to its end.
void _copyFromToolbar(EditableTextState field) {
  final value = field.textEditingValue;
  unawaited(_copySelected(value));
  field.hideToolbar(false);
  field.userUpdateTextEditingValue(
    value.copyWith(
      selection: TextSelection.collapsed(offset: value.selection.end),
    ),
    SelectionChangedCause.toolbar,
  );
}

/// A keyboard's copy shortcut, in place of the one `EditableText`
/// registers as overridable from above it.
class _MarkedCopyAction extends ContextAction<CopySelectionTextIntent> {
  @override
  void invoke(CopySelectionTextIntent intent, [BuildContext? context]) {
    // A cut: the kit is read-only, so nothing is cut or copied, as
    // Flutter's own action does for a read-only field.
    if (intent.collapseSelection) {
      return;
    }
    final field = context?.findAncestorStateOfType<EditableTextState>();
    if (field != null) {
      unawaited(_copySelected(field.textEditingValue));
    }
  }
}

/// Copies what is selected, if anything is. Neither path records the
/// kit saved or closes the dialog: a part of the kit is not the kit.
Future<void> _copySelected(TextEditingValue value) async {
  final selection = value.selection;
  if (!selection.isValid || selection.isCollapsed) {
    return;
  }
  try {
    await copySensitive(selection.textInside(value.text));
  } on Object catch (error) {
    _logger.warning('A part of the kit was not copied: ${error.runtimeType}');
  }
}
