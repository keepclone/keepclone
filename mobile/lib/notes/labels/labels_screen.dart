import 'dart:async';

import 'package:flutter/material.dart';

import '../../core/core_bindings.dart';
import '../../core/core_client.dart';
import '../../core/core_notes.dart';
import 'widgets/confirm_label_delete.dart';
import 'widgets/label_rows.dart';

/// The account's labels: made, renamed, moved to the label trash,
/// brought back and deleted for good.
///
/// **Every rule is the core's.** What the labels are, what they are
/// called and in what order is what `Labels` answered; whether a name
/// may be used is what `CreateLabel` or `RenameLabel` answers; what a
/// purge does to the notes carrying a label is `PurgeLabel`'s. Nothing
/// here folds, trims, compares or orders a name
/// (`mobile/doc/architecture/labels.md`).
///
/// **It re-reads after every write** rather than patching a list of its
/// own: there is no event saying the labels changed, and a list edited
/// here would be a second answer to a question the core already
/// answers. The one piece of state it keeps is which row is open.
///
/// Ticking labels onto notes is not here: that is the list's label
/// sheet, over a selection.
class LabelsScreen extends StatefulWidget {
  /// The Edit on the drawer's labels heading: the list, at rest.
  const LabelsScreen.edit({required this.core, super.key})
    : startCreating = false;

  /// The drawer's `Create new label`: the same screen, with the create
  /// row focused. Two constructors rather than a flag, because what the
  /// two entries differ in is the intent they were tapped with.
  const LabelsScreen.create({required this.core, super.key})
    : startCreating = true;

  final CoreClient core;

  /// Whether the create row takes the focus as it appears.
  final bool startCreating;

  @override
  State<LabelsScreen> createState() => _LabelsScreenState();
}

class _LabelsScreenState extends State<LabelsScreen> {
  final _createController = TextEditingController();
  final _createFocus = FocusNode();
  var _creating = false;

  /// The labels as `Labels` last answered them; null until it has.
  List<Label>? _labels;

  var _unread = false;

  /// The id of the label whose row is open for a new name, if any.
  String? _renaming;

  /// A question or a write is out, from its tap to its last reply. While
  /// it is, no other starts: a second tap on a button whose command is
  /// in flight would send it twice.
  var _busy = false;

  @override
  void initState() {
    super.initState();
    _createFocus.addListener(_createFocusChanged);
    unawaited(_read());
  }

  @override
  void dispose() {
    _createController.dispose();
    _createFocus.dispose();
    super.dispose();
  }

  /// No `mounted` check: this acts only on a gain of focus, which a
  /// field that has left the tree cannot have, and the node is disposed
  /// with this state.
  void _createFocusChanged() {
    if (_createFocus.hasFocus && !_creating) {
      setState(() => _creating = true);
    }
  }

  Future<void> _read() async {
    final List<Label> labels;
    try {
      labels = await widget.core.labels();
    } on Object {
      if (mounted) setState(() => _unread = true);
      return;
    }
    if (!mounted) return;
    setState(() {
      _labels = labels;
      _unread = false;
    });
  }

  /// Runs [action] unless another is out — the account screen's guard,
  /// one send per tap.
  Future<void> _once(Future<void> Function() action) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await action();
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// Sends one write and, once the core took it, re-reads the labels.
  /// Answers whether it was taken. [typed] is what the person typed, for
  /// the sentence a name in use is answered with.
  ///
  /// A refusal is said and nothing else is sent: the row stays as it
  /// was, holding what was typed. Two refusals are the exception, and
  /// close the row and read the list again, because the row no longer
  /// draws what the account holds: `NoSuchLabel`, the label is gone, and
  /// `LabelNotInTrash`, a label restored meanwhile that belongs back
  /// among the active ones.
  Future<bool> _write(Future<void> Function() write, {String? typed}) async {
    try {
      await write();
    } on CoreRefused catch (refused) {
      _say(_sentenceFor(refused.failure, typed: typed));
      if (_outdatesTheRow(refused.failure)) await _forget();
      return false;
    } on Object {
      _say(_coreIsGone);
      return false;
    }
    await _read();
    return true;
  }

  bool _outdatesTheRow(Failure failure) => switch (failure) {
    Failure_NoSuchLabel() || Failure_LabelNotInTrash() => true,
    _ => false,
  };

  Future<void> _forget() async {
    if (!mounted) return;
    setState(() => _renaming = null);
    await _read();
  }

  /// An empty field closes the row and sends nothing, as the old
  /// client's did. Anything else — a space included — is sent as typed,
  /// and whether it is a name is the core's answer.
  Future<void> _create() async {
    final typed = _createController.text;
    if (typed.isEmpty) {
      _cancelCreate();
      return;
    }
    await _once(() async {
      final taken = await _write(
        () => widget.core.createLabel(typed),
        typed: typed,
      );
      if (taken && mounted) _cancelCreate();
    });
  }

  void _cancelCreate() {
    _createController.clear();
    _createFocus.unfocus();
    setState(() => _creating = false);
  }

  Future<void> _rename(Label label, String name) => _once(() async {
    final taken = await _write(
      () => widget.core.renameLabel(labelId: label.id, name: name),
      typed: name,
    );
    if (taken && mounted) setState(() => _renaming = null);
  });

  Future<void> _trash(Label label) => _once(() async {
    final confirmed = await confirmTrashLabel(context, name: label.name);
    if (!confirmed || !mounted) return;
    final taken = await _write(() => widget.core.trashLabel(label.id));
    if (taken && mounted) setState(() => _renaming = null);
  });

  Future<void> _restore(Label label) =>
      _once(() => _write(() => widget.core.restoreLabel(label.id)));

  Future<void> _purge(Label label) => _once(() async {
    final confirmed = await confirmPurgeLabel(context, name: label.name);
    if (!confirmed || !mounted) return;
    await _write(() => widget.core.purgeLabel(label.id));
  });

  /// One sentence per refusal, written here. Nothing the core answered
  /// — not the name a `LabelNameInUse` carries — is rendered; a name in
  /// use is named by what the person typed, which is their own text, as
  /// the old client named it.
  String _sentenceFor(Failure failure, {String? typed}) => switch (failure) {
    Failure_LabelNameEmpty() => 'A label needs a name.',
    Failure_LabelNameInUse() when typed != null => '"$typed" already exists',
    Failure_LabelNameInUse() => 'There is already a label with that name.',
    Failure_NoSuchLabel() => 'That label is no longer there.',
    Failure_LabelNotInTrash() => 'Restored on another device — not deleted.',
    Failure_SignedOut() => 'This device is no longer signed in to the account.',
    _ => 'Your labels could not be changed. Try again.',
  };

  void _say(String sentence) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..removeCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(sentence)));
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Edit labels')),
      body: _body(),
    );
  }

  Widget _body() {
    if (_unread) {
      return _Trouble(onRetry: _read);
    }
    final labels = _labels;
    if (labels == null) {
      return const Center(child: CircularProgressIndicator());
    }
    final rows = _Rows.of(labels);
    return ListView.builder(
      itemCount: rows.length,
      itemBuilder: (context, index) => rows.build(
        index,
        createRow: _createRow,
        activeRow: _activeRow,
        deletedRow: _deletedRow,
      ),
    );
  }

  Widget _createRow() => CreateLabelRow(
    controller: _createController,
    focusNode: _createFocus,
    creating: _creating,
    autofocus: widget.startCreating,
    onCancel: _cancelCreate,
    onSubmit: () => unawaited(_create()),
  );

  Widget _activeRow(Label label) {
    if (_renaming == label.id) {
      return RenameLabelRow(
        key: ValueKey('rename-${label.id}'),
        name: label.name,
        onDelete: () => unawaited(_trash(label)),
        onRenamed: (name) => unawaited(_rename(label, name)),
        onUnchanged: () => setState(() => _renaming = null),
      );
    }
    return LabelRow(
      key: ValueKey(label.id),
      name: label.name,
      onEdit: () => setState(() => _renaming = label.id),
    );
  }

  Widget _deletedRow(Label label) => DeletedLabelRow(
    key: ValueKey('deleted-${label.id}'),
    name: label.name,
    onRestore: _busy ? null : () => unawaited(_restore(label)),
    onDeleteForever: _busy ? null : () => unawaited(_purge(label)),
  );
}

const _coreIsGone = 'The app could not reach its own core. Try again.';

/// The rows the screen draws, in the order `Labels` answered: the
/// create row, the labels in use, and under their own heading the ones
/// in the label trash. Split on the answer's own `trashed` field; the
/// order within each part is the core's, untouched.
class _Rows {
  _Rows._(this.active, this.trashed);

  factory _Rows.of(List<Label> labels) => _Rows._(
    [
      for (final label in labels)
        if (!label.trashed) label,
    ],
    [
      for (final label in labels)
        if (label.trashed) label,
    ],
  );

  final List<Label> active;
  final List<Label> trashed;

  int get length =>
      1 + active.length + (trashed.isEmpty ? 0 : 1 + trashed.length);

  Widget build(
    int index, {
    required Widget Function() createRow,
    required Widget Function(Label label) activeRow,
    required Widget Function(Label label) deletedRow,
  }) {
    if (index == 0) return createRow();
    final inActive = index - 1;
    if (inActive < active.length) return activeRow(active[inActive]);
    final inTrashed = inActive - active.length - 1;
    if (inTrashed < 0) return const _TrashedHeading();
    return deletedRow(trashed[inTrashed]);
  }
}

class _TrashedHeading extends StatelessWidget {
  const _TrashedHeading();

  @override
  Widget build(BuildContext context) {
    return const Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [Divider(), DeletedLabelsHeading()],
    );
  }
}

/// The labels could not be read: said in this screen's words, with the
/// one thing there is to do about it.
class _Trouble extends StatelessWidget {
  const _Trouble({required this.onRetry});

  final Future<void> Function() onRetry;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text(
              'Your labels could not be read. Try again.',
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 16),
            FilledButton(
              onPressed: () => unawaited(onRetry()),
              child: const Text('Try again'),
            ),
          ],
        ),
      ),
    );
  }
}
