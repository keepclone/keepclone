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
  const LabelsScreen.edit({super.key})
    : mode = LabelsMode.edit,
      noteId = null,
      _startCreating = false;

  /// The same page as [LabelsScreen.edit], landing in its create row.
  ///
  /// A constructor rather than an argument, because what the drawer's two
  /// entries differ in is the intent they were tapped with -- "create a
  /// label" against "edit my labels" -- and that reads at the call site.
  /// [LabelsMode] stays at two values: the page is for the same thing
  /// either way, only the focus starts elsewhere.
  const LabelsScreen.create({super.key})
    : mode = LabelsMode.edit,
      noteId = null,
      _startCreating = true;

  const LabelsScreen.select({super.key, required String this.noteId})
    : mode = LabelsMode.select,
      _startCreating = false;

  final LabelsMode mode;

  /// The note being labelled; null in [LabelsMode.edit].
  final String? noteId;

  /// Whether the create row opens focused. Not part of the screen's API:
  /// callers say which constructor they mean.
  final bool _startCreating;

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

  /// The create field's submit while labelling a note, which is the state an
  /// account with no labels at all opens in.
  Future<void> _createFromField() async {
    final name = _createController.text.trim();
    if (name.isEmpty) {
      _cancelCreate();
      return;
    }
    await _createOnNote(name);
    if (mounted) _cancelCreate();
  }

  /// Creates the label a typed name asks for and puts it on the note.
  ///
  /// Two services in sequence, the pair [_toggleOnNote] already sequences:
  /// which id a name lands on is the label domain's answer --
  /// [LabelService.idForName] restores a trashed entry rather than minting a
  /// second one -- and the reference on the note is [NoteService]'s to
  /// record. Nothing is cleared afterwards: the name now answers to a label,
  /// so the offer disappears and the row it names appears ticked, which is
  /// the feedback.
  Future<void> _createOnNote(String name) async {
    final noteId = widget.noteId;
    if (noteId == null) return;
    final labels = context.read<LabelService>();
    final notes = context.read<NoteService>();

    final labelId = await labels.idForName(name);
    await notes.addLabel(noteId: noteId, labelId: labelId);
    final note = await notes.getNote(noteId);
    if (!mounted || note == null) return;
    setState(() => _noteLabelIds = note.labelIds);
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

    // Outside the Scaffold, because the app bar's shape depends on the set
    // too: there is nothing to filter until a label exists.
    return StreamBuilder<LabelIndex>(
      stream: labels.watchIndex(),
      builder: (context, snapshot) {
        final index = snapshot.data ?? LabelIndex.empty;
        final visible = index.matching(_filter);
        final createName = index.nameToCreate(_filter);
        // **One text field on screen.** The app bar is a filter exactly when
        // there is something to filter, and the create row is a field
        // exactly when it is not -- complements, so no state can put two
        // fields holding the same name on screen.
        //
        // Both wait for the set to arrive: a field autofocused on the first
        // frame and gone on the next takes the focus from the one that
        // should hold it.
        final filtering =
            selecting && snapshot.hasData && index.active.isNotEmpty;
        // While labelling a note the row is only built when it is the one
        // field on screen, so it takes the focus; the edit page is idle
        // unless the drawer's create entry asked for it.
        final focusCreateRow = selecting || widget._startCreating;

        return Scaffold(
          appBar: AppBar(
            title: filtering
                ? TextField(
                    // Not autofocused: the page is reached to tick a label
                    // far more often than to type one, and a keyboard
                    // covering the list nobody asked to filter is in the
                    // way of the tap they came for.
                    controller: _filterController,
                    decoration: const InputDecoration(
                      hintText: 'Enter label name',
                      border: InputBorder.none,
                    ),
                    onChanged: (value) => setState(() => _filter = value),
                  )
                : Text(selecting ? 'Label note' : 'Edit labels'),
          ),
          body: ListView(
            children: [
              if (snapshot.hasData && !filtering)
                _CreateLabelRow(
                  controller: _createController,
                  focusNode: _createFocus,
                  creating: _creating,
                  autofocus: focusCreateRow,
                  onCancel: _cancelCreate,
                  onSubmit: selecting ? _createFromField : _submitCreate,
                ),
              if (filtering && createName != null)
                _CreateNameRow(
                  name: createName,
                  onTap: () => _createOnNote(createName),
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
              if (!selecting && index.trashed.isNotEmpty)
                _DeletedLabels(
                  labels: index.trashed,
                  onRestore: (label) => labels.restore(label.id),
                  onDeleteForever: _confirmPurge,
                ),
            ],
          ),
        );
      },
    );
  }
}

/// The "Create new label" row at the top of the edit list.
///
/// Idle it is a plus and a hint; focused it becomes cancel / field / done
/// between two rules, which is what tells the user the field is live.
///
/// Nothing moves as it wakes: the icons keep the position the plus had, so
/// the change the user sees is the one that happened.
class _CreateLabelRow extends StatelessWidget {
  const _CreateLabelRow({
    required this.controller,
    required this.focusNode,
    required this.creating,
    required this.autofocus,
    required this.onCancel,
    required this.onSubmit,
  });

  final TextEditingController controller;
  final FocusNode focusNode;
  final bool creating;

  /// Whether the field takes the focus as it mounts, which is also what puts
  /// the row into its typing state: [focusNode] is what drives [creating].
  final bool autofocus;

  final VoidCallback onCancel;
  final Future<void> Function() onSubmit;

  /// A button as wide as the bare icon the idle row shows, so cancel lands
  /// where the plus was and create at the row's own right edge.
  ///
  /// Three settings for one property: a button pads itself by 8, and its tap
  /// box is padded out to 48 square on top of that, which between them would
  /// inset both icons -- and the field between them -- the moment the row
  /// woke up. The height is what is left of the target to aim at, and the
  /// row is tall enough to carry it.
  static final _flushIconButton = IconButton.styleFrom(
    padding: EdgeInsets.zero,
    minimumSize: const Size(24, 48),
    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
  );

  @override
  Widget build(BuildContext context) {
    // The hint's own colour, because the rules are the same layer of the row
    // as the text placed between them: they frame the field, they are not a
    // separator between rows.
    final rule = Divider(
      height: 1,
      thickness: 1,
      color: Theme.of(context).colorScheme.onSurfaceVariant,
    );

    return Column(
      mainAxisSize: MainAxisSize.min,
      // The rules run the full width of the screen, so they take a tight
      // width from here rather than sizing to themselves.
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (creating) rule,
        ListTile(
          leading: creating
              ? IconButton(
                  tooltip: 'Cancel',
                  icon: const Icon(Icons.close),
                  style: _flushIconButton,
                  onPressed: onCancel,
                )
              : const Icon(Icons.add),
          title: TextField(
            controller: controller,
            focusNode: focusNode,
            autofocus: autofocus,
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
                  style: _flushIconButton,
                  onPressed: onSubmit,
                )
              : null,
        ),
        if (creating) rule,
      ],
    );
  }
}

/// The offer to create the name being searched for, while labelling a note.
///
/// A tap row rather than a field: the name is already being typed in the app
/// bar, and a second field holding the same answer is a state where the two
/// can disagree. The row `InlineLabelPicker` puts above the matches, down to
/// its key -- the same offer, so it looks and reads the same.
class _CreateNameRow extends StatelessWidget {
  const _CreateNameRow({required this.name, required this.onTap});

  final String name;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return ListTile(
      key: const ValueKey('create-label'),
      leading: const Icon(Icons.add),
      title: Text('Create "$name"'),
      onTap: onTap,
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
