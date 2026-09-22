import 'package:flutter/material.dart';

/// The row at the top of the labels screen that makes a label.
///
/// Idle it is a plus and a hint; focused it becomes cancel, field and
/// create, which is what tells a person the field is live. What is
/// typed is sent as typed: whether it is a name the account may use is
/// the core's to answer.
class CreateLabelRow extends StatelessWidget {
  const CreateLabelRow({
    super.key,
    required this.controller,
    required this.focusNode,
    required this.creating,
    required this.autofocus,
    required this.onCancel,
    required this.onSubmit,
  });

  final TextEditingController controller;
  final FocusNode focusNode;

  /// Whether the row is in its typing state, which the focus drives.
  final bool creating;

  /// Whether the field takes the focus as it mounts: the drawer's
  /// `Create new label` lands here, its `Labels` does not.
  final bool autofocus;

  final VoidCallback onCancel;
  final VoidCallback onSubmit;

  @override
  Widget build(BuildContext context) {
    return ListTile(
      leading: creating
          ? IconButton(
              tooltip: 'Cancel',
              onPressed: onCancel,
              icon: const Icon(Icons.close, semanticLabel: 'Cancel'),
            )
          : const Icon(Icons.add),
      title: TextField(
        key: const ValueKey('create-label-field'),
        controller: controller,
        focusNode: focusNode,
        autofocus: autofocus,
        textInputAction: TextInputAction.done,
        decoration: const InputDecoration(
          hintText: 'Create new label',
          border: InputBorder.none,
        ),
        onSubmitted: (_) => onSubmit(),
      ),
      trailing: creating
          ? IconButton(
              tooltip: 'Create',
              onPressed: onSubmit,
              icon: const Icon(Icons.check, semanticLabel: 'Create'),
            )
          : null,
    );
  }
}

/// One of the account's labels, at rest: its name and a way into
/// renaming it.
class LabelRow extends StatelessWidget {
  const LabelRow({super.key, required this.name, required this.onEdit});

  /// As `Labels` answered it. Only drawn.
  final String name;

  final VoidCallback onEdit;

  @override
  Widget build(BuildContext context) {
    return ListTile(
      leading: const Icon(Icons.label_outline),
      title: Text(name),
      trailing: IconButton(
        tooltip: 'Rename',
        onPressed: onEdit,
        icon: Icon(Icons.edit_outlined, semanticLabel: 'Rename $name'),
      ),
      onTap: onEdit,
    );
  }
}

/// A label's row opened for a new name: delete, the field, done.
///
/// It keeps what was typed for as long as it is open, so a name the
/// core refused is still there to be corrected.
class RenameLabelRow extends StatefulWidget {
  const RenameLabelRow({
    super.key,
    required this.name,
    required this.onDelete,
    required this.onRenamed,
    required this.onUnchanged,
  });

  /// The name the row opened with.
  final String name;

  final VoidCallback onDelete;

  /// Called with what the field holds when the person is done, if they
  /// changed it.
  final ValueChanged<String> onRenamed;

  /// Called when the person is done without having changed the field.
  final VoidCallback onUnchanged;

  @override
  State<RenameLabelRow> createState() => _RenameLabelRowState();
}

class _RenameLabelRowState extends State<RenameLabelRow> {
  late final _controller = TextEditingController(text: widget.name);

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  /// Whether the field still holds exactly what it opened with. This is
  /// about the edit, not about names: nothing is trimmed or folded, and
  /// whether a changed name collides with another is the core's answer.
  void _done() {
    final typed = _controller.text;
    if (typed == widget.name) {
      widget.onUnchanged();
      return;
    }
    widget.onRenamed(typed);
  }

  @override
  Widget build(BuildContext context) {
    return ListTile(
      leading: IconButton(
        tooltip: 'Delete',
        onPressed: widget.onDelete,
        icon: const Icon(Icons.delete_outline, semanticLabel: 'Delete'),
      ),
      title: TextField(
        key: const ValueKey('rename-label-field'),
        controller: _controller,
        autofocus: true,
        textInputAction: TextInputAction.done,
        decoration: const InputDecoration(border: InputBorder.none),
        onSubmitted: (_) => _done(),
      ),
      trailing: IconButton(
        tooltip: 'Done',
        onPressed: _done,
        icon: const Icon(Icons.check, semanticLabel: 'Done'),
      ),
    );
  }
}

/// The heading over the label trash.
class DeletedLabelsHeading extends StatelessWidget {
  const DeletedLabelsHeading({super.key});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
      child: Text(
        'Deleted labels',
        style: Theme.of(context).textTheme.titleSmall,
      ),
    );
  }
}

/// A label in the label trash: hidden from every note, and either
/// brought back or deleted for good from here.
class DeletedLabelRow extends StatelessWidget {
  const DeletedLabelRow({
    super.key,
    required this.name,
    required this.onRestore,
    required this.onDeleteForever,
  });

  final String name;

  /// Null while another write is out, which draws the button off.
  final VoidCallback? onRestore;
  final VoidCallback? onDeleteForever;

  @override
  Widget build(BuildContext context) {
    return ListTile(
      leading: const Icon(Icons.label_off_outlined),
      title: Text(name),
      subtitle: const Text('Hidden from your notes'),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          IconButton(
            tooltip: 'Restore',
            onPressed: onRestore,
            icon: Icon(
              Icons.restore_from_trash_outlined,
              semanticLabel: 'Restore $name',
            ),
          ),
          IconButton(
            tooltip: 'Delete forever',
            onPressed: onDeleteForever,
            icon: Icon(
              Icons.delete_forever_outlined,
              semanticLabel: 'Delete $name forever',
            ),
          ),
        ],
      ),
    );
  }
}
