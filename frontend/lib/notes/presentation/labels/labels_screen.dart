import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../data/label_repository.dart';
import '../../data/note_repository.dart';

/// What the labels page is for on this visit.
///
/// The list of labels is the same either way; what changes is what a row
/// does and what the app bar offers, so one screen serves both rather than
/// two screens duplicating the list.
enum LabelsMode {
  /// Rename, delete and create labels.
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
  String? _editing;
  bool _creating = false;
  String _filter = '';

  Set<String> _noteLabels = {};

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
      context.read<NoteRepository>().getNote(noteId).then((note) {
        if (!mounted || note == null) return;
        setState(() => _noteLabels = note.labels.toSet());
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
    final created = await context.read<LabelRepository>().create(name);
    if (!mounted) return;
    if (!created) {
      messenger.showSnackBar(
        SnackBar(content: Text('"$name" already exists')),
      );
      return;
    }
    _cancelCreate();
  }

  Future<void> _toggleOnNote(String label, bool selected) async {
    final noteId = widget.noteId;
    if (noteId == null) return;
    final notes = context.read<NoteRepository>();
    if (selected) {
      await notes.addLabel(noteId, label);
    } else {
      await notes.removeLabel(noteId, label);
    }
    if (!mounted) return;
    setState(() {
      if (selected) {
        _noteLabels.add(label);
      } else {
        _noteLabels.remove(label);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final labels = context.read<LabelRepository>();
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
      body: StreamBuilder<List<String>>(
        stream: labels.watchLabels(),
        builder: (context, snapshot) {
          final all = snapshot.data ?? const <String>[];
          final visible = all
              .where(
                (l) => l.toLowerCase().contains(_filter.toLowerCase()),
              )
              .toList(growable: false);

          return ListView(
            children: [
              if (!selecting) _CreateLabelRow(
                controller: _createController,
                focusNode: _createFocus,
                creating: _creating,
                onCancel: _cancelCreate,
                onSubmit: _submitCreate,
              ),
              for (final label in visible)
                if (selecting)
                  CheckboxListTile(
                    key: ValueKey(label),
                    value: _noteLabels.contains(label),
                    title: Text(label),
                    controlAffinity: ListTileControlAffinity.trailing,
                    onChanged: (value) =>
                        _toggleOnNote(label, value ?? false),
                  )
                else if (_editing == label)
                  _EditLabelRow(
                    key: ValueKey('edit-$label'),
                    label: label,
                    onDelete: () async {
                      await labels.delete(label);
                      if (mounted) setState(() => _editing = null);
                    },
                    onDone: (renamed) async {
                      // Captured before the await: the messenger must not be
                      // looked up from a context that may be gone by then.
                      final messenger = ScaffoldMessenger.of(context);
                      final ok = await labels.rename(label, renamed);
                      if (!mounted) return;
                      if (!ok && renamed.trim() != label) {
                        messenger.showSnackBar(
                          SnackBar(
                            content: Text('"$renamed" already exists'),
                          ),
                        );
                        return;
                      }
                      setState(() => _editing = null);
                    },
                  )
                else
                  ListTile(
                    key: ValueKey(label),
                    leading: const Icon(Icons.label_outline),
                    title: Text(label),
                    trailing: IconButton(
                      tooltip: 'Rename',
                      icon: const Icon(Icons.edit_outlined),
                      onPressed: () => setState(() => _editing = label),
                    ),
                    onTap: () => setState(() => _editing = label),
                  ),
              if (visible.isEmpty)
                const Padding(
                  padding: EdgeInsets.all(24),
                  child: Center(child: Text('No labels yet')),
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
    required this.label,
    required this.onDelete,
    required this.onDone,
  });

  final String label;
  final Future<void> Function() onDelete;
  final Future<void> Function(String renamed) onDone;

  @override
  State<_EditLabelRow> createState() => _EditLabelRowState();
}

class _EditLabelRowState extends State<_EditLabelRow> {
  late final TextEditingController _controller = TextEditingController(
    text: widget.label,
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
