import 'dart:async';

import 'package:flutter/material.dart';

import '../../../core/core_bindings.dart';
import '../label_sheet_actions.dart';

/// Opens the label sheet over the notes [actions] was made for: every
/// label in [labels], in the order `LabelsCarried` answered them, each
/// ticked, dashed or empty by its `coverage`.
///
/// A tap on a ticked row takes the label off every note; a tap on a
/// dashed or an empty one puts it on every note — Keep's tri-state, and
/// the old client's. The field above the rows narrows them and offers
/// to create what was typed on every note.
///
/// **The marks are the core's answer and nothing else.** No tick moves
/// when a row is tapped: the row waits, and the marks are redrawn from
/// the `LabelsCarried` read that follows each write. A tap refused for
/// some notes therefore shows as the core's `Some`.
///
/// Like the colour sheet it is modal, stays open and applies live;
/// what it has to say it says inside itself, above whatever is under it.
Future<void> showLabelSheet(
  BuildContext context, {
  required LabelSheetActions actions,
  required List<CarriedLabel> labels,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    builder: (context) => _LabelSheet(actions: actions, labels: labels),
  );
}

class _LabelSheet extends StatefulWidget {
  const _LabelSheet({required this.actions, required this.labels});

  final LabelSheetActions actions;
  final List<CarriedLabel> labels;

  @override
  State<_LabelSheet> createState() => _LabelSheetState();
}

class _LabelSheetState extends State<_LabelSheet> {
  late List<CarriedLabel> _labels = widget.labels;
  final _field = TextEditingController();

  /// A write is out: no row and no create takes another until it lands.
  var _busy = false;

  String? _notice;

  @override
  void dispose() {
    _field.dispose();
    super.dispose();
  }

  String get _title {
    final count = widget.actions.noteIds.length;
    return count == 1 ? 'Label note' : 'Label $count notes';
  }

  /// The ids the core last matched to the field's text, or null when
  /// nothing typed has been answered yet.
  Set<String>? _matched;

  /// The rows the field lets through: those the core matched to what
  /// was typed, accents and `ß` folded there, in `LabelsCarried`'s
  /// order. While a match is out the rows last drawn stay. It chooses
  /// what is drawn and nothing else — whether two names are one label
  /// is the core's too.
  List<CarriedLabel> get _drawn {
    final matched = _matched;
    if (_field.text.isEmpty || matched == null) return _labels;
    return [
      for (final label in _labels)
        if (matched.contains(label.id)) label,
    ];
  }

  /// An empty field draws every row and asks nothing.
  void _typed() {
    final query = _field.text;
    setState(() {
      if (query.isEmpty) _matched = null;
    });
    if (query.isNotEmpty) unawaited(_match(query));
  }

  /// The notice is a failed match's, which the next match that answers
  /// takes back; a write's sentence stays until the next write.
  var _noticeIsFromAMatch = false;

  /// Draws the core's match for [query] if it is still what the field
  /// holds; a match that fails keeps the rows and says so.
  Future<void> _match(String query) async {
    final Set<String> matched;
    try {
      matched = await widget.actions.matching(query);
    } on Object {
      if (_stillTyped(query)) {
        setState(() {
          _notice = LabelSheetActions.couldNotRead;
          _noticeIsFromAMatch = true;
        });
      }
      return;
    }
    if (!_stillTyped(query)) return;
    setState(() {
      _matched = matched;
      if (_noticeIsFromAMatch) _notice = null;
      _noticeIsFromAMatch = false;
    });
  }

  bool _stillTyped(String query) => mounted && _field.text == query;

  Future<void> _tap(CarriedLabel label) =>
      _send(() => widget.actions.apply(label));

  /// Sends the name as typed; an empty field sends nothing.
  Future<void> _create() async {
    final typed = _field.text;
    if (typed.isEmpty) return;
    await _send(() => widget.actions.create(typed));
  }

  Future<void> _send(Future<LabelSheetAnswer> Function() write) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _notice = null;
      _noticeIsFromAMatch = false;
    });
    final answer = await write();
    // The sheet can be closed while the write is out; what it answered
    // then has nowhere to go.
    if (!mounted) return;
    setState(() {
      _busy = false;
      _labels = answer.labels ?? _labels;
      _notice = answer.sentence;
      _noticeIsFromAMatch = false;
      if (answer.created) {
        _field.clear();
        _matched = null;
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      // The sheet rides the keyboard, so the field stays in sight.
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(context).height * 0.7,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _Title(_title),
              _FilterField(
                controller: _field,
                onChanged: _typed,
                onSubmitted: _create,
              ),
              Flexible(
                child: _Rows(
                  typed: _field.text,
                  anyLabel: _labels.isNotEmpty,
                  drawn: _drawn,
                  onCreate: _busy ? null : _create,
                  onTap: _busy ? null : _tap,
                ),
              ),
              if (_notice case final notice?) _Notice(notice),
            ],
          ),
        ),
      ),
    );
  }
}

/// The create row while something is typed, then the labels the field
/// lets through; `No labels yet` when there are none and nothing typed.
class _Rows extends StatelessWidget {
  const _Rows({
    required this.typed,
    required this.anyLabel,
    required this.drawn,
    required this.onCreate,
    required this.onTap,
  });

  final String typed;
  final bool anyLabel;
  final List<CarriedLabel> drawn;

  /// Null while a write is out, which turns every row off.
  final VoidCallback? onCreate;
  final ValueChanged<CarriedLabel>? onTap;

  @override
  Widget build(BuildContext context) {
    if (!anyLabel && typed.isEmpty) return const _NoLabels();
    final offset = typed.isEmpty ? 0 : 1;
    final tap = onTap;
    return ListView.builder(
      shrinkWrap: true,
      itemCount: drawn.length + offset,
      itemBuilder: (context, index) {
        if (index < offset) return _CreateRow(typed: typed, onTap: onCreate);
        final label = drawn[index - offset];
        return _LabelRow(
          name: label.name,
          coverage: label.coverage,
          onPressed: tap == null ? null : () => tap(label),
        );
      },
    );
  }
}

class _Title extends StatelessWidget {
  const _Title(this.title);

  final String title;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
      child: Text(title, style: Theme.of(context).textTheme.titleMedium),
    );
  }
}

/// The old client's `Enter label name`: not focused on opening, since
/// the sheet is opened to tick a label far more often than to type one.
class _FilterField extends StatelessWidget {
  const _FilterField({
    required this.controller,
    required this.onChanged,
    required this.onSubmitted,
  });

  final TextEditingController controller;
  final VoidCallback onChanged;
  final VoidCallback onSubmitted;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: TextField(
        key: const ValueKey('label-sheet-field'),
        controller: controller,
        decoration: const InputDecoration(hintText: 'Enter label name'),
        textInputAction: TextInputAction.done,
        onChanged: (_) => onChanged(),
        onSubmitted: (_) => onSubmitted(),
      ),
    );
  }
}

/// `Create "<typed>"`, offered whatever the rows are: whether the name
/// is taken is the core's answer to the create, not a guess here.
class _CreateRow extends StatelessWidget {
  const _CreateRow({required this.typed, required this.onTap});

  final String typed;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    return ListTile(
      leading: const Icon(Icons.add),
      title: Text('Create "$typed"'),
      onTap: onTap,
    );
  }
}

/// One label: ticked when every note carries it, dashed when some do,
/// empty when none do. Off while a write is out.
class _LabelRow extends StatelessWidget {
  const _LabelRow({
    required this.name,
    required this.coverage,
    required this.onPressed,
  });

  final String name;
  final LabelCoverage coverage;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final pressed = onPressed;
    return CheckboxListTile(
      tristate: true,
      value: switch (coverage) {
        LabelCoverage.all => true,
        LabelCoverage.some => null,
        LabelCoverage.none => false,
      },
      secondary: const Icon(Icons.label_outline),
      title: Text(name),
      onChanged: pressed == null ? null : (_) => pressed(),
    );
  }
}

class _NoLabels extends StatelessWidget {
  const _NoLabels();

  @override
  Widget build(BuildContext context) {
    return const Padding(
      padding: EdgeInsets.fromLTRB(16, 16, 16, 24),
      child: Text('No labels yet'),
    );
  }
}

/// What the last tap or create left to say: a refusal, or marks that
/// could not be read again.
class _Notice extends StatelessWidget {
  const _Notice(this.sentence);

  final String sentence;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
      child: Text(
        sentence,
        style: TextStyle(color: Theme.of(context).colorScheme.error),
      ),
    );
  }
}
