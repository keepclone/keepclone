import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../domain/label_entry.dart';
import '../../domain/label_index.dart';
import '../../domain/label_service.dart';
import '../../domain/note_service.dart';

/// Opens the label-selection screen for one note.
///
/// A function rather than two `Navigator.push` calls, because two surfaces
/// reach this screen -- the editor's more menu and the chips under its body
/// -- and them agreeing on the route is the requirement, not a coincidence.
///
/// Nothing to do on the way back: an open [EditorSession] watches both the
/// note and the label set, so whatever happened there has already arrived.
Future<void> openLabelSelection(
  BuildContext context, {
  required String noteId,
}) {
  return Navigator.of(context).push(
    MaterialPageRoute<void>(
      builder: (_) => LabelsScreen.select(noteId: noteId),
    ),
  );
}

/// What the labels page is for on this visit.
///
/// The list of labels is the same either way; what changes is what a row
/// does and what the app bar offers, so one screen serves both rather than
/// two screens duplicating the list.
enum LabelsMode {
  /// Rename, delete and create labels, and empty the label trash.
  edit,

  /// Tick labels on and off a note.
  select,
}

class LabelsScreen extends StatefulWidget {
  const LabelsScreen.edit({super.key}) : mode = LabelsMode.edit, noteId = null;

  const LabelsScreen.select({super.key, required String this.noteId})
    : mode = LabelsMode.select;

  final LabelsMode mode;

  /// The note being labelled; null in [LabelsMode.edit].
  final String? noteId;

  @override
  State<LabelsScreen> createState() => _LabelsScreenState();
}

class _LabelsScreenState extends State<LabelsScreen> {
  final _createController = TextEditingController();
  final _createFocus = FocusNode();
  final _filterController = TextEditingController();

  /// The label whose row is currently in edit mode, if any.
  String? _editingId;
  bool _creating = false;
  String _filter = '';

  /// The raw ids the note carries, which are resolved before they are
  /// compared with anything.
  List<String> _noteLabelIds = const [];

  @override
  void initState() {
    super.initState();
    _createFocus.addListener(() {
      if (_createFocus.hasFocus && !_creating) {
        setState(() => _creating = true);
      }
    });
    if (widget.mode == LabelsMode.select) _loadNoteLabels();
  }

  /// Reads the note's current labels so the checkboxes start ticked.
  void _loadNoteLabels() {
    final noteId = widget.noteId;
    if (noteId == null) return;
    unawaited(
      context.read<NoteService>().getNote(noteId).then((note) {
        if (!mounted || note == null) return;
        setState(() => _noteLabelIds = note.labelIds);
      }),
    );
  }

  @override
  void dispose() {
    _createController.dispose();
    _createFocus.dispose();
    _filterController.dispose();
    super.dispose();
  }

  void _cancelCreate() {
    _createController.clear();
    _createFocus.unfocus();
    setState(() => _creating = false);
  }

  Future<void> _submitCreate() async {
    final name = _createController.text.trim();
    if (name.isEmpty) {
      _cancelCreate();
      return;
    }
    final messenger = ScaffoldMessenger.of(context);
    final created = await context.read<LabelService>().create(name);
    if (!mounted) return;
    if (created == null) {
      messenger.showSnackBar(SnackBar(content: Text('"$name" already exists')));
      return;
    }
    _cancelCreate();
  }

  Future<void> _toggleOnNote(
    LabelIndex index,
    String labelId,
    bool selected,
  ) async {
    final noteId = widget.noteId;
    if (noteId == null) return;
    final notes = context.read<NoteService>();

    if (selected) {
      await notes.addLabel(noteId: noteId, labelId: labelId);
    } else {
      // Both sides of a merge have to go, or the label resolves back onto
      // the note the moment the screen redraws.
      for (final id in index.idsResolvingTo(_noteLabelIds, labelId)) {
        await notes.removeLabel(noteId: noteId, labelId: id);
      }
    }

    final note = await notes.getNote(noteId);
    if (!mounted || note == null) return;
    setState(() => _noteLabelIds = note.labelIds);
  }

  Future<void> _confirmTrash(ActiveLabel label) async {
    final labels = context.read<LabelService>();
    final confirmed = await _confirm(
      title: 'Delete "${label.name}"?',
      // Honest about what actually happens: nothing is rewritten and nothing
      // is lost yet. The notes keep the id; it simply stops resolving to
      // anything showable.
      message:
          'This hides it from all your notes. They keep it until you delete '
          'the label from the trash, so you can put it back.',
      action: 'Delete',
    );
    if (!confirmed || !mounted) return;
    await labels.trash(label.id);
    if (mounted) setState(() => _editingId = null);
  }

  Future<void> _confirmPurge(TrashedLabel label) async {
    final labels = context.read<LabelService>();
    final confirmed = await _confirm(
      title: 'Delete "${label.name}" forever?',
      message:
          'The name is removed from every note, on every device, and from '
          'their history. This cannot be undone.',
      action: 'Delete forever',
    );
    if (!confirmed) return;
    await labels.purge(label.id);
  }

  Future<bool> _confirm({
    required String title,
    required String message,
    required String action,
  }) async {
    final choice = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(title),
        content: Text(message),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: Text(action),
          ),
        ],
      ),
    );
    return choice ?? false;
  }

  @override
  Widget build(BuildContext context) {
    final labels = context.read<LabelService>();
    final selecting = widget.mode == LabelsMode.select;

    return Scaffold(
      appBar: AppBar(
        title: selecting
            ? TextField(
                controller: _filterController,
                autofocus: true,
                decoration: const InputDecoration(
                  hintText: 'Enter label name',
                  border: InputBorder.none,
                ),
                onChanged: (value) => setState(() => _filter = value),
              )
            : const Text('Edit labels'),
      ),
      body: StreamBuilder<LabelIndex>(
        stream: labels.watchIndex(),
        builder: (context, snapshot) {
          final index = snapshot.data ?? LabelIndex.empty;
          final visible = index.matching(_filter);

          return ListView(
            children: [
              if (!selecting)
                _CreateLabelRow(
                  controller: _createController,
                  focusNode: _createFocus,
                  creating: _creating,
                  onCancel: _cancelCreate,
                  onSubmit: _submitCreate,
                ),
              for (final label in visible)
                if (selecting)
                  CheckboxListTile(
                    key: ValueKey(label.id),
                    value: index.carriesLabel(_noteLabelIds, label.id),
                    title: Text(label.name),
                    controlAffinity: ListTileControlAffinity.trailing,
                    onChanged: (value) =>
                        _toggleOnNote(index, label.id, value ?? false),
                  )
                else if (_editingId == label.id)
                  _EditLabelRow(
                    key: ValueKey('edit-${label.id}'),
                    name: label.name,
                    onDelete: () => _confirmTrash(label),
                    onDone: (renamed) async {
                      // Captured before the await: the messenger must not be
                      // looked up from a context that may be gone by then.
                      final messenger = ScaffoldMessenger.of(context);
                      final ok = await labels.rename(
                        id: label.id,
                        name: renamed,
                      );
                      if (!mounted) return;
                      if (!ok && renamed.trim() != label.name) {
                        messenger.showSnackBar(
                          SnackBar(content: Text('"$renamed" already exists')),
                        );
                        return;
                      }
                      setState(() => _editingId = null);
                    },
                  )
                else
                  ListTile(
                    key: ValueKey(label.id),
                    leading: const Icon(Icons.label_outline),
                    title: Text(label.name),
                    trailing: IconButton(
                      tooltip: 'Rename',
                      icon: const Icon(Icons.edit_outlined),
                      onPressed: () => setState(() => _editingId = label.id),
                    ),
                    onTap: () => setState(() => _editingId = label.id),
                  ),
              if (visible.isEmpty)
                const Padding(
                  padding: EdgeInsets.all(24),
                  child: Center(child: Text('No labels yet')),
                ),
              if (!selecting && index.trashed.isNotEmpty)
                _DeletedLabels(
                  labels: index.trashed,
                  onRestore: (label) => labels.restore(label.id),
                  onDeleteForever: _confirmPurge,
                ),
            ],
          );
        },
      ),
    );
  }
}

/// The "Create new label" row at the top of the edit list.
///
/// Idle it is a plus and a hint; focused it becomes cancel / field / done,
/// which is what tells the user the field is live.
class _CreateLabelRow extends StatelessWidget {
  const _CreateLabelRow({
    required this.controller,
    required this.focusNode,
    required this.creating,
    required this.onCancel,
    required this.onSubmit,
  });

  final TextEditingController controller;
  final FocusNode focusNode;
  final bool creating;
  final VoidCallback onCancel;
  final Future<void> Function() onSubmit;

  @override
  Widget build(BuildContext context) {
    return ListTile(
      leading: creating
          ? IconButton(
              tooltip: 'Cancel',
              icon: const Icon(Icons.close),
              onPressed: onCancel,
            )
          : const Icon(Icons.add),
      title: TextField(
        controller: controller,
        focusNode: focusNode,
        decoration: const InputDecoration(
          hintText: 'Create new label',
          border: InputBorder.none,
        ),
        onSubmitted: (_) => onSubmit(),
      ),
      trailing: creating
          ? IconButton(
              tooltip: 'Create',
              icon: const Icon(Icons.check),
              onPressed: onSubmit,
            )
          : null,
    );
  }
}

/// A label row switched into edit mode: delete / field / done.
class _EditLabelRow extends StatefulWidget {
  const _EditLabelRow({
    super.key,
    required this.name,
    required this.onDelete,
    required this.onDone,
  });

  final String name;
  final Future<void> Function() onDelete;
  final Future<void> Function(String renamed) onDone;

  @override
  State<_EditLabelRow> createState() => _EditLabelRowState();
}

class _EditLabelRowState extends State<_EditLabelRow> {
  late final TextEditingController _controller = TextEditingController(
    text: widget.name,
  );

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ListTile(
      leading: IconButton(
        tooltip: 'Delete',
        icon: const Icon(Icons.delete_outline),
        onPressed: widget.onDelete,
      ),
      title: TextField(
        controller: _controller,
        autofocus: true,
        decoration: const InputDecoration(border: InputBorder.none),
        onSubmitted: widget.onDone,
      ),
      trailing: IconButton(
        tooltip: 'Done',
        icon: const Icon(Icons.check),
        onPressed: () => widget.onDone(_controller.text),
      ),
    );
  }
}

/// The label trash: what "delete" actually did, and the only way to make it
/// permanent.
///
/// Shown at the bottom of the edit list rather than on a screen of its own,
/// because it is only ever visited straight after deleting something.
class _DeletedLabels extends StatelessWidget {
  const _DeletedLabels({
    required this.labels,
    required this.onRestore,
    required this.onDeleteForever,
  });

  final List<TrashedLabel> labels;
  final void Function(TrashedLabel label) onRestore;
  final Future<void> Function(TrashedLabel label) onDeleteForever;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Divider(),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
          child: Text(
            'Deleted labels',
            style: Theme.of(context).textTheme.titleSmall,
          ),
        ),
        for (final label in labels)
          ListTile(
            key: ValueKey('trashed-${label.id}'),
            leading: const Icon(Icons.label_off_outlined),
            title: Text(label.name),
            subtitle: const Text('Hidden from your notes'),
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                IconButton(
                  tooltip: 'Restore',
                  icon: const Icon(Icons.restore_from_trash_outlined),
                  onPressed: () => onRestore(label),
                ),
                IconButton(
                  tooltip: 'Delete forever',
                  icon: const Icon(Icons.delete_forever_outlined),
                  onPressed: () => onDeleteForever(label),
                ),
              ],
            ),
          ),
      ],
    );
  }
}
